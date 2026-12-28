package main

import (
	"context"
	"fmt"
	"io"
	"net"
	"net/http"
	"sort"
	"sync"
	"sync/atomic"
	"time"

	"cucuvpn/internal/ipc"
	"cucuvpn/internal/msg"
	"cucuvpn/internal/netcfg"
)

// Test de velocidad contra el servidor público de Cloudflare (no envía datos
// del usuario). «vpn» obliga a los sockets a ir por el túnel (TunnelMark) y
// «direct» a salir por la conexión normal (FwMark), en cualquier modo.

const (
	speedBase    = "https://speed.cloudflare.com"
	speedStreams = 4
	speedPhase   = 8 * time.Second
)

// speedProgressState guarda el avance del test en curso.
type speedProgressState struct {
	mu sync.Mutex
	p  ipc.SpeedProgress
}

var progress speedProgressState

func (s *speedProgressState) update(f func(p *ipc.SpeedProgress)) {
	s.mu.Lock()
	f(&s.p)
	s.mu.Unlock()
}

func (s *speedProgressState) get() ipc.SpeedProgress {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.p
}

func speedTest(path string) (*ipc.SpeedResult, error) {
	var dialer *net.Dialer
	switch path {
	case "vpn":
		dialer = netcfg.MarkedDialer(int(netcfg.TunnelMark), 10*time.Second)
	case "direct":
		dialer = netcfg.MarkedDialer(int(netcfg.FwMark), 10*time.Second)
		// Con el kill switch bloqueando, el DNS normal no saldría.
		dialer.Resolver = netcfg.MarkedResolver(int(netcfg.FwMark))
	default:
		return nil, msg.New("speed.unknown_path", "value", path)
	}
	return runSpeedTest(path, dialer)
}

func runSpeedTest(path string, dialer *net.Dialer) (*ipc.SpeedResult, error) {
	tr := &http.Transport{
		DialContext:         dialer.DialContext,
		TLSHandshakeTimeout: 10 * time.Second,
		MaxIdleConnsPerHost: speedStreams,
		ForceAttemptHTTP2:   false,
	}
	defer tr.CloseIdleConnections()
	client := &http.Client{Transport: tr, Timeout: 30 * time.Second}

	progress.update(func(p *ipc.SpeedProgress) { *p = ipc.SpeedProgress{Running: true, Path: path, Phase: "latency"} })
	defer progress.update(func(p *ipc.SpeedProgress) { p.Running, p.Phase, p.Mbps = false, "done", 0 })

	lat, err := speedLatency(client)
	if err != nil {
		return nil, msg.New("speed.unreachable", "error", err)
	}
	progress.update(func(p *ipc.SpeedProgress) { p.LatencyMs, p.Phase, p.Fraction = lat, "download", 0 })
	down := speedPhaseRun(func(ctx context.Context, n *atomic.Int64) error {
		req, _ := http.NewRequestWithContext(ctx, "GET", speedBase+"/__down?bytes=25000000", nil)
		req.Header.Set("User-Agent", "CucuVPN")
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		defer resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			return fmt.Errorf("el servidor de pruebas respondió %s", resp.Status)
		}
		buf := make([]byte, 64*1024)
		for {
			k, err := resp.Body.Read(buf)
			n.Add(int64(k))
			if err != nil {
				return err
			}
		}
	})
	progress.update(func(p *ipc.SpeedProgress) { p.DownMbps, p.Phase, p.Fraction, p.Mbps = down, "upload", 0, 0 })
	up := speedPhaseRun(func(ctx context.Context, n *atomic.Int64) error {
		body := &countingZeros{left: 50_000_000, n: n}
		req, _ := http.NewRequestWithContext(ctx, "POST", speedBase+"/__up", body)
		req.ContentLength = body.left
		req.Header.Set("User-Agent", "CucuVPN")
		resp, err := client.Do(req)
		if err != nil {
			return err
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusOK {
			return fmt.Errorf("el servidor de pruebas respondió %s", resp.Status)
		}
		return nil
	})
	progress.update(func(p *ipc.SpeedProgress) { p.UpMbps, p.Fraction = up, 1 })
	if down == 0 && up == 0 {
		return nil, msg.New("speed.no_result")
	}
	return &ipc.SpeedResult{Path: path, LatencyMs: lat, DownMbps: down, UpMbps: up}, nil
}

// speedLatency devuelve la mediana de varias peticiones vacías sobre una
// conexión ya abierta (el tiempo de ida y vuelta, sin TLS ni DNS).
func speedLatency(client *http.Client) (float64, error) {
	var samples []float64
	for i := 0; i < 6; i++ {
		start := time.Now()
		req, _ := http.NewRequest("GET", speedBase+"/__down?bytes=0", nil)
		req.Header.Set("User-Agent", "CucuVPN")
		resp, err := client.Do(req)
		if err != nil {
			return 0, err
		}
		io.Copy(io.Discard, resp.Body)
		resp.Body.Close()
		if i > 0 { // la primera incluye abrir la conexión
			samples = append(samples, float64(time.Since(start).Microseconds())/1000)
			last := samples[len(samples)-1]
			progress.update(func(p *ipc.SpeedProgress) { p.LatencyMs, p.Fraction = last, float64(i)/5 })
		}
	}
	sort.Float64s(samples)
	return samples[len(samples)/2], nil
}

// speedPhaseRun lanza varias transferencias en paralelo durante speedPhase y
// devuelve los Mbit/s medidos (sin contar el primer segundo, de arranque).
func speedPhaseRun(transfer func(context.Context, *atomic.Int64) error) float64 {
	ctx, cancel := context.WithTimeout(context.Background(), speedPhase)
	defer cancel()
	var n atomic.Int64
	var wg sync.WaitGroup
	for i := 0; i < speedStreams; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for ctx.Err() == nil {
				if transfer(ctx, &n) != nil && ctx.Err() == nil {
					time.Sleep(200 * time.Millisecond)
				}
			}
		}()
	}
	// Velocidad de cada momento (media móvil), para la aguja y la gráfica de la app.
	began := time.Now()
	go func() {
		tick := time.NewTicker(250 * time.Millisecond)
		defer tick.Stop()
		prev, prevAt, smooth := int64(0), began, 0.0
		for {
			select {
			case <-ctx.Done():
				return
			case now := <-tick.C:
				cur := n.Load()
				if dt := now.Sub(prevAt).Seconds(); dt > 0 {
					inst := float64(cur-prev) * 8 / dt / 1e6
					if smooth == 0 {
						smooth = inst
					} else {
						smooth = 0.6*smooth + 0.4*inst
					}
				}
				prev, prevAt = cur, now
				frac := min(now.Sub(began).Seconds()/speedPhase.Seconds(), 1)
				mbps := smooth
				progress.update(func(p *ipc.SpeedProgress) { p.Mbps, p.Fraction = mbps, frac })
			}
		}
	}()
	time.Sleep(time.Second)
	startBytes, start := n.Load(), time.Now()
	<-ctx.Done()
	elapsed := time.Since(start).Seconds()
	total := n.Load() - startBytes
	wg.Wait()
	if elapsed <= 0 {
		return 0
	}
	return float64(total) * 8 / elapsed / 1e6
}

// countingZeros es un cuerpo de subida de ceros que cuenta lo enviado.
type countingZeros struct {
	left int64
	n    *atomic.Int64
}

func (c *countingZeros) Read(p []byte) (int, error) {
	if c.left <= 0 {
		return 0, io.EOF
	}
	if int64(len(p)) > c.left {
		p = p[:c.left]
	}
	clear(p)
	c.left -= int64(len(p))
	c.n.Add(int64(len(p)))
	return len(p), nil
}
