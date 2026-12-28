package ipc

import (
	"encoding/json"
	"strings"
	"testing"

	"cucuvpn/internal/msg"
)

func TestJSONConTextoYCodigo(t *testing.T) {
	st := Status{State: "blocked", Error: msg.New("state.connect_failed", "error", msg.New("auth.denied")),
		Warnings: []*msg.Msg{msg.New("tunnel.no_ipv6")}}
	r := Response{Error: msg.New("speed.busy"), Status: &st}
	data, err := json.Marshal(r)
	if err != nil {
		t.Fatal(err)
	}
	s := string(data)
	for _, want := range []string{
		`"error":"ya hay un test de velocidad en marcha"`,
		`"errorMsg":{"code":"speed.busy"}`,
		`"error":"No se pudo conectar: no autorizado para gestionar la VPN"`,
		`"code":"state.connect_failed"`,
		`"warnings":["El túnel no tiene IPv6`,
		`"warningMsgs":[{"code":"tunnel.no_ipv6"}]`,
	} {
		if !strings.Contains(s, want) {
			t.Errorf("falta %s en\n%s", want, s)
		}
	}
	var back Response
	if err := json.Unmarshal(data, &back); err != nil {
		t.Fatal(err)
	}
	if back.Error.Code != "speed.busy" || back.Status.Error.Error() != st.Error.Error() {
		t.Fatalf("tras leer: %+v", back)
	}
}
