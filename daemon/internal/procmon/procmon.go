// Package procmon vigila los procesos nuevos del sistema mediante el conector
// netlink del kernel de Linux (NETLINK_CONNECTOR / CN_IDX_PROC / PROC_EVENT_EXEC)
// para meter automáticamente las apps elegidas en el grupo de reparto sin tener
// que modificar ficheros .desktop.
package procmon

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"os"
	"syscall"
	"time"
)

const (
	cnIdxProc = 1
	cnValProc = 1

	procCnMcastListen = 1
	procCnMcastIgnore = 2

	procEventExec = 0x00000002

	cnMsgSize     = 20
	procEventHead = 16 // what (4) + cpu (4) + timestamp_ns (8)
)

// Run escucha eventos PROC_EVENT_EXEC del kernel y llama a onExec con cada PID
// (TGID) que hace execve. Si el kernel o el entorno no permiten NETLINK_CONNECTOR,
// devuelve error para que el servicio use el sondeo de respaldo.
func Run(ctx context.Context, onExec func(pid int), logf func(string, ...any)) error {
	fd, err := openConnector()
	if err != nil {
		return err
	}
	defer func() {
		_ = sendMcastOp(fd, procCnMcastIgnore)
		_ = syscall.Close(fd)
	}()

	// Desbloquea Recvfrom cuando se cancele ctx.
	done := make(chan struct{})
	go func() {
		select {
		case <-ctx.Done():
			_ = syscall.Shutdown(fd, syscall.SHUT_RDWR)
		case <-done:
		}
	}()
	defer close(done)

	buf := make([]byte, 64*1024)
	for {
		n, _, err := syscall.Recvfrom(fd, buf, 0)
		if err != nil {
			if ctx.Err() != nil {
				return nil
			}
			if errors.Is(err, syscall.EINTR) {
				continue
			}
			if errors.Is(err, syscall.ENOBUFS) {
				// Cola desbordada en un pico de procesos: seguimos escuchando.
				if logf != nil {
					logf("procmon: aviso, cola netlink desbordada (ENOBUFS)")
				}
				continue
			}
			return err
		}
		if n <= 0 {
			continue
		}
		msgs, err := syscall.ParseNetlinkMessage(buf[:n])
		if err != nil {
			continue
		}
		for _, m := range msgs {
			if pid, ok := parseExecEvent(m); ok && pid > 1 {
				onExec(pid)
			}
		}
	}
}

func openConnector() (int, error) {
	fd, err := syscall.Socket(syscall.AF_NETLINK, syscall.SOCK_DGRAM|syscall.SOCK_CLOEXEC, syscall.NETLINK_CONNECTOR)
	if err != nil {
		return -1, fmt.Errorf("socket NETLINK_CONNECTOR: %w", err)
	}
	_ = syscall.SetsockoptInt(fd, syscall.SOL_SOCKET, syscall.SO_RCVBUF, 1<<20)
	sa := &syscall.SockaddrNetlink{
		Family: syscall.AF_NETLINK,
		Groups: cnIdxProc,
		Pid:    uint32(os.Getpid()),
	}
	if err := syscall.Bind(fd, sa); err != nil {
		_ = syscall.Close(fd)
		return -1, fmt.Errorf("bind NETLINK_CONNECTOR: %w", err)
	}
	if err := sendMcastOp(fd, procCnMcastListen); err != nil {
		_ = syscall.Close(fd)
		return -1, fmt.Errorf("suscribir CN_IDX_PROC: %w", err)
	}
	return fd, nil
}

func sendMcastOp(fd int, op uint32) error {
	// nlmsghdr (16) + cn_msg (20) + proc_cn_mcast_op (4) = 40 bytes.
	var msg [40]byte
	binary.LittleEndian.PutUint32(msg[0:4], uint32(len(msg)))
	binary.LittleEndian.PutUint16(msg[4:6], syscall.NLMSG_DONE)
	binary.LittleEndian.PutUint16(msg[6:8], 0)
	binary.LittleEndian.PutUint32(msg[8:12], 1)
	binary.LittleEndian.PutUint32(msg[12:16], uint32(os.Getpid()))

	binary.LittleEndian.PutUint32(msg[16:20], cnIdxProc)
	binary.LittleEndian.PutUint32(msg[20:24], cnValProc)
	binary.LittleEndian.PutUint32(msg[24:28], 0)
	binary.LittleEndian.PutUint32(msg[28:32], 0)
	binary.LittleEndian.PutUint16(msg[32:34], 4)
	binary.LittleEndian.PutUint16(msg[34:36], 0)

	binary.LittleEndian.PutUint32(msg[36:40], op)

	return syscall.Sendto(fd, msg[:], 0, &syscall.SockaddrNetlink{Family: syscall.AF_NETLINK})
}

// parseExecEvent extrae el TGID (PID de espacio de usuario) de un mensaje
// PROC_EVENT_EXEC del conector de procesos.
func parseExecEvent(m syscall.NetlinkMessage) (int, bool) {
	if m.Header.Type == syscall.NLMSG_ERROR || m.Header.Type == syscall.NLMSG_NOOP {
		return 0, false
	}
	d := m.Data
	if len(d) < cnMsgSize+procEventHead+8 {
		return 0, false
	}
	idx := binary.LittleEndian.Uint32(d[0:4])
	val := binary.LittleEndian.Uint32(d[4:8])
	if idx != cnIdxProc || val != cnValProc {
		return 0, false
	}
	ev := d[cnMsgSize:]
	what := binary.LittleEndian.Uint32(ev[0:4])
	if what != procEventExec {
		return 0, false
	}
	// exec_proc_event: process_pid (4) + process_tgid (4).
	tgid := int32(binary.LittleEndian.Uint32(ev[procEventHead+4 : procEventHead+8]))
	return int(tgid), tgid > 0
}

// RunWithFallback ejecuta Run y, si falla o no está disponible, sondea /proc
// periódicamente como respaldo.
func RunWithFallback(ctx context.Context, onExec func(pid int), onRescan func(), logf func(string, ...any)) {
	err := Run(ctx, onExec, logf)
	if ctx.Err() != nil {
		return
	}
	if logf != nil && err != nil {
		logf("procmon: conector del kernel no disponible (%v); se usa sondeo cada 2 s", err)
	}
	t := time.NewTicker(2 * time.Second)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			if onRescan != nil {
				onRescan()
			}
		}
	}
}
