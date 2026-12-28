package procmon

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"

	"cucuvpn/internal/ipc"
)

// ProcInfo reúne lo leído de /proc/<pid> para comprobar si pertenece a una app.
type ProcInfo struct {
	PID     int
	UID     uint32
	Comm    string
	Exe     string
	Cgroup  string
	Cmdline string
}

// ReadProc lee los datos de /proc/<pid>. Si needCmdline es false no abre cmdline.
func ReadProc(pid int, needCmdline bool) (ProcInfo, bool) {
	dir := fmt.Sprintf("/proc/%d", pid)
	var st syscall.Stat_t
	if err := syscall.Stat(dir, &st); err != nil {
		return ProcInfo{}, false
	}
	comm, err := os.ReadFile(dir + "/comm")
	if err != nil {
		return ProcInfo{}, false
	}
	cg, err := os.ReadFile(dir + "/cgroup")
	if err != nil {
		return ProcInfo{}, false
	}
	exe, _ := os.Readlink(dir + "/exe")
	exe = strings.TrimSuffix(exe, " (deleted)")
	var cmdline string
	if needCmdline {
		if raw, err := os.ReadFile(dir + "/cmdline"); err == nil {
			cmdline = string(bytes.ReplaceAll(raw, []byte{0}, []byte{' '}))
		}
	}
	return ProcInfo{
		PID:     pid,
		UID:     st.Uid,
		Comm:    strings.TrimSpace(string(comm)),
		Exe:     exe,
		Cgroup:  string(cg),
		Cmdline: cmdline,
	}, true
}

// ListPIDs devuelve los PIDs actuales en /proc (excluyendo <= 1 y el propio).
func ListPIDs() []int {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil
	}
	self := os.Getpid()
	out := make([]int, 0, len(entries))
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		pid, err := strconv.Atoi(e.Name())
		if err != nil || pid <= 1 || pid == self {
			continue
		}
		out = append(out, pid)
	}
	return out
}

// Match indica si proc pertenece a la aplicación descrita por rule.
// Replica exactamente las reglas de ProcessMatcher en la app Flutter.
func Match(rule ipc.AppRule, proc ProcInfo) bool {
	if rule.UID != 0 && proc.UID != rule.UID {
		return false
	}
	if len(rule.ScopeNames) > 0 && proc.Cgroup != "" {
		cg := UnescapeSystemd(proc.Cgroup)
		for _, line := range strings.Split(cg, "\n") {
			if !strings.HasPrefix(line, "0::") {
				continue
			}
			i := strings.LastIndexByte(line, '/')
			unit := line
			if i >= 0 {
				unit = line[i+1:]
			}
			for _, s := range rule.ScopeNames {
				if s != "" && strings.HasPrefix(unit, s) {
					return true
				}
			}
		}
	}
	if rule.ProgramDir != "" && proc.Exe != "" && isWithin(rule.ProgramDir, proc.Exe) {
		return true
	}
	if rule.BinaryName != "" {
		short := rule.BinaryName
		if len(short) > 15 {
			short = short[:15]
		}
		if proc.Comm == short || (proc.Exe != "" && filepath.Base(proc.Exe) == rule.BinaryName) {
			return true
		}
	}
	if rule.FlatpakID != "" && strings.Contains(proc.Cmdline, rule.FlatpakID) {
		return true
	}
	return false
}

// MatchAny indica si proc coincide con alguna regla de rules.
func MatchAny(rules []ipc.AppRule, proc ProcInfo) bool {
	for _, r := range rules {
		if Match(r, proc) {
			return true
		}
	}
	return false
}

// NeedCmdline indica si alguna regla usa FlatpakID (y necesita leer /proc/<pid>/cmdline).
func NeedCmdline(rules []ipc.AppRule) bool {
	for _, r := range rules {
		if r.FlatpakID != "" {
			return true
		}
	}
	return false
}

// UnescapeSystemd deshace los escapes \xHH de systemd (p. ej. google\x2dchrome).
func UnescapeSystemd(s string) string {
	if !strings.Contains(s, `\x`) {
		return s
	}
	var b strings.Builder
	b.Grow(len(s))
	for i := 0; i < len(s); i++ {
		if s[i] == '\\' && i+3 < len(s) && s[i+1] == 'x' {
			if v, err := strconv.ParseUint(s[i+2:i+4], 16, 8); err == nil {
				b.WriteByte(byte(v))
				i += 3
				continue
			}
		}
		b.WriteByte(s[i])
	}
	return b.String()
}

func isWithin(dir, path string) bool {
	dir = filepath.Clean(dir)
	path = filepath.Clean(path)
	if dir == "/" || dir == "" || dir == "." {
		return false
	}
	return path == dir || strings.HasPrefix(path, dir+string(filepath.Separator))
}
