package main

import (
	"context"
	"log"
	"strings"

	"cucuvpn/internal/ipc"
	"cucuvpn/internal/netcfg"
	"cucuvpn/internal/procmon"
	"cucuvpn/internal/split"
)

// Reglas de aplicaciones elegidas para el reparto de tráfico.
//
// En lugar de modificar ficheros .desktop (lo que desvincula las ventanas
// abiertas del icono de la barra lateral en GNOME/ubuntu-dock), el servicio
// vigila los eventos PROC_EVENT_EXEC del kernel y mete automáticamente cada
// proceso nuevo que coincida en el grupo cucu-vpn-exclude.

// setAppsLocked sustituye las reglas del usuario uid, reconcilia los procesos
// abiertos de ese usuario y reinicia las conexiones activas de los movidos.
// Requiere d.op.
func (d *daemon) setAppsLocked(uid uint32, incoming []ipc.AppRule) int {
	clean := make([]ipc.AppRule, 0, len(incoming))
	for _, r := range incoming {
		r.UID = uid
		clean = append(clean, r)
	}

	d.mu.Lock()
	var oldForUID, others []ipc.AppRule
	for _, r := range d.appRules {
		if r.UID == uid {
			oldForUID = append(oldForUID, r)
		} else {
			others = append(others, r)
		}
	}
	next := make([]ipc.AppRule, 0, len(others)+len(clean))
	next = append(next, others...)
	next = append(next, clean...)
	d.appRules = next
	cfg := d.cfg
	active := cfg != nil || d.status.State == "blocked"
	allowLAN := d.opts.AllowLAN
	d.saveStateLocked()
	d.mu.Unlock()

	moved := d.reconcileAppsForUID(uid, oldForUID, clean)
	if len(moved) > 0 && active {
		closed, err := d.tunnel.ResetPidConnections(moved, allowLAN, netcfg.ProtectedEndpoints(cfg))
		if err != nil {
			log.Printf("no se pudieron reiniciar conexiones de las apps: %v", err)
		}
		if closed > 0 {
			log.Printf("apps (uid %d): reiniciadas %d conexiones activas de %d procesos", uid, closed, len(moved))
		}
	}
	return len(moved)
}

// reconcileAppsForUID añade al grupo los procesos del usuario que ahora
// coinciden con newRules y saca los que coincidían con oldRules y ya no.
func (d *daemon) reconcileAppsForUID(uid uint32, oldRules, newRules []ipc.AppRule) map[int]bool {
	moved := map[int]bool{}
	if d.group == nil {
		return moved
	}
	if len(oldRules) == 0 && len(newRules) == 0 {
		return moved
	}
	inGroup := map[int]bool{}
	if pids, err := d.group.Pids(); err == nil {
		for _, pid := range pids {
			inGroup[pid] = true
		}
	}
	needCmd := procmon.NeedCmdline(oldRules) || procmon.NeedCmdline(newRules)
	for _, pid := range procmon.ListPIDs() {
		proc, ok := procmon.ReadProc(pid, needCmd)
		if !ok || proc.UID != uid {
			continue
		}
		want := procmon.MatchAny(newRules, proc)
		if want && !inGroup[pid] {
			if err := d.group.Add(pid); err == nil {
				moved[pid] = true
			}
		} else if !want && inGroup[pid] && procmon.MatchAny(oldRules, proc) {
			if err := d.group.Remove(pid); err == nil {
				moved[pid] = true
			}
		}
	}
	return moved
}

// reconcileAllApps mete en el grupo los procesos ya abiertos que coincidan con
// cualquier regla guardada (al arrancar el servicio o en el sondeo de respaldo).
func (d *daemon) reconcileAllApps() {
	if d.group == nil {
		return
	}
	d.mu.Lock()
	rules := d.appRules
	d.mu.Unlock()
	if len(rules) == 0 {
		return
	}
	needCmd := procmon.NeedCmdline(rules)
	for _, pid := range procmon.ListPIDs() {
		proc, ok := procmon.ReadProc(pid, needCmd)
		if !ok || alreadyInGroup(proc.Cgroup, d.group.Mode) {
			continue
		}
		if procmon.MatchAny(rules, proc) {
			_ = d.group.Add(pid)
		}
	}
}

// onProcExec se llama en tiempo real al ejecutarse un proceso nuevo.
func (d *daemon) onProcExec(pid int) {
	if d.group == nil {
		return
	}
	d.mu.Lock()
	rules := d.appRules
	d.mu.Unlock()
	if len(rules) == 0 {
		return
	}
	proc, ok := procmon.ReadProc(pid, procmon.NeedCmdline(rules))
	if !ok || alreadyInGroup(proc.Cgroup, d.group.Mode) {
		return
	}
	if procmon.MatchAny(rules, proc) {
		_ = d.group.Add(pid)
	}
}

func alreadyInGroup(cgroup string, mode split.Mode) bool {
	if mode == split.ModeNetCls {
		return strings.Contains(cgroup, ":net_cls:/"+split.GroupName+"\n") ||
			strings.HasSuffix(cgroup, ":net_cls:/"+split.GroupName)
	}
	return strings.Contains(cgroup, "0::/"+split.GroupName+"\n") ||
		strings.HasSuffix(cgroup, "0::/"+split.GroupName)
}

func (d *daemon) startProcMonitor() {
	go procmon.RunWithFallback(context.Background(), d.onProcExec, d.reconcileAllApps, log.Printf)
}
