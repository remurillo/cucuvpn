# Funciones comunes de build-deb.sh y build-rpm.sh (se cargan con «source»).
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export PATH=$HOME/flutter/bin:/usr/local/go/bin:$PATH
VERSION=$(sed -n 's/^version: *\([0-9.]*\).*/\1/p' "$REPO/app/pubspec.yaml")
PKG=cucu-vpn
OUT="$REPO/dist"
FILES="$REPO/packaging/files"

build_all() {
  (cd "$REPO/daemon" && go test ./... && \
    CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o bin/ ./cmd/...)
  local stage
  stage=$(mktemp -d /tmp/cucu-vpn-build.XXXXXX)
  mkdir -p "$stage/app" "$stage/symbols"
  tar -C "$REPO/app" \
    --exclude=./build --exclude=./.dart_tool --exclude=./linux/flutter/ephemeral \
    -cf - . | tar -C "$stage/app" -xf -
  if ! (cd "$stage/app" && flutter build linux --release \
      --split-debug-info="$stage/symbols" "$@" --dart-define=APP_VERSION="$VERSION"); then
    rm -rf "$stage"
    return 1
  fi
  rm -rf "$REPO/app/build/linux/x64/release/bundle"
  mkdir -p "$REPO/app/build/linux/x64/release"
  cp -a "$stage/app/build/linux/x64/release/bundle" "$REPO/app/build/linux/x64/release/bundle"
  rm -rf "$stage"
  BUNDLE="$REPO/app/build/linux/x64/release/bundle"
  fetch_wstunnel
}

# wstunnel (ofuscación): binario oficial, comprobado con su suma SHA-256. Se
# guarda en packaging/cache/ (no va a git) para no descargarlo cada vez.
WSTUNNEL_VERSION=11.1.0
WSTUNNEL_SHA256=512edf4e7bb64fc133522220123514868fae75b5bae4124b53e396787276aa23
fetch_wstunnel() {
  local cache="$REPO/packaging/cache" tgz="wstunnel_${WSTUNNEL_VERSION}_linux_amd64.tar.gz"
  mkdir -p "$cache"
  if ! echo "$WSTUNNEL_SHA256  $cache/$tgz" | sha256sum -c --status 2>/dev/null; then
    curl -fsSL -o "$cache/$tgz" "https://github.com/erebe/wstunnel/releases/download/v$WSTUNNEL_VERSION/$tgz"
    echo "$WSTUNNEL_SHA256  $cache/$tgz" | sha256sum -c --quiet
  fi
  rm -rf "$cache/wstunnel-$WSTUNNEL_VERSION"
  mkdir -p "$cache/wstunnel-$WSTUNNEL_VERSION"
  tar -xzf "$cache/$tgz" -C "$cache/wstunnel-$WSTUNNEL_VERSION" wstunnel LICENSE
  WSTUNNEL_BIN="$cache/wstunnel-$WSTUNNEL_VERSION/wstunnel"
}

# install_tree <raíz>: copia todos los ficheros del paquete bajo <raíz>.
install_tree() {
  local R=$1
  install -d "$R/opt/$PKG" "$R/usr/bin" "$R/usr/libexec/$PKG" \
    "$R/usr/lib/systemd/system" "$R/usr/share/polkit-1/actions" "$R/usr/lib/modules-load.d" \
    "$R/usr/share/applications" "$R/usr/share/doc/$PKG" \
    "$R/usr/share/cucusoftware/apt" \
    "$R/usr/share/icons/hicolor/512x512/apps" "$R/usr/share/icons/hicolor/24x24/apps" \
    "$R/usr/share/icons/hicolor/48x48/apps"
  cp -a "$BUNDLE/." "$R/opt/$PKG/"
  ln -sf "/opt/$PKG/cucu_vpn" "$R/usr/bin/cucu-vpn"
  install -m 755 "$REPO/daemon/bin/cucu-vpnd" "$R/usr/libexec/$PKG/cucu-vpnd"
  install -m 755 "$WSTUNNEL_BIN" "$R/usr/libexec/$PKG/wstunnel"
  install -m 755 "$REPO/daemon/bin/cucu-vpn-exclude" "$R/usr/bin/cucu-vpn-exclude"
  install -m 755 "$FILES/limpiar-accesos.sh" "$R/usr/libexec/$PKG/limpiar-accesos.sh"
  install -m 644 "$FILES/cucu-vpnd.service" "$R/usr/lib/systemd/system/cucu-vpnd.service"
  install -m 644 "$FILES/com.cucuvpn.manage.policy" "$R/usr/share/polkit-1/actions/com.cucuvpn.manage.policy"
  install -m 644 "$FILES/cucu-vpn.modules-load.conf" "$R/usr/lib/modules-load.d/cucu-vpn.conf"
  install -m 644 "$FILES/com.cucuvpn.app.desktop" "$R/usr/share/applications/com.cucuvpn.app.desktop"
  install -m 644 "$REPO/README.md" "$R/usr/share/doc/$PKG/README.md"
  if [ -f "$REPO/LICENSE" ]; then
    install -m 644 "$REPO/LICENSE" "$R/usr/share/doc/$PKG/LICENSE"
  fi
  install -m 644 "$REPO/app/assets/icon.png" "$R/usr/share/icons/hicolor/512x512/apps/cucu-vpn.png"
  if [ -f "$REPO/packaging/apt/cucusoftware.gpg" ]; then
    install -m 644 "$REPO/packaging/apt/cucusoftware.gpg" "$R/usr/share/cucusoftware/apt/cucusoftware.gpg"
  fi
  if [ -f "$REPO/packaging/apt/cucusoftware-gpg.asc" ]; then
    install -m 644 "$REPO/packaging/apt/cucusoftware-gpg.asc" "$R/usr/share/cucusoftware/apt/RPM-GPG-KEY-cucusoftware"
  fi
  for kind in ok syncing error paused; do
    install -m 644 "$REPO/app/assets/tray/cucu-vpn-tray-$kind-24.png" "$R/usr/share/icons/hicolor/24x24/apps/cucu-vpn-tray-$kind.png"
    install -m 644 "$REPO/app/assets/tray/cucu-vpn-tray-$kind.png" "$R/usr/share/icons/hicolor/48x48/apps/cucu-vpn-tray-$kind.png"
  done
  # Directorios 755 y nada escribible por grupo u otros (la umask local puede ser 002).
  find "$R" -type d -exec chmod 755 {} +
  chmod -R go-w "$R"
}

POSTINST='if command -v apt-get >/dev/null 2>&1 && [ -f /usr/share/cucusoftware/apt/cucusoftware.gpg ]; then
  install -d -m 0755 /usr/share/keyrings
  install -m 0644 /usr/share/cucusoftware/apt/cucusoftware.gpg /usr/share/keyrings/cucusoftware.gpg
  if [ ! -f /etc/apt/sources.list.d/cucusoftware.list ]; then
    printf "deb [arch=amd64 signed-by=/usr/share/keyrings/cucusoftware.gpg] https://repo.cucusoftware.com/apt stable main\n" > /etc/apt/sources.list.d/cucusoftware.list
    chmod 0644 /etc/apt/sources.list.d/cucusoftware.list
  fi
fi
if (command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1) && [ -f /usr/share/cucusoftware/apt/RPM-GPG-KEY-cucusoftware ]; then
  install -d -m 0755 /etc/pki/rpm-gpg /etc/yum.repos.d
  install -m 0644 /usr/share/cucusoftware/apt/RPM-GPG-KEY-cucusoftware /etc/pki/rpm-gpg/RPM-GPG-KEY-cucusoftware
  if [ ! -f /etc/yum.repos.d/cucusoftware.repo ]; then
    cat > /etc/yum.repos.d/cucusoftware.repo <<'\''REPOEOF'\''
[cucusoftware]
name=CucuSoftware Official Repository
baseurl=https://repo.cucusoftware.com/rpm/
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-cucusoftware
REPOEOF
    chmod 0644 /etc/yum.repos.d/cucusoftware.repo
  fi
fi
install -d -m 700 /etc/wireguard
modprobe wireguard 2>/dev/null || true
systemctl daemon-reload || true
systemctl enable cucu-vpnd.service >/dev/null 2>&1 || true
systemctl restart cucu-vpnd.service || true'

PREUN_REMOVE='systemctl disable --now cucu-vpnd.service >/dev/null 2>&1 || true
# Al parar con el kill switch activo, el servicio deja el bloqueo puesto: quitarlo.
nft delete table inet cucuvpn >/dev/null 2>&1 || true
rm -rf /var/lib/cucu-vpn
/usr/libexec/cucu-vpn/limpiar-accesos.sh || true'
