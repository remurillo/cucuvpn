package procmon

import (
	"encoding/binary"
	"syscall"
	"testing"

	"cucuvpn/internal/ipc"
)

func TestParseExecEvent(t *testing.T) {
	data := make([]byte, cnMsgSize+procEventHead+8)
	binary.LittleEndian.PutUint32(data[0:4], cnIdxProc)
	binary.LittleEndian.PutUint32(data[4:8], cnValProc)
	binary.LittleEndian.PutUint16(data[16:18], procEventHead+8)
	ev := data[cnMsgSize:]
	binary.LittleEndian.PutUint32(ev[0:4], procEventExec)
	binary.LittleEndian.PutUint32(ev[procEventHead:procEventHead+4], 12345)   // tid
	binary.LittleEndian.PutUint32(ev[procEventHead+4:procEventHead+8], 12340) // tgid

	pid, ok := parseExecEvent(syscall.NetlinkMessage{
		Header: syscall.NlMsghdr{Type: syscall.NLMSG_DONE},
		Data:   data,
	})
	if !ok || pid != 12340 {
		t.Fatalf("parseExecEvent = (%d, %v); se esperaba (12340, true)", pid, ok)
	}

	// Un evento FORK (no EXEC) debe ignorarse.
	binary.LittleEndian.PutUint32(ev[0:4], 0x00000001)
	if _, ok := parseExecEvent(syscall.NetlinkMessage{Header: syscall.NlMsghdr{Type: syscall.NLMSG_DONE}, Data: data}); ok {
		t.Fatal("FORK no debía devolver ok")
	}
}

func TestMatchChromeYFirefox(t *testing.T) {
	chrome := ipc.AppRule{
		ID:         "google-chrome.desktop",
		ScopeNames: []string{"app-gnome-google-chrome-", "app-google-chrome-", "app-com.google.Chrome-"},
		BinaryName: "google-chrome-stable",
		ProgramDir: "/opt/google/chrome",
		UID:        1000,
	}
	if !Match(chrome, ProcInfo{
		UID:    1000,
		Comm:   "chrome",
		Exe:    "/opt/google/chrome/chrome",
		Cgroup: "1:net_cls:/\n0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-com.google.Chrome-121685.scope\n",
	}) {
		t.Error("Chrome debería coincidir por scope y programDir")
	}
	if !Match(chrome, ProcInfo{
		UID:    1000,
		Comm:   "chrome",
		Exe:    "/usr/bin/x",
		Cgroup: "0::/user.slice/app-gnome-google\\x2dchrome-38085.scope\n",
	}) {
		t.Error("Chrome debería coincidir por scope escapado de GNOME")
	}
	// Otro usuario no debe coincidir.
	if Match(chrome, ProcInfo{UID: 1001, Exe: "/opt/google/chrome/chrome"}) {
		t.Error("otro UID no debía coincidir")
	}
	// crashpad de otra app Electron no es Chrome.
	if Match(chrome, ProcInfo{
		UID:    1000,
		Comm:   "chrome_crashpad",
		Exe:    "/tmp/.mount_SyncBox/chrome_crashpad_handler",
		Cgroup: "0::/user.slice/app-gnome-syncbox-11469.scope\n",
	}) {
		t.Error("crashpad de SyncBox no debía coincidir con Chrome")
	}

	firefox := ipc.AppRule{
		ID:         "firefox_firefox.desktop",
		ScopeNames: []string{"app-gnome-firefox_firefox-", "snap.firefox.firefox", "snap.firefox."},
		BinaryName: "firefox",
		UID:        1000,
	}
	if !Match(firefox, ProcInfo{
		UID:    1000,
		Comm:   "Isolated Web Co",
		Exe:    "/snap/firefox/9303/usr/lib/firefox/firefox",
		Cgroup: "0::/user.slice/user-1000.slice/user@1000.service/app.slice/snap.firefox.firefox-1a2b.scope\n",
	}) {
		t.Error("Firefox snap debería coincidir")
	}
}

func TestUnescapeSystemd(t *testing.T) {
	if got := UnescapeSystemd(`app-gnome-google\x2dchrome-1.scope`); got != "app-gnome-google-chrome-1.scope" {
		t.Fatalf("UnescapeSystemd = %q", got)
	}
}
