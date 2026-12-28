package netcfg

import (
	"fmt"
	"net/netip"
	"strings"
)

// Modos de reparto del tráfico.
const (
	// ModeExclude: todo va por la VPN menos lo seleccionado.
	ModeExclude = "exclude"
	// ModeInclude: solo lo seleccionado va por la VPN.
	ModeInclude = "include"
)

// RulesetOptions describe la tabla nftables «inet cucuvpn».
type RulesetOptions struct {
	Iface string
	// Mode es ModeExclude (por defecto) o ModeInclude.
	Mode string
	// AppMatch es la expresión que reconoce los paquetes de las apps
	// seleccionadas (por ejemplo «meta cgroup 0x63750001»).
	AppMatch string
	// TunnelNets son redes que en modo ModeInclude siguen yendo por el túnel
	// aunque no estén seleccionadas: los DNS del túnel y sus AllowedIPs que no
	// son ruta por defecto (servicios internos de la VPN).
	TunnelNets []netip.Prefix
	// BlockIPv6 bloquea el IPv6 que no vaya por el túnel cuando el túnel no
	// tiene IPv6, para que no se escape por la conexión normal.
	BlockIPv6 bool
	// KillSwitch bloquea todo lo que debería ir por el túnel y no va (salvo la
	// red local si AllowLAN). La tabla se mantiene aunque el túnel se caiga.
	KillSwitch bool
	// AllowLAN deja acceder a la red local (impresoras, NAS...).
	AllowLAN bool
	// ResolvedUID es el usuario de systemd-resolved, el único que puede hacer
	// consultas DNS fuera del túnel (nombres de la red local). -1 si no se
	// conoce: entonces ningún DNS sale fuera del túnel.
	ResolvedUID int
	// Blocked indica que el túnel no está y el kill switch retiene el tráfico.
	Blocked bool
}

// Redes locales (RFC 1918, enlace local, multidifusión y difusión).
const (
	lan4 = "{ 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 }"
	lan6 = "{ fe80::/10, fc00::/7, ff00::/8 }"
)

// Ruleset genera la tabla «inet cucuvpn».
//
//   - split_out: decide qué sale fuera del túnel y lo marca. Al cambiar la
//     marca en una cadena «route», el kernel vuelve a enrutar el paquete y la
//     regla «not fwmark» lo manda por la tabla principal.
//   - split_pre: recupera la marca en las respuestas, para que el filtro de ruta
//     inversa (rp_filter) no las descarte.
//   - split_nat: el origen se eligió con la ruta del túnel; se enmascara con la
//     dirección de la interfaz real.
//   - guard_out: protección contra fugas (DNS, IPv6, red local) y kill switch.
//
// Los conjuntos sel_* tienen las direcciones seleccionadas: en ModeExclude
// salen fuera; en ModeInclude son lo único que va por el túnel.
func Ruleset(o RulesetOptions) string {
	var b strings.Builder
	fmt.Fprintf(&b, "table inet %s {\n", NftTable)
	// Redes fijas (intervalos) e IPs aprendidas de dominios (caducan).
	b.WriteString("\tset sel_net4 { type ipv4_addr; flags interval; auto-merge; }\n")
	b.WriteString("\tset sel_net6 { type ipv6_addr; flags interval; auto-merge; }\n")
	b.WriteString("\tset sel_dom4 { type ipv4_addr; flags timeout; }\n")
	b.WriteString("\tset sel_dom6 { type ipv6_addr; flags timeout; }\n")
	if o.Mode == ModeInclude {
		var t4, t6 []netip.Prefix
		for _, p := range o.TunnelNets {
			if p.Addr().Is4() {
				t4 = append(t4, p)
			} else {
				t6 = append(t6, p)
			}
		}
		writeSet(&b, "tun_net4", "ipv4_addr", t4)
		writeSet(&b, "tun_net6", "ipv6_addr", t6)
	}

	out := fmt.Sprintf("ct mark set 0x%08x meta mark set 0x%x", CtMark, FwMark)
	in := fmt.Sprintf("ct mark set 0x%08x", CtMarkIn)
	b.WriteString("\tchain split_out {\n\t\ttype route hook output priority mangle; policy accept;\n")
	b.WriteString("\t\tip daddr 127.0.0.0/8 return\n\t\tip6 daddr ::1 return\n")
	fmt.Fprintf(&b, "\t\tmeta mark 0x%x return\n", TunnelMark)
	// Cada conexión mantiene el camino con el que nació (fuera o por el túnel):
	// cambiarlo a medias sin reiniciar el socket rompe el NAT y deja la conexión colgada.
	fmt.Fprintf(&b, "\t\tct mark 0x%08x meta mark set 0x%x return\n", CtMark, FwMark)
	fmt.Fprintf(&b, "\t\tct mark 0x%08x return\n", CtMarkIn)
	// Paquetes cifrados de WireGuard y sockets ya marcados (SO_MARK = FwMark).
	fmt.Fprintf(&b, "\t\tmeta mark 0x%x return\n", FwMark)
	sel := []string{
		o.AppMatch,
		"ip daddr @sel_net4", "ip6 daddr @sel_net6",
		"ip daddr @sel_dom4", "ip6 daddr @sel_dom6",
	}
	if o.Mode == ModeInclude {
		b.WriteString("\t\tip daddr @tun_net4 return\n\t\tip6 daddr @tun_net6 return\n")
		for _, m := range sel {
			if m == "" {
				continue
			}
			fmt.Fprintf(&b, "\t\t%s %s return\n", m, in)
		}
		fmt.Fprintf(&b, "\t\t%s\n", out)
	} else {
		for _, m := range sel {
			if m == "" {
				continue
			}
			fmt.Fprintf(&b, "\t\t%s %s return\n", m, out)
		}
		fmt.Fprintf(&b, "\t\t%s\n", in)
	}
	b.WriteString("\t}\n")
	b.WriteString("\tchain split_pre {\n\t\ttype filter hook prerouting priority mangle; policy accept;\n")
	fmt.Fprintf(&b, "\t\tct mark 0x%08x meta mark set 0x%x\n", CtMark, FwMark)
	b.WriteString("\t}\n")
	b.WriteString("\tchain split_nat {\n\t\ttype nat hook postrouting priority srcnat; policy accept;\n")
	fmt.Fprintf(&b, "\t\tct mark 0x%08x oifname != %q masquerade\n", CtMark, o.Iface)
	b.WriteString("\t}\n")
	writeGuard(&b, o)
	b.WriteString("}\n")
	return b.String()
}

func writeSet(b *strings.Builder, name, typ string, ps []netip.Prefix) {
	fmt.Fprintf(b, "\tset %s { type %s; flags interval; auto-merge;", name, typ)
	if len(ps) > 0 {
		fmt.Fprintf(b, " elements = { %s };", joinPrefixes(ps))
	}
	b.WriteString(" }\n")
}

func writeGuard(b *strings.Builder, o RulesetOptions) {
	const reject = "reject with icmpx type admin-prohibited"
	b.WriteString("\tchain guard_out {\n\t\ttype filter hook output priority filter; policy accept;\n")
	// Lo que va por el túnel, los paquetes cifrados de WireGuard y lo que sale
	// fuera a propósito (apps y direcciones según el modo).
	fmt.Fprintf(b, "\t\toifname { \"lo\", %q } accept\n", o.Iface)
	fmt.Fprintf(b, "\t\tmeta mark 0x%x accept\n", FwMark)
	fmt.Fprintf(b, "\t\tct mark 0x%08x accept\n", CtMark)
	// DNS fuera del túnel: solo systemd-resolved (nombres de la red local) y
	// nunca con el túnel caído. Así una app que pregunte directamente al router
	// no filtra sus consultas.
	if o.ResolvedUID >= 0 && !o.Blocked {
		fmt.Fprintf(b, "\t\tmeta l4proto { tcp, udp } th dport { 53, 853 } meta skuid != %d %s\n", o.ResolvedUID, reject)
	} else {
		fmt.Fprintf(b, "\t\tmeta l4proto { tcp, udp } th dport { 53, 853 } %s\n", reject)
	}
	// DHCP y descubrimiento de vecinos IPv6: imprescindibles para seguir en la red.
	b.WriteString("\t\tudp dport { 67, 547 } accept\n")
	b.WriteString("\t\ticmpv6 type { nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert, mld2-listener-report } accept\n")
	if o.AllowLAN {
		fmt.Fprintf(b, "\t\tip daddr %s accept\n", lan4)
		fmt.Fprintf(b, "\t\tip6 daddr %s accept\n", lan6)
	} else {
		fmt.Fprintf(b, "\t\tip daddr %s %s\n", lan4, reject)
		fmt.Fprintf(b, "\t\tip6 daddr %s %s\n", lan6, reject)
	}
	switch {
	case o.KillSwitch || o.Blocked:
		fmt.Fprintf(b, "\t\t%s\n", reject)
	case o.BlockIPv6:
		fmt.Fprintf(b, "\t\tmeta nfproto ipv6 %s\n", reject)
	}
	b.WriteString("\t}\n")
}

// ReplaceScript sustituye la tabla entera en una sola transacción, sin un
// instante en que no haya reglas (importante con el kill switch).
func ReplaceScript(o RulesetOptions) string {
	return fmt.Sprintf("table inet %s\ndelete table inet %s\n", NftTable, NftTable) + Ruleset(o)
}

// DomainIPTimeout es lo que dura en la lista una IP aprendida de un dominio. Si
// el dominio se vuelve a resolver después, la IP se añade otra vez.
const DomainIPTimeout = "6h"

// NetsScript sustituye las redes seleccionadas (una sola transacción nft).
func NetsScript(nets4, nets6 []netip.Prefix) string {
	var b strings.Builder
	fmt.Fprintf(&b, "flush set inet %s sel_net4\n", NftTable)
	fmt.Fprintf(&b, "flush set inet %s sel_net6\n", NftTable)
	if len(nets4) > 0 {
		fmt.Fprintf(&b, "add element inet %s sel_net4 { %s }\n", NftTable, joinPrefixes(nets4))
	}
	if len(nets6) > 0 {
		fmt.Fprintf(&b, "add element inet %s sel_net6 { %s }\n", NftTable, joinPrefixes(nets6))
	}
	return b.String()
}

// FlushDomainsScript vacía las IPs aprendidas de dominios.
func FlushDomainsScript() string {
	return fmt.Sprintf("flush set inet %s sel_dom4\nflush set inet %s sel_dom6\n", NftTable, NftTable)
}

// DomainAddrsScript añade IPs de dominios seleccionados, con caducidad.
func DomainAddrsScript(addrs []netip.Addr) string {
	var v4, v6 []string
	for _, a := range addrs {
		e := a.String() + " timeout " + DomainIPTimeout
		if a.Is4() {
			v4 = append(v4, e)
		} else {
			v6 = append(v6, e)
		}
	}
	var b strings.Builder
	if len(v4) > 0 {
		fmt.Fprintf(&b, "add element inet %s sel_dom4 { %s }\n", NftTable, strings.Join(v4, ", "))
	}
	if len(v6) > 0 {
		fmt.Fprintf(&b, "add element inet %s sel_dom6 { %s }\n", NftTable, strings.Join(v6, ", "))
	}
	return b.String()
}

func joinPrefixes(ps []netip.Prefix) string {
	parts := make([]string, len(ps))
	for i, p := range ps {
		parts[i] = p.String()
	}
	return strings.Join(parts, ", ")
}
