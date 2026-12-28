// Package netcfg levanta y baja la interfaz WireGuard con enrutamiento de
// túnel completo (como wg-quick con AllowedIPs = 0.0.0.0/0) y deja fuera del
// túnel el tráfico marcado por las apps excluidas.
package netcfg

import (
	"cucuvpn/internal/msg"

	"bytes"
	"fmt"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"cucuvpn/internal/wgconf"
)

const (
	// Iface es la interfaz WireGuard que crea CucuVPN.
	Iface = "cucuvpn0"
	// FwMark marca el tráfico que NO va por el túnel: los paquetes cifrados del
	// propio WireGuard y los de las apps excluidas.
	FwMark uint32 = 0x6375
	// Table es la tabla de rutas del túnel.
	Table = 25461
	// CtMark marca en conntrack las conexiones que salen fuera del túnel.
	CtMark uint32 = 0x63756375
	// CtMarkIn marca en conntrack las conexiones que van por el túnel, para que
	// no cambien de camino a medias al modificar las reglas de exclusión.
	CtMarkIn uint32 = 0x63756376
	// TunnelMark obliga a un socket del servicio a ir por el túnel en cualquier
	// modo (test de velocidad).
	TunnelMark uint32 = 0x6376
	// NftTable es la tabla nftables propia (inet cucuvpn).
	NftTable = "cucuvpn"

	// SetConfPattern es el nombre de los ficheros temporales para `wg setconf`.
	SetConfPattern = "cucuvpn-setconf-*.conf"

	rulePrioSuppress = 32090
	rulePrioTunnel   = 32091
	defaultMTU       = 1420
)

// Runner ejecuta órdenes del sistema; se puede sustituir en las pruebas.
type Runner interface {
	Run(stdin string, name string, args ...string) (string, error)
}

// ExecRunner ejecuta las órdenes de verdad.
type ExecRunner struct{}

func (ExecRunner) Run(stdin, name string, args ...string) (string, error) {
	cmd := exec.Command(name, args...)
	if stdin != "" {
		cmd.Stdin = strings.NewReader(stdin)
	}
	var out, errb bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &errb
	if err := cmd.Run(); err != nil {
		msg := strings.TrimSpace(errb.String())
		if msg == "" {
			msg = err.Error()
		}
		return out.String(), fmt.Errorf("%s %s: %s", name, strings.Join(args, " "), msg)
	}
	return out.String(), nil
}

// Tunnel aplica y retira la configuración de red.
type Tunnel struct {
	R Runner
	// AppMatch: ver RulesetOptions.
	AppMatch string
	// TmpDir es donde se escribe un momento la configuración para `wg setconf`
	// (/etc/wireguard: el perfil AppArmor de wg en Ubuntu no deja leer otras rutas).
	TmpDir string
	// SetSysctl permite desactivar la escritura en /proc/sys en las pruebas.
	SetSysctl func(path, value string) error
	// Obfs arranca la ofuscación (wstunnel) si la configuración la pide.
	Obfs Obfuscator
}

// Obfuscator mete el tráfico WireGuard en HTTPS (ver el paquete obfs).
type Obfuscator interface {
	// Start devuelve el Endpoint local que hay que poner al peer.
	Start(o *wgconf.Obfuscation, wgPort int) (string, error)
	Stop()
}

// UpResult resume lo aplicado.
type UpResult struct {
	Warnings []*msg.Msg
}

// Up crea la interfaz y aplica rutas, reglas, nftables y DNS. Si algo falla,
// deshace el túnel pero deja las reglas nftables como estuvieran (con el kill
// switch, siguen bloqueando): decide quien llama.
func (t *Tunnel) Up(cfg *wgconf.Config, opts RulesetOptions) (res UpResult, err error) {
	t.DownTunnel()
	defer func() {
		if err != nil {
			t.DownTunnel()
		}
	}()
	res.Warnings = append(res.Warnings, cfg.Warnings...)

	if _, err = t.R.Run("", "ip", "link", "add", Iface, "type", "wireguard"); err != nil {
		return res, msg.New("tunnel.create_failed", "error", err)
	}
	if cfg.Obfuscation != nil {
		if err = t.startObfs(cfg); err != nil {
			return res, err
		}
	}
	if err = t.setConf(cfg); err != nil {
		return res, err
	}
	for _, a := range cfg.Addresses {
		if _, err = t.R.Run("", "ip", fam(a.Addr().Is6()), "address", "add", a.String(), "dev", Iface); err != nil {
			return res, err
		}
	}
	mtu := cfg.MTU
	if mtu == 0 {
		mtu = defaultMTU
	}
	if _, err = t.R.Run("", "ip", "link", "set", "mtu", strconv.Itoa(mtu), "up", "dev", Iface); err != nil {
		return res, err
	}

	has := map[bool]bool{}
	seen := map[string]bool{}
	for _, p := range cfg.Peers {
		for _, a := range p.AllowedIPs {
			if seen[a.String()] {
				continue
			}
			seen[a.String()] = true
			v6 := a.Addr().Is6()
			has[v6] = true
			if _, err = t.R.Run("", "ip", fam(v6), "route", "add", a.String(), "dev", Iface, "table", strconv.Itoa(Table)); err != nil {
				return res, err
			}
		}
	}
	for _, v6 := range []bool{false, true} {
		if !has[v6] {
			continue
		}
		if _, err = t.R.Run("", "ip", fam(v6), "rule", "add", "table", "main", "suppress_prefixlength", "0", "priority", strconv.Itoa(rulePrioSuppress)); err != nil {
			return res, err
		}
		if _, err = t.R.Run("", "ip", fam(v6), "rule", "add", "not", "fwmark", fmt.Sprintf("0x%x", FwMark), "table", strconv.Itoa(Table), "priority", strconv.Itoa(rulePrioTunnel)); err != nil {
			return res, err
		}
	}
	if !cfg.HasDefaultRoute4() {
		res.Warnings = append(res.Warnings, msg.New("tunnel.partial_ipv4"))
	}
	if t.SetSysctl != nil {
		// Igual que wg-quick: el filtro de ruta inversa debe tener en cuenta la marca.
		if e := t.SetSysctl("/proc/sys/net/ipv4/conf/all/src_valid_mark", "1"); e != nil {
			res.Warnings = append(res.Warnings, msg.New("tunnel.src_valid_mark", "error", e))
		}
	}

	blockV6 := !cfg.HasDefaultRoute6()
	opts.BlockIPv6 = blockV6
	opts.Blocked = false
	opts.TunnelNets = TunnelNets(cfg)
	if err = t.ApplyRuleset(opts); err != nil {
		return res, msg.New("tunnel.nft_failed", "error", err)
	}
	if blockV6 {
		res.Warnings = append(res.Warnings, msg.New("tunnel.no_ipv6"))
	}

	res.Warnings = append(res.Warnings, t.setDNS(cfg)...)
	return res, nil
}

// startObfs arranca wstunnel y pone su dirección local como Endpoint del peer
// (la configuración ya comprobó que hay un solo peer y tiene Endpoint).
func (t *Tunnel) startObfs(cfg *wgconf.Config) error {
	if t.Obfs == nil {
		return msg.New("obfs.no_wstunnel", "path", "wstunnel")
	}
	_, port, err := net.SplitHostPort(cfg.Peers[0].Endpoint)
	if err != nil {
		return err
	}
	wgPort, _ := strconv.Atoi(port)
	ep, err := t.Obfs.Start(cfg.Obfuscation, wgPort)
	if err != nil {
		return err
	}
	cfg.Peers[0].Endpoint = ep
	return nil
}

func (t *Tunnel) setConf(cfg *wgconf.Config) error {
	f, err := os.CreateTemp(t.TmpDir, SetConfPattern)
	if err != nil {
		return err
	}
	defer os.Remove(f.Name())
	if err := f.Chmod(0o600); err != nil {
		f.Close()
		return err
	}
	if _, err := f.WriteString(cfg.SetConf(FwMark)); err != nil {
		f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if _, err := t.R.Run("", "wg", "setconf", Iface, f.Name()); err != nil {
		return msg.New("tunnel.wg_rejected", "error", err)
	}
	return nil
}

// FallbackDNS se usa, a través del túnel, si el .conf no trae «DNS =»: así las
// consultas nunca van a los servidores de la red local.
var FallbackDNS = []string{"1.1.1.1", "9.9.9.9"}

func (t *Tunnel) setDNS(cfg *wgconf.Config) []*msg.Msg {
	var warns []*msg.Msg
	var servers []string
	for _, d := range cfg.DNSServers {
		servers = append(servers, d.String())
	}
	if len(servers) == 0 {
		servers = FallbackDNS
		warns = append(warns, msg.New("dns.fallback", "dns1", FallbackDNS[0], "dns2", FallbackDNS[1]))
	}
	args := append([]string{"dns", Iface}, servers...)
	if _, err := t.R.Run("", "resolvectl", args...); err != nil {
		return append(warns, msg.New("dns.resolved_failed", "error", err))
	}
	// «~.» hace que todas las consultas vayan a los DNS del túnel.
	dom := append([]string{"domain", Iface, "~."}, cfg.DNSSearch...)
	if _, err := t.R.Run("", "resolvectl", dom...); err != nil {
		warns = append(warns, msg.New("dns.domain_failed", "error", err))
	}
	if _, err := t.R.Run("", "resolvectl", "default-route", Iface, "yes"); err != nil {
		warns = append(warns, msg.New("dns.default_failed", "error", err))
	}
	return warns
}

// RunNft ejecuta un guion de nftables (una transacción).
func (t *Tunnel) RunNft(script string) error {
	if script == "" {
		return nil
	}
	_, err := t.R.Run(script, "nft", "-f", "-")
	return err
}

// ApplyRuleset sustituye la tabla nftables de forma atómica.
func (t *Tunnel) ApplyRuleset(o RulesetOptions) error {
	if o.Iface == "" {
		o.Iface = Iface
	}
	if o.AppMatch == "" {
		o.AppMatch = t.AppMatch
	}
	return t.RunNft(ReplaceScript(o))
}

// TunnelNets devuelve los DNS del túnel y las AllowedIPs que no son ruta por
// defecto: en modo «solo lo seleccionado» siguen yendo por el túnel.
func TunnelNets(cfg *wgconf.Config) []netip.Prefix {
	var out []netip.Prefix
	for _, d := range cfg.DNSServers {
		out = append(out, netip.PrefixFrom(d, d.BitLen()))
	}
	if len(cfg.DNSServers) == 0 {
		for _, s := range FallbackDNS {
			a := netip.MustParseAddr(s)
			out = append(out, netip.PrefixFrom(a, a.BitLen()))
		}
	}
	for _, p := range cfg.Peers {
		for _, a := range p.AllowedIPs {
			if a.Bits() > 0 {
				out = append(out, a.Masked())
			}
		}
	}
	return out
}

// RemoveRuleset quita la tabla nftables (y con ella el kill switch).
func (t *Tunnel) RemoveRuleset() {
	t.R.Run("", "nft", "delete", "table", "inet", NftTable)
}

// Down retira todo: túnel y reglas nftables.
func (t *Tunnel) Down() {
	t.DownTunnel()
	t.RemoveRuleset()
}

// DownTunnel retira interfaz, rutas, reglas de enrutamiento y DNS, pero deja la
// tabla nftables (no falla si no hay nada).
func (t *Tunnel) DownTunnel() {
	t.R.Run("", "resolvectl", "revert", Iface)
	for _, v6 := range []bool{false, true} {
		for _, prio := range []int{rulePrioTunnel, rulePrioSuppress} {
			for i := 0; i < 8; i++ {
				if _, err := t.R.Run("", "ip", fam(v6), "rule", "del", "priority", strconv.Itoa(prio)); err != nil {
					break
				}
			}
		}
		t.R.Run("", "ip", fam(v6), "route", "flush", "table", strconv.Itoa(Table))
	}
	t.R.Run("", "ip", "link", "del", Iface)
	if t.Obfs != nil {
		t.Obfs.Stop()
	}
}

func fam(v6 bool) string {
	if v6 {
		return "-6"
	}
	return "-4"
}

// PeerStatus es el estado de un peer según `wg show dump`.
type PeerStatus struct {
	PublicKey     string    `json:"publicKey"`
	Endpoint      string    `json:"endpoint"`
	LastHandshake time.Time `json:"lastHandshake"`
	RxBytes       int64     `json:"rxBytes"`
	TxBytes       int64     `json:"txBytes"`
}

// Stats lee el estado de la interfaz.
func (t *Tunnel) Stats() ([]PeerStatus, error) {
	out, err := t.R.Run("", "wg", "show", Iface, "dump")
	if err != nil {
		return nil, err
	}
	return ParseDump(out), nil
}

// ParseDump interpreta la salida de `wg show <iface> dump`.
func ParseDump(out string) []PeerStatus {
	var peers []PeerStatus
	lines := strings.Split(strings.TrimSpace(out), "\n")
	for i, line := range lines {
		if i == 0 {
			continue // línea de la interfaz
		}
		f := strings.Split(line, "\t")
		if len(f) < 8 {
			continue
		}
		p := PeerStatus{PublicKey: f[0], Endpoint: f[2]}
		if p.Endpoint == "(none)" {
			p.Endpoint = ""
		}
		if ts, _ := strconv.ParseInt(f[4], 10, 64); ts > 0 {
			p.LastHandshake = time.Unix(ts, 0)
		}
		p.RxBytes, _ = strconv.ParseInt(f[5], 10, 64)
		p.TxBytes, _ = strconv.ParseInt(f[6], 10, 64)
		peers = append(peers, p)
	}
	return peers
}
