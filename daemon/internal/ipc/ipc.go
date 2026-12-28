// Package ipc define el protocolo entre la app (usuario) y el servicio (root):
// una petición JSON por conexión al socket Unix y una respuesta JSON.
package ipc

import (
	"cucuvpn/internal/msg"

	"encoding/json"
	"net"
	"time"
)

// SocketPath es el socket del servicio.
const SocketPath = "/run/cucu-vpn/cucu-vpnd.sock"

// AppRule identifica los procesos de una aplicación elegida para el reparto de
// tráfico, sin necesidad de modificar ficheros .desktop.
type AppRule struct {
	ID         string   `json:"id"`
	ScopeNames []string `json:"scopeNames,omitempty"`
	BinaryName string   `json:"binaryName,omitempty"`
	ProgramDir string   `json:"programDir,omitempty"`
	FlatpakID  string   `json:"flatpakId,omitempty"`
	// UID es el usuario propietario de la regla (lo fija el servicio al recibirla).
	UID uint32 `json:"uid,omitempty"`
}

// Request es una petición de la app.
type Request struct {
	// Cmd: status, validate, connect, disconnect, exclude, include, excluded,
	// set-targets, set-apps, set-options, speedtest, speed-progress.
	Cmd    string `json:"cmd"`
	Name   string `json:"name,omitempty"`
	Config string `json:"config,omitempty"`
	Pids   []int  `json:"pids,omitempty"`
	// Targets son las IPs, redes y dominios excluidos de la VPN (connect y
	// set-targets). En connect, nil deja la lista que ya tuviera el servicio.
	Targets []string `json:"targets"`
	// Apps son las reglas de aplicaciones elegidas (connect y set-apps). En
	// connect, nil deja las que ya tuviera el servicio.
	Apps []AppRule `json:"apps"`
	// Options (connect y set-options): nil deja las que tenga el servicio.
	Options *Options `json:"options,omitempty"`
	// Path (speedtest): "vpn" o "direct".
	Path string `json:"path,omitempty"`
}

// Options son los ajustes de red que guarda el servicio (sobreviven a
// reinicios: el kill switch debe funcionar también al arrancar).
type Options struct {
	// KillSwitch bloquea Internet si el túnel se cae (hasta reconectar o
	// pulsar «Desconectar»).
	KillSwitch bool `json:"killSwitch"`
	// AllowLAN deja acceder a la red local (impresoras, NAS...).
	AllowLAN bool `json:"allowLan"`
	// Mode: "exclude" (todo por la VPN menos lo seleccionado) o "include"
	// (solo lo seleccionado por la VPN).
	Mode string `json:"mode"`
}

// DefaultOptions son las opciones de una instalación nueva.
func DefaultOptions() Options {
	return Options{AllowLAN: true, Mode: "exclude"}
}

// SpeedResult es el resultado del test de velocidad por un camino.
type SpeedResult struct {
	Path      string  `json:"path"`
	LatencyMs float64 `json:"latencyMs"`
	DownMbps  float64 `json:"downMbps"`
	UpMbps    float64 `json:"upMbps"`
}

// SpeedProgress es el avance del test de velocidad en curso (orden
// speed-progress), para que la app lo dibuje en vivo.
type SpeedProgress struct {
	Running bool   `json:"running"`
	Path    string `json:"path,omitempty"`
	// Phase: latency, download, upload o done.
	Phase string `json:"phase,omitempty"`
	// Fraction es lo que va de la fase (0 a 1).
	Fraction float64 `json:"fraction"`
	// Mbps es la velocidad de este momento en la fase de bajada o subida.
	Mbps      float64 `json:"mbps"`
	LatencyMs float64 `json:"latencyMs"`
	DownMbps  float64 `json:"downMbps"`
	UpMbps    float64 `json:"upMbps"`
}

// Peer es el estado de un peer.
type Peer struct {
	PublicKey     string `json:"publicKey"`
	Endpoint      string `json:"endpoint"`
	LastHandshake int64  `json:"lastHandshake"` // segundos Unix, 0 si nunca
	RxBytes       int64  `json:"rxBytes"`
	TxBytes       int64  `json:"txBytes"`
}

// Status es el estado del túnel.
type Status struct {
	// State: disconnected, connecting, connected, error, blocked (el túnel no
	// está y el kill switch bloquea el tráfico).
	State     string   `json:"state"`
	Tunnel    string   `json:"tunnel,omitempty"`
	Iface     string   `json:"iface,omitempty"`
	Addresses []string `json:"addresses,omitempty"`
	DNS       []string `json:"dns,omitempty"`
	Since     int64    `json:"since,omitempty"`
	Peers     []Peer   `json:"peers,omitempty"`
	// Error y Warnings van traducibles («errorMsg», «warningMsgs») y, además,
	// ya escritos en español («error», «warnings»): ver MarshalJSON.
	Error         *msg.Msg   `json:"errorMsg,omitempty"`
	Warnings      []*msg.Msg `json:"warningMsgs,omitempty"`
	SplitMode     string     `json:"splitMode,omitempty"`
	ExcludedCount int        `json:"excludedCount"`
	// Direcciones excluidas: redes, dominios e IPs aprendidas de esos dominios.
	ExcludedNets    int     `json:"excludedNets"`
	ExcludedDomains int     `json:"excludedDomains"`
	DomainIPs       int     `json:"domainIps"`
	Options         Options `json:"options"`
	// Obfuscation es el servidor de la ofuscación por HTTPS («host:puerto»),
	// si el túnel conectado la usa.
	Obfuscation string `json:"obfuscation,omitempty"`
}

// ProcInfo describe un proceso excluido.
type ProcInfo struct {
	Pid  int    `json:"pid"`
	Comm string `json:"comm"`
	Exe  string `json:"exe,omitempty"`
}

// Response es la respuesta del servicio.
type Response struct {
	OK       bool           `json:"ok"`
	Error    *msg.Msg       `json:"errorMsg,omitempty"`
	Status   *Status        `json:"status,omitempty"`
	Warnings []*msg.Msg     `json:"warningMsgs,omitempty"`
	Procs    []ProcInfo     `json:"procs,omitempty"`
	Speed    *SpeedResult   `json:"speed,omitempty"`
	Progress *SpeedProgress `json:"progress,omitempty"`
	// Moved es cuántos procesos abiertos se movieron al aplicar set-apps.
	Moved int `json:"moved,omitempty"`
}

// MarshalJSON añade los textos en español de Error y Warnings.
func (s Status) MarshalJSON() ([]byte, error) {
	type plain Status
	return json.Marshal(struct {
		plain
		ErrorText    string   `json:"error,omitempty"`
		WarningTexts []string `json:"warnings,omitempty"`
	}{plain(s), msg.Text(s.Error), msg.Texts(s.Warnings)})
}

// MarshalJSON añade los textos en español de Error y Warnings.
func (r Response) MarshalJSON() ([]byte, error) {
	type plain Response
	return json.Marshal(struct {
		plain
		ErrorText    string   `json:"error,omitempty"`
		WarningTexts []string `json:"warnings,omitempty"`
	}{plain(r), msg.Text(r.Error), msg.Texts(r.Warnings)})
}

// Call envía una petición al servicio y espera la respuesta.
func Call(req Request, timeout time.Duration) (*Response, error) {
	c, err := net.DialTimeout("unix", SocketPath, 3*time.Second)
	if err != nil {
		return nil, msg.New("ipc.not_running", "error", err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(timeout))
	if err := json.NewEncoder(c).Encode(req); err != nil {
		return nil, err
	}
	var resp Response
	if err := json.NewDecoder(c).Decode(&resp); err != nil {
		return nil, err
	}
	return &resp, nil
}
