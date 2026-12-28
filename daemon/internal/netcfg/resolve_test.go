package netcfg

import (
	"context"
	"net"
	"strings"
	"testing"
	"time"

	"cucuvpn/internal/wgconf"
)

func TestResolveEndpoints(t *testing.T) {
	cfg, err := wgconf.Parse(strings.Replace(conf, "Endpoint = 192.0.2.1:51820", "Endpoint = vpn.example.test:51820", 1))
	if err != nil {
		t.Fatal(err)
	}
	r := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
		return nil, &net.OpError{Op: "dial", Err: context.DeadlineExceeded}
	}}
	if err := ResolveEndpoints(cfg, r); err == nil || !strings.Contains(err.Error(), "vpn.example.test") {
		t.Errorf("se esperaba error de resolución con el nombre del servidor: %v", err)
	}
	// Las IPs no se tocan ni se resuelven.
	cfg2, _ := wgconf.Parse(conf)
	start := time.Now()
	if err := ResolveEndpoints(cfg2, r); err != nil || cfg2.Peers[0].Endpoint != "192.0.2.1:51820" || time.Since(start) > time.Second {
		t.Errorf("una IP no debe resolverse: %v %s", err, cfg2.Peers[0].Endpoint)
	}
}
