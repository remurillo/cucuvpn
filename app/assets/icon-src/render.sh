#!/usr/bin/env bash
# Genera los PNG de los iconos a partir de los SVG de esta carpeta.
# Usa Chrome sin ventana (perfil temporal) para dibujar a 4x y Pillow para reducir.
set -euo pipefail
cd "$(dirname "$0")"
CHROME=$(command -v google-chrome || command -v chromium || command -v chromium-browser)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# render <svg> <tamaño> <salida.png>
render() {
  local svg=$1 size=$2 out=$3 big=$(( $2 * 4 ))
  cat > "$TMP/p.html" <<HTML
<html><body style="margin:0;background:transparent"><img src="file://$PWD/$svg" width="$big" height="$big" style="display:block"></body></html>
HTML
  "$CHROME" --headless=new --disable-gpu --no-first-run --user-data-dir="$TMP/perfil" \
    --allow-file-access-from-files --default-background-color=00000000 --hide-scrollbars \
    --window-size=$big,$big --screenshot="$TMP/big.png" "file://$TMP/p.html" >/dev/null 2>&1
  python3 -c "
from PIL import Image
im = Image.open('$TMP/big.png').convert('RGBA').crop((0, 0, $big, $big))
im.resize(($size, $size), Image.LANCZOS).save('$out', optimize=True)"
  echo "✓ $out"
}

render icon.svg 512 ../icon.png
for s in ok syncing paused error; do
  render "tray-$s.svg" 48 "../tray/cucu-vpn-tray-$s.png"
  render "tray-$s.svg" 24 "../tray/cucu-vpn-tray-$s-24.png"
done
