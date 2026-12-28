#!/usr/bin/env bash
# Paquete para Fedora/RHEL: packaging/build-rpm.sh → dist/cucu-vpn-<versión>-1.x86_64.rpm
source "$(dirname "$0")/common.sh"
command -v rpmbuild >/dev/null || { echo "ERROR: falta rpmbuild (sudo apt install rpm)" >&2; exit 1; }
ARCH=x86_64
build_all --dart-define=LINUX_PKG=rpm
TOPDIR=$(mktemp -d)
trap 'rm -rf "$TOPDIR"' EXIT
mkdir -p "$TOPDIR"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}
STAGE="$TOPDIR/stage"
install_tree "$STAGE"
SPEC="$TOPDIR/SPECS/$PKG.spec"
# - AutoReqProv no: evita dependencias falsas de las bibliotecas internas de Flutter.
# - __os_install_post vacío: brp-strip estropearía libapp.so (instantánea AOT de Dart).
cat > "$SPEC" <<SPEC
%define debug_package %{nil}
%define __os_install_post %{nil}
%define _build_id_links none

Name:           $PKG
Version:        $VERSION
Release:        1
Summary:        VPN WireGuard con exclusión de apps
License:        GPL-3.0-only
AutoReqProv:    no
Requires:       wireguard-tools, iproute, nftables, polkit, systemd-resolved, gtk3, libstdc++
Recommends:     libayatana-appindicator-gtk3, gnome-shell-extension-appindicator

%description
Conecta con un fichero de configuración de WireGuard y envía todo el tráfico
por el túnel salvo el de las aplicaciones que elijas.

%install
rm -rf %{buildroot}
mkdir -p %{buildroot}
cp -a "$STAGE/." %{buildroot}/

%post
$POSTINST

%preun
if [ "\$1" = 0 ]; then
$PREUN_REMOVE
fi

%postun
systemctl daemon-reload >/dev/null 2>&1 || true

%files
/opt/$PKG
/usr/bin/cucu-vpn
/usr/bin/cucu-vpn-exclude
/usr/libexec/$PKG
/usr/lib/systemd/system/cucu-vpnd.service
/usr/lib/modules-load.d/cucu-vpn.conf
/usr/share/polkit-1/actions/com.cucuvpn.manage.policy
/usr/share/applications/com.cucuvpn.app.desktop
/usr/share/doc/$PKG
/usr/share/cucusoftware/apt/cucusoftware.gpg
/usr/share/cucusoftware/apt/RPM-GPG-KEY-cucusoftware
/usr/share/icons/hicolor/512x512/apps/cucu-vpn.png
/usr/share/icons/hicolor/24x24/apps/cucu-vpn-tray-*.png
/usr/share/icons/hicolor/48x48/apps/cucu-vpn-tray-*.png
SPEC
rpmbuild -bb --define "_rpmformat 4" --define "_buildhost cucusoftware" --target "$ARCH" --define "_topdir $TOPDIR" "$SPEC" >/dev/null
BUILT=$(find "$TOPDIR/RPMS" -name '*.rpm' | head -n1)
mkdir -p "$OUT"
cp -f "$BUILT" "$OUT/${PKG}-${VERSION}-1.${ARCH}.rpm"
echo "✓ $OUT/${PKG}-${VERSION}-1.${ARCH}.rpm"
