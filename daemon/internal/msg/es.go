package msg

// Spanish son los textos en español de cada código. Deben ser idénticos a las
// claves «svc.<código>» de app/assets/idiomas/es.conf (lo comprueba msg_test).
// Para traducir, no se toca este fichero: se traducen los .conf de la app.
var Spanish = map[string]string{
	"raw":  "{text}",
	"join": "{a}; {b}",

	// Fichero .conf de WireGuard
	"wg.line":                "línea {line}: {error}",
	"wg.unknown_section":     "sección desconocida [{section}]",
	"wg.expected_key_value":  "se esperaba «Clave = Valor»",
	"wg.key_outside_section": "clave fuera de una sección",
	"wg.field":               "{field}: {error}",
	"wg.bad_listenport":      "ListenPort no válido: «{value}»",
	"wg.bad_dns":             "DNS no válido: «{value}»",
	"wg.bad_mtu":             "MTU no válido: «{value}»",
	"wg.ignored_routing":     "Se ignora «{key}»: CucuVPN gestiona el enrutamiento",
	"wg.ignored_hook":        "Se ignora «{key}»: por seguridad no se ejecutan órdenes del fichero",
	"wg.unknown_key":         "clave desconocida en [{section}]: «{key}»",
	"wg.bad_allowedips":      "AllowedIPs: «{value}» no es una red válida",
	"wg.bad_keepalive":       "PersistentKeepalive no válido: «{value}»",
	"wg.missing":             "falta {key} en [Interface]",
	"wg.no_peer":             "no hay ninguna sección [Peer]",
	"wg.peer_no_key":         "al peer {n} le falta PublicKey",
	"wg.bad_key":             "la clave no es una clave WireGuard válida",
	"wg.bad_endpoint":        "Endpoint no válido: «{value}»",
	"wg.bad_endpoint_port":   "puerto de Endpoint no válido: «{value}»",
	"wg.bad_endpoint_host":   "host de Endpoint no válido: «{value}»",

	// Ofuscación (WireGuard dentro de HTTPS con wstunnel)
	"obfs.bad_url":      "URL de ofuscación no válida: «{value}» (se espera wss://servidor/clave)",
	"obfs.no_secret":    "a la URL de ofuscación le falta la clave secreta (wss://servidor/clave)",
	"obfs.one_peer":     "la ofuscación necesita un único [Peer] con Endpoint",
	"obfs.unresolved":   "no se sabe la IP del servidor de ofuscación {host}",
	"obfs.no_wstunnel":  "no está instalado wstunnel ({path}): reinstala CucuVPN",
	"obfs.start_failed": "no se pudo arrancar la ofuscación (wstunnel): {error}",

	// Direcciones (IPs, redes y dominios)
	"target.empty":       "entrada vacía",
	"target.bad_net":     "«{value}» no es una red válida",
	"target.bad_address": "«{value}» no es una dirección válida",
	"target.invalid":     "«{value}» no es una IP, red ni dominio válido",

	// Túnel y DNS
	"tunnel.create_failed":    "no se pudo crear la interfaz WireGuard (¿falta el módulo wireguard?): {error}",
	"tunnel.wg_rejected":      "WireGuard rechazó la configuración: {error}",
	"tunnel.partial_ipv4":     "El túnel no lleva todo el tráfico IPv4 (falta 0.0.0.0/0 en AllowedIPs): solo irán por la VPN las redes indicadas",
	"tunnel.src_valid_mark":   "No se pudo activar src_valid_mark: {error}",
	"tunnel.nft_failed":       "no se pudieron cargar las reglas nftables: {error}",
	"tunnel.no_ipv6":          "El túnel no tiene IPv6: se bloquea el IPv6 fuera de la VPN para evitar fugas",
	"tunnel.resolve_failed":   "no se pudo resolver el servidor {host}: {error}",
	"tunnel.no_addresses":     "no tiene direcciones",
	"dns.fallback":            "La configuración no tiene DNS: se usan {dns1} y {dns2} a través del túnel para que las consultas no salgan fuera",
	"dns.resolved_failed":     "No se pudo configurar el DNS con systemd-resolved: {error}",
	"dns.domain_failed":       "No se pudo fijar el dominio DNS del túnel: {error}",
	"dns.default_failed":      "No se pudo marcar el DNS del túnel como predeterminado: {error}",
	"state.connect_failed":    "No se pudo conectar: {error}",
	"state.lost_blocked":      "Se ha perdido el túnel: el tráfico queda bloqueado hasta que vuelva a conectar",
	"state.lost":              "Se ha perdido el túnel (la interfaz ya no existe)",
	"state.resuming":          "Reanudando la conexión: el tráfico queda bloqueado hasta que el túnel esté listo",
	"state.iface_gone":        "la interfaz del túnel ya no existe: {error}",
	"split.restart_to_rejoin": "para volver a meter la app en la VPN hay que reiniciarla",

	// Test de velocidad
	"speed.unknown_path": "camino desconocido: «{value}»",
	"speed.unreachable":  "no se pudo contactar con el servidor de pruebas: {error}",
	"speed.no_result":    "el servidor de pruebas no permitió medir la velocidad",
	"speed.busy":         "ya hay un test de velocidad en marcha",

	// Peticiones y permisos
	"req.bad":           "petición no válida",
	"req.bad_config":    "configuración no válida: {error}",
	"req.no_options":    "faltan las opciones",
	"req.unknown":       "orden desconocida: {cmd}",
	"req.not_connected": "la VPN no está conectada",
	"auth.identify":     "no se pudo identificar el proceso que llama: {error}",
	"auth.bad_stat":     "formato de /proc/<pid>/stat inesperado",
	"auth.denied":       "no autorizado para gestionar la VPN",
	"auth.polkit":       "no se pudo consultar polkit: {error}",
	"proc.bad_pid":      "pid no válido: {pid}",
	"proc.missing":      "el proceso {pid} no existe",
	"proc.other_user":   "el proceso {pid} es de otro usuario",
	"proc.failed":       "pid {pid}: {error}",
	"ipc.not_running":   "el servicio cucu-vpnd no está en marcha ({error})",
}
