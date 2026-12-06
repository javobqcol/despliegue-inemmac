# Aula Libre — Gestión Integral de Laboratorios Escolares Linux con Samba AD, GPO y Monitor en Vivo

[![Licencia: GPL v3](https://img.shields.io/badge/Licencia-GPLv3-blue.svg)](LICENSE)
[![Servidor: Debian 13](https://img.shields.io/badge/Servidor-Debian%2013%20Trixie-A81D33.svg)](server-installer/README.md)
[![Clientes: Arch Linux + Plasma 6](https://img.shields.io/badge/Clientes-Arch%20Linux%20%2B%20KDE%20Plasma%206-1793D1.svg)](#3-despliegue-en-los-equipos-clientes)
[![Panel Web: Cockpit](https://img.shields.io/badge/Panel%20Web-Cockpit-0066CC.svg)](#consola-web-en-cockpit)

**Aula Libre** es una plataforma modular de software libre diseñada para **rescatar y administrar laboratorios de informática escolares** —incluyendo equipos modestos de 4 GB de RAM soldada, procesadores Celeron y disco mecánico donde Windows 10 quedó sin soporte y Windows 11 es inviable— con capacidades reales de **Active Directory, Directivas de Grupo (GPO) y control de aula en tiempo real** desde el navegador, sin costos de licencia.

---

## Tabla de contenidos

1. [¿Por qué existe este proyecto?](#por-qué-existe-este-proyecto)
2. [Arquitectura general](#arquitectura-general)
3. [Funcionalidades principales](#funcionalidades-principales)
4. [Probar el proyecto en máquinas virtuales (Laboratorio aislado)](#probar-el-proyecto-en-máquinas-virtuales-laboratorio-aislado)
5. [Guía de instalación y ejecución paso a paso](#guía-de-instalación-y-ejecución-paso-a-paso)
6. [Apartado técnico detallado](#apartado-técnico-detallado)
7. [Operación diaria, respaldos y buenas prácticas](#operación-diaria-respaldos-y-buenas-prácticas)
8. [Cómo ampliar y contribuir al proyecto](#cómo-ampliar-y-contribuir-al-proyecto)
9. [Licencia](#licencia)

---

## ¿Por qué existe este proyecto?

Unir un equipo Linux a un dominio Samba Active Directory es solo el primer 20 % del trabajo en un colegio. El 80 % restante es **gobernar un salón de 20–30 estudiantes en clase real**:

- Ver en vivo qué está haciendo cada equipo desde el puesto del docente.
- Silenciar parlantes de un equipo puntual o de todo el salón con un clic.
- Congelar las pantallas (*"Atención al Tablero"*) mientras se explica un tema.
- Activar **Modo Evaluación** (navegación restringida a una lista blanca en Chrome, bloqueo de memorias USB y bloqueo de terminal).
- Distribuir fondos de pantalla institucionales y carpetas compartidas (Samba/NFS) con permisos `Solo lectura` o `Lectura/Escritura` según el curso, unidad organizativa o usuario.
- Evitar bloqueos de login (`faillock`) o suspensiones automáticas que desconectan equipos del dominio.
- Apagar equipos individuales o todo el salón de forma segura al finalizar la jornada.

**Aula Libre** cubre todo ese ciclo con herramientas estándar de Linux (**Debian 13**, **Samba AD**, **ISC DHCP + DDNS**, **Cockpit**, **Arch Linux**, **KDE Plasma 6**, **systemd**, **Python** y **Bash**), sin dependencias pesadas ni cajas negras.

---

## Arquitectura general

```mermaid
flowchart LR
    subgraph SRV["Servidor Escolar (Debian 13 — ej. 4-8 GB RAM + SSD)"]
        AD["Samba AD DC\n(LDAP / Kerberos / DNS :53 / SYSVOL / Shares)"]
        DHCP["ISC DHCP + dhcp-dyndns.sh\n(Registro DNS A y PTR automático)"]
        VIGIA["vigia-server.py (:8765)\nAPI REST • Estado • GPO • Wallpapers\n(screens en tmpfs 32M RAM)"]
        COCKPIT["Cockpit Web (:9090)\n• Aula Vigía v2\n• Políticas AD (GPO)"]
        OPT["Módulos Opcionales\n• FreeRADIUS (802.1X)\n• Pi-hole (:5300)"]
    end

    subgraph ADMIN["Equipo del Docente / Admin"]
        BROWSER["Navegador Web\n(Cockpit :9090)"]
        CLI["Orquestador SSH\n• aula.sh\n• deploy-dc01.sh\n• backup-dc01.sh"]
    end

    subgraph LAB["Estaciones Clientes (Arch Linux + KDE Plasma 6 Wayland)"]
        PC1["LAB-01 .. LAB-N\n• SDDM Wayland + tema propio\n• kde-gpo-sync.py (PAM/LDAP)\n• aula-vigia.timer (5s / 12s)\n• aula-gpo-ad.timer (20s)"]
    end

    BROWSER -->|"HTTPS :9090"| COCKPIT
    COCKPIT -->|"127.0.0.1 :8765 + PAM"| VIGIA
    COCKPIT -->|"backend.py (sam.ldb + SYSVOL)"| AD
    CLI -->|"SSH / SCP"| PC1
    CLI -->|"SSH / SCP"| SRV
    DHCP -->|"Kerberos keytab"| AD
    AD -.->|"Forwarder opcional"| OPT
    PC1 -->|"SMB/CIFS Kerberos + LDAP + DNS"| AD
    PC1 -->|"HTTP :8765 (/api/policy, /api/gpo, /api/upload)"| VIGIA
```

---

## Funcionalidades principales

### Consola Web en Cockpit

El servidor instala dos módulos propios en **Cockpit** (`https://<IP-SERVIDOR>:9090`), 100 % compatibles con la política estricta `Content-Security-Policy` de Cockpit:

#### 1. Aula Vigía v2 (Control del salón en tiempo real)
- **Cuadrícula en vivo** de todas las estaciones (3, 4 o 5 columnas) mostrando usuario activo y captura actualizada cada ~12 segundos.
- **Modos globales o individuales por equipo:**
  - `🟢 Clase Normal`: internet abierto (respetando políticas base de Chrome), USB y terminal habilitados.
  - `🟡 Modo Evaluación`: bloquea internet en Chrome salvo la **lista blanca editable** desde el modal *"Sitios Evaluación"*, bloquea memorias USB (Polkit) y bloquea `Konsole`.
  - `🔴 Atención al Tablero`: superpone una pantalla completa bloqueada (*"ATENCIÓN AL TABLERO"*) encima de todo con regla KWin, bloquea navegación, USB y terminal.
- **Control de audio:** silenciar o reactivar parlantes (`wpctl`) de un equipo puntual o de todo el salón.
- **Exención automática de docentes:** los usuarios del grupo configurado (`EXEMPT_GROUP`, ej. `Docentes`) nunca son bloqueados ni capturados.
- **Apagado remoto seguro (individual o masivo):** botón `⏻` por tarjeta y botón global **`⏻ Apagar todos`**, que **siempre exige re-confirmación real de contraseña administrativa contra PAM** (`libpam.so.0`) y envía una orden *one-shot* con expiración de 90s (evitando bucles de apagado al volver a encender los equipos).

#### 2. Políticas AD (GPO)
- **Objetos GPO reutilizables** separados por ámbito (**Configuración de Equipo** y **Configuración de Usuario**) con precedencia automática: `OU → Grupo/Curso → Usuario`.
- **Wallpapers con vista previa en miniatura:** lista las imágenes de `/srv/samba/wallpaper`, muestra una miniatura ligera (`thumb=1`) y aplica tanto el fondo de inicio de sesión **SDDM** como el fondo de **escritorio KDE Plasma 6** (incluso con widgets bloqueados en modo Kiosk).
- **Recursos compartidos de red (Samba / NFS) autodetectados:**
  - Escanea automáticamente `/etc/samba/smb.conf` y `/etc/exports` (incluyendo `/etc/exports.d/*.exports`), mostrando protocolo y permiso real del servidor.
  - Permite asignar **múltiples recursos por GPO** con permiso **`Solo lectura (ro)` por defecto** o **`Lectura/Escritura (rw)`**, nombre de carpeta visible y botones individuales de **Pausar / Activar** y **Quitar**, más soporte para recursos SMB/NFS de otros servidores.
  - Los clientes los montan automáticamente con **Kerberos SSO** y los exponen en `~/Compartidos/<Nombre>`.
- **Política de bloqueo de login (`faillock`):** permite desactivar el bloqueo por intentos fallidos en clase (`deny = 0`) o configurar intentos permitidos y tiempo de bloqueo en segundos.
- **Política de energía (`disable_sleep`):** desactiva suspensión e hibernación automática en `systemd` y **KDE Plasma 6 PowerDevil** para que ningún portátil se desconecte de la red ni del dominio (con apagado opcional solo de la pantalla tras *N* minutos).
- **Políticas base de Chrome/Chromium:** bloqueo de incógnito, bloqueo de DevTools (F12), impedir agregar perfiles y forzar SafeSearch/YouTube restringido.
- **Inventario en vivo:** muestra versión del agente, usuario activo, GPO aplicada, última sincronización y estado por equipo.

---

## Probar el proyecto en máquinas virtuales (Laboratorio aislado)

Antes de llevar Aula Libre a un laboratorio físico real, te recomendamos **probarlo tú mismo en máquinas virtuales** (KVM/`virt-manager` o VirtualBox) con **1 servidor `dc01` (2 GB RAM) + 1 o 2 clientes KDE Plasma 6 (2–4 GB RAM)** sin afectar la red de tu casa u oficina.

La clave para que Active Directory, DNS y DHCP funcionen igual que en un salón real es crear **dos redes virtuales**:

```text
[ Internet / Tu PC Anfitrión ]
              │
   RED 1: Externa / NAT (DHCP del hipervisor)  ← Acceso a Cockpit e internet
              │ NIC 1 (WAN)
        ┌─────┴─────┐
        │   dc01    │  Debian 13 (Samba AD + DNS + DHCP + NAT + Cockpit)
        └─────┬─────┘
              │ NIC 2 (LAN fija: 10.0.0.1/24)
   RED 2: Interna aislada (SIN DHCP del hipervisor)  ← Red privada del aula
      ┌───────┴───────┐
      │ 1 sola NIC    │ 1 sola NIC
  [ LAB-01 ]      [ LAB-02 ]    (Arch, Fedora, Debian/Kubuntu u openSUSE KDE)
```

- **`dc01` lleva 2 tarjetas de red:** la **Externa (NAT)** para salir a internet y abrir Cockpit desde tu navegador (`https://<IP-externa>:9090`), y la **Interna aislada (sin DHCP)** (`10.0.0.1/24`) donde entrega DHCP, DNS de Active Directory y NAT hacia el laboratorio.
- **Los clientes (`LAB-01`, `LAB-02`) llevan 1 sola tarjeta** conectada únicamente a la **Red Interna aislada**, para que dependan al 100 % de `dc01` y ningún router casero pise el DNS/DHCP.
- **No necesitas una tercera VM de administración:** puedes clonar el repositorio y lanzar `./aula.sh` o `./client-multidistro/aula-md.sh` directamente desde `dc01`.

👉 **Lee la guía completa paso a paso (KVM y VirtualBox + recorrido de pruebas en 5 minutos):** [docs/GUIA-PRUEBAS-VM.md](docs/GUIA-PRUEBAS-VM.md)

---

## Guía de instalación y ejecución paso a paso

### 1. Instalar el servidor (Debian 13 limpio)

En un equipo/portátil con **Debian 13 (Trixie)** e IP fija configurada en su interfaz LAN:

```bash
git clone <URL-DEL-REPOSITORIO> aula-libre
cd aula-libre/server-installer
sudo ./install-server.sh
```

**Qué solicita el asistente:**
- Nombre corto del servidor (ej. `dc01`), dominio AD (ej. `ad.colegio.lan` — **no uses `.local`**, reservado para Avahi/mDNS) y workgroup NetBIOS (ej. `AD`).
- Interfaz LAN e IP/máscara en formato CIDR (ej. `192.168.10.10/24` — calcula automáticamente subred, máscara, broadcast, gateway sugerido, rango DHCP y zona inversa DNS).
- Nombre de la institución, prefijo sugerido de nombres de equipos (ej. `LAB-` → `LAB-01..LAB-25`), cantidad de equipos y grupo exento (`Docentes`).
- **Selección modular:**
  - `[X] 1. Núcleo: Samba AD DC + Shares + ZRAM + SMART`
  - `[X] 2. Núcleo: ISC DHCP + DDNS automático a Samba AD`
  - `[X] 3. Núcleo: Cockpit + Aula Vigía (tmpfs 32M + Wake-on-LAN) + Políticas AD (GPO)`
  - `[ ] 4. Opcional: FreeRADIUS (Wi-Fi 802.1X contra Samba AD)`
  - `[ ] 5. Opcional: Pi-hole (Filtro DNS en puerto :5300)`
  - `[ ] 6. Opcional: Caché local de Pacman (nginx :8088 para acelerar pacman -Syu)`

**Resultado esperado:**
- Cockpit disponible en `https://<IP-SERVIDOR>:9090` con los menús **Aula Vigía v2** y **Políticas AD (GPO)**.
- API de Aula Vigía respondiendo en `http://<IP-SERVIDOR>:8765/api/config`.
- Archivo sugerido `/opt/aula-libre/aula-cliente.conf` generado listo para copiar al equipo administrador.

---

### 2. Configurar tu laboratorio en el equipo de administración

En tu PC de administración (con Arch Linux o Linux con `ssh`, `scp`, `sshpass` y `gum`), copia la plantilla de configuración y personalízala:

```bash
cp aula.conf.example aula.conf
nano aula.conf
```

Variables principales de `aula.conf` *(archivo ignorado en Git para proteger tus datos)*:

| Variable | Descripción | Ejemplo |
| --- | --- | --- |
| `SCHOOL_NAME` | Nombre mostrado en consola y login SDDM | `"Colegio Técnico Central"` |
| `DOMAIN` / `REALM` | Dominio AD y Realm Kerberos (no usar `.local`, reservado para Avahi) | `"ad.colegio.lan"` |
| `DC_HOSTNAME` / `SERVER_IP` | Nombre corto e IP fija del servidor | `"dc01"` / `"192.168.10.10"` |
| `HOST_PREFIX` / `EQUIPOS_TOTAL` | Prefijo y cantidad de estaciones | `"LAB-"` / `25` |
| `USUARIO` | Usuario local con `sudo` en los clientes | `"estudiante"` |
| `DC_SSH_USER` | Usuario SSH con `sudo` en el servidor | `"admin"` |
| `TIMEZONE` / `KEYMAP_X11` / `LOCALE` | Zona horaria, teclado e idioma | `"America/Bogota"` / `"latam"` / `"es_CO.UTF-8"` |

---

### 3. Despliegue en los equipos clientes

Ejecuta el orquestador interactivo:

```bash
./aula.sh
```

1. Marca con **Espacio** las tareas a aplicar (puedes combinar varias):
   - **`0. Unir equipo al dominio Active Directory (sin AUR/yay)`**: para equipos recién instalados que solo tienen `sshd` arriba — instala paquetes oficiales (`samba`, `krb5`, `sssd`, `cifs-utils`, `avahi`, `nss-mdns`), configura NTP/DNS/Kerberos, ejecuta `net ads join` en `OU=Computadores_laboratorio`, genera `/etc/krb5.keytab`, configura SSSD y `pam_mkhomedir.so` sin depender de AUR ni `yay`.
   - **`1. Aplicar configuración base del laboratorio (SDDM, Avahi, ZRAM, WoL)`**: zona horaria, teclado, Avahi mDNS, tuning ZRAM + `earlyoom`, Wake-on-LAN, caché Pacman (si está configurado), tema QML de SDDM Wayland y sincronización de fondo SDDM.
   - **`2. Aplicar políticas KDE (GPO) a usuarios de dominio`**: desactiva KWallet, configura Chrome Flatpak, instala `kde-gpo-sync.py` en PAM (`sddm`) y exporta `XDG_CONFIG_DIRS` para Plasma Wayland.
   - **`3. Instalar monitor de pantallas en vivo (Aula Vigía)`**: instala agente `aula-vigia.sh`, helper privilegiado `aula-vigia-sync.py`, wrapper de `konsole`, regla Polkit USB, regla KWin y timer de usuario cada 5s.
   - **`4. Sincronizar GPO AD e inventario (Cockpit)`**: instala `cifs-utils`/`nfs-utils`, gancho PAM `--pam` de Kiosk/KCM, `aula-gpo-ad-sync.sh` y `aula-gpo-ad.timer` (arranque + login + cada 3 min) para aplicar wallpaper, recursos SMB/NFS, Chrome, `faillock`, no-suspensión y reportar inventario/MAC.
   - **`5. Instalar clave SSH (ed25519) para conexión rápida`**: genera `~/.ssh/aula_libre_ed25519` y la instala en los clientes.
   - **`6. Sincronizar token de seguridad API (X-Aula-Token)`**: obtiene/crea `/etc/aula-vigia/token` del servidor y lo instala `0600 root:root` en los clientes.
   - **`7. Actualizar paquetes del sistema (pacman -Syu)`**: actualización completa de Arch Linux *(ver advertencia de equipo canario más abajo)*.
   - **`8. Reiniciar equipos seleccionados`** / **`9. Apagar equipos seleccionados`**.
2. Selecciona **1 equipo de prueba** o **`TODOS`**, confirma e ingresa una sola vez la contraseña de `USUARIO`.

**Resultado esperado:** salida en vivo por equipo y resumen final (`✔ Completados / ✘ Fallidos`). En menos de 20 segundos el equipo aparecerá en **Cockpit → Aula Vigía v2** y en **Políticas AD (GPO) → Inventario**.

---

## Apartado técnico detallado

### Estructura del repositorio

```text
.
├── LICENSE                         # Licencia oficial GNU GPL v3 (GPL-3.0-or-later)
├── README.md                       # Documentación principal
├── aula.conf.example               # Plantilla de configuración (copiar a aula.conf)
├── aula.sh                         # Orquestador interactivo SSH para estaciones clientes
├── backup-dc01.sh                  # Respaldo externo completo del servidor AD hacia PC/USB
├── deploy-dc01.sh                  # Despliegue seguro de actualizaciones Vigía/Cockpit al servidor
├── files/
│   ├── kde-gpo-sync.py             # Hook PAM/LDAP que materializa políticas Kiosk en /run/kde-gpo/$USER
│   └── sddm-login.jpg              # Imagen por defecto del greeter SDDM
├── lib/
│   ├── 00-config-ui.sh             # Validación de dependencias en el equipo de control
│   ├── 01-base-sddm.sh             # Configuración base, SDDM Wayland, tema QML y sync wallpaper SDDM
│   ├── 02-gpo-kde.sh               # Instalación PAM + kde-gpo-sync.py + KWallet off + XDG_CONFIG_DIRS
│   ├── 03-vigia.sh                 # Agente Aula Vigía, Polkit USB, wrapper Konsole y apagado remoto
│   ├── 04-gpo-ad.sh                # Sincronizador GPO AD (wallpaper Kiosk, SMB/NFS, faillock, energía)
│   └── 05-ssh-runner.sh            # Motor SCP/SSH con sshpass, sudo keep-alive y manejo de RC=255
└── server-installer/
    ├── README.md                   # Guía rápida del instalador de servidor
    ├── install-server.sh           # Asistente interactivo modular (Debian 13)
    ├── modules/
    │   ├── 01-base-samba-ad.sh     # Samba AD DC + shares + ZRAM + SMART
    │   ├── 02-dhcp-ddns.sh         # ISC DHCP + keytab dhcpduser + AppArmor + DDNS
    │   ├── 03-cockpit-aula.sh      # Cockpit + Aula Vigía (tmpfs 32M) + plugins GPO
    │   ├── 04-opt-freeradius.sh    # [Opcional] FreeRADIUS 3.0 contra Samba AD
    │   └── 05-opt-pihole.sh        # [Opcional] Pi-hole en puerto :5300
    └── templates/                  # Plantillas limpias del servidor (fuente única de verdad)
        ├── aula-vigia.service
        ├── dhcp-dyndns.sh
        ├── profiles.json
        ├── vigia-server.py
        └── cockpit/
            ├── aula-gpo/           # Plugin Cockpit Políticas AD (index, style, app, backend, manifest)
            └── aula-vigia/         # Plugin Cockpit Aula Vigía (index, style, app, poweroff-auth, manifest)
```

### API REST de `vigia-server.py` (puerto `:8765`)

| Endpoint | Método | Acceso | Descripción |
| --- | --- | --- | --- |
| `/api/config` | `GET` | Admin (`127.0.0.1` / Token) | Metadatos del laboratorio, modo global y parlantes |
| `/api/grid` | `GET` | Admin (`127.0.0.1` / Token) | Estado online/offline, usuario, modo y mute de los *N* equipos |
| `/screens/<HOST>.jpg` | `GET` | Admin (`127.0.0.1` / Token) | Última captura JPEG almacenada en `tmpfs` |
| `/api/mode`, `/api/host-mode` | `POST` | Admin (`127.0.0.1` / Token) | Cambia modo global o por estación (`normal` / `exam` / `attention`) |
| `/api/speakers`, `/api/host-speakers` | `POST` | Admin (`127.0.0.1` / Token) | Silencia o activa parlantes globalmente o por estación |
| `/api/allowlist` | `GET`/`POST` | Admin (`127.0.0.1` / Token) | Consulta o guarda la lista blanca de sitios de Modo Evaluación |
| `/api/poweroff` | `POST` | Admin (`127.0.0.1` / Token) | Encola orden de apagado *one-shot* (TTL 90s) para un equipo o `ALL` |
| `/api/policy?host=&user=` | `GET` | Cliente (Token opcional) | Entrega modo efectivo, mute, `exempt_group` y `poweroff_id` |
| `/api/upload?host=&user=` | `POST` | Cliente (Token opcional) | Sube captura JPEG (máx. 5 MB) escrita atómicamente en `tmpfs` |
| `/api/gpo?host=&user=` | `GET` | Cliente (Token opcional) | Resuelve y fusiona GPOs por precedencia (`OU → Grupo → Usuario`) |
| `/api/wallpaper?file=&thumb=` | `GET` | Cliente / Admin | Sirve imágenes de `/srv/samba/wallpaper` (o miniatura JPEG si `thumb=1`) |
| `/api/inventory` | `POST` | Cliente (Token opcional) | Recibe reporte JSON de versión, usuario y GPO aplicada por estación |

### Decisiones técnicas clave

1. **Separación de políticas Chrome sin conflictos:**
   - `04-gpo-ad.sh` escribe las reglas base en `/etc/opt/chrome/policies/managed/10-aula-gpo.json`.
   - `03-vigia.sh` escribe las reglas en tiempo real (Evaluación / Atención) en `/etc/opt/chrome/policies/managed/20-aula-vigia.json`.
   - Chrome fusiona todos los `.json` alfabéticamente: **Aula Vigía siempre prevalece en clase** y, al volver a *Clase Normal*, las políticas base (SafeSearch, bloqueo de incógnito/DevTools) permanecen intactas.

2. **Wallpaper en KDE Plasma 6 bajo modo Kiosk (`Widgets are locked`):**
   - Cuando el GPO LDAP bloquea los widgets (`plasma/plasmashell/unlockedDesktop=false` inmutable), Plasma rechaza `plasma-apply-wallpaperimage` y D-Bus `evaluateScript`.
   - `aula-gpo-ad-sync.sh` detecta ese caso, guarda la imagen con nombre único basado en su SHA-256 (`aula-desktop-<hash>.jpg` para invalidar la caché interna de QML), detiene brevemente `plasma-plasmashell.service` (~1.5 s sin cerrar aplicaciones), actualiza `Image=` en `~/.config/plasma-org.kde.plasma.desktop-appletsrc` y reinicia `plasma-plasmashell.service` únicamente cuando el hash cambia.

3. **Montaje SMB/CIFS con Kerberos SSO en Arch Linux + SSSD:**
   - SSSD/PAM almacena el ticket de usuario con sufijo aleatorio (`/tmp/krb5cc_<uid>_XXXXXX`), mientras que `cifs.upcall` consulta `/tmp/krb5cc_<uid>`.
   - Antes de montar con `sec=krb5,cruid=<uid>`, `aula-gpo-ad-sync.sh` sincroniza atómicamente el ticket más reciente en `/tmp/krb5cc_<uid>` (`0600`, propiedad del usuario), con respaldo de ticket de máquina (`HOST$@REALM`) para recursos accesibles a `Domain Computers`.
   - Los recursos se montan bajo `/run/aula-shares/<usuario>/<Nombre>` y se exponen como enlaces simbólicos en `~/Compartidos/<Nombre>`. Si se pausa, quita o cambia el permiso (`ro` ↔ `rw`) en Cockpit, el cliente remonta o desmonta automáticamente en el siguiente ciclo.

4. **Modelo de seguridad:**
   - **Endpoints administrativos restringidos a loopback (`127.0.0.1`) o `X-Aula-Token`** (Cockpit conecta por localhost; los estudiantes en la LAN reciben `403 Forbidden` si intentan alterar modos, parlantes o lista blanca).
   - **Token compartido opcional:** creando `/etc/aula-vigia/token` (`0600 root:root`) en servidor y clientes se autentican también los endpoints de cliente.
   - **Apagado remoto con verificación PAM directa:** `poweroff-auth.py` recibe la contraseña por `stdin` y autentica contra `libpam.so.0` (`pam_authenticate` + `pam_acct_mgmt`), exigiendo contraseña real incluso si Cockpit ya tiene *"Acceso administrativo"* o el usuario tiene `NOPASSWD`.
   - **Polkit USB de mínimo privilegio:** `10-aula-usb.rules` solo retorna `NO` cuando el modo bloquea USB y delega a la política estándar cuando está permitido (evitando conceder montaje sin contraseña a particiones internas del sistema).
   - **Escrituras atómicas + locks (`RLock`):** `vigia-server.py` y `backend.py` escriben todos los JSON y capturas mediante archivo temporal + `os.replace()` para evitar corrupción con 25+ estaciones concurrentes.
   - **Cockpit CSP estricto:** cero estilos en línea (`style="..."`) en los plugins `aula-vigia` y `aula-gpo`.

5. **Optimización para hardware modesto y SSD económicos:**
   - En el servidor: `/opt/aula-libre/data/screens` montado en **`tmpfs` (32 MB RAM)** para eliminar decenas de miles de escrituras diarias al SSD; caché de 60s para `wbinfo`; `zram-tools` y `smartmontools` incluidos.
   - En los clientes: desactivación de Baloo, Discover y efectos pesados de KWin; política `disable_sleep` para mantener la red y el dominio estables.

---

## Operación diaria, respaldos y buenas prácticas

### Respaldar el servidor hacia tu PC o memoria USB
```bash
./backup-dc01.sh
```
Genera un archivo `backups-dc01/server-full-backup-YYYYMMDD-HHMMSS.tar.gz` con:
- Respaldo oficial offline de Samba AD (`samba-tool domain backup offline`: usuarios, contraseñas, GPOs, SYSVOL y DNS).
- Exportación LDIF de `OU=PoliticasLinux`.
- Configuraciones de Samba, DHCP/DDNS, Aula Vigía, Cockpit, Wallpapers, FreeRADIUS y Pi-hole.

### Actualizar Aula Vigía / Cockpit en el servidor tras editar código
```bash
./deploy-dc01.sh
```
Saca respaldo automático en `/root/backup-aula-vigia-*.tar.gz`, despliega desde `server-installer/templates/`, ajusta permisos y reinicia `aula-vigia.service` y `cockpit.service`.

### Regla de oro para actualizar Arch Linux (`pacman -Syu`)
Como Arch Linux es *rolling release*, **no ejecutes la opción `4` sobre `TODOS` de golpe**:
1. Actualiza primero **1 equipo canario** (ej. `LAB-01`) y pruébalo una jornada (audio, Wi-Fi, login AD, SDDM, Chrome, Aula Vigía).
2. Solo cuando confirmes que todo sigue perfecto, actualiza el resto del laboratorio.

---

## Cómo ampliar y contribuir al proyecto

El diseño modular hace muy sencillo extender **Aula Libre** sin romper lo existente:

### 1. Agregar una nueva directiva GPO (3 pasos)
1. **UI Cockpit** ([server-installer/templates/cockpit/aula-gpo/app.js](server-installer/templates/cockpit/aula-gpo/app.js)): agrega el nuevo objeto en `TREE_BY_SCOPE.user` o `TREE_BY_SCOPE.machine` (con su `key`, `code`, `title`, `desc` y opcionalmente `numFields` o `pathKey`).
2. **Validación opcional en servidor** ([server-installer/templates/cockpit/aula-gpo/backend.py](server-installer/templates/cockpit/aula-gpo/backend.py)): si la regla usa campos numéricos o listas, sanitízala en `save_gpo()`.
3. **Aplicación en cliente** ([lib/04-gpo-ad.sh](lib/04-gpo-ad.sh)): lee `rules.get("tu_nueva_regla")` dentro del bloque `PYGPO` y aplica el cambio de forma idempotente.

### 2. Agregar un nuevo módulo de despliegue a clientes
- Crea `lib/06-mi-modulo.sh` con una función `payload_mi_modulo() { cat << 'EOF' ... EOF }`.
- Impórtalo en el bucle `for mod in ...` de [aula.sh](aula.sh) y agrega su opción al menú `gum choose` y al bloque `case`.

### 3. Agregar un módulo opcional al servidor
- Crea `server-installer/modules/06-opt-mi-servicio.sh` con una función `run_mod_06_...()`.
- Regístralo en el menú interactivo de [server-installer/install-server.sh](server-installer/install-server.sh).

### Ideas sugeridas para futuras versiones (Roadmap comunitario)
- **Módulo cliente `zram` + `earlyoom`** en `lib/01-base-sddm.sh` para evitar congelamientos por *swap* en portátiles de 4 GB con HDD mecánico.
- **Encendido remoto (Wake-on-LAN)** desde cada tarjeta de **Aula Vigía v2**.
- **Autenticación por llave SSH (`ed25519`)** opcional en `lib/05-ssh-runner.sh` para reemplazar contraseñas compartidas.
- **Caché local de paquetes Pacman en el servidor** (o `pacserve`) para actualizar 25 estaciones Arch sin saturar el enlace a internet del colegio.
- **Script `restore-server.sh`** automatizado para restaurar en un clic un paquete creado por `backup-dc01.sh`.
- **Unificación total LDAP + SYSVOL** para que las reglas `kiosk_*` y `kcm_*` del panel de Cockpit escriban directamente al motor de políticas de Plasma.

---

## Licencia

Este proyecto se distribuye bajo la licencia **GNU General Public License v3.0 o posterior (`GPL-3.0-or-later`)**. Consulta el archivo [LICENSE](LICENSE) para más detalles.

Eres libre de usar, estudiar, adaptar, mejorar y compartir este software en cualquier institución educativa, manteniendo siempre la misma libertad bajo GPL v3.
