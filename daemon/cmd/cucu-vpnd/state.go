package main

import (
	"encoding/json"
	"log"
	"net"
	"net/netip"
	"os"
	"os/user"
	"path/filepath"
	"strconv"
	"time"

	"cucuvpn/internal/ipc"
	"cucuvpn/internal/msg"
	"cucuvpn/internal/netcfg"
	"cucuvpn/internal/targets"
	"cucuvpn/internal/wgconf"
)

// Estado que sobrevive a reinicios del servicio y del equipo. Guarda la
// configuración del túnel activo (con su clave privada, solo legible por root)
// para que, con el kill switch, el servicio pueda reanudar la conexión al
// arrancar sin dejar salir nada mientras tanto.

var stateFile = "/var/lib/cucu-vpn/estado.json"
var ifaceAddrs = netcfg.IfaceAddrs

type savedState struct {
	Options ipc.Options   `json:"opciones"`
	Targets []string      `json:"direcciones"`
	Apps    []ipc.AppRule `json:"apps,omitempty"`
	// Tunnel y Config: el túnel que estaba conectado (vacío si se desconectó).
	Tunnel string `json:"tunel,omitempty"`
	Config string `json:"config,omitempty"`
}

// reconnectEvery es la espera entre intentos de reconexión con el kill switch.
const reconnectEvery = 15 * time.Second

func loadState() savedState {
	st := savedState{Options: ipc.DefaultOptions()}
	data, err := os.ReadFile(stateFile)
	if err != nil {
		return st
	}
	if err := json.Unmarshal(data, &st); err != nil {
		log.Printf("estado guardado ilegible, se usan los valores por defecto: %v", err)
		return savedState{Options: ipc.DefaultOptions()}
	}
	if st.Options.Mode != netcfg.ModeInclude {
		st.Options.Mode = netcfg.ModeExclude
	}
	return st
}

// saveStateLocked guarda el estado. Requiere d.mu.
func (d *daemon) saveStateLocked() {
	st := savedState{Options: d.opts, Targets: d.rawTargets, Apps: d.appRules}
	if d.saved != nil {
		st.Tunnel, st.Config = d.saved.name, d.saved.config
	}
	data, _ := json.MarshalIndent(st, "", "  ")
	if err := os.MkdirAll(filepath.Dir(stateFile), 0o700); err != nil {
		log.Printf("no se pudo guardar el estado: %v", err)
		return
	}
	tmp := stateFile + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err == nil {
		err = os.Rename(tmp, stateFile)
		if err != nil {
			log.Printf("no se pudo guardar el estado: %v", err)
		}
	} else {
		log.Printf("no se pudo guardar el estado: %v", err)
	}
}

// resolvedUID es el usuario de systemd-resolved (-1 si no existe).
func resolvedUID() int {
	for _, name := range []string{"systemd-resolve", "systemd-resolved"} {
		if u, err := user.Lookup(name); err == nil {
			if id, err := strconv.Atoi(u.Uid); err == nil {
				return id
			}
		}
	}
	return -1
}

// rulesetOpts devuelve las opciones de nftables. cfg puede ser nil (bloqueo).
// Requiere d.mu.
func (d *daemon) rulesetOptsLocked(cfg *wgconf.Config, blocked bool) netcfg.RulesetOptions {
	o := netcfg.RulesetOptions{
		Iface:       netcfg.Iface,
		Mode:        d.opts.Mode,
		KillSwitch:  d.opts.KillSwitch,
		AllowLAN:    d.opts.AllowLAN,
		ResolvedUID: d.resolvedUID,
		Blocked:     blocked,
	}
	if cfg != nil {
		o.BlockIPv6 = !cfg.HasDefaultRoute6()
		o.TunnelNets = netcfg.TunnelNets(cfg)
	}
	return o
}

// connectLocked levanta el túnel. Si falla y el kill switch está activo, deja
// el tráfico bloqueado. Requiere d.op.
func (d *daemon) connectLocked(name, config string, cfg *wgconf.Config) ([]*msg.Msg, error) {
	d.mu.Lock()
	d.status = ipc.Status{State: "connecting", Tunnel: name}
	opts := d.rulesetOptsLocked(cfg, false)
	var skip []netip.Addr
	if d.cfg != nil {
		skip = d.cfg.DNSServers
	}
	d.mu.Unlock()

	// El nombre del servidor se resuelve fuera del túnel y con paquetes
	// marcados: con el kill switch bloqueando, una consulta normal no saldría.
	err := netcfg.ResolveEndpoints(cfg, netcfg.MarkedResolver(int(netcfg.FwMark), skip...))
	var res netcfg.UpResult
	if err == nil {
		res, err = d.tunnel.Up(cfg, opts)
	}
	if err != nil {
		d.mu.Lock()
		ks := d.opts.KillSwitch
		d.mu.Unlock()
		if ks {
			d.mu.Lock()
			d.saved = &savedTunnel{name: name, config: config}
			d.saveStateLocked()
			d.mu.Unlock()
			d.blockLocked(name, msg.New("state.connect_failed", "error", err))
		} else {
			d.tunnel.Down()
			d.mu.Lock()
			d.cfg = nil
			d.status = ipc.Status{State: "error", Tunnel: name, Error: msg.From(err)}
			d.mu.Unlock()
		}
		return nil, err
	}
	d.mu.Lock()
	d.cfg = cfg
	d.lastTunnelAddrs = netcfg.TunnelAddrs(cfg)
	d.saved = &savedTunnel{name: name, config: config}
	d.status = ipc.Status{State: "connected", Tunnel: name, Since: time.Now().Unix(), Warnings: res.Warnings}
	d.domainIPs = map[netip.Addr]*domainIP{}
	list := d.targets
	opts = d.rulesetOptsLocked(cfg, false)
	d.saveStateLocked()
	d.mu.Unlock()
	d.applyTargetsLocked(list)
	d.resetCapturedOnConnectLocked(cfg, opts, list)
	return res.Warnings, nil
}

// resetCapturedOnConnectLocked cierra las conexiones previas a conectar el
// túnel que acaban de quedar atrapadas en su ruta (con IP origen física).
// Requiere d.op.
func (d *daemon) resetCapturedOnConnectLocked(cfg *wgconf.Config, opts netcfg.RulesetOptions, list targets.List) {
	selectedPids := map[int]bool{}
	if d.group != nil {
		if pids, err := d.group.Pids(); err == nil {
			for _, pid := range pids {
				selectedPids[pid] = true
			}
		}
	}
	var allowed []netip.Prefix
	for _, p := range cfg.Peers {
		allowed = append(allowed, p.AllowedIPs...)
	}
	selNets := make([]netip.Prefix, 0, len(list.Nets4)+len(list.Nets6))
	selNets = append(selNets, list.Nets4...)
	selNets = append(selNets, list.Nets6...)
	closed, err := d.tunnel.ResetCapturedConnections(netcfg.CaptureFilter{
		Mode:         opts.Mode,
		AllowLAN:     opts.AllowLAN,
		BlockIPv6:    opts.BlockIPv6,
		TunnelAddrs:  netcfg.TunnelAddrs(cfg),
		AllowedIPs:   allowed,
		TunnelNets:   opts.TunnelNets,
		SelectedNets: selNets,
		SelectedPids: selectedPids,
		Protect:      netcfg.ProtectedEndpoints(cfg),
	})
	if err != nil {
		log.Printf("no se pudieron reiniciar conexiones previas al túnel: %v", err)
	}
	if closed > 0 {
		log.Printf("conectar: reiniciadas %d conexiones previas", closed)
	}
}

// blockLocked quita el túnel y deja el kill switch bloqueando. Lo seleccionado
// para salir fuera (modo excluir) sigue funcionando. Requiere d.op.
func (d *daemon) blockLocked(name string, reason *msg.Msg) {
	d.tunnel.DownTunnel()
	d.mu.Lock()
	opts := d.rulesetOptsLocked(nil, true)
	d.cfg = nil
	d.domainIPs = nil
	d.status = ipc.Status{State: "blocked", Tunnel: name, Error: reason}
	list := d.targets
	d.lastAttempt = time.Now()
	d.mu.Unlock()
	if err := d.tunnel.ApplyRuleset(opts); err != nil {
		log.Printf("no se pudo aplicar el bloqueo del kill switch: %v", err)
	}
	if err := d.tunnel.RunNft(netcfg.NetsScript(list.Nets4, list.Nets6)); err != nil {
		log.Printf("no se pudieron aplicar las direcciones: %v", err)
	}
	log.Printf("kill switch: tráfico bloqueado (%s)", reason)
}

// disconnectLocked lo quita todo, incluido el bloqueo, y cierra los sockets que
// quedaron ligados a las IPs del túnel para que no se queden colgados.
// Requiere d.op.
func (d *daemon) disconnectLocked() {
	d.mu.Lock()
	addrs := append([]netip.Addr(nil), d.lastTunnelAddrs...)
	if d.cfg != nil {
		addrs = append(addrs, netcfg.TunnelAddrs(d.cfg)...)
	}
	d.mu.Unlock()
	addrs = append(addrs, ifaceAddrs(netcfg.Iface)...)

	d.tunnel.Down()
	d.mu.Lock()
	d.cfg = nil
	d.lastTunnelAddrs = nil
	d.saved = nil
	d.domainIPs = nil
	d.status = ipc.Status{State: "disconnected"}
	d.saveStateLocked()
	d.mu.Unlock()

	if len(addrs) > 0 {
		closed, err := d.tunnel.ResetSourceConnections(addrs)
		if err != nil {
			log.Printf("no se pudieron reiniciar conexiones del túnel: %v", err)
		}
		if closed > 0 {
			log.Printf("desconectar: reiniciadas %d conexiones del túnel", closed)
		}
	}
}

// setOptionsLocked cambia las opciones y las aplica en el acto. Requiere d.op.
func (d *daemon) setOptionsLocked(o ipc.Options) {
	if o.Mode != netcfg.ModeInclude {
		o.Mode = netcfg.ModeExclude
	}
	d.mu.Lock()
	d.opts = o
	d.saveStateLocked()
	state := d.status.State
	cfg := d.cfg
	name := d.status.Tunnel
	opts := d.rulesetOptsLocked(cfg, state == "blocked")
	list := d.targets
	d.mu.Unlock()

	switch {
	case state == "connected" && cfg != nil:
		if err := d.tunnel.ApplyRuleset(opts); err != nil {
			log.Printf("no se pudieron aplicar las opciones: %v", err)
		}
		d.mu.Lock()
		d.domainIPs = map[netip.Addr]*domainIP{}
		d.mu.Unlock()
		d.applyTargetsLocked(list)
	case state == "blocked" && !o.KillSwitch:
		d.disconnectLocked()
		log.Print("kill switch desactivado: se quita el bloqueo")
	case state == "blocked":
		d.blockLocked(name, d.currentError())
	}
}

func (d *daemon) currentError() *msg.Msg {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.status.Error
}

// watch vigila el túnel: si la interfaz desaparece, bloquea (kill switch) o
// limpia; con el kill switch bloqueando, reintenta la conexión.
func (d *daemon) watch() {
	for range time.Tick(3 * time.Second) {
		d.op.Lock()
		d.mu.Lock()
		state := d.status.State
		name := d.status.Tunnel
		ks := d.opts.KillSwitch
		saved := d.saved
		due := time.Since(d.lastAttempt) >= reconnectEvery
		d.mu.Unlock()

		switch {
		case state == "connected":
			if _, err := net.InterfaceByName(netcfg.Iface); err != nil {
				if ks {
					d.blockLocked(name, msg.New("state.lost_blocked"))
				} else {
					d.tunnel.Down()
					d.mu.Lock()
					d.cfg = nil
					d.status = ipc.Status{State: "error", Tunnel: name, Error: msg.New("state.lost")}
					d.mu.Unlock()
				}
			}
		case state == "blocked" && saved != nil && due:
			d.mu.Lock()
			d.lastAttempt = time.Now()
			d.mu.Unlock()
			if cfg, err := wgconf.Parse(saved.config); err == nil {
				if _, err := d.connectLocked(saved.name, saved.config, cfg); err == nil {
					log.Printf("kill switch: reconectado «%s»", saved.name)
				}
			}
		}
		d.op.Unlock()
	}
}

// restore aplica al arrancar el estado guardado: con el kill switch y un túnel
// que estaba conectado, bloquea y deja que watch reconecte enseguida.
func (d *daemon) restore(st savedState) {
	d.op.Lock()
	defer d.op.Unlock()
	d.mu.Lock()
	d.opts = st.Options
	d.rawTargets = st.Targets
	d.targets, _ = targets.Parse(st.Targets)
	d.appRules = st.Apps
	d.mu.Unlock()
	d.reconcileAllApps()
	if st.Options.KillSwitch && st.Config != "" {
		d.mu.Lock()
		d.saved = &savedTunnel{name: st.Tunnel, config: st.Config}
		d.mu.Unlock()
		d.blockLocked(st.Tunnel, msg.New("state.resuming"))
		d.mu.Lock()
		d.lastAttempt = time.Time{}
		d.mu.Unlock()
		return
	}
	// Restos de una ejecución anterior que terminara mal.
	addrs := ifaceAddrs(netcfg.Iface)
	d.tunnel.Down()
	if len(addrs) > 0 {
		d.tunnel.ResetSourceConnections(addrs)
	}
	if st.Config != "" {
		d.mu.Lock()
		d.saved = nil
		d.saveStateLocked()
		d.mu.Unlock()
	}
}

// stop se ejecuta al parar el servicio: con el kill switch y un túnel activo o
// bloqueando, deja el bloqueo puesto (reinicio, actualización o apagado) para
// que no se escape nada hasta que el servicio vuelva.
func (d *daemon) stop() {
	d.op.Lock()
	d.mu.Lock()
	keep := d.opts.KillSwitch && d.saved != nil
	opts := d.rulesetOptsLocked(nil, true)
	d.mu.Unlock()
	if keep {
		d.tunnel.DownTunnel()
		d.tunnel.ApplyRuleset(opts)
		log.Print("parando: se mantiene el bloqueo del kill switch hasta que el servicio vuelva")
		return
	}
	d.tunnel.Down()
}
