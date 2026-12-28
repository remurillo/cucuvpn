// Package dnsmon se suscribe a las respuestas DNS de systemd-resolved
// (io.systemd.Resolve.Monitor, protocolo Varlink) para saber qué IPs tiene en
// cada momento un dominio, tal como lo están resolviendo las apps.
//
// Solo root puede suscribirse sin autenticación de polkit.
package dnsmon

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"net/netip"
	"time"
)

// SocketPath es el socket Varlink del monitor de systemd-resolved.
const SocketPath = "/run/systemd/resolve/io.systemd.Resolve.Monitor"

// Result es una respuesta DNS: los nombres preguntados (incluidos los de la
// cadena de CNAME) y las direcciones A/AAAA de la respuesta.
type Result struct {
	Names []string
	Addrs []netip.Addr
}

type resourceKey struct {
	Type int    `json:"type"`
	Name string `json:"name"`
}

type message struct {
	Parameters struct {
		Question           []resourceKey `json:"question"`
		CollectedQuestions []resourceKey `json:"collectedQuestions"`
		Answer             []struct {
			RR *struct {
				Key     resourceKey `json:"key"`
				Address []int       `json:"address"`
			} `json:"rr"`
		} `json:"answer"`
	} `json:"parameters"`
	Error string `json:"error"`
}

const (
	typeA     = 1
	typeAAAA  = 28
	typeCNAME = 5
)

// ParseMessage interpreta un mensaje Varlink (sin el byte NUL final).
func ParseMessage(data []byte) (Result, error) {
	var m message
	if err := json.Unmarshal(data, &m); err != nil {
		return Result{}, err
	}
	if m.Error != "" {
		return Result{}, fmt.Errorf("systemd-resolved: %s", m.Error)
	}
	var r Result
	seen := map[string]bool{}
	addName := func(n string) {
		if n != "" && !seen[n] {
			seen[n] = true
			r.Names = append(r.Names, n)
		}
	}
	for _, q := range m.Parameters.Question {
		addName(q.Name)
	}
	for _, q := range m.Parameters.CollectedQuestions {
		addName(q.Name)
	}
	for _, a := range m.Parameters.Answer {
		if a.RR == nil {
			continue
		}
		addName(a.RR.Key.Name)
		if a.RR.Key.Type != typeA && a.RR.Key.Type != typeAAAA {
			continue
		}
		b := make([]byte, len(a.RR.Address))
		for i, v := range a.RR.Address {
			b[i] = byte(v)
		}
		if ip, ok := netip.AddrFromSlice(b); ok {
			r.Addrs = append(r.Addrs, ip.Unmap())
		}
	}
	return r, nil
}

// Run se suscribe y llama a onResult con cada respuesta. Si systemd-resolved
// se reinicia, vuelve a conectar. Termina cuando ctx se cancela.
func Run(ctx context.Context, socket string, onResult func(Result), logf func(string, ...any)) {
	wait := time.Second
	for ctx.Err() == nil {
		err := subscribe(ctx, socket, onResult)
		if ctx.Err() != nil {
			return
		}
		logf("monitor DNS desconectado (%v); reintento en %s", err, wait)
		select {
		case <-ctx.Done():
			return
		case <-time.After(wait):
		}
		if wait < 30*time.Second {
			wait *= 2
		}
	}
}

func subscribe(ctx context.Context, socket string, onResult func(Result)) error {
	var d net.Dialer
	c, err := d.DialContext(ctx, "unix", socket)
	if err != nil {
		return err
	}
	defer c.Close()
	go func() {
		<-ctx.Done()
		c.Close()
	}()
	req := []byte(`{"method":"io.systemd.Resolve.Monitor.SubscribeQueryResults","parameters":{},"more":true}`)
	if _, err := c.Write(append(req, 0)); err != nil {
		return err
	}
	rd := bufio.NewReaderSize(c, 256*1024)
	for {
		data, err := rd.ReadBytes(0)
		if err != nil {
			return err
		}
		r, err := ParseMessage(data[:len(data)-1])
		if err != nil {
			return err
		}
		if len(r.Addrs) > 0 {
			onResult(r)
		}
	}
}
