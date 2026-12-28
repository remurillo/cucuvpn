#!/usr/bin/env bash
# Instala la ofuscación de CucuVPN en un servidor WireGuard (Ubuntu/Debian).
#
# Pone delante de WireGuard un servidor wstunnel que recibe conexiones HTTPS
# (WebSocket con TLS) en el puerto 443 y las entrega al WireGuard local. Para la
# red, el tráfico de CucuVPN parece una conexión web normal.
#
# Uso (como root; el puerto es opcional, 443 por defecto):
#
#   En el servidor:
#     curl -fsSL https://cucusoftware.com/vpn/instalar-ofuscacion.sh | sudo bash
#     curl -fsSL https://cucusoftware.com/vpn/instalar-ofuscacion.sh | sudo bash -s -- 8443
#
# Se puede repetir sin miedo: conserva la clave secreta y el certificado que
# ya existan, y actualiza wstunnel si cambia la versión.
#
# Al terminar muestra la URL que hay que poner en CucuVPN
# (Túneles › ⋮ › Ofuscación).
set -euo pipefail

PUERTO=${1:-443}
WSTUNNEL_VERSION=11.1.0
WSTUNNEL_SHA256=512edf4e7bb64fc133522220123514868fae75b5bae4124b53e396787276aa23  # linux_amd64
DIR=/etc/cucu-wstunnel
BIN=/usr/local/bin/wstunnel
UNIDAD=/etc/systemd/system/cucu-wstunnel.service

[ "$(id -u)" = 0 ] || { echo "Hay que ejecutarlo como root." >&2; exit 1; }
[ "$(uname -m)" = x86_64 ] || { echo "Solo preparado para x86_64 (amd64)." >&2; exit 1; }
command -v wg >/dev/null || { echo "No está WireGuard (wg) instalado." >&2; exit 1; }

# Puerto de WireGuard: el de la primera interfaz que escuche.
WG_PUERTO=$(wg show all listen-port | awk 'NR==1 {print $2}')
[ -n "$WG_PUERTO" ] || { echo "No hay ninguna interfaz WireGuard activa." >&2; exit 1; }

if ss -Htln "sport = :$PUERTO" | grep -q . && ! systemctl is-active -q cucu-wstunnel; then
  echo "El puerto $PUERTO/tcp ya lo usa otro programa:" >&2
  ss -Htlnp "sport = :$PUERTO" >&2
  exit 1
fi

# 1. wstunnel (descarga oficial comprobada con su suma SHA-256).
if ! [ -x "$BIN" ] || ! "$BIN" --version 2>/dev/null | grep -q " $WSTUNNEL_VERSION"; then
  echo "· Instalando wstunnel $WSTUNNEL_VERSION"
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  TGZ="wstunnel_${WSTUNNEL_VERSION}_linux_amd64.tar.gz"
  curl -fsSL -o "$TMP/$TGZ" "https://github.com/erebe/wstunnel/releases/download/v$WSTUNNEL_VERSION/$TGZ"
  echo "$WSTUNNEL_SHA256  $TMP/$TGZ" | sha256sum -c --quiet
  tar -xzf "$TMP/$TGZ" -C "$TMP" wstunnel
  install -m 755 "$TMP/wstunnel" "$BIN"
fi

# 2. Usuario sin privilegios para el servicio.
id cucu-wstunnel >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin cucu-wstunnel

# 3. Clave secreta (va en la ruta de la petición HTTPS: sin ella, el servidor
#    rechaza la conexión) y certificado propio (no el que trae wstunnel, que es
#    igual en todas las instalaciones y lo delata).
install -d -m 750 -o root -g cucu-wstunnel "$DIR"
if ! [ -s "$DIR/secreto" ]; then
  echo "· Generando clave secreta"
  (umask 027; head -c 24 /dev/urandom | base64 | tr '+/' '-_' | tr -d '=' > "$DIR/secreto")
fi
if ! [ -s "$DIR/cert.pem" ]; then
  echo "· Generando certificado"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3650 \
    -subj "/CN=$(hostname)" -keyout "$DIR/key.pem" -out "$DIR/cert.pem" 2>/dev/null
fi
chown root:cucu-wstunnel "$DIR"/*
chmod 640 "$DIR"/*
SECRETO=$(cat "$DIR/secreto")
printf 'WSTUNNEL_RESTRICT_HTTP_UPGRADE_PATH_PREFIX=%s\n' "$SECRETO" > "$DIR/entorno"
chown root:cucu-wstunnel "$DIR/entorno"
chmod 640 "$DIR/entorno"

# 4. Servicio systemd.
echo "· Configurando el servicio cucu-wstunnel"
cat > "$UNIDAD" <<UNIT
[Unit]
Description=Ofuscación de CucuVPN (WireGuard dentro de HTTPS con wstunnel)
After=network-online.target
Wants=network-online.target

[Service]
User=cucu-wstunnel
Group=cucu-wstunnel
EnvironmentFile=$DIR/entorno
ExecStart=$BIN server --log-lvl WARN --restrict-to 127.0.0.1:$WG_PUERTO --tls-certificate $DIR/cert.pem --tls-private-key $DIR/key.pem wss://[::]:$PUERTO
Restart=always
RestartSec=3
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
LockPersonality=yes
MemoryDenyWriteExecute=yes

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable cucu-wstunnel >/dev/null 2>&1
systemctl restart cucu-wstunnel

# 5. Cortafuegos (solo si ufw está activo).
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow "$PUERTO/tcp" >/dev/null
fi

sleep 1
systemctl is-active -q cucu-wstunnel || { journalctl -u cucu-wstunnel -n 20 --no-pager >&2; exit 1; }

# IP pública: la de salida hacia Internet (si el servidor está detrás de NAT,
# poner a mano la IP pública en la URL).
IP=$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i < NF; i++) if ($i == "src") print $(i + 1)}')
if [ "$PUERTO" = 443 ]; then HOSTPORT=$IP; else HOSTPORT=$IP:$PUERTO; fi
echo
echo "✓ Ofuscación activa: HTTPS en el puerto $PUERTO/tcp → WireGuard 127.0.0.1:$WG_PUERTO"
echo
echo "  URL para CucuVPN (Túneles › ⋮ › Ofuscación):"
echo
echo "    wss://$HOSTPORT/$SECRETO"
echo
echo "  Es secreta: quien la tenga puede llegar a tu WireGuard por HTTPS (aunque"
echo "  sin una clave de WireGuard válida no puede conectarse)."
echo
echo "  Si tu proveedor tiene un cortafuegos en su panel web, abre allí el puerto"
echo "  $PUERTO/TCP de entrada: si no, CucuVPN no podrá llegar al servidor."
