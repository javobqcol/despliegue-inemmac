# Aula Libre — Gestión de Laboratorios Linux con Samba AD, GPO y Monitor en Vivo

> **Licencia:** GNU General Public License v3.0 o posterior (`GPL-3.0-or-later`). Consulta [LICENSE](LICENSE).

Suite ligera y modular pensada para revitalizar laboratorios escolares con equipos modestos (incluso portátiles de 4 GB RAM y disco mecánico) usando **Debian 13** en el servidor y **Arch Linux + KDE Plasma 6 (Wayland)** en las estaciones clientes, sin licencias privativas.

## Arquitectura del repositorio

- **`server-installer/`**: instalador modular del servidor AD/DHCP/Cockpit para Debian 13 (ver [server-installer/README.md](server-installer/README.md)).
  - **Núcleo:** Samba AD DC + DNS interno + carpetas compartidas + ISC DHCP con DDNS automático + Cockpit + **Aula Vigía v2** (capturas en RAM `tmpfs` para cuidar SSD + apagado remoto con re-autenticación PAM) + **Políticas AD (GPO)**.
  - **Opcionales:** FreeRADIUS (`EAP` + `MSCHAP` + `ntlm_auth` contra Samba AD) y Pi-hole (`:5300`).
- **`aula.sh` + `lib/` + `files/`**: orquestador interactivo (con `gum`) para desplegar y administrar los equipos clientes por SSH:
  1. Configuración base (zona horaria, teclado, tema SDDM Wayland personalizable y sincronización de fondo SDDM).
  2. Políticas KDE vía LDAP/PAM (`kde-gpo-sync.py`) y desactivación de KWallet.
  3. Agente **Aula Vigía** (pantallas en vivo, silenciar parlantes, *Atención al Tablero*, *Modo Evaluación* con lista blanca Chrome, bloqueo USB Polkit, bloqueo Konsole, exención de docentes y apagado remoto).
  4. Sincronizador periódico **GPO AD** (`aula-gpo-ad.timer`, cada 20s): wallpaper de escritorio (compatible con modo Kiosk), recursos compartidos Samba/NFS con Kerberos SSO (`ro`/`rw`) en `~/Compartidos/`, `faillock`, política de no-suspensión (`systemd` + Plasma 6 PowerDevil) e inventario hacia Cockpit.
- **`deploy-dc01.sh`**: actualiza el código de Aula Vigía y los plugins de Cockpit en el servidor desde `server-installer/templates/` con respaldo automático previo.
- **`backup-dc01.sh`**: genera un respaldo completo offline de Samba AD + configuraciones + wallpapers y lo descarga a tu equipo local (`backups-dc01/`).

## Inicio rápido

### 1. Instalar el servidor (Debian 13 limpio)
```bash
cd server-installer
sudo ./install-server.sh
```

### 2. Configurar tu laboratorio para los scripts de administración
Copia la plantilla y edita tus datos (dominio, IP del servidor, prefijo de equipos, nombre del colegio):
```bash
cp aula.conf.example aula.conf
nano aula.conf
```
*(El archivo `aula.conf` está ignorado en Git para no exponer datos específicos de tu red.)*

### 3. Desplegar en los equipos clientes
```bash
./aula.sh
```

### 4. Respaldar o actualizar el servidor
```bash
./backup-dc01.sh   # Descarga respaldo completo de Samba AD y configs
./deploy-dc01.sh   # Sube actualizaciones de Vigía y Cockpit al servidor
```
