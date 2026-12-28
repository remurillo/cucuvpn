package netcfg

import (
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"

	"cucuvpn/internal/wgconf"
)

const resetBatchSize = 32

// ProtectedEndpoints devuelve los destinos (IP y puerto) del propio túnel y su
// ofuscación, para no cerrar nunca sus sockets al reiniciar conexiones.
func ProtectedEndpoints(cfg *wgconf.Config) []netip.AddrPort {
	if cfg == nil {
		return nil
	}
	var out []netip.AddrPort
	seen := map[netip.AddrPort]bool{}
	add := func(ap netip.AddrPort) {
		if !ap.IsValid() || ap.Port() == 0 {
			return
		}
		a := ap.Addr().Unmap()
		if a.IsLoopback() || a.IsUnspecified() {
			return
		}
		ap = netip.AddrPortFrom(a, ap.Port())
		if !seen[ap] {
			seen[ap] = true
			out = append(out, ap)
		}
	}
	if o := cfg.Obfuscation; o != nil && o.Addr.IsValid() && o.Port > 0 && o.Port <= 65535 {
		add(netip.AddrPortFrom(o.Addr, uint16(o.Port)))
	}
	for _, p := range cfg.Peers {
		if ap, err := netip.ParseAddrPort(p.Endpoint); err == nil {
			add(ap)
		}
	}
	return out
}

// TunnelAddrs devuelve las IPs locales de la interfaz del túnel.
func TunnelAddrs(cfg *wgconf.Config) []netip.Addr {
	if cfg == nil {
		return nil
	}
	var out []netip.Addr
	seen := map[netip.Addr]bool{}
	for _, p := range cfg.Addresses {
		a := p.Addr().Unmap()
		if !a.IsValid() || a.IsLoopback() || a.IsUnspecified() || seen[a] {
			continue
		}
		seen[a] = true
		out = append(out, a)
	}
	return out
}

// IfaceAddrs devuelve las IPs globales/privadas asignadas ahora mismo a name.
func IfaceAddrs(name string) []netip.Addr {
	iface, err := net.InterfaceByName(name)
	if err != nil {
		return nil
	}
	ifAddrs, err := iface.Addrs()
	if err != nil {
		return nil
	}
	var out []netip.Addr
	for _, a := range ifAddrs {
		ipNet, ok := a.(*net.IPNet)
		if !ok {
			continue
		}
		if addr, ok := netip.AddrFromSlice(ipNet.IP); ok {
			addr = addr.Unmap()
			if !addr.IsLoopback() && !addr.IsLinkLocalUnicast() && !addr.IsUnspecified() {
				out = append(out, addr)
			}
		}
	}
	return out
}

// ResetConnections cierra las conexiones TCP y UDP activas hacia los prefijos
// indicados (mediante `ss -K`), para que los clientes (como SFTP/SSH con
// ControlMaster) reconecten enseguida por el camino nuevo en lugar de quedarse
// colgados o atrapados en el anterior.
//
// Nunca cierra conexiones hacia loopback ni hacia los endpoints en protect.
// Devuelve el número de sockets cerrados.
func (t *Tunnel) ResetConnections(prefixes []netip.Prefix, protect []netip.AddrPort) (int, error) {
	clean := cleanResetPrefixes(prefixes)
	if len(clean) == 0 {
		return 0, nil
	}
	excludes := resetExcludeArgs(protect)
	closed := 0
	var firstErr error
	for i := 0; i < len(clean); i += resetBatchSize {
		end := i + resetBatchSize
		if end > len(clean) {
			end = len(clean)
		}
		args := make([]string, 0, 8+3*(end-i)+len(excludes))
		args = append(args, "-K", "-n", "-H", "-t", "-u", "(")
		for j, p := range clean[i:end] {
			if j > 0 {
				args = append(args, "or")
			}
			args = append(args, "dst", p.String())
		}
		args = append(args, ")")
		args = append(args, excludes...)
		out, err := t.R.Run("", "ss", args...)
		closed += countNonEmptyLines(out)
		if err != nil && firstErr == nil {
			firstErr = err
		}
	}
	return closed, firstErr
}

// ResetSourceConnections cierra las conexiones TCP y UDP activas ligadas a las
// direcciones locales indicadas (las IPs del túnel al desconectar): una vez
// borrada la interfaz WireGuard esos sockets quedan huérfanos y colgados.
func (t *Tunnel) ResetSourceConnections(addrs []netip.Addr) (int, error) {
	var clean []netip.Prefix
	seen := map[netip.Addr]bool{}
	for _, a := range addrs {
		a = a.Unmap()
		if !a.IsValid() || a.IsLoopback() || a.IsUnspecified() || seen[a] {
			continue
		}
		seen[a] = true
		clean = append(clean, netip.PrefixFrom(a, a.BitLen()))
	}
	if len(clean) == 0 {
		return 0, nil
	}
	args := make([]string, 0, 8+3*len(clean))
	args = append(args, "-K", "-n", "-H", "-t", "-u", "(")
	for i, p := range clean {
		if i > 0 {
			args = append(args, "or")
		}
		args = append(args, "src", p.String())
	}
	args = append(args, ")")
	out, err := t.R.Run("", "ss", args...)
	return countNonEmptyLines(out), err
}

// CaptureFilter indica qué conexiones previas a conectar el túnel deben
// reiniciarse porque su tráfico pasa ahora a ir por la VPN (y su IP origen
// física ya no sirve dentro del túnel).
type CaptureFilter struct {
	Mode         string
	AllowLAN     bool
	BlockIPv6    bool
	TunnelAddrs  []netip.Addr
	AllowedIPs   []netip.Prefix
	TunnelNets   []netip.Prefix
	SelectedNets []netip.Prefix
	SelectedPids map[int]bool
	Protect      []netip.AddrPort
}

type sockTuple struct {
	proto string // "tcp" o "udp"
	local netip.AddrPort
	peer  netip.AddrPort
	pids  []int
}

// ResetCapturedConnections cierra las conexiones abiertas antes de conectar el
// túnel que acaban de quedar capturadas por el enrutamiento de la VPN. Respeta
// loopback, red local (si AllowLAN), direcciones excluidas, apps en el grupo de
// exclusión y los endpoints del propio túnel.
func (t *Tunnel) ResetCapturedConnections(f CaptureFilter) (int, error) {
	out, err := t.R.Run("", "ss", "-n", "-H", "-t", "-u", "-p")
	if err != nil {
		return 0, err
	}
	var tcpKill, udpKill []sockTuple
	for _, s := range parseSockets(out) {
		if !f.shouldReset(s) {
			continue
		}
		if s.proto == "tcp" {
			tcpKill = append(tcpKill, s)
		} else if s.proto == "udp" {
			udpKill = append(udpKill, s)
		}
	}
	closed := 0
	var firstErr error
	for _, group := range []struct {
		flag   string
		tuples []sockTuple
	}{
		{"-t", tcpKill},
		{"-u", udpKill},
	} {
		n, e := t.killTuples(group.flag, group.tuples)
		closed += n
		if e != nil && firstErr == nil {
			firstErr = e
		}
	}
	return closed, firstErr
}

// ResetPidConnections cierra las conexiones TCP y UDP activas de los procesos
// indicados (al meter o sacar una app abierta de la VPN), para que sus sockets
// persistentes (HTTP/2, QUIC, SSH...) reconecten enseguida por el camino nuevo.
// Respeta loopback, DHCP, red local (si allowLAN) y los endpoints en protect.
func (t *Tunnel) ResetPidConnections(pids map[int]bool, allowLAN bool, protect []netip.AddrPort) (int, error) {
	if len(pids) == 0 {
		return 0, nil
	}
	out, err := t.R.Run("", "ss", "-n", "-H", "-t", "-u", "-p")
	if err != nil {
		return 0, err
	}
	var tcpKill, udpKill []sockTuple
	for _, s := range parseSockets(out) {
		if !shouldResetPidSocket(s, pids, allowLAN, protect) {
			continue
		}
		if s.proto == "tcp" {
			tcpKill = append(tcpKill, s)
		} else if s.proto == "udp" {
			udpKill = append(udpKill, s)
		}
	}
	closed := 0
	var firstErr error
	for _, group := range []struct {
		flag   string
		tuples []sockTuple
	}{
		{"-t", tcpKill},
		{"-u", udpKill},
	} {
		n, e := t.killTuples(group.flag, group.tuples)
		closed += n
		if e != nil && firstErr == nil {
			firstErr = e
		}
	}
	return closed, firstErr
}

func shouldResetPidSocket(s sockTuple, pids map[int]bool, allowLAN bool, protect []netip.AddrPort) bool {
	matched := false
	for _, pid := range s.pids {
		if pids[pid] {
			matched = true
			break
		}
	}
	if !matched {
		return false
	}
	ra := s.peer.Addr()
	if !s.local.Addr().IsValid() || !ra.IsValid() {
		return false
	}
	if ra.IsLoopback() || ra.IsUnspecified() || ra.IsMulticast() || ra.IsLinkLocalUnicast() {
		return false
	}
	if s.proto == "udp" && (s.peer.Port() == 67 || s.peer.Port() == 547) {
		return false
	}
	if allowLAN && isLAN(ra) {
		return false
	}
	for _, ep := range protect {
		if ep.Addr().Unmap() == ra && ep.Port() == s.peer.Port() {
			return false
		}
	}
	return true
}

func (t *Tunnel) killTuples(protoFlag string, tuples []sockTuple) (int, error) {
	if len(tuples) == 0 {
		return 0, nil
	}
	closed := 0
	var firstErr error
	for i := 0; i < len(tuples); i += resetBatchSize {
		end := i + resetBatchSize
		if end > len(tuples) {
			end = len(tuples)
		}
		batch := tuples[i:end]
		args := make([]string, 0, 8+14*len(batch))
		args = append(args, "-K", "-n", "-H", protoFlag, "(")
		for j, s := range batch {
			if j > 0 {
				args = append(args, "or")
			}
			lp := netip.PrefixFrom(s.local.Addr(), s.local.Addr().BitLen())
			rp := netip.PrefixFrom(s.peer.Addr(), s.peer.Addr().BitLen())
			args = append(args,
				"(",
				"src", lp.String(), "and", "sport", "=", fmt.Sprintf(":%d", s.local.Port()),
				"and",
				"dst", rp.String(), "and", "dport", "=", fmt.Sprintf(":%d", s.peer.Port()),
				")",
			)
		}
		args = append(args, ")")
		out, err := t.R.Run("", "ss", args...)
		closed += countNonEmptyLines(out)
		if err != nil && firstErr == nil {
			firstErr = err
		}
	}
	return closed, firstErr
}

func (f *CaptureFilter) shouldReset(s sockTuple) bool {
	la, ra := s.local.Addr(), s.peer.Addr()
	if !la.IsValid() || !ra.IsValid() {
		return false
	}
	// Ya nace en el túnel.
	for _, ta := range f.TunnelAddrs {
		if la == ta.Unmap() {
			return false
		}
	}
	// Loopback, DHCP y destinos locales/multidifusión.
	if ra.IsLoopback() || ra.IsUnspecified() || ra.IsMulticast() || ra.IsLinkLocalUnicast() {
		return false
	}
	if s.proto == "udp" && (s.peer.Port() == 67 || s.peer.Port() == 547) {
		return false
	}
	if f.AllowLAN && isLAN(ra) {
		return false
	}
	for _, ep := range f.Protect {
		if ep.Addr().Unmap() == ra && ep.Port() == s.peer.Port() {
			return false
		}
	}
	// Solo si el túnel enruta este destino (o bloquea IPv6 fuera del túnel).
	routed := containsPrefixAddr(f.AllowedIPs, ra)
	if !routed && !(ra.Is6() && f.BlockIPv6) {
		return false
	}
	appSelected := false
	for _, pid := range s.pids {
		if f.SelectedPids[pid] {
			appSelected = true
			break
		}
	}
	netSelected := containsPrefixAddr(f.SelectedNets, ra)
	if f.Mode == ModeInclude {
		return appSelected || netSelected || containsPrefixAddr(f.TunnelNets, ra)
	}
	// ModeExclude: todo va por el túnel salvo lo seleccionado.
	return !appSelected && !netSelected
}

func parseSockets(out string) []sockTuple {
	var res []sockTuple
	for _, line := range strings.Split(out, "\n") {
		fields := strings.Fields(line)
		if len(fields) < 6 {
			continue
		}
		proto := fields[0]
		if proto != "tcp" && proto != "udp" {
			continue
		}
		local, ok1 := parseSSAddrPort(fields[4])
		peer, ok2 := parseSSAddrPort(fields[5])
		if !ok1 || !ok2 {
			continue
		}
		var pids []int
		if len(fields) >= 7 {
			pids = parseSSPids(strings.Join(fields[6:], " "))
		}
		res = append(res, sockTuple{proto: proto, local: local, peer: peer, pids: pids})
	}
	return res
}

func parseSSAddrPort(s string) (netip.AddrPort, bool) {
	if i := strings.IndexByte(s, '%'); i >= 0 {
		if j := strings.IndexAny(s[i:], "]:"); j >= 0 {
			s = s[:i] + s[i+j:]
		}
	}
	ap, err := netip.ParseAddrPort(s)
	if err != nil {
		return netip.AddrPort{}, false
	}
	return netip.AddrPortFrom(ap.Addr().Unmap(), ap.Port()), true
}

func parseSSPids(s string) []int {
	var pids []int
	for {
		i := strings.Index(s, "pid=")
		if i < 0 {
			break
		}
		s = s[i+4:]
		j := 0
		for j < len(s) && s[j] >= '0' && s[j] <= '9' {
			j++
		}
		if j > 0 {
			if n, err := strconv.Atoi(s[:j]); err == nil {
				pids = append(pids, n)
			}
			s = s[j:]
		}
	}
	return pids
}

func containsPrefixAddr(ps []netip.Prefix, a netip.Addr) bool {
	for _, p := range ps {
		if p.Contains(a) {
			return true
		}
	}
	return false
}

var broadcast4 = netip.MustParseAddr("255.255.255.255")

func isLAN(a netip.Addr) bool {
	return a.IsPrivate() || a.IsLinkLocalUnicast() || a.IsLinkLocalMulticast() || a.IsMulticast() || a == broadcast4
}

func cleanResetPrefixes(prefixes []netip.Prefix) []netip.Prefix {
	var out []netip.Prefix
	seen := map[netip.Prefix]bool{}
	for _, p := range prefixes {
		if !p.IsValid() {
			continue
		}
		if p.Addr().Is4In6() && p.Bits() >= 96 {
			p = netip.PrefixFrom(p.Addr().Unmap(), p.Bits()-96)
		}
		p = p.Masked()
		if p.Addr().IsLoopback() {
			continue
		}
		if !seen[p] {
			seen[p] = true
			out = append(out, p)
		}
	}
	return out
}

func resetExcludeArgs(protect []netip.AddrPort) []string {
	args := []string{
		"and", "not", "dst", "127.0.0.0/8",
		"and", "not", "dst", "::1/128",
	}
	seen := map[netip.AddrPort]bool{}
	for _, ep := range protect {
		if !ep.IsValid() || ep.Port() == 0 {
			continue
		}
		a := ep.Addr().Unmap()
		if a.IsLoopback() || a.IsUnspecified() {
			continue
		}
		ep = netip.AddrPortFrom(a, ep.Port())
		if seen[ep] {
			continue
		}
		seen[ep] = true
		p := netip.PrefixFrom(a, a.BitLen())
		args = append(args, "and", "not", "(", "dst", p.String(), "and", "dport", "=", fmt.Sprintf(":%d", ep.Port()), ")")
	}
	return args
}

func countNonEmptyLines(s string) int {
	n := 0
	for _, line := range strings.Split(s, "\n") {
		if strings.TrimSpace(line) != "" {
			n++
		}
	}
	return n
}
