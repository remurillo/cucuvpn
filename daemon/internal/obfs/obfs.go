// Package obfs arranca y vigila el cliente wstunnel que mete el tráfico
// WireGuard en una conexión HTTPS (WebSocket con TLS) para redes que bloquean
// VPN.
//
//	WireGuard (cucuvpn0) ──UDP──▶ 127.0.0.1:<puerto local> (wstunnel)
//	    ──wss://servidor:443/<secreto>──▶ wstunnel server ──UDP──▶ WireGuard 127.0.0.1:51820
//
// El socket de wstunnel lleva la marca FwMark, como los paquetes cifrados de
// WireGuard: sale por la conexión normal y el kill switch lo deja pasar.
package obfs

import (
	"cucuvpn/internal/msg"

	"bufio"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"strconv"
	"sync"
	"syscall"
	"time"

	"cucuvpn/internal/wgconf"
)

// DefaultBin es donde instala wstunnel el paquete de CucuVPN.
const DefaultBin = "/usr/libexec/cucu-vpn/wstunnel"

// restartDelay es la espera antes de volver a arrancar wstunnel si termina.
const restartDelay = 2 * time.Second

// Proxy es el proceso wstunnel del túnel activo (como mucho uno).
type Proxy struct {
	Bin  string
	Mark uint32

	mu  sync.Mutex
	cmd *exec.Cmd
	// done se cierra cuando termina cmd; stopped, cuando se llama a Stop.
	done    chan struct{}
	stopped chan struct{}
}

// Args son los argumentos de wstunnel. El secreto no va aquí (los argumentos
// los puede leer cualquier usuario en /proc): va en el entorno (Env).
func Args(o *wgconf.Obfuscation, mark uint32, localPort, wgPort int) []string {
	host := o.Addr.Unmap().String()
	if o.Addr.Unmap().Is6() {
		host = "[" + host + "]"
	}
	args := []string{
		"client",
		"--log-lvl", "WARN",
		"--no-color",
		"--socket-so-mark", strconv.FormatUint(uint64(mark), 10),
		"--websocket-ping-frequency", "20s",
		"--connection-retry-max-backoff", "10s",
		"-L", fmt.Sprintf("udp://127.0.0.1:%d:127.0.0.1:%d?timeout_sec=0", localPort, wgPort),
	}
	if _, err := netip.ParseAddr(o.Host); err != nil {
		// Con nombre: se conecta a la IP ya resuelta, pero el TLS y la petición
		// llevan el nombre (como un navegador).
		args = append(args, "--tls-sni-override", o.Host, "-H", "Host: "+o.Host)
	}
	return append(args, fmt.Sprintf("wss://%s:%d", host, o.Port))
}

// Env es el entorno de wstunnel: solo el secreto. (Nada de NO_COLOR=1:
// wstunnel lo lee como valor de --no-color y solo acepta true o false.)
func Env(o *wgconf.Obfuscation) []string {
	return []string{"WSTUNNEL_HTTP_UPGRADE_PATH_PREFIX=" + o.Secret}
}

// Start arranca wstunnel hacia o.Addr y devuelve el Endpoint local que hay que
// poner al peer. wgPort es el puerto de WireGuard en el servidor. Si wstunnel
// termina, se vuelve a arrancar hasta que se llame a Stop.
func (p *Proxy) Start(o *wgconf.Obfuscation, wgPort int) (string, error) {
	p.Stop()
	if !o.Addr.IsValid() {
		return "", msg.New("obfs.unresolved", "host", o.Host)
	}
	bin := p.Bin
	if bin == "" {
		bin = DefaultBin
	}
	if _, err := os.Stat(bin); err != nil {
		return "", msg.New("obfs.no_wstunnel", "path", bin)
	}
	port, err := freeUDPPort()
	if err != nil {
		return "", msg.New("obfs.start_failed", "error", err)
	}
	args := Args(o, p.Mark, port, wgPort)
	env := Env(o)

	stopped := make(chan struct{})
	p.mu.Lock()
	p.stopped = stopped
	p.mu.Unlock()

	first := make(chan error, 1)
	go p.supervise(bin, args, env, stopped, first)
	if err := <-first; err != nil {
		p.Stop()
		return "", msg.New("obfs.start_failed", "error", err)
	}
	log.Printf("ofuscación: wstunnel hacia %s (local 127.0.0.1:%d)", o.Server(), port)
	return net.JoinHostPort("127.0.0.1", strconv.Itoa(port)), nil
}

// supervise ejecuta wstunnel y lo reinicia si termina. En first manda el
// resultado del primer arranque.
func (p *Proxy) supervise(bin string, args, env []string, stopped chan struct{}, first chan<- error) {
	for n := 0; ; n++ {
		cmd := exec.Command(bin, args...)
		cmd.Env = env
		cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGTERM}
		out, _ := cmd.StdoutPipe()
		cmd.Stderr = cmd.Stdout
		err := cmd.Start()
		var exited chan error
		if err == nil {
			go logOutput(out)
			exited = make(chan error, 1)
			done := make(chan struct{})
			go func() { exited <- cmd.Wait(); close(done) }()
			p.mu.Lock()
			if p.stopped != stopped { // Stop llegó mientras arrancaba
				p.mu.Unlock()
				cmd.Process.Kill()
				<-done
				return
			}
			p.cmd, p.done = cmd, done
			p.mu.Unlock()
		}
		if n == 0 {
			if err == nil {
				// Si los argumentos no valen, wstunnel termina enseguida.
				select {
				case err = <-exited:
					if err == nil {
						err = fmt.Errorf("wstunnel terminó al arrancar")
					}
				case <-time.After(400 * time.Millisecond):
				}
			}
			first <- err
			if err != nil {
				return
			}
		}
		if err == nil {
			select {
			case err = <-exited:
				log.Printf("ofuscación: wstunnel terminó (%v); se reinicia", err)
			case <-stopped:
				return
			}
		}
		select {
		case <-stopped:
			return
		case <-time.After(restartDelay):
		}
	}
}

func logOutput(r io.Reader) {
	sc := bufio.NewScanner(r)
	for sc.Scan() {
		log.Printf("wstunnel: %s", sc.Text())
	}
}

// Running indica si hay un wstunnel en marcha o arrancando.
func (p *Proxy) Running() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.stopped != nil
}

// Stop para wstunnel y espera a que termine (no falla si no está en marcha).
func (p *Proxy) Stop() {
	p.mu.Lock()
	cmd, done, stopped := p.cmd, p.done, p.stopped
	p.cmd, p.done, p.stopped = nil, nil, nil
	p.mu.Unlock()
	if stopped != nil {
		close(stopped)
	}
	if cmd == nil {
		return
	}
	cmd.Process.Signal(syscall.SIGTERM)
	select {
	case <-done:
	case <-time.After(time.Second):
		cmd.Process.Kill()
		<-done
	}
}

// freeUDPPort elige un puerto UDP libre en 127.0.0.1.
func freeUDPPort() (int, error) {
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		return 0, err
	}
	defer c.Close()
	return c.LocalAddr().(*net.UDPAddr).Port, nil
}
