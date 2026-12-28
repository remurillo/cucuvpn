// Package split implementa el split tunneling por aplicación en modo exclusión:
// todo el tráfico va por la VPN menos el de los procesos que están en el grupo
// de control «cucu-vpn-exclude».
//
// Se usa preferentemente el controlador net_cls de cgroup v1 (montado aparte en
// /run/cucu-vpn/net_cls): su marca la heredan los hijos y no se pierde aunque
// snap, flatpak o systemd muevan después el proceso a otro cgroup v2. Si el
// kernel no tiene net_cls, se usa un cgroup v2 en la raíz.
package split

import (
	"cucuvpn/internal/msg"

	"bufio"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

const (
	// GroupName es el nombre del grupo de procesos excluidos.
	GroupName = "cucu-vpn-exclude"
	// ClassID es el net_cls.classid de los procesos excluidos (0x6375 = «cu»).
	ClassID uint32 = 0x63750001

	netClsMount = "/run/cucu-vpn/net_cls"
	cgroup2Root = "/sys/fs/cgroup"
)

// Mode indica qué mecanismo se usa para reconocer los procesos excluidos.
type Mode string

const (
	ModeNetCls  Mode = "net_cls"
	ModeCgroup2 Mode = "cgroup2"
)

// Group es el grupo de procesos excluidos de la VPN.
type Group struct {
	Mode Mode
	// Root es la raíz de la jerarquía y Dir el directorio del grupo.
	Root, Dir string
}

// Setup prepara el grupo de exclusión (crea y monta lo que haga falta).
func Setup() (*Group, error) {
	if g, err := setupNetCls(); err == nil {
		return g, nil
	} else if !errors.Is(err, errNoNetCls) {
		fmt.Fprintf(os.Stderr, "net_cls no disponible (%v); se usa cgroup v2\n", err)
	}
	dir := filepath.Join(cgroup2Root, GroupName)
	if err := os.Mkdir(dir, 0o755); err != nil && !os.IsExist(err) {
		return nil, fmt.Errorf("no se pudo crear %s: %w", dir, err)
	}
	return &Group{Mode: ModeCgroup2, Root: cgroup2Root, Dir: dir}, nil
}

var errNoNetCls = errors.New("el kernel no tiene net_cls")

func setupNetCls() (*Group, error) {
	if !kernelHasNetCls() {
		return nil, errNoNetCls
	}
	root := existingNetClsMount()
	if root == "" {
		if err := os.MkdirAll(netClsMount, 0o755); err != nil {
			return nil, err
		}
		if err := syscall.Mount("cucu-vpn", netClsMount, "cgroup", 0, "net_cls"); err != nil {
			return nil, fmt.Errorf("montar net_cls: %w", err)
		}
		root = netClsMount
	}
	dir := filepath.Join(root, GroupName)
	if err := os.Mkdir(dir, 0o755); err != nil && !os.IsExist(err) {
		return nil, err
	}
	if err := os.WriteFile(filepath.Join(dir, "net_cls.classid"), []byte(strconv.FormatUint(uint64(ClassID), 10)), 0); err != nil {
		return nil, fmt.Errorf("escribir net_cls.classid: %w", err)
	}
	return &Group{Mode: ModeNetCls, Root: root, Dir: dir}, nil
}

func kernelHasNetCls() bool {
	f, err := os.Open("/proc/cgroups")
	if err != nil {
		return false
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		fields := strings.Fields(sc.Text())
		if len(fields) >= 4 && fields[0] == "net_cls" && fields[3] == "1" {
			return true
		}
	}
	return false
}

// existingNetClsMount devuelve dónde está montado net_cls, si ya lo está.
func existingNetClsMount() string {
	data, err := os.ReadFile("/proc/self/mounts")
	if err != nil {
		return ""
	}
	for _, line := range strings.Split(string(data), "\n") {
		f := strings.Fields(line)
		if len(f) >= 4 && f[2] == "cgroup" {
			for _, opt := range strings.Split(f[3], ",") {
				if opt == "net_cls" {
					return f[1]
				}
			}
		}
	}
	return ""
}

// Add mete un proceso (y los hijos que cree a partir de ahora) en el grupo.
func (g *Group) Add(pid int) error {
	return writePid(filepath.Join(g.Dir, "cgroup.procs"), pid)
}

// Remove devuelve un proceso a la VPN. Solo es posible con net_cls: en cgroup v2
// no se sabe a qué cgroup volver sin estropear la gestión de systemd.
func (g *Group) Remove(pid int) error {
	if g.Mode != ModeNetCls {
		return msg.New("split.restart_to_rejoin")
	}
	return writePid(filepath.Join(g.Root, "cgroup.procs"), pid)
}

// Pids devuelve los procesos que están ahora mismo excluidos.
func (g *Group) Pids() ([]int, error) {
	data, err := os.ReadFile(filepath.Join(g.Dir, "cgroup.procs"))
	if err != nil {
		return nil, err
	}
	var out []int
	for _, s := range strings.Fields(string(data)) {
		if n, err := strconv.Atoi(s); err == nil {
			out = append(out, n)
		}
	}
	return out, nil
}

func writePid(path string, pid int) error {
	if pid <= 1 {
		return msg.New("proc.bad_pid", "pid", pid)
	}
	f, err := os.OpenFile(path, os.O_WRONLY, 0)
	if err != nil {
		return err
	}
	defer f.Close()
	_, err = f.WriteString(strconv.Itoa(pid))
	return err
}

// Match es la expresión nftables que reconoce los paquetes de los procesos excluidos.
func (g *Group) Match() string {
	if g.Mode == ModeNetCls {
		return fmt.Sprintf("meta cgroup 0x%08x", ClassID)
	}
	return fmt.Sprintf("socket cgroupv2 level 1 %q", GroupName)
}
