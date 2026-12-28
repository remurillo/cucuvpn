#!/usr/bin/env bash
# CucuVPN — Validación de instalación y compatibilidad multi-distro (.deb y .rpm)
# Verifica dependencias del gestor de paquetes, librerías compartidas (ldd),
# binarios del servicio, lanzador .desktop, iconos, unidad systemd y política polkit.
set -euo pipefail

PKG_PATH="${1:-}"
DISTRO_LABEL="${DISTRO_LABEL:-$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-Linux}" || echo "Linux")}"

if [[ -z "${PKG_PATH}" || ! -f "${PKG_PATH}" ]]; then
  echo "Uso: $0 <ruta-al-paquete.deb|.rpm>" >&2
  exit 1
fi

FAILURES=0
SUMMARY_ROWS=()

log_step() {
  printf '\n=== %s ===\n' "$1"
}

record_check() {
  local name="$1"
  local status="$2"
  local detail="${3:-}"
  SUMMARY_ROWS+=("| ${DISTRO_LABEL} | ${name} | ${status} | ${detail} |")
  if [[ "${status}" != "PASS" ]]; then
    FAILURES=$((FAILURES + 1))
  fi
}

log_step "1. Instalando paquete $(basename "${PKG_PATH}") en ${DISTRO_LABEL}"
if [[ "${PKG_PATH}" == *.deb ]]; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends python3 desktop-file-utils >/dev/null
  if apt-get install -y "${PKG_PATH}"; then
    record_check "Instalación APT (.deb)" "PASS" "$(basename "${PKG_PATH}")"
  else
    record_check "Instalación APT (.deb)" "FAIL" "Error resolviendo dependencias"
  fi
elif [[ "${PKG_PATH}" == *.rpm ]]; then
  dnf install -y -q --setopt=install_weak_deps=False python3 desktop-file-utils >/dev/null
  if dnf install -y "${PKG_PATH}"; then
    record_check "Instalación DNF (.rpm)" "PASS" "$(basename "${PKG_PATH}")"
  else
    record_check "Instalación DNF (.rpm)" "FAIL" "Error resolviendo dependencias"
  fi
else
  echo "Formato no soportado: ${PKG_PATH}" >&2
  exit 1
fi

log_step "2. Verificando binarios, enlaces y librerías compartidas (ldd)"
BINS_OK=1
for f in \
  /opt/cucu-vpn/cucu_vpn \
  /usr/libexec/cucu-vpn/cucu-vpnd \
  /usr/libexec/cucu-vpn/wstunnel \
  /usr/libexec/cucu-vpn/limpiar-accesos.sh \
  /usr/bin/cucu-vpn-exclude; do
  if [[ ! -x "${f}" ]]; then
    echo "Falta ejecutable: ${f}"
    BINS_OK=0
  fi
done
if [[ ! -L /usr/bin/cucu-vpn ]]; then
  echo "Falta enlace simbólico: /usr/bin/cucu-vpn"
  BINS_OK=0
fi
if (( BINS_OK == 1 )); then
  record_check "Binarios y enlace" "PASS" "cucu_vpn, cucu-vpnd, cucu-vpn-exclude, wstunnel OK"
else
  record_check "Binarios y enlace" "FAIL" "Falta algún ejecutable o /usr/bin/cucu-vpn"
fi

MISSING_LIBS=""
while IFS= read -r target; do
  [[ -f "${target}" ]] || continue
  [[ "$(basename "${target}")" == "libdartjni.so" ]] && continue
  LDD_OUT="$(LD_LIBRARY_PATH="/opt/cucu-vpn/lib:${LD_LIBRARY_PATH:-}" ldd "${target}" 2>&1 || true)"
  if grep -q "not found" <<< "${LDD_OUT}"; then
    MISSING_LIBS+="${target}: $(grep "not found" <<< "${LDD_OUT}" | tr '\n' '; ') "
  fi
done < <(printf '%s\n' /opt/cucu-vpn/cucu_vpn; find /opt/cucu-vpn/lib -maxdepth 1 -name '*.so*' 2>/dev/null)

if [[ -z "${MISSING_LIBS}" ]]; then
  GLIBC_VER="$(ldd --version 2>/dev/null | head -n 1 || echo glibc)"
  echo "ldd: todas las librerías resueltas (${GLIBC_VER})"
  record_check "Librerías compartidas (ldd)" "PASS" "${GLIBC_VER}"
else
  echo "Librerías faltantes:"
  echo "${MISSING_LIBS}"
  record_check "Librerías compartidas (ldd)" "FAIL" "$(echo "${MISSING_LIBS}" | cut -c1-160 | tr '|' '/')"
fi

log_step "3. Verificando .desktop, iconos, systemd y polkit"
DESK_FILE="/usr/share/applications/com.cucuvpn.app.desktop"
if [[ -f "${DESK_FILE}" ]] && desktop-file-validate "${DESK_FILE}"; then
  record_check "Archivo .desktop" "PASS" "desktop-file-validate OK"
else
  record_check "Archivo .desktop" "FAIL" "inválido o ausente"
fi

ICON_OK=1
for f in \
  /usr/share/icons/hicolor/512x512/apps/cucu-vpn.png \
  /usr/share/icons/hicolor/24x24/apps/cucu-vpn-tray-ok.png \
  /usr/share/icons/hicolor/48x48/apps/cucu-vpn-tray-ok.png \
  /usr/share/icons/hicolor/24x24/apps/cucu-vpn-tray-paused.png \
  /usr/share/icons/hicolor/48x48/apps/cucu-vpn-tray-paused.png; do
  if [[ ! -f "${f}" ]]; then
    echo "Falta icono: ${f}"
    ICON_OK=0
  fi
done
if (( ICON_OK == 1 )); then
  record_check "Iconos de app y bandeja" "PASS" "512px + tray 24/48px OK"
else
  record_check "Iconos de app y bandeja" "FAIL" "faltan iconos en /usr/share/icons"
fi

SYS_OK=1
for f in \
  /usr/lib/systemd/system/cucu-vpnd.service \
  /usr/lib/modules-load.d/cucu-vpn.conf \
  /usr/share/polkit-1/actions/com.cucuvpn.manage.policy; do
  if [[ ! -f "${f}" ]]; then
    echo "Falta archivo de sistema: ${f}"
    SYS_OK=0
  fi
done
# Los contenedores oficiales de Ubuntu/Fedora excluyen /usr/share/doc (nodocs),
# así que verificamos LICENSE directamente en el índice del paquete instalado.
LIC_OK=0
if [[ "${PKG_PATH}" == *.deb ]] && dpkg-deb -c "${PKG_PATH}" | grep -q 'usr/share/doc/cucu-vpn/LICENSE'; then
  LIC_OK=1
elif [[ "${PKG_PATH}" == *.rpm ]] && rpm -qpl "${PKG_PATH}" | grep -q '/usr/share/doc/cucu-vpn/LICENSE'; then
  LIC_OK=1
else
  echo "Falta /usr/share/doc/cucu-vpn/LICENSE dentro del paquete"
fi
if (( SYS_OK == 1 && LIC_OK == 1 )) && python3 -c "import xml.etree.ElementTree as ET; ET.parse('/usr/share/polkit-1/actions/com.cucuvpn.manage.policy')"; then
  record_check "Systemd, polkit y licencia" "PASS" "service, modules-load, policy XML y LICENSE OK"
else
  record_check "Systemd, polkit y licencia" "FAIL" "falta archivo o XML de polkit inválido"
fi

log_step "Resumen de compatibilidad (${DISTRO_LABEL})"
{
  echo "| Distro | Comprobación | Estado | Detalle |"
  echo "|--------|--------------|--------|---------|"
  for row in "${SUMMARY_ROWS[@]}"; do
    echo "${row}"
  done
} | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"

if (( FAILURES > 0 )); then
  echo "Se detectaron ${FAILURES} fallos en ${DISTRO_LABEL}." >&2
  exit 1
fi
echo "Todas las comprobaciones pasaron en ${DISTRO_LABEL}."
