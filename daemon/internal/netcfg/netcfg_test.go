package netcfg

import (
	"net/netip"
	"os/exec"
	"strings"
	"testing"

	"cucuvpn/internal/wgconf"
)

type fakeRunner struct{ cmds []string }

func (f *fakeRunner) Run(stdin, name string, args ...string) (string, error) {
	f.cmds = append(f.cmds, name+" "+strings.Join(args, " "))
	return "", nil
}

const conf = `[Interface]
PrivateKey = yAnz5TF+lXXJte14tji3zlMNq+hd2rYUIgJBgB3fBmk=
Address = 10.66.0.2/32
DNS = 10.66.0.1
[Peer]
PublicKey = xTIBA5rboUvnH4htodjb6e697QjLERt1NAB4mZqp8Dg=
AllowedIPs = 0.0.0.0/0
Endpoint = 192.0.2.1:51820
`

func TestUpOrden(t *testing.T) {
	cfg, err := wgconf.Parse(conf)
	if err != nil {
		t.Fatal(err)
	}
	r := &fakeRunner{}
	tu := &Tunnel{R: r, AppMatch: "meta cgroup 0x63750001", TmpDir: t.TempDir()}
	res, err := tu.Up(cfg, RulesetOptions{AllowLAN: true, ResolvedUID: 990})
	if err != nil {
		t.Fatal(err)
	}
	all := strings.Join(r.cmds, "\n")
	for _, want := range []string{
		"ip link add cucuvpn0 type wireguard",
		"wg setconf cucuvpn0",
		"ip -4 address add 10.66.0.2/32 dev cucuvpn0",
		"ip -4 route add 0.0.0.0/0 dev cucuvpn0 table 25461",
		"ip -4 rule add not fwmark 0x6375 table 25461 priority 32091",
		"nft -f -",
		"resolvectl domain cucuvpn0 ~.",
	} {
		if !strings.Contains(all, want) {
			t.Errorf("falta %q en:\n%s", want, all)
		}
	}
	if strings.Contains(all, "ip -6 rule add") {
		t.Error("no debe haber reglas IPv6 si el túnel no tiene IPv6")
	}
	found := false
	for _, w := range res.Warnings {
		found = found || strings.Contains(w.Error(), "IPv6")
	}
	if !found {
		t.Error("falta el aviso de bloqueo IPv6")
	}
}

// La sintaxis nftables se comprueba con «nft -c» dentro de un espacio de
// nombres de usuario y red (no hace falta ser root).
func TestRulesetSintaxis(t *testing.T) {
	if _, err := exec.LookPath("nft"); err != nil {
		t.Skip("nft no instalado")
	}
	tn := []netip.Prefix{netip.MustParsePrefix("10.66.0.1/32"), netip.MustParsePrefix("fd00::/64")}
	var cases []RulesetOptions
	for _, m := range []string{"meta cgroup 0x63750001", `socket cgroupv2 level 1 "user.slice"`} {
		for _, mode := range []string{ModeExclude, ModeInclude} {
			cases = append(cases,
				RulesetOptions{Iface: Iface, AppMatch: m, Mode: mode, BlockIPv6: true, AllowLAN: true, ResolvedUID: 990, TunnelNets: tn},
				RulesetOptions{Iface: Iface, AppMatch: m, Mode: mode, KillSwitch: true, ResolvedUID: -1},
				RulesetOptions{Iface: Iface, AppMatch: m, Mode: mode, KillSwitch: true, Blocked: true, AllowLAN: true},
			)
		}
	}
	for _, o := range cases {
		m := o.AppMatch
		rs := ReplaceScript(o)
		cmd := exec.Command("unshare", "-rn", "nft", "-c", "-f", "-")
		cmd.Stdin = strings.NewReader(rs)
		if out, err := cmd.CombinedOutput(); err != nil {
			if strings.Contains(string(out), "unshare") {
				t.Skipf("sin espacios de nombres de usuario: %s", out)
			}
			t.Errorf("nft rechaza las reglas (%s): %v\n%s\n%s", m, err, out, rs)
		}
	}
}

func TestParseDump(t *testing.T) {
	out := "priv\tpub\t0\t0x6375\npeerpub\t(none)\t192.0.2.1:51820\t0.0.0.0/0\t1700000000\t1234\t5678\t25\n"
	p := ParseDump(out)
	if len(p) != 1 || p[0].RxBytes != 1234 || p[0].TxBytes != 5678 || p[0].Endpoint != "192.0.2.1:51820" || p[0].LastHandshake.Unix() != 1700000000 {
		t.Fatalf("dump mal interpretado: %+v", p)
	}
}

func TestScriptsDirecciones(t *testing.T) {
	n4 := []netip.Prefix{netip.MustParsePrefix("203.0.113.5/32"), netip.MustParsePrefix("10.20.0.0/16")}
	s := NetsScript(n4, nil)
	if !strings.Contains(s, "flush set inet cucuvpn sel_net4") || !strings.Contains(s, "add element inet cucuvpn sel_net4 { 203.0.113.5/32, 10.20.0.0/16 }") || strings.Contains(s, "add element inet cucuvpn sel_net6") {
		t.Errorf("guion de redes incorrecto:\n%s", s)
	}
	d := DomainAddrsScript([]netip.Addr{netip.MustParseAddr("203.0.113.7"), netip.MustParseAddr("2001:db8::7")})
	if !strings.Contains(d, "sel_dom4 { 203.0.113.7 timeout 6h }") || !strings.Contains(d, "sel_dom6 { 2001:db8::7 timeout 6h }") {
		t.Errorf("guion de dominios incorrecto:\n%s", d)
	}
	rs := Ruleset(RulesetOptions{Iface: Iface, AppMatch: "meta cgroup 0x63750001"})
	for _, want := range []string{
		"set sel_net4",
		"ct mark 0x63756375 meta mark set 0x6375 return",
		"ct mark 0x63756376 return",
		"meta mark 0x6375 return",
		"ip daddr @sel_net4 ct mark set 0x63756375 meta mark set 0x6375 return",
		"ip6 daddr @sel_dom6 ct mark set 0x63756375 meta mark set 0x6375 return",
		"\t\tct mark set 0x63756376\n\t}",
	} {
		if !strings.Contains(rs, want) {
			t.Errorf("falta %q en las reglas:\n%s", want, rs)
		}
	}
}

type outputRunner struct {
	cmds []string
	out  string
}

func (f *outputRunner) Run(stdin, name string, args ...string) (string, error) {
	f.cmds = append(f.cmds, name+" "+strings.Join(args, " "))
	return f.out, nil
}

func TestResetConnections(t *testing.T) {
	r := &outputRunner{out: "tcp ESTAB 0 0 10.66.0.2:41234 203.0.113.5:22\n"}
	tu := &Tunnel{R: r}

	// Loopback solo: no debe ejecutar ss.
	closed, err := tu.ResetConnections([]netip.Prefix{netip.MustParsePrefix("127.0.0.1/32"), netip.MustParsePrefix("::1/128")}, nil)
	if err != nil || closed != 0 || len(r.cmds) != 0 {
		t.Fatalf("loopback no debería ejecutar ss: closed=%d err=%v cmds=%v", closed, err, r.cmds)
	}

	protect := []netip.AddrPort{netip.MustParseAddrPort("203.0.113.5:51820")}
	prefixes := []netip.Prefix{
		netip.MustParsePrefix("203.0.113.5/32"),
		netip.MustParsePrefix("203.0.113.5/32"), // duplicado
		netip.MustParsePrefix("2001:db8::/32"),
		netip.MustParsePrefix("127.0.0.1/32"), // loopback ignorado
	}
	closed, err = tu.ResetConnections(prefixes, protect)
	if err != nil {
		t.Fatal(err)
	}
	if closed != 1 {
		t.Fatalf("closed = %d; se esperaba 1", closed)
	}
	if len(r.cmds) != 1 {
		t.Fatalf("se esperaba 1 llamada a ss, hubo %d: %v", len(r.cmds), r.cmds)
	}
	want := "ss -K -n -H -t -u ( dst 203.0.113.5/32 or dst 2001:db8::/32 ) and not dst 127.0.0.0/8 and not dst ::1/128 and not ( dst 203.0.113.5/32 and dport = :51820 )"
	if r.cmds[0] != want {
		t.Errorf("orden ss:\n got: %s\nwant: %s", r.cmds[0], want)
	}
}

func TestProtectedEndpoints(t *testing.T) {
	cfg, err := wgconf.Parse(strings.Replace(conf, "[Peer]", "# CucuVPN-Obfuscation = wss://198.51.100.9:443/sec\n[Peer]", 1))
	if err != nil {
		t.Fatal(err)
	}
	cfg.Obfuscation.Addr = netip.MustParseAddr("198.51.100.9")
	cfg.Peers[0].Endpoint = "127.0.0.1:40000"
	got := ProtectedEndpoints(cfg)
	if len(got) != 1 || got[0].String() != "198.51.100.9:443" {
		t.Fatalf("ProtectedEndpoints = %v", got)
	}
}

func TestResetSourceConnections(t *testing.T) {
	r := &outputRunner{out: "tcp ESTAB 0 0 10.66.0.2:41234 198.51.100.42:22\n"}
	tu := &Tunnel{R: r}
	closed, err := tu.ResetSourceConnections([]netip.Addr{
		netip.MustParseAddr("10.66.0.2"),
		netip.MustParseAddr("10.66.0.2"),
		netip.MustParseAddr("127.0.0.1"),
		netip.MustParseAddr("fd00::2"),
	})
	if err != nil || closed != 1 || len(r.cmds) != 1 {
		t.Fatalf("ResetSourceConnections: closed=%d err=%v cmds=%v", closed, err, r.cmds)
	}
	want := "ss -K -n -H -t -u ( src 10.66.0.2/32 or src fd00::2/128 )"
	if r.cmds[0] != want {
		t.Errorf("orden ss:\n got: %s\nwant: %s", r.cmds[0], want)
	}
}

type scriptRunner struct {
	cmds    []string
	listOut string
	killOut string
}

func (s *scriptRunner) Run(stdin, name string, args ...string) (string, error) {
	cmd := name + " " + strings.Join(args, " ")
	s.cmds = append(s.cmds, cmd)
	if name == "ss" && len(args) > 0 && args[0] == "-K" {
		return s.killOut, nil
	}
	return s.listOut, nil
}

func TestResetCapturedConnections(t *testing.T) {
	const ssOut = `tcp ESTAB 0 0 192.168.1.50:45000 198.51.100.42:22 users:(("ssh",pid=59931,fd=3))
tcp ESTAB 0 0 192.168.1.50:45001 203.0.113.5:22 users:(("ssh",pid=59932,fd=3))
udp ESTAB 0 0 192.168.1.50:55094 203.0.113.44:443 users:(("chrome",pid=9641,fd=36))
udp ESTAB 0 0 192.168.1.50%eth0:68 192.168.1.1:67
tcp ESTAB 0 0 192.168.1.50:40000 192.168.1.10:445 users:(("gvfsd-smb",pid=4000,fd=9))
tcp ESTAB 0 0 127.0.0.1:41000 127.0.0.1:5432 users:(("app",pid=4001,fd=4))
tcp ESTAB 0 0 192.168.1.50:42000 198.51.100.9:443 users:(("wstunnel",pid=4002,fd=5))
tcp ESTAB 0 0 10.66.0.2:53780 198.51.100.55:993 users:(("mail-app",pid=5271,fd=134))
`
	r := &scriptRunner{listOut: ssOut, killOut: "tcp ESTAB 0 0 192.168.1.50:45000 198.51.100.42:22\n"}
	tu := &Tunnel{R: r}
	closed, err := tu.ResetCapturedConnections(CaptureFilter{
		Mode:         ModeExclude,
		AllowLAN:     true,
		BlockIPv6:    true,
		TunnelAddrs:  []netip.Addr{netip.MustParseAddr("10.66.0.2")},
		AllowedIPs:   []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0")},
		SelectedNets: []netip.Prefix{netip.MustParsePrefix("203.0.113.5/32")},
		SelectedPids: map[int]bool{9641: true},
		Protect:      []netip.AddrPort{netip.MustParseAddrPort("198.51.100.9:443")},
	})
	if err != nil || closed != 1 {
		t.Fatalf("closed=%d err=%v", closed, err)
	}
	if len(r.cmds) != 2 {
		t.Fatalf("se esperaban 2 órdenes (listado y kill TCP), hubo %d: %v", len(r.cmds), r.cmds)
	}
	wantKill := "ss -K -n -H -t ( ( src 192.168.1.50/32 and sport = :45000 and dst 198.51.100.42/32 and dport = :22 ) )"
	if r.cmds[1] != wantKill {
		t.Errorf("kill inesperado:\n got: %s\nwant: %s", r.cmds[1], wantKill)
	}

	// En ModeInclude solo deben cerrarse los sockets seleccionados (203.0.113.5 y pid 9641).
	r2 := &scriptRunner{listOut: ssOut}
	tu2 := &Tunnel{R: r2}
	if _, err := tu2.ResetCapturedConnections(CaptureFilter{
		Mode:         ModeInclude,
		AllowLAN:     true,
		TunnelAddrs:  []netip.Addr{netip.MustParseAddr("10.66.0.2")},
		AllowedIPs:   []netip.Prefix{netip.MustParsePrefix("0.0.0.0/0")},
		SelectedNets: []netip.Prefix{netip.MustParsePrefix("203.0.113.5/32")},
		SelectedPids: map[int]bool{9641: true},
		Protect:      []netip.AddrPort{netip.MustParseAddrPort("198.51.100.9:443")},
	}); err != nil {
		t.Fatal(err)
	}
	all := strings.Join(r2.cmds, "\n")
	if !strings.Contains(all, "dst 203.0.113.5/32 and dport = :22") || !strings.Contains(all, "dst 203.0.113.44/32 and dport = :443") {
		t.Errorf("ModeInclude debía cerrar red y app seleccionadas:\n%s", all)
	}
	if strings.Contains(all, "198.51.100.42") {
		t.Errorf("ModeInclude no debía cerrar 198.51.100.42:\n%s", all)
	}
}

func TestResetPidConnections(t *testing.T) {
	const ssOut = `tcp ESTAB 0 0 10.66.0.2:45000 203.0.113.44:443 users:(("chrome",pid=9641,fd=20))
udp ESTAB 0 0 10.66.0.2:55094 203.0.113.44:443 users:(("chrome",pid=9641,fd=36))
tcp ESTAB 0 0 127.0.0.1:41000 127.0.0.1:9222 users:(("chrome",pid=9641,fd=40))
tcp ESTAB 0 0 192.168.1.50:40000 192.168.1.10:80 users:(("chrome",pid=9641,fd=41))
tcp ESTAB 0 0 10.66.0.2:53780 198.51.100.55:993 users:(("mail-app",pid=5271,fd=134))
`
	r := &scriptRunner{listOut: ssOut, killOut: "line\n"}
	tu := &Tunnel{R: r}
	closed, err := tu.ResetPidConnections(map[int]bool{9641: true}, true, nil)
	if err != nil || closed != 2 {
		t.Fatalf("closed=%d err=%v cmds=%v", closed, err, r.cmds)
	}
	all := strings.Join(r.cmds, "\n")
	if !strings.Contains(all, "ss -K -n -H -t ( ( src 10.66.0.2/32 and sport = :45000 and dst 203.0.113.44/32 and dport = :443 ) )") {
		t.Errorf("falta kill TCP de chrome:\n%s", all)
	}
	if !strings.Contains(all, "ss -K -n -H -u ( ( src 10.66.0.2/32 and sport = :55094 and dst 203.0.113.44/32 and dport = :443 ) )") {
		t.Errorf("falta kill UDP/QUIC de chrome:\n%s", all)
	}
	if strings.Contains(all, "127.0.0.1") || strings.Contains(all, "192.168.1.10") || strings.Contains(all, "198.51.100.55") {
		t.Errorf("no debía tocar loopback, LAN ni otra app:\n%s", all)
	}
}

func TestRulesetProteccion(t *testing.T) {
	base := RulesetOptions{Iface: Iface, AppMatch: "meta cgroup 0x63750001", ResolvedUID: 990}

	o := base
	o.AllowLAN = true
	rs := Ruleset(o)
	if !strings.Contains(rs, "th dport { 53, 853 } meta skuid != 990 reject") {
		t.Error("falta el bloqueo de DNS fuera del túnel")
	}
	if !strings.Contains(rs, "ip daddr "+lan4+" accept") {
		t.Error("la red local debería estar permitida")
	}
	if strings.Contains(rs, "\t\treject with icmpx type admin-prohibited\n") {
		t.Error("sin kill switch no debe haber bloqueo general")
	}

	o = base
	o.KillSwitch = true
	rs = Ruleset(o)
	if !strings.Contains(rs, "ip daddr "+lan4+" reject") || !strings.Contains(rs, "\t\treject with icmpx type admin-prohibited\n\t}") {
		t.Errorf("kill switch sin red local mal generado:\n%s", rs)
	}

	o.Blocked = true
	rs = Ruleset(o)
	if strings.Contains(rs, "skuid") {
		t.Error("con el túnel caído ningún DNS debe salir")
	}
}

func TestRulesetModoIncluir(t *testing.T) {
	rs := Ruleset(RulesetOptions{Iface: Iface, Mode: ModeInclude, AppMatch: "meta cgroup 0x63750001",
		TunnelNets: []netip.Prefix{netip.MustParsePrefix("10.66.0.1/32")}, AllowLAN: true})
	for _, want := range []string{
		"set tun_net4 { type ipv4_addr; flags interval; auto-merge; elements = { 10.66.0.1/32 }; }",
		"meta cgroup 0x63750001 ct mark set 0x63756376 return",
		"ip daddr @sel_dom4 ct mark set 0x63756376 return",
		"ip daddr @tun_net4 return",
		"\t\tct mark set 0x63756375 meta mark set 0x6375\n\t}",
	} {
		if !strings.Contains(rs, want) {
			t.Errorf("falta %q en:\n%s", want, rs)
		}
	}
}

func TestTunnelNets(t *testing.T) {
	cfg, err := wgconf.Parse(strings.Replace(conf, "AllowedIPs = 0.0.0.0/0", "AllowedIPs = 0.0.0.0/0, 10.66.0.0/24", 1))
	if err != nil {
		t.Fatal(err)
	}
	got := TunnelNets(cfg)
	if len(got) != 2 || got[0].String() != "10.66.0.1/32" || got[1].String() != "10.66.0.0/24" {
		t.Errorf("TunnelNets = %v", got)
	}
}

type fakeObfs struct {
	started, stopped int
	wgPort           int
}

func (f *fakeObfs) Start(o *wgconf.Obfuscation, wgPort int) (string, error) {
	f.started++
	f.wgPort = wgPort
	return "127.0.0.1:40000", nil
}
func (f *fakeObfs) Stop() { f.stopped++ }

func TestUpOfuscacion(t *testing.T) {
	cfg, err := wgconf.Parse(strings.Replace(conf, "[Peer]", "# CucuVPN-Obfuscation = wss://192.0.2.1/s\n[Peer]", 1))
	if err != nil {
		t.Fatal(err)
	}
	cfg.Obfuscation.Addr = netip.MustParseAddr("192.0.2.1")
	ob := &fakeObfs{}
	tu := &Tunnel{R: &fakeRunner{}, TmpDir: t.TempDir(), Obfs: ob}
	if _, err := tu.Up(cfg, RulesetOptions{}); err != nil {
		t.Fatal(err)
	}
	if ob.started != 1 || ob.wgPort != 51820 || cfg.Peers[0].Endpoint != "127.0.0.1:40000" {
		t.Fatalf("arranques %d, puerto %d, endpoint %q", ob.started, ob.wgPort, cfg.Peers[0].Endpoint)
	}
	stops := ob.stopped
	tu.Down()
	if ob.stopped != stops+1 {
		t.Fatal("Down debe parar wstunnel")
	}
}
