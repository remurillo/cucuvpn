package targets

import "testing"

func TestNormalize(t *testing.T) {
	casos := map[string][2]string{
		"root@203.0.113.5":                 {"net", "203.0.113.5/32"},
		"ssh://root@203.0.113.5:2222":      {"net", "203.0.113.5/32"},
		"203.0.113.5:22":                   {"net", "203.0.113.5/32"},
		"10.20.0.7/16":                     {"net", "10.20.0.0/16"},
		"2001:db8::1":                      {"net", "2001:db8::1/128"},
		"[2001:db8::1]:443":                {"net", "2001:db8::1/128"},
		"https://Dominio.com/ruta?x=1":     {"domain", "dominio.com"},
		"https://usuario@www.dominio.com/": {"domain", "www.dominio.com"},
		"dominio.com/ruta":                 {"domain", "dominio.com"},
		"*.dominio.com":                    {"domain", "dominio.com"},
		"dominio.com.":                     {"domain", "dominio.com"},
	}
	for in, want := range casos {
		kind, v, err := Normalize(in)
		if err != nil || kind != want[0] || v != want[1] {
			t.Errorf("Normalize(%q) = %q %q %v; se esperaba %v", in, kind, v, err, want)
		}
	}
	for _, malo := range []string{"", "hola", "http://", "dominio..com", "-a.com", "a b.com", "10.0.0.0/40", "2001:db8::/200"} {
		if _, _, err := Normalize(malo); err == nil {
			t.Errorf("Normalize(%q) debería fallar", malo)
		}
	}
}

func TestParseYMatch(t *testing.T) {
	l, warns := Parse([]string{"dominio.com", "https://dominio.com", "10.0.0.1", "2001:db8::/32", "mal"})
	if len(warns) != 1 || len(l.Domains) != 1 || len(l.Nets4) != 1 || len(l.Nets6) != 1 {
		t.Fatalf("lista mal interpretada: %+v %v", l, warns)
	}
	for _, n := range []string{"dominio.com", "www.dominio.com.", "a.b.DOMINIO.com"} {
		if !l.MatchDomain(n) {
			t.Errorf("%q debería coincidir", n)
		}
	}
	for _, n := range []string{"otrodominio.com", "dominio.com.evil.net", "com"} {
		if l.MatchDomain(n) {
			t.Errorf("%q no debería coincidir", n)
		}
	}
}

func TestDiffYContains(t *testing.T) {
	oldList, _ := Parse([]string{"203.0.113.5", "10.20.0.0/16", "a.com", "b.com"})
	newList, _ := Parse([]string{"10.20.0.0/16", "10.20.1.5", "198.51.100.7", "2001:db8::1", "a.com", "sub.a.com", "c.com"})

	if !oldList.ContainsAddr(oldList.Nets4[0].Addr()) {
		t.Error("ContainsAddr debería incluir 203.0.113.5")
	}
	diff := DiffNets(oldList, newList)
	got := map[string]bool{}
	for _, p := range diff {
		got[p.String()] = true
	}
	// 10.20.1.5 ya estaba cubierto por 10.20.0.0/16, no debe aparecer.
	for _, want := range []string{"203.0.113.5/32", "198.51.100.7/32", "2001:db8::1/128"} {
		if !got[want] {
			t.Errorf("falta %s en DiffNets: %v", want, diff)
		}
	}
	if len(got) != 3 {
		t.Errorf("DiffNets inesperado: %v", diff)
	}

	added, removed := DiffDomains(oldList, newList)
	if len(added) != 1 || added[0] != "c.com" {
		t.Errorf("added = %v; se esperaba [c.com]", added)
	}
	if len(removed) != 1 || removed[0] != "b.com" {
		t.Errorf("removed = %v; se esperaba [b.com]", removed)
	}
}
