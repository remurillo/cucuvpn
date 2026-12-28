package dnsmon

import "testing"

// Mensaje con la forma de io.systemd.Resolve.Monitor (www.dominio.com con CNAME).
const ejemplo = `{"parameters":{"state":"success","result":"success","rcode":0,
"question":[{"class":1,"type":1,"name":"www.dominio.com"}],
"collectedQuestions":[{"class":1,"type":1,"name":"www.dominio.com"},{"class":1,"type":1,"name":"cdn.ejemplo.net"}],
"answer":[
 {"rr":{"key":{"class":1,"type":5,"name":"www.dominio.com"},"name":"cdn.ejemplo.net"},"raw":"","ifindex":3},
 {"rr":{"key":{"class":1,"type":1,"name":"cdn.ejemplo.net"},"address":[203,0,113,7]},"raw":"","ifindex":3},
 {"rr":{"key":{"class":1,"type":28,"name":"cdn.ejemplo.net"},"address":[32,1,13,184,0,0,0,0,0,0,0,0,0,0,0,7]},"raw":""}
]},"continues":true}`

func TestParseMessage(t *testing.T) {
	r, err := ParseMessage([]byte(ejemplo))
	if err != nil {
		t.Fatal(err)
	}
	if len(r.Addrs) != 2 || r.Addrs[0].String() != "203.0.113.7" || r.Addrs[1].String() != "2001:db8::7" {
		t.Fatalf("direcciones mal leídas: %v", r.Addrs)
	}
	found := false
	for _, n := range r.Names {
		found = found || n == "www.dominio.com"
	}
	if !found {
		t.Fatalf("falta el nombre preguntado: %v", r.Names)
	}
	if _, err := ParseMessage([]byte(`{"error":"io.systemd.System"}`)); err == nil {
		t.Fatal("un error de Varlink debe devolverse como error")
	}
}
