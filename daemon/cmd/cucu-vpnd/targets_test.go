package main

import (
	"net/netip"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"cucuvpn/internal/dnsmon"
	"cucuvpn/internal/ipc"
	"cucuvpn/internal/netcfg"
	"cucuvpn/internal/targets"
	"cucuvpn/internal/wgconf"
)

type recordCmd struct {
	name  string
	args  []string
	stdin string
}

type recordRunner struct {
	cmds []recordCmd
}

func (r *recordRunner) Run(stdin, name string, args ...string) (string, error) {
	r.cmds = append(r.cmds, recordCmd{name: name, args: append([]string(nil), args...), stdin: stdin})
	return "", nil
}

func newTestDaemon(t *testing.T, r *recordRunner) *daemon {
	t.Helper()
	prev := stateFile
	stateFile = filepath.Join(t.TempDir(), "estado.json")
	prevIfaceAddrs := ifaceAddrs
	ifaceAddrs = func(string) []netip.Addr { return nil }
	t.Cleanup(func() {
		stateFile = prev
		ifaceAddrs = prevIfaceAddrs
	})
	return &daemon{
		tunnel: &netcfg.Tunnel{R: r},
		status: ipc.Status{State: "connected"},
		cfg: &wgconf.Config{
			Peers: []wgconf.Peer{{Endpoint: "198.51.100.1:51820"}},
		},
		domainIPs: map[netip.Addr]*domainIP{},
	}
}

func TestSetTargetsReiniciaConexionesAlAnadirYQuitar(t *testing.T) {
	r := &recordRunner{}
	d := newTestDaemon(t, r)

	// 1. Añadir una IP: primero nft, después ss -K para esa IP (protegiendo el endpoint).
	l1, _ := targets.Parse([]string{"198.51.100.42"})
	d.setTargetsLocked(l1)
	if len(r.cmds) != 2 {
		t.Fatalf("se esperaban 2 órdenes (nft y ss), hubo %d: %+v", len(r.cmds), r.cmds)
	}
	if r.cmds[0].name != "nft" || !strings.Contains(r.cmds[0].stdin, "198.51.100.42/32") {
		t.Fatalf("primera orden inesperada: %+v", r.cmds[0])
	}
	ssArgs := strings.Join(r.cmds[1].args, " ")
	if r.cmds[1].name != "ss" || !strings.Contains(ssArgs, "-K") || !strings.Contains(ssArgs, "dst 198.51.100.42/32") || !strings.Contains(ssArgs, "198.51.100.1/32 and dport = :51820") {
		t.Fatalf("segunda orden ss inesperada: %s %s", r.cmds[1].name, ssArgs)
	}

	// 2. Quitar la IP: primero nft (vacía el set), después ss -K para esa misma IP.
	r.cmds = nil
	d.setTargetsLocked(targets.List{})
	if len(r.cmds) != 2 {
		t.Fatalf("se esperaban 2 órdenes al quitar, hubo %d: %+v", len(r.cmds), r.cmds)
	}
	if r.cmds[0].name != "nft" || strings.Contains(r.cmds[0].stdin, "198.51.100.42/32") {
		t.Fatalf("nft al quitar inesperado: %+v", r.cmds[0])
	}
	ssArgs = strings.Join(r.cmds[1].args, " ")
	if r.cmds[1].name != "ss" || !strings.Contains(ssArgs, "dst 198.51.100.42/32") {
		t.Fatalf("ss al quitar inesperado: %s %s", r.cmds[1].name, ssArgs)
	}
}

func TestSetTargetsDominiosConservaIntactosYReiniciaQuitados(t *testing.T) {
	r := &recordRunner{}
	d := newTestDaemon(t, r)
	initial, _ := targets.Parse([]string{"a.com", "b.com"})
	d.targets = initial
	future := time.Now().Add(time.Hour)
	d.domainIPs[netip.MustParseAddr("203.0.113.10")] = &domainIP{until: future, names: map[string]struct{}{"www.a.com": {}}}
	d.domainIPs[netip.MustParseAddr("203.0.113.20")] = &domainIP{until: future, names: map[string]struct{}{"sftp.b.com": {}}}

	// Añadir una IP no debe vaciar sel_dom ni tocar los dominios existentes.
	withIP, _ := targets.Parse([]string{"a.com", "b.com", "198.51.100.42"})
	d.setTargetsLocked(withIP)
	if len(r.cmds) != 2 {
		t.Fatalf("se esperaban 2 órdenes, hubo %d", len(r.cmds))
	}
	if strings.Contains(r.cmds[0].stdin, "flush set inet cucuvpn sel_dom4") {
		t.Errorf("no debía vaciar sel_dom al añadir solo una IP:\n%s", r.cmds[0].stdin)
	}
	if d.domainIPCountLocked() != 2 {
		t.Fatalf("domainIPs = %d; se esperaban 2", d.domainIPCountLocked())
	}

	// Quitar b.com debe vaciar sel_dom, conservar 203.0.113.10 (a.com) y reiniciar solo 203.0.113.20 (b.com).
	r.cmds = nil
	onlyA, _ := targets.Parse([]string{"a.com", "198.51.100.42"})
	d.setTargetsLocked(onlyA)
	if len(r.cmds) != 2 {
		t.Fatalf("se esperaban 2 órdenes, hubo %d: %+v", len(r.cmds), r.cmds)
	}
	if !strings.Contains(r.cmds[0].stdin, "flush set inet cucuvpn sel_dom4") || !strings.Contains(r.cmds[0].stdin, "203.0.113.10 timeout") {
		t.Errorf("nft al quitar dominio incorrecto:\n%s", r.cmds[0].stdin)
	}
	ssArgs := strings.Join(r.cmds[1].args, " ")
	if r.cmds[1].name != "ss" || !strings.Contains(ssArgs, "dst 203.0.113.20/32") || strings.Contains(ssArgs, "203.0.113.10") {
		t.Errorf("ss al quitar dominio incorrecto: %s", ssArgs)
	}
}

func TestOnDNSNoReiniciaPeroDominioNuevoSi(t *testing.T) {
	r := &recordRunner{}
	d := newTestDaemon(t, r)
	d.targets, _ = targets.Parse([]string{"ejemplo.com"})

	// Respuesta DNS en vivo: actualiza nft pero NO reinicia conexiones.
	d.onDNS(dnsmon.Result{Names: []string{"cdn.ejemplo.com"}, Addrs: []netip.Addr{netip.MustParseAddr("203.0.113.30")}})
	if len(r.cmds) != 1 || r.cmds[0].name != "nft" {
		t.Fatalf("onDNS solo debía ejecutar nft: %+v", r.cmds)
	}

	// Resolución inicial de dominio recién añadido: actualiza nft Y reinicia la IP nueva.
	r.cmds = nil
	d.addDomainAddrs([]string{"ejemplo.com"}, []netip.Addr{netip.MustParseAddr("203.0.113.31")}, true)
	if len(r.cmds) != 2 || r.cmds[0].name != "nft" || r.cmds[1].name != "ss" {
		t.Fatalf("addDomainAddrs(reset=true) debía ejecutar nft y ss: %+v", r.cmds)
	}
	if !strings.Contains(strings.Join(r.cmds[1].args, " "), "dst 203.0.113.31/32") {
		t.Fatalf("ss inesperado: %+v", r.cmds[1])
	}
}

func TestSetTargetsBloqueadoYDesconectado(t *testing.T) {
	r := &recordRunner{}
	d := newTestDaemon(t, r)
	d.cfg = nil
	d.status.State = "blocked"

	l, _ := targets.Parse([]string{"198.51.100.42"})
	d.setTargetsLocked(l)
	if len(r.cmds) != 2 || r.cmds[0].name != "nft" || r.cmds[1].name != "ss" {
		t.Fatalf("en estado blocked debía ejecutar nft y ss: %+v", r.cmds)
	}

	r.cmds = nil
	d.status.State = "disconnected"
	d.setTargetsLocked(targets.List{})
	if len(r.cmds) != 0 {
		t.Fatalf("desconectado no debía ejecutar nada: %+v", r.cmds)
	}
}

func TestDisconnectReiniciaConexionesDelTunel(t *testing.T) {
	r := &recordRunner{}
	d := newTestDaemon(t, r)
	d.cfg.Addresses = []netip.Prefix{netip.MustParsePrefix("10.66.0.2/32")}
	d.lastTunnelAddrs = []netip.Addr{netip.MustParseAddr("10.66.0.2")}

	d.disconnectLocked()

	last := r.cmds[len(r.cmds)-1]
	got := last.name + " " + strings.Join(last.args, " ")
	want := "ss -K -n -H -t -u ( src 10.66.0.2/32 )"
	if got != want {
		t.Fatalf("última orden al desconectar:\n got: %s\nwant: %s", got, want)
	}
}
