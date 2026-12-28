// Package wgconf interpreta ficheros de configuración de WireGuard en el formato
// de wg-quick (.conf) y los valida antes de aplicarlos.
//
// Por seguridad, las claves que ejecutan órdenes (PreUp, PostUp, PreDown,
// PostDown) se ignoran: el servicio corre como root y nunca debe ejecutar
// texto que venga de un fichero importado por el usuario.
package wgconf

import (
	"cucuvpn/internal/msg"

	"bufio"
	"encoding/base64"
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"
)

// Peer es una sección [Peer].
type Peer struct {
	PublicKey           string
	PresharedKey        string
	AllowedIPs          []netip.Prefix
	Endpoint            string
	PersistentKeepalive int
}

// Config es un fichero .conf ya validado.
type Config struct {
	PrivateKey string
	ListenPort int
	Addresses  []netip.Prefix
	DNSServers []netip.Addr
	DNSSearch  []string
	MTU        int
	Peers      []Peer
	// Obfuscation es la ofuscación por HTTPS (línea «# CucuVPN-Obfuscation =»).
	Obfuscation *Obfuscation
	// Warnings recoge claves ignoradas o no soportadas, para mostrarlas en la interfaz.
	Warnings []*msg.Msg
}

// HasDefaultRoute4 indica si algún peer enruta todo el tráfico IPv4.
func (c *Config) HasDefaultRoute4() bool { return c.hasDefault(false) }

// HasDefaultRoute6 indica si algún peer enruta todo el tráfico IPv6.
func (c *Config) HasDefaultRoute6() bool { return c.hasDefault(true) }

func (c *Config) hasDefault(v6 bool) bool {
	for _, p := range c.Peers {
		for _, a := range p.AllowedIPs {
			if a.Bits() == 0 && a.Addr().Is6() == v6 {
				return true
			}
		}
	}
	return false
}

// HasAddress6 indica si la interfaz tiene alguna dirección IPv6.
func (c *Config) HasAddress6() bool {
	for _, a := range c.Addresses {
		if a.Addr().Is6() {
			return true
		}
	}
	return false
}

var ignoredHooks = map[string]bool{"preup": true, "postup": true, "predown": true, "postdown": true}

// Parse interpreta el texto de un fichero .conf.
func Parse(text string) (*Config, error) {
	cfg := &Config{}
	section := ""
	var peer *Peer
	sc := bufio.NewScanner(strings.NewReader(text))
	sc.Buffer(make([]byte, 64*1024), 1024*1024)
	line := 0
	for sc.Scan() {
		line++
		raw := sc.Text()
		if v, ok := obfuscationLine(raw); ok {
			o, err := ParseObfuscation(v)
			if err != nil {
				return nil, msg.New("wg.line", "line", line, "error", err)
			}
			cfg.Obfuscation = o
			continue
		}
		if i := strings.IndexByte(raw, '#'); i >= 0 {
			raw = raw[:i]
		}
		s := strings.TrimSpace(raw)
		if s == "" {
			continue
		}
		if strings.HasPrefix(s, "[") && strings.HasSuffix(s, "]") {
			section = strings.ToLower(strings.TrimSpace(s[1 : len(s)-1]))
			switch section {
			case "interface":
			case "peer":
				cfg.Peers = append(cfg.Peers, Peer{})
				peer = &cfg.Peers[len(cfg.Peers)-1]
			default:
				return nil, msg.New("wg.line", "line", line, "error", msg.New("wg.unknown_section", "section", section))
			}
			continue
		}
		k, v, ok := strings.Cut(s, "=")
		if !ok {
			return nil, msg.New("wg.line", "line", line, "error", msg.New("wg.expected_key_value"))
		}
		key := strings.ToLower(strings.TrimSpace(k))
		val := strings.TrimSpace(v)
		var err error
		switch section {
		case "interface":
			err = cfg.setInterface(key, val)
		case "peer":
			err = peer.set(key, val, cfg)
		default:
			return nil, msg.New("wg.line", "line", line, "error", msg.New("wg.key_outside_section"))
		}
		if err != nil {
			return nil, msg.New("wg.line", "line", line, "error", err)
		}
	}
	if err := sc.Err(); err != nil {
		return nil, err
	}
	return cfg, cfg.validate()
}

func (c *Config) setInterface(key, val string) error {
	switch key {
	case "privatekey":
		if err := checkKey(val); err != nil {
			return msg.New("wg.field", "field", "PrivateKey", "error", err)
		}
		c.PrivateKey = val
	case "listenport":
		n, err := strconv.Atoi(val)
		if err != nil || n < 0 || n > 65535 {
			return msg.New("wg.bad_listenport", "value", val)
		}
		c.ListenPort = n
	case "address":
		for _, item := range splitList(val) {
			p, err := parsePrefix(item)
			if err != nil {
				return msg.New("wg.field", "field", "Address", "error", err)
			}
			c.Addresses = append(c.Addresses, p)
		}
	case "dns":
		for _, item := range splitList(val) {
			if a, err := netip.ParseAddr(item); err == nil {
				c.DNSServers = append(c.DNSServers, a)
			} else if validDomain(item) {
				c.DNSSearch = append(c.DNSSearch, item)
			} else {
				return msg.New("wg.bad_dns", "value", item)
			}
		}
	case "mtu":
		n, err := strconv.Atoi(val)
		if err != nil || n < 1280 || n > 9000 {
			return msg.New("wg.bad_mtu", "value", val)
		}
		c.MTU = n
	case "table", "fwmark", "saveconfig":
		c.Warnings = append(c.Warnings, msg.New("wg.ignored_routing", "key", key))
	default:
		if ignoredHooks[key] {
			c.Warnings = append(c.Warnings, msg.New("wg.ignored_hook", "key", key))
			return nil
		}
		return msg.New("wg.unknown_key", "section", "Interface", "key", key)
	}
	return nil
}

func (p *Peer) set(key, val string, cfg *Config) error {
	switch key {
	case "publickey":
		if err := checkKey(val); err != nil {
			return msg.New("wg.field", "field", "PublicKey", "error", err)
		}
		p.PublicKey = val
	case "presharedkey":
		if err := checkKey(val); err != nil {
			return msg.New("wg.field", "field", "PresharedKey", "error", err)
		}
		p.PresharedKey = val
	case "allowedips":
		for _, item := range splitList(val) {
			pr, err := netip.ParsePrefix(item)
			if err != nil {
				return msg.New("wg.bad_allowedips", "value", item)
			}
			p.AllowedIPs = append(p.AllowedIPs, pr.Masked())
		}
	case "endpoint":
		if err := checkEndpoint(val); err != nil {
			return err
		}
		p.Endpoint = val
	case "persistentkeepalive":
		if strings.EqualFold(val, "off") {
			p.PersistentKeepalive = 0
			return nil
		}
		n, err := strconv.Atoi(val)
		if err != nil || n < 0 || n > 65535 {
			return msg.New("wg.bad_keepalive", "value", val)
		}
		p.PersistentKeepalive = n
	default:
		return msg.New("wg.unknown_key", "section", "Peer", "key", key)
	}
	return nil
}

func (c *Config) validate() error {
	if c.PrivateKey == "" {
		return msg.New("wg.missing", "key", "PrivateKey")
	}
	if len(c.Addresses) == 0 {
		return msg.New("wg.missing", "key", "Address")
	}
	if len(c.Peers) == 0 {
		return msg.New("wg.no_peer")
	}
	for i, p := range c.Peers {
		if p.PublicKey == "" {
			return msg.New("wg.peer_no_key", "n", i+1)
		}
	}
	if c.Obfuscation != nil && (len(c.Peers) != 1 || c.Peers[0].Endpoint == "") {
		return msg.New("obfs.one_peer")
	}
	return nil
}

// SetConf genera el texto que acepta `wg setconf`: solo claves de WireGuard,
// sin Address, DNS ni MTU (esas las aplica el servicio).
func (c *Config) SetConf(fwmark uint32) string {
	var b strings.Builder
	b.WriteString("[Interface]\n")
	fmt.Fprintf(&b, "PrivateKey = %s\n", c.PrivateKey)
	if c.ListenPort > 0 {
		fmt.Fprintf(&b, "ListenPort = %d\n", c.ListenPort)
	}
	if fwmark != 0 {
		fmt.Fprintf(&b, "FwMark = 0x%x\n", fwmark)
	}
	for _, p := range c.Peers {
		b.WriteString("\n[Peer]\n")
		fmt.Fprintf(&b, "PublicKey = %s\n", p.PublicKey)
		if p.PresharedKey != "" {
			fmt.Fprintf(&b, "PresharedKey = %s\n", p.PresharedKey)
		}
		if len(p.AllowedIPs) > 0 {
			parts := make([]string, len(p.AllowedIPs))
			for i, a := range p.AllowedIPs {
				parts[i] = a.String()
			}
			fmt.Fprintf(&b, "AllowedIPs = %s\n", strings.Join(parts, ", "))
		}
		if p.Endpoint != "" {
			fmt.Fprintf(&b, "Endpoint = %s\n", p.Endpoint)
		}
		if p.PersistentKeepalive > 0 {
			fmt.Fprintf(&b, "PersistentKeepalive = %d\n", p.PersistentKeepalive)
		}
	}
	return b.String()
}

func splitList(v string) []string {
	var out []string
	for _, s := range strings.Split(v, ",") {
		if s = strings.TrimSpace(s); s != "" {
			out = append(out, s)
		}
	}
	return out
}

// parsePrefix acepta «10.0.0.2/32» o una IP sola (se toma como /32 o /128).
func parsePrefix(s string) (netip.Prefix, error) {
	if strings.Contains(s, "/") {
		return netip.ParsePrefix(s)
	}
	a, err := netip.ParseAddr(s)
	if err != nil {
		return netip.Prefix{}, err
	}
	return netip.PrefixFrom(a, a.BitLen()), nil
}

func checkKey(v string) error {
	b, err := base64.StdEncoding.DecodeString(v)
	if err != nil || len(b) != 32 {
		return msg.New("wg.bad_key")
	}
	return nil
}

func checkEndpoint(v string) error {
	host, port, err := net.SplitHostPort(v)
	if err != nil {
		return msg.New("wg.bad_endpoint", "value", v)
	}
	if n, err := strconv.Atoi(port); err != nil || n < 1 || n > 65535 {
		return msg.New("wg.bad_endpoint_port", "value", port)
	}
	if _, err := netip.ParseAddr(host); err != nil && !validDomain(host) {
		return msg.New("wg.bad_endpoint_host", "value", host)
	}
	return nil
}

func validDomain(s string) bool {
	if s == "" || len(s) > 253 {
		return false
	}
	for _, label := range strings.Split(strings.TrimSuffix(s, "."), ".") {
		if label == "" || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, r := range label {
			if !(r == '-' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9') {
				return false
			}
		}
	}
	return true
}
