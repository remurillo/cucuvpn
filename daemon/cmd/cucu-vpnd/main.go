// cucu-vpnd es el servicio con privilegios de CucuVPN. Escucha en un socket
// Unix, conecta y desconecta el túnel WireGuard y mete procesos en el grupo de
// apps excluidas de la VPN.
//
// Conectar y desconectar exigen autorización de polkit (acción
// com.cucuvpn.manage). Excluir procesos solo se permite sobre procesos del
// mismo usuario que hace la petición.
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"cucuvpn/internal/ipc"
	"cucuvpn/internal/msg"
	"cucuvpn/internal/netcfg"
	"cucuvpn/internal/obfs"
	"cucuvpn/internal/split"
	"cucuvpn/internal/targets"
	"cucuvpn/internal/wgconf"
)

const (
	polkitAction = "com.cucuvpn.manage"
	wgConfDir    = "/etc/wireguard"
)

type daemon struct {
	// op serializa conectar y desconectar; mu protege el estado.
	op     sync.Mutex
	mu     sync.Mutex
	tunnel *netcfg.Tunnel
	group  *split.Group
	status ipc.Status
	cfg    *wgconf.Config
	// Direcciones seleccionadas y las IPs aprendidas de sus dominios (con caducidad).
	targets         targets.List
	rawTargets      []string
	domainIPs       map[netip.Addr]*domainIP
	lastTunnelAddrs []netip.Addr
	// Reglas de aplicaciones elegidas para vigilar procesos nuevos.
	appRules []ipc.AppRule
	// Opciones de red, túnel a reanudar (kill switch) y último intento.
	opts        ipc.Options
	saved       *savedTunnel
	lastAttempt time.Time
	resolvedUID int
	// speed impide dos tests de velocidad a la vez.
	speed sync.Mutex
}

type savedTunnel struct{ name, config string }

func main() {
	log.SetFlags(0)
	if os.Geteuid() != 0 {
		log.Fatal("cucu-vpnd debe ejecutarse como root (servicio systemd cucu-vpnd.service)")
	}
	runDir := filepath.Dir(ipc.SocketPath)
	if err := os.MkdirAll(runDir, 0o755); err != nil {
		log.Fatal(err)
	}
	// `wg` solo puede leer ficheros en /etc/wireguard: Ubuntu lo limita con
	// AppArmor (/etc/apparmor.d/wg). Allí se escribe un momento la configuración.
	if err := os.MkdirAll(wgConfDir, 0o700); err != nil {
		log.Fatalf("no se pudo crear %s: %v", wgConfDir, err)
	}
	if old, _ := filepath.Glob(filepath.Join(wgConfDir, netcfg.SetConfPattern)); len(old) > 0 {
		for _, f := range old {
			os.Remove(f)
		}
	}
	group, err := split.Setup()
	if err != nil {
		log.Fatalf("no se pudo preparar el grupo de apps excluidas: %v", err)
	}
	log.Printf("apps excluidas mediante %s (%s)", group.Mode, group.Dir)

	d := &daemon{
		group: group,
		tunnel: &netcfg.Tunnel{
			R:         netcfg.ExecRunner{},
			AppMatch:  group.Match(),
			TmpDir:    wgConfDir,
			SetSysctl: func(p, v string) error { return os.WriteFile(p, []byte(v), 0) },
			Obfs:      &obfs.Proxy{Mark: netcfg.FwMark},
		},
		status:      ipc.Status{State: "disconnected"},
		opts:        ipc.DefaultOptions(),
		resolvedUID: resolvedUID(),
	}
	d.restore(loadState())
	d.startDNSMonitor()
	d.startProcMonitor()
	go d.watch()

	os.Remove(ipc.SocketPath)
	ln, err := net.Listen("unix", ipc.SocketPath)
	if err != nil {
		log.Fatal(err)
	}
	// Cualquier usuario local puede hablar con el servicio; cada orden comprueba
	// sus permisos (polkit o propietario del proceso).
	os.Chmod(ipc.SocketPath, 0o666)

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sig
		d.stop()
		os.Remove(ipc.SocketPath)
		os.Exit(0)
	}()

	for {
		c, err := ln.Accept()
		if err != nil {
			log.Print(err)
			continue
		}
		go d.serve(c.(*net.UnixConn))
	}
}

func (d *daemon) serve(c *net.UnixConn) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(2 * time.Minute))
	cred, err := peerCred(c)
	if err != nil {
		return
	}
	var req ipc.Request
	if err := json.NewDecoder(c).Decode(&req); err != nil {
		json.NewEncoder(c).Encode(ipc.Response{Error: msg.New("req.bad")})
		return
	}
	resp := d.handle(req, cred)
	json.NewEncoder(c).Encode(resp)
}

func (d *daemon) handle(req ipc.Request, cred *syscall.Ucred) ipc.Response {
	switch req.Cmd {
	case "status":
		st := d.currentStatus()
		return ipc.Response{OK: true, Status: &st}

	case "validate":
		cfg, err := wgconf.Parse(req.Config)
		if err != nil {
			return ipc.Response{Error: msg.From(err)}
		}
		return ipc.Response{OK: true, Warnings: cfg.Warnings}

	case "connect":
		if err := authorize(cred); err != nil {
			return ipc.Response{Error: msg.From(err)}
		}
		cfg, err := wgconf.Parse(req.Config)
		if err != nil {
			return ipc.Response{Error: msg.New("req.bad_config", "error", err)}
		}
		d.op.Lock()
		defer d.op.Unlock()
		var warns []*msg.Msg
		if req.Options != nil {
			d.mu.Lock()
			d.opts = *req.Options
			if d.opts.Mode != netcfg.ModeInclude {
				d.opts.Mode = netcfg.ModeExclude
			}
			d.mu.Unlock()
		}
		if req.Targets != nil {
			list, w := targets.Parse(req.Targets)
			warns = w
			d.mu.Lock()
			d.targets = list
			d.rawTargets = req.Targets
			d.mu.Unlock()
		}
		if req.Apps != nil {
			d.setAppsLocked(cred.Uid, req.Apps)
		}
		name := sanitizeName(req.Name)
		w, err := d.connectLocked(name, req.Config, cfg)
		warns = append(w, warns...)
		log.Printf("conectar «%s» (uid %d): %v", name, cred.Uid, errOrOK(err))
		st := d.currentStatus()
		if err != nil {
			return ipc.Response{Error: msg.From(err), Status: &st}
		}
		return ipc.Response{OK: true, Status: &st, Warnings: warns}

	case "disconnect":
		if err := authorize(cred); err != nil {
			return ipc.Response{Error: msg.From(err)}
		}
		d.op.Lock()
		d.disconnectLocked()
		d.op.Unlock()
		log.Printf("desconectar (uid %d)", cred.Uid)
		st := d.currentStatus()
		return ipc.Response{OK: true, Status: &st}

	case "set-options":
		if err := authorize(cred); err != nil {
			return ipc.Response{Error: msg.From(err)}
		}
		if req.Options == nil {
			return ipc.Response{Error: msg.New("req.no_options")}
		}
		d.op.Lock()
		d.setOptionsLocked(*req.Options)
		d.op.Unlock()
		o := *req.Options
		log.Printf("opciones (uid %d): kill switch %v, red local %v, modo %s", cred.Uid, o.KillSwitch, o.AllowLAN, o.Mode)
		st := d.currentStatus()
		return ipc.Response{OK: true, Status: &st}

	case "speedtest":
		if !d.speed.TryLock() {
			return ipc.Response{Error: msg.New("speed.busy")}
		}
		defer d.speed.Unlock()
		if req.Path == "vpn" {
			d.mu.Lock()
			connected := d.cfg != nil
			d.mu.Unlock()
			if !connected {
				return ipc.Response{Error: msg.New("req.not_connected")}
			}
		}
		r, err := speedTest(req.Path)
		if err != nil {
			return ipc.Response{Error: msg.From(err)}
		}
		return ipc.Response{OK: true, Speed: r}

	case "speed-progress":
		p := progress.get()
		return ipc.Response{OK: true, Progress: &p}

	case "exclude", "include":
		pids := req.Pids
		fromApp := len(pids) > 0
		if !fromApp {
			pids = []int{int(cred.Pid)}
		}
		var errs []*msg.Msg
		moved := map[int]bool{}
		for _, pid := range pids {
			if err := checkOwner(pid, cred); err != nil {
				errs = append(errs, msg.From(err))
				continue
			}
			var err error
			if req.Cmd == "exclude" {
				err = d.group.Add(pid)
			} else {
				err = d.group.Remove(pid)
			}
			if err != nil {
				errs = append(errs, msg.New("proc.failed", "pid", pid, "error", err))
			} else {
				moved[pid] = true
			}
		}
		if fromApp && len(moved) > 0 {
			d.op.Lock()
			d.mu.Lock()
			cfg := d.cfg
			active := cfg != nil || d.status.State == "blocked"
			allowLAN := d.opts.AllowLAN
			d.mu.Unlock()
			if active {
				closed, err := d.tunnel.ResetPidConnections(moved, allowLAN, netcfg.ProtectedEndpoints(cfg))
				if err != nil {
					log.Printf("no se pudieron reiniciar conexiones de la app (%s): %v", req.Cmd, err)
				}
				if closed > 0 {
					log.Printf("%s: reiniciadas %d conexiones activas de %d procesos", req.Cmd, closed, len(moved))
				}
			}
			d.op.Unlock()
		}
		if len(errs) > 0 {
			return ipc.Response{Error: msg.Join(errs)}
		}
		return ipc.Response{OK: true}

	case "set-apps":
		d.op.Lock()
		moved := d.setAppsLocked(cred.Uid, req.Apps)
		d.op.Unlock()
		log.Printf("apps elegidas (uid %d): %d reglas, %d procesos movidos", cred.Uid, len(req.Apps), moved)
		return ipc.Response{OK: true, Moved: moved}

	case "set-targets":
		if err := authorize(cred); err != nil {
			return ipc.Response{Error: msg.From(err)}
		}
		list, warns := targets.Parse(req.Targets)
		d.op.Lock()
		d.mu.Lock()
		d.rawTargets = req.Targets
		d.mu.Unlock()
		d.setTargetsLocked(list)
		d.op.Unlock()
		log.Printf("direcciones excluidas (uid %d): %d redes, %d dominios", cred.Uid, len(list.Nets4)+len(list.Nets6), len(list.Domains))
		return ipc.Response{OK: true, Warnings: warns}

	case "excluded":
		pids, err := d.group.Pids()
		if err != nil {
			return ipc.Response{Error: msg.From(err)}
		}
		var procs []ipc.ProcInfo
		for _, pid := range pids {
			if !sameUser(pid, cred) {
				continue
			}
			comm, _ := os.ReadFile(fmt.Sprintf("/proc/%d/comm", pid))
			exe, _ := os.Readlink(fmt.Sprintf("/proc/%d/exe", pid))
			procs = append(procs, ipc.ProcInfo{Pid: pid, Comm: strings.TrimSpace(string(comm)), Exe: exe})
		}
		return ipc.Response{OK: true, Procs: procs}
	}
	return ipc.Response{Error: msg.New("req.unknown", "cmd", req.Cmd)}
}

func (d *daemon) currentStatus() ipc.Status {
	d.mu.Lock()
	st := d.status
	cfg := d.cfg
	st.ExcludedNets = len(d.targets.Nets4) + len(d.targets.Nets6)
	st.ExcludedDomains = len(d.targets.Domains)
	st.DomainIPs = d.domainIPCountLocked()
	st.Options = d.opts
	d.mu.Unlock()
	st.SplitMode = string(d.group.Mode)
	if pids, err := d.group.Pids(); err == nil {
		st.ExcludedCount = len(pids)
	}
	if st.State != "connected" || cfg == nil {
		return st
	}
	st.Iface = netcfg.Iface
	if cfg.Obfuscation != nil {
		st.Obfuscation = cfg.Obfuscation.Server()
	}
	for _, a := range cfg.Addresses {
		st.Addresses = append(st.Addresses, a.String())
	}
	for _, s := range cfg.DNSServers {
		st.DNS = append(st.DNS, s.String())
	}
	if len(st.DNS) == 0 {
		st.DNS = append(st.DNS, netcfg.FallbackDNS...)
	}
	peers, err := d.tunnel.Stats()
	if err != nil {
		// La interfaz ha desaparecido (por ejemplo, alguien la borró a mano).
		st.State = "error"
		st.Error = msg.New("state.iface_gone", "error", err)
		return st
	}
	for _, p := range peers {
		var hs int64
		if !p.LastHandshake.IsZero() {
			hs = p.LastHandshake.Unix()
		}
		st.Peers = append(st.Peers, ipc.Peer{PublicKey: p.PublicKey, Endpoint: p.Endpoint, LastHandshake: hs, RxBytes: p.RxBytes, TxBytes: p.TxBytes})
	}
	return st
}

func peerCred(c *net.UnixConn) (*syscall.Ucred, error) {
	raw, err := c.SyscallConn()
	if err != nil {
		return nil, err
	}
	var cred *syscall.Ucred
	var credErr error
	err = raw.Control(func(fd uintptr) {
		cred, credErr = syscall.GetsockoptUcred(int(fd), syscall.SOL_SOCKET, syscall.SO_PEERCRED)
	})
	if err != nil {
		return nil, err
	}
	return cred, credErr
}

// authorize pregunta a polkit si el proceso que llama puede gestionar la VPN.
func authorize(cred *syscall.Ucred) error {
	if cred.Uid == 0 {
		return nil
	}
	start, err := procStartTime(int(cred.Pid))
	if err != nil {
		return msg.New("auth.identify", "error", err)
	}
	subject := fmt.Sprintf("%d,%s,%d", cred.Pid, start, cred.Uid)
	cmd := exec.Command("pkcheck", "--action-id", polkitAction, "--process", subject, "--allow-user-interaction")
	out, err := cmd.CombinedOutput()
	if err != nil {
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			return msg.New("auth.denied")
		}
		return msg.New("auth.polkit", "error", strings.TrimSpace(err.Error()+" "+string(out)))
	}
	return nil
}

// procStartTime devuelve el campo 22 de /proc/<pid>/stat (inicio del proceso).
func procStartTime(pid int) (string, error) {
	data, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid))
	if err != nil {
		return "", err
	}
	s := string(data)
	i := strings.LastIndexByte(s, ')')
	if i < 0 {
		return "", msg.New("auth.bad_stat")
	}
	fields := strings.Fields(s[i+1:])
	// Tras «)» el primer campo es el 3 (state); el 22 es el índice 19.
	if len(fields) < 20 {
		return "", msg.New("auth.bad_stat")
	}
	return fields[19], nil
}

func procUID(pid int) (uint32, error) {
	var st syscall.Stat_t
	if err := syscall.Stat(fmt.Sprintf("/proc/%d", pid), &st); err != nil {
		return 0, err
	}
	return st.Uid, nil
}

func sameUser(pid int, cred *syscall.Ucred) bool {
	uid, err := procUID(pid)
	return err == nil && (cred.Uid == 0 || uid == cred.Uid)
}

func checkOwner(pid int, cred *syscall.Ucred) error {
	if pid <= 1 {
		return msg.New("proc.bad_pid", "pid", pid)
	}
	uid, err := procUID(pid)
	if err != nil {
		return msg.New("proc.missing", "pid", pid)
	}
	if cred.Uid != 0 && uid != cred.Uid {
		return msg.New("proc.other_user", "pid", pid)
	}
	return nil
}

func sanitizeName(s string) string {
	s = strings.TrimSpace(s)
	if len(s) > 64 {
		s = s[:64]
	}
	if s == "" {
		return "túnel"
	}
	return strings.Map(func(r rune) rune {
		if r < 32 {
			return -1
		}
		return r
	}, s)
}

func errOrOK(err error) string {
	if err != nil {
		return "error: " + err.Error()
	}
	return "correcto"
}
