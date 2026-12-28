# Ofuscación: WireGuard dentro de HTTPS

Para redes que bloquean las VPN (hoteles, empresas, wifis públicas que solo dejan pasar la web),
CucuVPN puede meter el túnel WireGuard en una conexión **HTTPS (WebSocket con TLS) al puerto 443**
con [wstunnel](https://github.com/erebe/wstunnel) (licencia BSD-3-Clause). Para la red parece una
conexión web normal.

```
Equipo                                                       Servidor
WireGuard cucuvpn0 ─UDP─▶ wstunnel client 127.0.0.1:<libre>
                           ══ wss://IP:443/<secreto> (TLS) ══▶ wstunnel server :443
                                                                 ─UDP─▶ WireGuard 127.0.0.1:51820
```

- El servidor WireGuard no cambia: sigue aceptando a la vez conexiones UDP normales en su puerto
  (51820) y las que llegan por HTTPS.
- La **clave secreta** va en la ruta de la petición (dentro del TLS). Sin ella, el servidor responde
  400 y no deja pasar nada. Además, wstunnel solo puede llevar tráfico al WireGuard local
  (`--restrict-to 127.0.0.1:51820`): no sirve como proxy abierto.
- El cifrado de verdad sigue siendo el de WireGuard. El TLS solo sirve de disfraz, por eso el
  cliente no comprueba el certificado (es autofirmado).
- Es algo más lenta que WireGuard directo (TCP dentro de TCP): se activa solo en los túneles que lo
  necesiten.

## Montarla en un servidor

Requisitos: Ubuntu o Debian x86_64 con WireGuard ya funcionando (`wg show` muestra la interfaz) y
el puerto 443/TCP libre (si hay una web en el 443, usar otro puerto: ver abajo).

1. Instalar el servicio con el script (la ayuda de la app enseña la primera forma):

   ```bash
   # en el servidor, desde la web:
   curl -fsSL https://cucusoftware.com/vpn/instalar-ofuscacion.sh | sudo bash
   # desde este repositorio:
   ssh root@SERVIDOR 'bash -s' < servidor/instalar-ofuscacion.sh
   # con otro puerto, añadir «-s -- 8443»:  … | sudo bash -s -- 8443
   ```

   El script descarga wstunnel de GitHub y comprueba su SHA-256. Después crea el usuario, la clave
   secreta, el certificado y el servicio systemd, abre el puerto en `ufw` (si está activo) y muestra
   la URL `wss://IP/clave`. Se puede repetir: conserva la clave y el certificado que ya haya.

2. **Si el proveedor tiene un cortafuegos propio (panel web), abrir allí el 443/TCP de entrada.**
   Con el 443 cerrado, CucuVPN conecta pero
   no hay respuesta del servidor, y en `journalctl -u cucu-vpnd` sale
   `Cannot connect to tcp endpoint …:443 due to timeout`. Comprobarlo desde fuera de la VPN (debe dar 400):

   ```bash
   cucu-vpn-exclude curl -skI https://vpn.ejemplo.com/
   ```

3. En CucuVPN: **Túneles › ⋮ › Ofuscación (HTTPS)…**, pegar la URL y guardar. Si el túnel estaba
   conectado, desconectar y volver a conectar. En Inicio aparece «Servidor (por HTTPS)».

La URL se guarda en el `.conf` del túnel como un comentario, así que el fichero sigue valiendo para
otros clientes WireGuard:

```ini
[Interface]
# CucuVPN-Obfuscation = wss://203.0.113.5/clave-secreta
PrivateKey = …
```

También se puede escribir esa línea a mano en el `.conf` antes de importarlo. La ofuscación exige un
solo `[Peer]` con `Endpoint`: se usa el **puerto** del Endpoint como puerto de WireGuard en el
servidor, y la IP de la URL para conectar.

## Comprobar

En el servidor:

```bash
systemctl status cucu-wstunnel
journalctl -u cucu-wstunnel -n 30 --no-pager
curl -sk -o /dev/null -w '%{http_code}\n' https://127.0.0.1/     # 400: responde y exige la clave
wg show wg0 | grep -B1 'endpoint: 127.0.0.1'                     # peers que llegan por HTTPS
```

En el equipo, con el túnel conectado:

```bash
journalctl -u cucu-vpnd -n 30 --no-pager | grep -i -E 'ofusc|wstunnel'
ps -o pid,args -C wstunnel          # «client … wss://IP:443» (la clave va en el entorno, no aquí)
sudo wg show cucuvpn0 endpoints     # 127.0.0.1:<puerto>
ss -tnp | grep wstunnel             # conexión TCP al 443 del servidor
```

## Cambiar la clave o quitarla

- **Nueva clave** (si se ha filtrado): en el servidor `rm /etc/cucu-wstunnel/secreto` y volver a
  ejecutar el script. Después, poner la URL nueva en cada equipo.
- **Quitar del servidor**:

  ```bash
  systemctl disable --now cucu-wstunnel
  rm -rf /etc/systemd/system/cucu-wstunnel.service /etc/cucu-wstunnel /usr/local/bin/wstunnel
  userdel cucu-wstunnel; systemctl daemon-reload
  ```

- **Quitar en un equipo**: Túneles › ⋮ › Ofuscación (HTTPS)… › Quitar.

## Mejoras posibles

- **Dominio propio con certificado de Let's Encrypt** (por ejemplo `vpn.ejemplo.com`): el TLS
  llevaría un nombre (SNI) y un certificado válido, como cualquier web, y sería más difícil de
  distinguir que una conexión a una IP con certificado autofirmado. CucuVPN ya lo admite: con
  `wss://vpn.ejemplo.com/clave` resuelve el nombre fuera del túnel y manda el nombre en el TLS. En el
  servidor bastaría con apuntar `--tls-certificate` y `--tls-private-key` al certificado de certbot.
- **AmneziaWG**, para la censura que analiza el contenido de los paquetes y deja pasar UDP: es más
  rápido, pero hay que cambiar el WireGuard del servidor.
