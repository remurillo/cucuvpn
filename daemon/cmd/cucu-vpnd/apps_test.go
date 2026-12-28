package main

import (
	"testing"

	"cucuvpn/internal/ipc"
	"cucuvpn/internal/split"
)

func TestAlreadyInGroup(t *testing.T) {
	if !alreadyInGroup("1:net_cls:/cucu-vpn-exclude\n0::/user.slice/app.scope\n", split.ModeNetCls) {
		t.Error("debería reconocer net_cls en cucu-vpn-exclude")
	}
	if alreadyInGroup("1:net_cls:/\n0::/user.slice/app.scope\n", split.ModeNetCls) {
		t.Error("net_cls raíz no está excluido")
	}
	if !alreadyInGroup("0::/cucu-vpn-exclude\n", split.ModeCgroup2) {
		t.Error("debería reconocer cgroup2 en cucu-vpn-exclude")
	}
}

func TestSetAppsAislaPorUID(t *testing.T) {
	r := &recordRunner{}
	d := newTestDaemon(t, r)
	d.appRules = []ipc.AppRule{
		{ID: "firefox.desktop", BinaryName: "firefox", UID: 1001},
	}

	d.setAppsLocked(1000, []ipc.AppRule{
		{ID: "google-chrome.desktop", BinaryName: "google-chrome-stable", ProgramDir: "/opt/google/chrome"},
	})
	if len(d.appRules) != 2 {
		t.Fatalf("appRules = %+v; se esperaban 2 (uid 1001 y uid 1000)", d.appRules)
	}
	if d.appRules[1].UID != 1000 {
		t.Fatalf("UID de la nueva regla = %d; se esperaba 1000", d.appRules[1].UID)
	}

	// Vaciar reglas de uid 1000 no debe borrar las de uid 1001.
	d.setAppsLocked(1000, nil)
	if len(d.appRules) != 1 || d.appRules[0].UID != 1001 {
		t.Fatalf("appRules tras vaciar uid 1000 = %+v", d.appRules)
	}
}
