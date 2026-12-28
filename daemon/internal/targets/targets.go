// Package targets interpreta la lista de direcciones excluidas de la VPN:
// IPs, redes y dominios. Acepta lo que un usuario pegaría tal cual
// («root@203.0.113.5», «https://dominio.com/ruta», «10.0.0.0/8») y lo reduce a
// una red o a un dominio. Un dominio incluye siempre sus subdominios.
package targets

import (
	"cucuvpn/internal/msg"

	"net"
	"net/netip"
	"net/url"
	"sort"
	"strings"
)

// List es la lista ya validada.
type List struct {
	Nets4   []netip.Prefix
	Nets6   []netip.Prefix
	Domains []string
}

// Empty indica si no hay nada que excluir.
func (l List) Empty() bool { return len(l.Nets4)+len(l.Nets6)+len(l.Domains) == 0 }

// Normalize reduce una entrada a una red («203.0.113.5/32») o a un dominio
// («dominio.com»). kind es "net" o "domain".
func Normalize(raw string) (kind, value string, err error) {
	s := strings.ToLower(strings.TrimSpace(raw))
	if s == "" {
		return "", "", msg.New("target.empty")
	}
	if p, err := netip.ParsePrefix(s); err == nil {
		return "net", p.Masked().String(), nil
	}
	// «IP/número» con una máscara imposible: no tratarlo como IP con ruta.
	if ip, bits, ok := strings.Cut(s, "/"); ok && isDigits(bits) {
		if _, err := netip.ParseAddr(ip); err == nil {
			return "", "", msg.New("target.bad_net", "value", raw)
		}
	}
	host := s
	if strings.Contains(s, "://") {
		u, err := url.Parse(s)
		if err != nil || u.Hostname() == "" {
			return "", "", msg.New("target.bad_address", "value", raw)
		}
		host = u.Hostname()
	} else {
		// usuario@host (ssh), y lo que venga tras la primera «/» (ruta).
		if i := strings.LastIndexByte(host, '@'); i >= 0 {
			host = host[i+1:]
		}
		if i := strings.IndexByte(host, '/'); i >= 0 {
			host = host[:i]
		}
		if h, _, err := net.SplitHostPort(host); err == nil {
			host = h
		}
		host = strings.TrimSuffix(strings.TrimPrefix(host, "["), "]")
	}
	if a, err := netip.ParseAddr(host); err == nil {
		a = a.Unmap()
		return "net", netip.PrefixFrom(a, a.BitLen()).String(), nil
	}
	host = strings.TrimSuffix(strings.TrimPrefix(host, "*."), ".")
	if !validDomain(host) || !strings.Contains(host, ".") {
		return "", "", msg.New("target.invalid", "value", raw)
	}
	return "domain", host, nil
}

// Parse valida la lista. Las entradas no válidas se devuelven como avisos.
func Parse(items []string) (List, []*msg.Msg) {
	var l List
	var warns []*msg.Msg
	seen := map[string]bool{}
	for _, it := range items {
		kind, v, err := Normalize(it)
		if err != nil {
			warns = append(warns, msg.From(err))
			continue
		}
		if seen[v] {
			continue
		}
		seen[v] = true
		if kind == "domain" {
			l.Domains = append(l.Domains, v)
			continue
		}
		p := netip.MustParsePrefix(v)
		if p.Addr().Is4() {
			l.Nets4 = append(l.Nets4, p)
		} else {
			l.Nets6 = append(l.Nets6, p)
		}
	}
	sort.Strings(l.Domains)
	return l, warns
}

// MatchDomain indica si name es uno de los dominios o un subdominio suyo.
func (l List) MatchDomain(name string) bool {
	name = strings.TrimSuffix(strings.ToLower(name), ".")
	for _, d := range l.Domains {
		if name == d || strings.HasSuffix(name, "."+d) {
			return true
		}
	}
	return false
}

// ContainsAddr indica si la IP pertenece a alguna de las redes de la lista.
func (l List) ContainsAddr(a netip.Addr) bool {
	if !a.IsValid() {
		return false
	}
	a = a.Unmap()
	nets := l.Nets6
	if a.Is4() {
		nets = l.Nets4
	}
	for _, n := range nets {
		if n.Contains(a) {
			return true
		}
	}
	return false
}

// ContainsPrefix indica si p queda cubierto por alguna red de la lista.
func (l List) ContainsPrefix(p netip.Prefix) bool {
	if !p.IsValid() {
		return false
	}
	p = p.Masked()
	nets := l.Nets6
	if p.Addr().Is4() {
		nets = l.Nets4
	}
	for _, n := range nets {
		if n.Bits() <= p.Bits() && n.Contains(p.Addr()) {
			return true
		}
	}
	return false
}

// DiffNets devuelve los prefijos añadidos o retirados entre old y cur.
func DiffNets(old, cur List) []netip.Prefix {
	var diff []netip.Prefix
	seen := map[netip.Prefix]bool{}
	add := func(p netip.Prefix) {
		p = p.Masked()
		if !seen[p] {
			seen[p] = true
			diff = append(diff, p)
		}
	}
	for _, p := range old.Nets4 {
		if !cur.ContainsPrefix(p) {
			add(p)
		}
	}
	for _, p := range old.Nets6 {
		if !cur.ContainsPrefix(p) {
			add(p)
		}
	}
	for _, p := range cur.Nets4 {
		if !old.ContainsPrefix(p) {
			add(p)
		}
	}
	for _, p := range cur.Nets6 {
		if !old.ContainsPrefix(p) {
			add(p)
		}
	}
	return diff
}

// DiffDomains devuelve los dominios añadidos y retirados entre old y cur.
func DiffDomains(old, cur List) (added, removed []string) {
	for _, d := range cur.Domains {
		if !old.MatchDomain(d) {
			added = append(added, d)
		}
	}
	for _, d := range old.Domains {
		if !cur.MatchDomain(d) {
			removed = append(removed, d)
		}
	}
	return added, removed
}

func isDigits(s string) bool {
	if s == "" {
		return false
	}
	for _, r := range s {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}

func validDomain(s string) bool {
	if s == "" || len(s) > 253 {
		return false
	}
	for _, label := range strings.Split(s, ".") {
		if label == "" || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, r := range label {
			if !(r == '-' || r == '_' || r >= 'a' && r <= 'z' || r >= '0' && r <= '9') {
				return false
			}
		}
	}
	return true
}
