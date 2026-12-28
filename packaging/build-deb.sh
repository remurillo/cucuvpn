#!/usr/bin/env bash
# Paquete para Ubuntu/Debian: packaging/build-deb.sh → dist/cucu-vpn_<versión>_amd64.deb
source "$(dirname "$0")/common.sh"
ARCH=amd64
build_all
ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT"' EXIT
install_tree "$ROOT"
install -d "$ROOT/DEBIAN"
SIZE=$(du -sk "$ROOT" | cut -f1)
cat > "$ROOT/DEBIAN/control" <<CTRL
Package: $PKG
Version: $VERSION
Section: net
Priority: optional
Architecture: $ARCH
Installed-Size: $SIZE
Depends: wireguard-tools, iproute2, nftables, polkitd | policykit-1, systemd-resolved | systemd (<< 251), libgtk-3-0t64 | libgtk-3-0, libstdc++6
Recommends: libayatana-appindicator3-1 | libappindicator3-1
Maintainer: CucuSoftware <packages@cucusoftware.com>
Description: CucuVPN - VPN WireGuard con exclusión de apps
 Conecta con un fichero de configuración de WireGuard y envía todo el tráfico
 por el túnel salvo el de las aplicaciones que elijas.
CTRL
printf '#!/bin/sh\nset -e\nif [ "$1" = configure ]; then\n%s\nfi\nexit 0\n' "$POSTINST" > "$ROOT/DEBIAN/postinst"
printf '#!/bin/sh\nset -e\nif [ "$1" = remove ]; then\n%s\nfi\nexit 0\n' "$PREUN_REMOVE" > "$ROOT/DEBIAN/prerm"
printf '#!/bin/sh\nset -e\nsystemctl daemon-reload >/dev/null 2>&1 || true\nexit 0\n' > "$ROOT/DEBIAN/postrm"
chmod 755 "$ROOT/DEBIAN/postinst" "$ROOT/DEBIAN/prerm" "$ROOT/DEBIAN/postrm"
mkdir -p "$OUT"
dpkg-deb --root-owner-group --build "$ROOT" "$OUT/${PKG}_${VERSION}_${ARCH}.deb"
echo "✓ $OUT/${PKG}_${VERSION}_${ARCH}.deb"
