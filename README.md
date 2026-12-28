<p align="center">
  <img src="app/assets/icon.png" alt="CucuVPN" width="84" />
</p>

<h1 align="center">CucuVPN</h1>

<p align="center">
  <strong>Cliente Open Source de VPN WireGuard para Linux con split tunneling por aplicación y dirección</strong><br />
  <em>Ubuntu, Debian y Fedora — todo tu tráfico por la VPN salvo las apps, IPs o dominios que elijas (o al revés), con kill switch y ofuscación HTTPS.</em>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-GNU%20GPLv3-10b981.svg" alt="Licencia: GNU GPLv3" /></a>
  <a href="https://cucusoftware.com/vpn/"><img src="https://img.shields.io/badge/Web-cucusoftware.com%2Fvpn-38bdf8.svg" alt="Web oficial" /></a>
  <img src="https://img.shields.io/badge/Linux-Ubuntu%20%7C%20Debian%20%7C%20Fedora-02569B.svg" alt="Linux: Ubuntu, Debian y Fedora" />
  <img src="https://img.shields.io/badge/Stack-Flutter%20%2B%20Go%20%2B%20nftables-0f172a.svg" alt="Flutter + Go + nftables" />
  <a href="https://github.com/remurillo/cucuvpn/actions/workflows/ci-compatibility.yml"><img src="https://github.com/remurillo/cucuvpn/actions/workflows/ci-compatibility.yml/badge.svg" alt="CI & Linux Compatibility" /></a>
</p>

<p align="center">
  <strong><a href="#capturas-de-pantalla--screenshots">Capturas / Screenshots</a></strong> · <strong><a href="#español">Español</a></strong> · <strong><a href="#english">English</a></strong>
</p>

---

## Capturas de pantalla / Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/inicio.webp" alt="Panel de inicio de CucuVPN" /><br />
      <sub><strong>Inicio / Home</strong> — Estado del túnel, kill switch y protección DNS/IPv6</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/apps.webp" alt="Split tunneling por aplicación" /><br />
      <sub><strong>Apps</strong> — Exclusión o inclusión por aplicación (incluidos Snap y Flatpak)</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/screenshots/direcciones.webp" alt="Split tunneling por IP, red o dominio" /><br />
      <sub><strong>Direcciones / Addresses</strong> — IPs, subredes y dominios con seguimiento DNS en vivo</sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/screenshots/velocidad.webp" alt="Test de velocidad integrado" /><br />
      <sub><strong>Test de velocidad / Speed test</strong> — Latencia, bajada y subida con o sin VPN</sub>
    </td>
  </tr>
</table>

---

## Español

**CucuVPN** es software libre (**GNU GPLv3 · `GPL-3.0-only`**) escrito en **Flutter / Dart** (interfaz GTK) y **Go** (servicio `cucu-vpnd` sin dependencias externas) para usar **WireGuard** en Linux con *split tunneling* real por aplicación, IP, red o dominio.

### Características principales

* **Split tunneling por aplicación (exclusión o inclusión):** elige qué apps salen fuera de la VPN —o qué apps son las únicas que pasan por ella—. Aplica al instante sobre procesos ya abiertos y nuevos, y se mantiene en **Snap** y **Flatpak** mediante `net_cls` (con respaldo automático en cgroup v2). Incluye el lanzador de terminal `cucu-vpn-exclude <programa>`.
* **Split tunneling por IP, subred o dominio:** pega directamente una IP (`203.0.113.5`), red (`10.20.0.0/16`), dominio, URL o comando `ssh`. Para dominios (y sus subdominios), el servicio escucha las respuestas de `systemd-resolved` y actualiza los conjuntos de `nftables` automáticamente.
* **Kill switch persistente y protección contra fugas:** bloquea cualquier salida fuera del túnel si la interfaz cae o al reiniciar/suspender el equipo, fuerza el DNS del túnel (`systemd-resolved` con dominio `~.`), bloquea fugas DNS en puertos `53/853` e impide fugas IPv6 cuando el túnel es solo IPv4. Permite permitir o bloquear la red local (impresoras, NAS).
* **Ofuscación sobre HTTPS (puerto 443):** envuelve WireGuard en WebSocket sobre TLS mediante `wstunnel` para redes que bloquean VPNs, con script listo para servidor en [`servidor/instalar-ofuscacion.sh`](servidor/instalar-ofuscacion.sh) (ver [docs/OFUSCACION.md](docs/OFUSCACION.md)).
* **Test de velocidad integrado:** mide latencia, bajada y subida contra `speed.cloudflare.com` tanto a través de la VPN como por fuera para comparar rendimiento al instante.
* **Seguridad por diseño:** ignora `PreUp`/`PostUp`/`PreDown`/`PostDown` de los ficheros `.conf` importados, guarda los túneles con permisos `600` en `~/.local/share/cucuvpn/tuneles/`, gestiona permisos con `polkit` (`com.cucuvpn.manage`) y solo permite excluir procesos del mismo usuario.
* **Multi-idioma y actualizaciones verificadas:** interfaz en español e inglés extensible con ficheros `*.conf` en `~/.local/share/cucuvpn/idiomas/`. Los paquetes oficiales configuran el repositorio firmado APT/DNF de `repo.cucusoftware.com` y comprueban actualizaciones mediante manifiestos firmados con **Ed25519** y verificación **SHA-256**.

### Arquitectura

```text
App Flutter (usuario)  ──socket Unix /run/cucu-vpn/cucu-vpnd.sock──▶  cucu-vpnd (root, systemd)
  · importar .conf                                                     · interfaz cucuvpn0 (WireGuard)
  · conectar / desconectar        (polkit: com.cucuvpn.manage)         · rutas, reglas y nftables
  · elegir apps y direcciones                                          · DNS con systemd-resolved
                                                                       · grupo net_cls / cgroup v2
cucu-vpn-exclude <programa>  ── «exclúyeme» ──▶  cucu-vpnd  ── mete el proceso en el grupo ──▶ exec
```

| Ruta | Contenido |
| :--- | :--- |
| [`app/`](app/) | Aplicación de escritorio en Flutter (Linux GTK) |
| [`daemon/`](daemon/) | Servicio `cucu-vpnd` y lanzador `cucu-vpn-exclude` (Go, solo biblioteca estándar) |
| [`daemon/internal/`](daemon/internal/) | Paquetes `wgconf`, `netcfg` (rutas/nftables/DNS), `split`, `dnsmon`, `procmon`, `obfs`, `targets`, `ipc` y `msg` |
| [`servidor/`](servidor/) | Script [`instalar-ofuscacion.sh`](servidor/instalar-ofuscacion.sh) para desplegar ofuscación HTTPS en un servidor WireGuard |
| [`packaging/`](packaging/) | Scripts [`build-deb.sh`](packaging/build-deb.sh), [`build-rpm.sh`](packaging/build-rpm.sh), unidad `systemd`, política `polkit` y clave pública del repo |
| [`docs/`](docs/) | Guía de [ofuscación HTTPS](docs/OFUSCACION.md) y capturas de pantalla |

### Instalación rápida

Descarga el paquete oficial desde [cucusoftware.com/vpn](https://cucusoftware.com/vpn/) o compílalo localmente:

```bash
sudo apt install ./dist/cucu-vpn_<versión>_amd64.deb      # Ubuntu / Debian
sudo dnf install ./dist/cucu-vpn-<versión>-1.x86_64.rpm   # Fedora
```

El paquete activa `cucu-vpnd.service` automáticamente. Para abrir cualquier comando fuera de la VPN desde la terminal:

```bash
cucu-vpn-exclude firefox
```

### Compilación y pruebas

Requisitos: **Flutter SDK**, **Go ≥ 1.21**, `dpkg-deb` y `rpmbuild` (para `.rpm`). La primera compilación descarga `wstunnel` desde GitHub comprobando su suma SHA-256 fija en [`packaging/common.sh`](packaging/common.sh).

```bash
# Tests
cd daemon && go test ./...
cd ../app && flutter test

# Paquetes Linux
./packaging/build-deb.sh   # → dist/cucu-vpn_<versión>_amd64.deb (Ubuntu / Debian)
./packaging/build-rpm.sh   # → dist/cucu-vpn-<versión>-1.x86_64.rpm (Fedora)
```

<details>
<summary><strong>Diagnóstico y limitaciones conocidas</strong></summary>

#### Comandos de diagnóstico

```bash
systemctl status cucu-vpnd                 # estado del servicio
journalctl -u cucu-vpnd -f                 # registro en directo
sudo wg show cucuvpn0                      # estado de WireGuard
sudo nft list table inet cucuvpn           # reglas de reparto, kill switch y fugas
sudo nft list set inet cucuvpn sel_dom4    # IPs aprendidas de dominios excluidos
sudo nft delete table inet cucuvpn         # quitar manualmente un bloqueo del kill switch
ip rule; ip route show table 25461
grep net_cls /proc/<pid>/cgroup            # «1:net_cls:/cucu-vpn-exclude» = fuera de la VPN
curl -s https://api.ipify.org; cucu-vpn-exclude curl -s https://api.ipify.org
```

#### Limitaciones conocidas

* **Apps ya abiertas:** se localizan por scope de systemd, carpeta real y nombre del ejecutable; si algún proceso en segundo plano queda fuera (p. ej. Chrome en segundo plano), basta con cerrar la app por completo y volver a abrirla.
* **Apps sin `.desktop`:** los procesos lanzados desde terminal se excluyen con `cucu-vpn-exclude <comando>`.
* **Kernels sin `net_cls` (respaldo cgroup v2):** una app Snap o Flatpak puede perder la exclusión si cambia de cgroup y requiere reinicio para volver a la VPN.
* **Dominios compartidos en CDN:** si un dominio excluido comparte IP en un CDN, las webs alojadas en esa misma IP salen también por el mismo camino mientras siga activo. Las consultas DNS van siempre por el túnel.
* **Requisitos de sistema:** requiere `systemd-resolved` (por defecto en Ubuntu y Fedora). En GNOME para Fedora hace falta `gnome-shell-extension-appindicator` para ver el icono de bandeja.

</details>

### Documentación

* **[Guía de ofuscación HTTPS](docs/OFUSCACION.md)** — cómo envolver WireGuard en TLS/443 en tu servidor y cliente.
* **[Ayuda y privacidad en la web](https://cucusoftware.com/vpn/ayuda.html)** — guía de uso y licencias de terceros.

### Licencia

**CucuVPN** es software libre distribuido bajo la licencia **GNU General Public License v3.0 (`GPL-3.0-only`)**.

* Copyright © 2026 **Robert Eduardo Murillo Orellana**
* Texto completo de la licencia: [LICENSE](LICENSE)
* Web oficial: [https://cucusoftware.com/vpn/](https://cucusoftware.com/vpn/)

---

## English

**CucuVPN** is **Free & Open Source software (`GPL-3.0-only`)** built with **Flutter / Dart** (Linux GTK UI) and **Go** (`cucu-vpnd` daemon with zero external dependencies) for using **WireGuard** on Linux with real per-app, IP, subnet, and domain split tunneling.

### Key Features

* **Per-App Split Tunneling (Exclude or Include Mode):** Route all traffic through the VPN except selected apps — or route only selected apps through the VPN. Works for both running and newly launched apps, including **Snap** and **Flatpak**, via `net_cls` (with automatic cgroup v2 fallback) plus the `cucu-vpn-exclude <command>` CLI launcher.
* **Per-IP, Subnet & Domain Split Tunneling:** Paste an IP (`203.0.113.5`), CIDR (`10.20.0.0/16`), domain, URL, or `ssh` command directly. For domains (including subdomains), the daemon monitors `systemd-resolved` DNS answers and updates `nftables` sets dynamically.
* **Persistent Kill Switch & Leak Protection:** Blocks non-VPN traffic if the tunnel drops or across reboots/updates, enforces tunnel DNS via `systemd-resolved` (`~.`), blocks port `53/853` DNS leaks, and prevents IPv6 leaks on IPv4-only tunnels. Includes a toggle to allow or block LAN access.
* **HTTPS Obfuscation (Port 443):** Wraps WireGuard inside TLS WebSockets using `wstunnel` to bypass restrictive networks, with a ready-to-use server setup script in [`servidor/instalar-ofuscacion.sh`](servidor/instalar-ofuscacion.sh) (see [docs/OFUSCACION.md](docs/OFUSCACION.md)).
* **Built-in Speed Test:** Measures latency, download, and upload against `speed.cloudflare.com` both inside and outside the VPN.
* **Secure by Design:** Ignores `PreUp`/`PostUp`/`PreDown`/`PostDown` in imported `.conf` files, stores configs with `0600` permissions in `~/.local/share/cucuvpn/tuneles/`, uses `polkit` (`com.cucuvpn.manage`) for privileged actions, and restricts process exclusion to the same user.
* **Multilingual & Verified Updates:** Ships in Spanish and English with drop-in `*.conf` translations in `~/.local/share/cucuvpn/idiomas/`. Official packages configure the signed APT/DNF repository at `repo.cucusoftware.com` and verify in-app updates with **Ed25519** signatures and **SHA-256** checksums.

### Repository Structure

| Path | Contents |
| :--- | :--- |
| [`app/`](app/) | Flutter Linux GTK desktop application |
| [`daemon/`](daemon/) | `cucu-vpnd` daemon and `cucu-vpn-exclude` launcher (Go standard library only) |
| [`servidor/`](servidor/) | [`instalar-ofuscacion.sh`](servidor/instalar-ofuscacion.sh) helper to enable HTTPS obfuscation on a WireGuard server |
| [`packaging/`](packaging/) | [`build-deb.sh`](packaging/build-deb.sh), [`build-rpm.sh`](packaging/build-rpm.sh), systemd unit, polkit policy, and repo GPG keys |
| [`docs/`](docs/) | [HTTPS obfuscation guide](docs/OFUSCACION.md) and screenshots |

### Quick Install

Download the official package from [cucusoftware.com/vpn](https://cucusoftware.com/vpn/) or build it locally:

```bash
sudo apt install ./dist/cucu-vpn_<version>_amd64.deb      # Ubuntu / Debian
sudo dnf install ./dist/cucu-vpn-<version>-1.x86_64.rpm   # Fedora
```

Launch any command outside the VPN from a terminal:

```bash
cucu-vpn-exclude firefox
```

### Quick Build & Tests

Requirements: **Flutter SDK**, **Go ≥ 1.21**, `dpkg-deb`, and `rpmbuild` (for `.rpm`). The first build fetches `wstunnel` from GitHub and verifies its pinned SHA-256 checksum in [`packaging/common.sh`](packaging/common.sh).

```bash
# Tests
cd daemon && go test ./...
cd ../app && flutter test

# Linux packages
./packaging/build-deb.sh   # → dist/cucu-vpn_<version>_amd64.deb (Ubuntu / Debian)
./packaging/build-rpm.sh   # → dist/cucu-vpn-<version>-1.x86_64.rpm (Fedora)
```

### License

**CucuVPN** is free software licensed under the **GNU General Public License v3.0 (`GPL-3.0-only`)**.

* Copyright © 2026 **Robert Eduardo Murillo Orellana**
* Full license text: [LICENSE](LICENSE)
* Official website: [https://cucusoftware.com/vpn/](https://cucusoftware.com/vpn/)
