// cucu-vpn-exclude lanza un programa fuera de la VPN:
//
//	cucu-vpn-exclude firefox
//
// Pide al servicio que meta este mismo proceso en el grupo de apps excluidas y
// después se sustituye por el programa (exec), que hereda la exclusión junto
// con todos sus procesos hijos.
package main

import (
	"fmt"
	"os"
	"os/exec"
	"syscall"
	"time"

	"cucuvpn/internal/ipc"
)

func main() {
	if len(os.Args) < 2 || os.Args[1] == "-h" || os.Args[1] == "--help" {
		fmt.Fprintln(os.Stderr, "Uso: cucu-vpn-exclude <programa> [argumentos...]\nEjecuta el programa sin pasar por la VPN de CucuVPN.")
		os.Exit(2)
	}
	resp, err := ipc.Call(ipc.Request{Cmd: "exclude"}, 10*time.Second)
	if err == nil && !resp.OK && resp.Error != nil {
		err = resp.Error
	}
	if err != nil {
		// Si no se puede excluir, el programa se abre igualmente (irá por la VPN
		// si está conectada, que es lo seguro).
		fmt.Fprintf(os.Stderr, "cucu-vpn-exclude: no se pudo excluir de la VPN: %v\n", err)
	}
	path, err := exec.LookPath(os.Args[1])
	if err != nil {
		fmt.Fprintf(os.Stderr, "cucu-vpn-exclude: %v\n", err)
		os.Exit(127)
	}
	if err := syscall.Exec(path, os.Args[1:], os.Environ()); err != nil {
		fmt.Fprintf(os.Stderr, "cucu-vpn-exclude: %v\n", err)
		os.Exit(126)
	}
}
