#!/bin/sh
# Al desinstalar CucuVPN: quita de cada usuario las copias .desktop que pasan por
# cucu-vpn-exclude (si no, esas apps dejarían de abrirse) y restaura las suyas.
for dir in /root/.local/share/applications /home/*/.local/share/applications; do
  [ -d "$dir" ] || continue
  for f in "$dir"/*.desktop; do
    [ -f "$f" ] || continue
    grep -q '^X-CucuVPN-Excluded=true' "$f" || continue
    rm -f "$f"
    if [ -f "$f.cucuvpn-copia" ]; then mv "$f.cucuvpn-copia" "$f"; fi
  done
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "$dir" 2>/dev/null || true
done
exit 0
