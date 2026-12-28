package obfs

import (
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"cucuvpn/internal/wgconf"
)

func TestArgs(t *testing.T) {
	o, _ := wgconf.ParseObfuscation("wss://203.0.113.7/secreto")
	o.Addr = netip.MustParseAddr("203.0.113.7")
	got := strings.Join(Args(o, 0x6375, 40000, 51820), " ")
	for _, want := range []string{
		"client ", "--socket-so-mark 25461",
		"-L udp://127.0.0.1:40000:127.0.0.1:51820?timeout_sec=0", " wss://203.0.113.7:443",
	} {
		if !strings.Contains(got, want) {
			t.Errorf("falta %q en %q", want, got)
		}
	}
	if strings.Contains(got, "secreto") || strings.Contains(got, "sni") {
		t.Errorf("argumentos de más: %q", got)
	}
	if env := strings.Join(Env(o), " "); env != "WSTUNNEL_HTTP_UPGRADE_PATH_PREFIX=secreto" {
		t.Errorf("entorno: %q", env)
	}

	o, _ = wgconf.ParseObfuscation("wss://vpn.ejemplo.com:8443/s")
	o.Addr = netip.MustParseAddr("2001:db8::1")
	got = strings.Join(Args(o, 1, 1, 2), " ")
	if !strings.Contains(got, "--tls-sni-override vpn.ejemplo.com -H Host: vpn.ejemplo.com wss://[2001:db8::1]:8443") {
		t.Errorf("con nombre: %q", got)
	}
}

// Con un «wstunnel» de mentira: arranca, se reinicia si termina y para.
func TestStartStop(t *testing.T) {
	dir := t.TempDir()
	bin := filepath.Join(dir, "wstunnel")
	marca := filepath.Join(dir, "arranques")
	os.WriteFile(bin, []byte("#!/bin/sh\necho x >> "+marca+"\nexec sleep 30\n"), 0o755)
	p := &Proxy{Bin: bin, Mark: 1}
	o := &wgconf.Obfuscation{Host: "203.0.113.7", Port: 443, Secret: "s", Addr: netip.MustParseAddr("203.0.113.7")}
	ep, err := p.Start(o, 51820)
	if err != nil || !strings.HasPrefix(ep, "127.0.0.1:") {
		t.Fatalf("Start: %q %v", ep, err)
	}
	if !p.Running() {
		t.Fatal("debería estar en marcha")
	}
	// Si muere, vuelve a arrancar.
	p.mu.Lock()
	p.cmd.Process.Kill()
	p.mu.Unlock()
	time.Sleep(restartDelay + 500*time.Millisecond)
	if b, _ := os.ReadFile(marca); strings.Count(string(b), "x") != 2 {
		t.Fatalf("arranques: %q", b)
	}
	p.Stop()
	if p.Running() {
		t.Fatal("debería estar parado")
	}

	// Un programa que termina al arrancar es un error.
	os.WriteFile(bin, []byte("#!/bin/sh\nexit 1\n"), 0o755)
	if _, err := p.Start(o, 51820); err == nil {
		t.Fatal("debería fallar")
	}
	if p.Running() {
		t.Fatal("tras fallar no debe quedar nada en marcha")
	}
}
