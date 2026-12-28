package wgconf

import (
	"cucuvpn/internal/msg"

	"net"
	"net/netip"
	"net/url"
	"strconv"
	"strings"
)

// ObfuscationKey es la clave de la línea de comentario que activa la
// ofuscación: «# CucuVPN-Obfuscation = wss://servidor[:puerto]/secreto». Al ser
// un comentario, el fichero sigue valiendo para wg-quick y otros clientes.
const ObfuscationKey = "CucuVPN-Obfuscation"

// Obfuscation lleva el tráfico WireGuard dentro de una conexión HTTPS
// (WebSocket con TLS) hasta un servidor wstunnel, para redes que bloquean VPN.
type Obfuscation struct {
	// Host es la IP o el nombre del servidor wstunnel; Port, su puerto TCP.
	Host string
	Port int
	// Secret es la ruta secreta que exige el servidor (--restrict-http-upgrade-path-prefix).
	Secret string
	// Addr es la IP de Host, ya resuelta fuera del túnel (la rellena el servicio).
	Addr netip.Addr
}

// Server devuelve «servidor:puerto», sin el secreto (para mostrar).
func (o *Obfuscation) Server() string {
	return net.JoinHostPort(o.Host, strconv.Itoa(o.Port))
}

// URL devuelve la URL completa, con el secreto.
func (o *Obfuscation) URL() string {
	h := o.Host
	if strings.Contains(h, ":") {
		h = "[" + h + "]"
	}
	if o.Port != 443 {
		h += ":" + strconv.Itoa(o.Port)
	}
	return "wss://" + h + "/" + o.Secret
}

// obfuscationLine reconoce «# CucuVPN-Obfuscation = valor».
func obfuscationLine(raw string) (string, bool) {
	s := strings.TrimSpace(raw)
	if !strings.HasPrefix(s, "#") {
		return "", false
	}
	k, v, ok := strings.Cut(strings.TrimSpace(s[1:]), "=")
	if !ok || !strings.EqualFold(strings.TrimSpace(k), ObfuscationKey) {
		return "", false
	}
	return strings.TrimSpace(v), true
}

// ParseObfuscation interpreta «wss://servidor[:puerto]/secreto».
func ParseObfuscation(s string) (*Obfuscation, error) {
	bad := msg.New("obfs.bad_url", "value", s)
	u, err := url.Parse(strings.TrimSpace(s))
	if err != nil || !strings.EqualFold(u.Scheme, "wss") || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return nil, bad
	}
	o := &Obfuscation{Host: u.Hostname(), Port: 443}
	if p := u.Port(); p != "" {
		n, err := strconv.Atoi(p)
		if err != nil || n < 1 || n > 65535 {
			return nil, bad
		}
		o.Port = n
	}
	if _, err := netip.ParseAddr(o.Host); err != nil && !validDomain(o.Host) {
		return nil, bad
	}
	o.Secret = strings.Trim(u.Path, "/")
	if o.Secret == "" {
		return nil, msg.New("obfs.no_secret")
	}
	for _, r := range o.Secret {
		if !(r == '-' || r == '_' || r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9') {
			return nil, bad
		}
	}
	return o, nil
}
