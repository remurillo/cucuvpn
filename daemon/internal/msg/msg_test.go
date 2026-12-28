package msg

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// esConf lee las claves svc.* de app/assets/idiomas/es.conf.
func esConf(t *testing.T) map[string]string {
	data, err := os.ReadFile("../../../app/assets/idiomas/es.conf")
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(line)
		k, v, ok := strings.Cut(line, "=")
		if !ok || strings.HasPrefix(line, "#") {
			continue
		}
		if k = strings.TrimSpace(k); strings.HasPrefix(k, "svc.") {
			out[strings.TrimPrefix(k, "svc.")] = strings.TrimSpace(v)
		}
	}
	return out
}

func TestCatalogoIgualQueEsConf(t *testing.T) {
	conf := esConf(t)
	for code, text := range Spanish {
		got, ok := conf[code]
		if !ok {
			t.Errorf("falta svc.%s en es.conf", code)
		} else if got != text {
			t.Errorf("svc.%s distinto:\n  es.go:   %s\n  es.conf: %s", code, text, got)
		}
	}
	for code := range conf {
		if _, ok := Spanish[code]; !ok {
			t.Errorf("svc.%s está en es.conf pero el servicio no lo usa", code)
		}
	}
}

func TestTextoYJSON(t *testing.T) {
	m := New("wg.line", "line", 3, "error", New("wg.bad_mtu", "value", "12"))
	if got, want := m.Error(), "línea 3: MTU no válido: «12»"; got != want {
		t.Fatalf("%q, quería %q", got, want)
	}
	data, err := json.Marshal(m)
	if err != nil {
		t.Fatal(err)
	}
	var back Msg
	if err := json.Unmarshal(data, &back); err != nil {
		t.Fatal(err)
	}
	if back.Error() != m.Error() {
		t.Fatalf("tras JSON: %q", back.Error())
	}
	if got := Join([]*Msg{New("proc.missing", "pid", 5), New("auth.denied")}).Error(); got != "el proceso 5 no existe; no autorizado para gestionar la VPN" {
		t.Fatalf("Join: %q", got)
	}
	if got := From(os.ErrNotExist).Error(); got != os.ErrNotExist.Error() {
		t.Fatalf("From: %q", got)
	}
}
