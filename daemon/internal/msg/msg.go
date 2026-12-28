// Package msg define los mensajes que el servicio muestra al usuario (errores
// y avisos) de forma traducible: un código y sus variables.
//
// La app los traduce con la clave «svc.<código>» de sus ficheros de idioma
// (app/assets/idiomas/*.conf). El servicio, además, los manda ya escritos en
// español (para cucu-vpn-exclude, el registro y versiones antiguas de la app):
// esos textos están en es.go y deben coincidir con los de es.conf (lo comprueba
// el test).
package msg

import (
	"encoding/json"
	"fmt"
	"sort"
	"strings"
)

// Msg es un mensaje para el usuario. Cumple la interfaz error.
type Msg struct {
	Code string `json:"code"`
	// Args son las variables del texto ({nombre}): texto o, si es otro
	// mensaje (por ejemplo el error que lo causó), un *Msg.
	Args map[string]any `json:"args,omitempty"`
}

// New crea un mensaje con pares nombre, valor. Un valor error se guarda como
// mensaje (traducible si ya lo era); el resto, como texto.
func New(code string, kv ...any) *Msg {
	m := &Msg{Code: code}
	for i := 0; i+1 < len(kv); i += 2 {
		if m.Args == nil {
			m.Args = map[string]any{}
		}
		name := fmt.Sprint(kv[i])
		switch v := kv[i+1].(type) {
		case *Msg:
			m.Args[name] = v
		case error:
			m.Args[name] = From(v)
		default:
			m.Args[name] = fmt.Sprint(v)
		}
	}
	return m
}

// From convierte un error en mensaje. Si no es un *Msg, su texto se pasa tal
// cual (mensajes técnicos de las órdenes del sistema, que no se traducen).
func From(err error) *Msg {
	if err == nil {
		return nil
	}
	if m, ok := err.(*Msg); ok {
		return m
	}
	return New("raw", "text", err.Error())
}

// Join une varios mensajes en uno («a; b; c»).
func Join(ms []*Msg) *Msg {
	if len(ms) == 0 {
		return nil
	}
	out := ms[0]
	for _, m := range ms[1:] {
		out = New("join", "a", out, "b", m)
	}
	return out
}

// Error devuelve el texto en español.
func (m *Msg) Error() string { return m.Spanish() }

// Spanish escribe el mensaje en español con el catálogo de es.go.
func (m *Msg) Spanish() string {
	if m == nil {
		return ""
	}
	text, ok := Spanish[m.Code]
	if !ok {
		// Código sin texto: al menos que se vea qué pasó.
		keys := make([]string, 0, len(m.Args))
		for k := range m.Args {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		parts := []string{m.Code}
		for _, k := range keys {
			parts = append(parts, argText(m.Args[k]))
		}
		return strings.Join(parts, ": ")
	}
	for k, v := range m.Args {
		text = strings.ReplaceAll(text, "{"+k+"}", argText(v))
	}
	return text
}

func argText(v any) string {
	if m, ok := v.(*Msg); ok {
		return m.Spanish()
	}
	return fmt.Sprint(v)
}

// Text es el texto en español de un mensaje que puede ser nil.
func Text(m *Msg) string { return m.Spanish() }

// Texts pasa una lista de mensajes a textos en español.
func Texts(ms []*Msg) []string {
	if len(ms) == 0 {
		return nil
	}
	out := make([]string, len(ms))
	for i, m := range ms {
		out[i] = m.Spanish()
	}
	return out
}

// UnmarshalJSON reconstruye las variables que son otros mensajes.
func (m *Msg) UnmarshalJSON(data []byte) error {
	var raw struct {
		Code string                     `json:"code"`
		Args map[string]json.RawMessage `json:"args"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}
	m.Code, m.Args = raw.Code, nil
	for k, v := range raw.Args {
		if m.Args == nil {
			m.Args = map[string]any{}
		}
		var s string
		if json.Unmarshal(v, &s) == nil {
			m.Args[k] = s
			continue
		}
		var sub Msg
		if err := json.Unmarshal(v, &sub); err != nil {
			return err
		}
		m.Args[k] = &sub
	}
	return nil
}
