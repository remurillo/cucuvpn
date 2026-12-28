package netcfg

import (
	"cucuvpn/internal/msg"

	"context"
	"net"
	"net/netip"
	"os"
	"strings"
	"syscall"
	"time"

	"cucuvpn/internal/wgconf"
)

// uplinkResolvConf lista los servidores DNS reales de la red (no el 127.0.0.53).
const uplinkResolvConf = "/run/systemd/resolve/resolv.conf"

// MarkedDialer crea conexiones con la marca indicada (SO_MARK, requiere root):
// con FwMark salen por la conexión normal aunque la VPN esté activa o el kill
// switch esté bloqueando.
func MarkedDialer(mark int, timeout time.Duration) *net.Dialer {
	return &net.Dialer{
		Timeout: timeout,
		Control: func(network, address string, c syscall.RawConn) error {
			var serr error
			if err := c.Control(func(fd uintptr) {
				serr = syscall.SetsockoptInt(int(fd), syscall.SOL_SOCKET, syscall.SO_MARK, mark)
			}); err != nil {
				return err
			}
			return serr
		},
	}
}

// MarkedResolver resuelve nombres con los DNS reales de la red y paquetes
// marcados, sin pasar por el túnel. Sirve para el Endpoint: con el kill switch
// activo y el túnel caído, una resolución normal estaría bloqueada. skip son
// servidores que no hay que usar (los DNS internos del túnel actual: no se
// llega a ellos por fuera).
func MarkedResolver(mark int, skip ...netip.Addr) *net.Resolver {
	var servers []string
	for _, s := range uplinkServers() {
		a := netip.MustParseAddr(s)
		ok := true
		for _, k := range skip {
			ok = ok && k.Unmap() != a
		}
		if ok {
			servers = append(servers, s)
		}
	}
	d := MarkedDialer(mark, 5*time.Second)
	return &net.Resolver{
		PreferGo: true,
		Dial: func(ctx context.Context, network, address string) (net.Conn, error) {
			var last error
			for _, s := range servers {
				c, err := d.DialContext(ctx, network, net.JoinHostPort(s, "53"))
				if err == nil {
					return c, nil
				}
				last = err
			}
			if last == nil {
				// Sin servidores conocidos: el del sistema, también marcado.
				return d.DialContext(ctx, network, address)
			}
			return nil, last
		},
	}
}

func uplinkServers() []string {
	data, err := os.ReadFile(uplinkResolvConf)
	if err != nil {
		return nil
	}
	var out []string
	for _, line := range strings.Split(string(data), "\n") {
		f := strings.Fields(line)
		if len(f) >= 2 && f[0] == "nameserver" {
			if a, err := netip.ParseAddr(f[1]); err == nil && !a.IsLoopback() {
				out = append(out, a.String())
			}
		}
	}
	return out
}

// resolveErr es la causa de no poder resolver un nombre (err puede ser nil si
// no hubo error pero tampoco direcciones).
func resolveErr(err error) error {
	if err == nil {
		return msg.New("tunnel.no_addresses")
	}
	return err
}

// ResolveEndpoints sustituye los nombres de los Endpoint por su IP, resolviendo
// fuera del túnel. wg también los resolvería, pero sus consultas no van marcadas.
func ResolveEndpoints(cfg *wgconf.Config, r *net.Resolver) error {
	if o := cfg.Obfuscation; o != nil {
		a, err := resolveHost(o.Host, r)
		if err != nil {
			return err
		}
		o.Addr = a
	}
	for i, p := range cfg.Peers {
		if p.Endpoint == "" || cfg.Obfuscation != nil { // con ofuscación solo cuenta su puerto
			continue
		}
		host, port, err := net.SplitHostPort(p.Endpoint)
		if err != nil {
			return err
		}
		if _, err := netip.ParseAddr(host); err == nil {
			continue
		}
		best, err := resolveHost(host, r)
		if err != nil {
			return err
		}
		cfg.Peers[i].Endpoint = net.JoinHostPort(best.String(), port)
	}
	return nil
}

// resolveHost devuelve la IP de host (prefiere IPv4: es lo que casi siempre
// tiene la red local).
func resolveHost(host string, r *net.Resolver) (netip.Addr, error) {
	if a, err := netip.ParseAddr(host); err == nil {
		return a.Unmap(), nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	addrs, err := r.LookupNetIP(ctx, "ip", host)
	cancel()
	if err != nil || len(addrs) == 0 {
		return netip.Addr{}, msg.New("tunnel.resolve_failed", "host", host, "error", resolveErr(err))
	}
	best := addrs[0].Unmap()
	for _, a := range addrs {
		if a.Unmap().Is4() {
			best = a.Unmap()
			break
		}
	}
	return best, nil
}
