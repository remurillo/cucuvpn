package main

import (
	"context"
	"log"
	"net"
	"net/netip"
	"strings"
	"time"

	"cucuvpn/internal/dnsmon"
	"cucuvpn/internal/netcfg"
	"cucuvpn/internal/targets"
	"cucuvpn/internal/wgconf"
)

// Direcciones seleccionadas (IPs, redes y dominios): salen fuera de la VPN en
// el modo «excluir» y son lo único que va por ella en el modo «incluir».
//
// Las redes se cargan tal cual en nftables. Para los dominios, el servicio
// escucha las respuestas DNS de systemd-resolved: cuando una app resuelve un
// dominio excluido (o un subdominio suyo), sus IPs entran en la lista durante
// unas horas. Además, al conectar o cambiar la lista se resuelven de antemano,
// para que la primera conexión ya salga fuera.

// domainIP guarda una IP aprendida de un dominio, su caducidad y los nombres
// DNS con los que se aprendió (para saber cuáles retirar si se borra un dominio).
type domainIP struct {
	until time.Time
	names map[string]struct{}
}

func (e *domainIP) matchesAny(list targets.List) bool {
	for n := range e.names {
		if list.MatchDomain(n) {
			return true
		}
	}
	return false
}

// setTargetsLocked guarda la lista, aplica los cambios en nftables y reinicia
// las conexiones activas cuyas direcciones hayan entrado o salido de la lista.
// Requiere d.op.
func (d *daemon) setTargetsLocked(list targets.List) {
	now := time.Now()
	d.mu.Lock()
	old := d.targets
	oldDomainIPs := d.domainIPs
	d.targets = list
	cfg := d.cfg
	connected := cfg != nil
	blocked := d.status.State == "blocked"

	changed := targets.DiffNets(old, list)
	addedDomains, removedDomains := targets.DiffDomains(old, list)

	kept := map[netip.Addr]*domainIP{}
	var keptAddrs []netip.Addr
	for addr, ent := range oldDomainIPs {
		if !ent.until.After(now) {
			continue
		}
		if ent.matchesAny(list) {
			kept[addr] = ent
			keptAddrs = append(keptAddrs, addr)
			continue
		}
		if !list.ContainsAddr(addr) {
			changed = append(changed, netip.PrefixFrom(addr, addr.BitLen()))
		}
	}
	if connected {
		d.domainIPs = kept
	} else {
		d.domainIPs = map[netip.Addr]*domainIP{}
	}
	d.saveStateLocked()
	d.mu.Unlock()

	switch {
	case connected:
		script := netcfg.NetsScript(list.Nets4, list.Nets6)
		if len(removedDomains) > 0 {
			script += netcfg.FlushDomainsScript() + netcfg.DomainAddrsScript(keptAddrs)
		}
		if err := d.tunnel.RunNft(script); err != nil {
			log.Printf("no se pudieron aplicar las direcciones excluidas: %v", err)
		}
		if len(changed) > 0 {
			d.resetConnectionsLocked(changed, cfg)
		}
		if len(addedDomains) > 0 {
			go d.preResolve(addedDomains, true)
		}
	case blocked:
		// Con el kill switch bloqueando, las redes que salen fuera siguen saliendo.
		if err := d.tunnel.RunNft(netcfg.NetsScript(list.Nets4, list.Nets6)); err != nil {
			log.Printf("no se pudieron aplicar las direcciones excluidas: %v", err)
		}
		if len(changed) > 0 {
			d.resetConnectionsLocked(changed, nil)
		}
	}
}

// applyTargetsLocked carga las redes y vacía las IPs de dominios. Requiere d.op.
func (d *daemon) applyTargetsLocked(list targets.List) {
	script := netcfg.NetsScript(list.Nets4, list.Nets6) + netcfg.FlushDomainsScript()
	if err := d.tunnel.RunNft(script); err != nil {
		log.Printf("no se pudieron aplicar las direcciones excluidas: %v", err)
	}
	if len(list.Domains) > 0 {
		go d.preResolve(list.Domains, false)
	}
}

// resetConnectionsLocked cierra las conexiones activas hacia prefixes para que
// reconecten enseguida por el camino nuevo. Requiere d.op.
func (d *daemon) resetConnectionsLocked(prefixes []netip.Prefix, cfg *wgconf.Config) {
	closed, err := d.tunnel.ResetConnections(prefixes, netcfg.ProtectedEndpoints(cfg))
	if err != nil {
		log.Printf("no se pudieron reiniciar conexiones activas: %v", err)
	}
	if closed > 0 {
		log.Printf("direcciones: reiniciadas %d conexiones activas", closed)
	}
}

// preResolve resuelve los dominios excluidos para tener sus IPs desde ya.
func (d *daemon) preResolve(domains []string, reset bool) {
	for _, dom := range domains {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		addrs, err := net.DefaultResolver.LookupNetIP(ctx, "ip", dom)
		cancel()
		if err != nil {
			continue
		}
		d.addDomainAddrs([]string{dom}, addrs, reset)
	}
}

// onDNS recibe cada respuesta DNS del monitor de systemd-resolved.
func (d *daemon) onDNS(r dnsmon.Result) {
	d.addDomainAddrs(r.Names, r.Addrs, false)
}

func (d *daemon) addDomainAddrs(names []string, addrs []netip.Addr, reset bool) {
	if len(names) == 0 || len(addrs) == 0 {
		return
	}
	d.mu.Lock()
	list := d.targets
	connected := d.cfg != nil
	d.mu.Unlock()
	if !connected || len(list.Domains) == 0 || !anyDomainMatch(list, names) {
		return
	}
	var clean []netip.Addr
	for _, a := range addrs {
		a = a.Unmap()
		// Nunca sacar del túnel direcciones locales ni la del propio servidor DNS.
		if a.IsLoopback() || a.IsUnspecified() || a.IsMulticast() {
			continue
		}
		clean = append(clean, a)
	}
	if len(clean) == 0 {
		return
	}

	d.op.Lock()
	defer d.op.Unlock()

	d.mu.Lock()
	list = d.targets
	cfg := d.cfg
	d.mu.Unlock()
	if cfg == nil || len(list.Domains) == 0 {
		return
	}
	matched := matchedDomainNames(list, names)
	if len(matched) == 0 {
		return
	}
	if err := d.tunnel.RunNft(netcfg.DomainAddrsScript(clean)); err != nil {
		return // el túnel se acaba de desconectar
	}
	now := time.Now()
	until := now.Add(6 * time.Hour)
	var toReset []netip.Prefix
	d.mu.Lock()
	if d.domainIPs == nil {
		d.domainIPs = map[netip.Addr]*domainIP{}
	}
	for _, a := range clean {
		ent, exists := d.domainIPs[a]
		wasActive := exists && ent.until.After(now)
		if !exists {
			ent = &domainIP{names: map[string]struct{}{}}
			d.domainIPs[a] = ent
		}
		ent.until = until
		for _, n := range matched {
			ent.names[n] = struct{}{}
		}
		if reset && !wasActive && !list.ContainsAddr(a) {
			toReset = append(toReset, netip.PrefixFrom(a, a.BitLen()))
		}
	}
	d.mu.Unlock()
	if len(toReset) > 0 {
		d.resetConnectionsLocked(toReset, cfg)
	}
}

func anyDomainMatch(list targets.List, names []string) bool {
	for _, n := range names {
		if list.MatchDomain(n) {
			return true
		}
	}
	return false
}

func matchedDomainNames(list targets.List, names []string) []string {
	var out []string
	for _, n := range names {
		if list.MatchDomain(n) {
			out = append(out, strings.TrimSuffix(strings.ToLower(n), "."))
		}
	}
	return out
}

// domainIPCount cuenta las IPs aprendidas que siguen vigentes. Requiere d.mu.
func (d *daemon) domainIPCountLocked() int {
	now := time.Now()
	n := 0
	for a, ent := range d.domainIPs {
		if ent.until.After(now) {
			n++
		} else {
			delete(d.domainIPs, a)
		}
	}
	return n
}

// startDNSMonitor escucha las respuestas DNS durante toda la vida del servicio.
func (d *daemon) startDNSMonitor() {
	go dnsmon.Run(context.Background(), dnsmon.SocketPath, d.onDNS, log.Printf)
}
