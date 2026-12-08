# Roadmap v2.0 — Separación en Dos Productos Independientes (`linux-ad-gpo` + `labwatch`)

> **Regla de oro:** La rama `main` de este repositorio queda como línea **v1.x estable** para no afectar los laboratorios ya desplegados en producción. La arquitectura **v2.0** se construye en dos repositorios públicos nuevos, limpios y desacoplados, probados primero en VMs (Arch Linux, Debian/Kubuntu, Fedora KDE y openSUSE Leap 16.1).

---

## 1. Nombres elegidos para los repositorios v2.0

| Producto | Nombre propuesto | Audiencia | Rol |
|---|---|---|---|
| **Repo 1 (Core Infraestructura)** | **`linux-ad-gpo`** | Colegios, universidades, empresas, oficinas, bibliotecas | Controlador Samba 4 AD + Gestión AD/GPO Linux en Cockpit + Agente cliente multi-distro (KDE Plasma 6) |
| **Repo 2 (Suite de Aula)** | **`labwatch`** *(alt. `classwatch`)* | Docentes, salas de informática, salas de examen | Monitoreo de pantallas en vivo, modo evaluación, bloqueo de atención y Portal Docente independiente |

---

## 2. Estado base consolidado en v1.x (ya probado en campo)

Todo lo siguiente ya quedó validado en laboratorio real y multi-distro (`client-multidistro/` + `server-installer/`):

- **Cliente multi-distro probado:** Arch Linux, Fedora KDE, Debian/Kubuntu y **openSUSE Leap 16.1** (`/usr/lib/pam.d/sddm` stateless, `firewalld`, locks de `zypper`, `KRB5CCNAME`).
- **Desbloqueo automático de gestores de paquetes:** `aula_pkg_unlock()` detiene `packagekit.service` y limpia locks huérfanos en `pacman`, `dnf`, `apt` y `zypper`.
- **SSSD compatible con `c-ares 1.34+`:** `ad_server` + `krb5_server` explícitos en `sssd.conf` (evita fallo RFC 3597 SRV con DNS interno de Samba).
- **Kiosk KDE Plasma 6 no destructivo y reversible por perfil (`Docentes` exento):**
  - Overlays XDG por usuario en `/run/aula-gpo-ad/xdg/$USER` (`TryExec=/nonexistent`, `Exec=/bin/false`, limpieza/reconstrucción automática de `ksycoca6`).
  - Wrappers reversibles en `/usr/local/bin/{plasma-discover,systemsettings}` y bloqueo de `kscreenlockerrc` (`Autolock`, `Timeout`, `LockOnResume`) + refresco D-Bus.
  - Scripts de inicio de sesión genéricos (`logon_scripts`) con interruptor maestro (`logon_scripts_enabled`) y 3 estados por script (`enabled` / `disabled` / `unset`), ejecutados bajo `nice -n 19 ionice -c 3`.
  - Precedencia estricta de GPO: **Equipo (`machine`) → Usuario (`user`)**, y dentro de cada ámbito **`OU → Grupo → Usuario`**.
  - SDDM en Wayland priorizado (`Main.qml` + `/var/lib/sddm/state.conf`).
- **Cierre de sesión Plasma 6 sin cuelgues:** `aula-vigia.service` sin `PartOf=graphical-session.target` (solo `aula-vigia.timer` lleva `PartOf`).
- **Aula Vigía:** apagado y Wake-on-LAN individuales, globales o **por selección múltiple** (una sola contraseña PAM para apagar N equipos seleccionados).
- **Extras opcionales desacoplados:** Wi-Fi 802.1X EAP-TLS (`wifi-eap-tls/`), caché local de Pacman en `nginx :8088` (`06-opt-pacman-cache.sh`) y ejemplo autónomo de respaldo de documentos (`examples/backup-documentos-gpo/`).

---

## 3. Arquitectura objetivo v2.0

```text
+-------------------------------------------------------------------+
| Repo 1: linux-ad-gpo (Infraestructura Core, 100% agnostica)       |
|  - Servidor Debian 13: Samba 4 AD (dc01 + dc02 HA) + Chrony       |
|  - Servicio GPO API propio (desacoplado de Aula Vigia)            |
|  - Cockpit UI unificada (i18n EN/ES): AD Directory + Plasma GPO   |
|  - Agente multi-distro: Arch / Fedora / Debian / openSUSE         |
|  - Extras opt: Wi-Fi 802.1X EAP-TLS, Flatpak GPO, Kea/Router DHCP |
+-------------------------------------------------------------------+
                                 ^
                                 | (se monta encima usando el mismo AD/token)
+-------------------------------------------------------------------+
| Repo 2: labwatch (Control de Salon y Portal Docente)              |
|  - Daemon labwatch-server (multi-sala por OU o prefijo de host)   |
|  - Portal Web Docente HTTPS propio (login AD grupo Docentes,      |
|    sin entrar a Cockpit :9090; TI mantiene vista global)          |
|  - Vista en vivo, modo evaluacion, atencion al tablero, WOL/off   |
+-------------------------------------------------------------------+
```

### Mapa de migración desde este repo

1. **Hacia `linux-ad-gpo` (Repo 1):**
   - `server-installer/modules/01-base-samba-ad.sh` (quitar OUs escolares quemadas; usar OUs neutras + plantilla importable; añadir modo opcional `dc02` secundario).
   - `server-installer/templates/cockpit/aula-ad/` → renombrar a neutro (`ad-directory`) + `i18n/{en,es}.json`.
   - `server-installer/templates/cockpit/aula-gpo/` → renombrar a neutro (`plasma-gpo`) + `i18n/{en,es}.json` + endpoint GPO propio fuera de `vigia-server.py`.
   - `server-installer/modules/04-opt-freeradius.sh` + `wifi-eap-tls/` + `06-opt-pacman-cache.sh`.
   - `client-multidistro/` como **único** orquestador cliente (jubilar el `aula.sh` exclusivo de Arch).
   - `examples/` para recetas opcionales específicas (como `backup-documentos-gpo`).

2. **Hacia `labwatch` (Repo 2):**
   - `server-installer/templates/vigia-server.py` (solo pantallas, modos de aula, allowlist, WOL, poweroff multi-sala).
   - `server-installer/templates/cockpit/aula-vigia/` + nuevo Portal Web Docente HTTPS fuera de Cockpit.
   - Agente cliente de monitoreo (`client-multidistro/lib/03-vigia.sh`).

---

## 4. Backlog de nuevas funcionalidades para v2.0

1. **Desacoplar `/api/gpo` e inventario de `vigia-server.py`:**
   - Repo 1 debe funcionar al 100 % sin instalar `labwatch`.
2. **Multi-Sala (`Rooms`) + Portal Web Docente fuera de Cockpit (`labwatch`):**
   - Salas independientes por OU de AD o prefijo de equipo (`LAB-`, `SALA2-`, `BIBLIO-`).
   - Login web directo contra AD/LDAP para miembros de `Docentes` (cero acceso a Cockpit `:9090` ni `sudo`).
3. **Despliegue declarativo de aplicaciones Flatpak por GPO de Equipo (`linux-ad-gpo`):**
   - Equivalente Linux de *Software Installation (.msi)* independiente de la distro: lista de IDs Flatpak instalada con `flatpak install --system` bajo `nice/ionice`, con caché/mirror HTTP local opcional en el servidor.
4. **Internacionalización (`i18n`) y autodetección regional:**
   - Inglés (`en`) por defecto + Español (`es`) completo en Cockpit, SDDM y `README.md` / `README.es.md`.
   - Heredar `LOCALE`, `TIMEZONE` y `KEYMAP` del servidor/entorno en lugar de valores fijos.
5. **Retiro de `isc-dhcp-server`:**
   - Activar `dyndns_update = True` en SSSD de forma estándar y soportar DHCP delegado en router/Kea DHCP.
6. **Modo "Datos de demostración" estilo Odoo (`load-demo-data.sh`):**
   - Script opt-in (`[s/N]`, default `N`) para poblar VMs de prueba con usuarios, grupos, GPOs enlazadas y recursos de ejemplo (más `--clean`).
7. **CI en GitHub Actions:**
   - Validación automática (`bash -n`, `py_compile`, `node --check`, tests unitarios de precedencia GPO y Kiosk) en cada push/PR.
