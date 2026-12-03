# Aula Libre — Instalador Modular de Servidor Escolar (Debian 13)

> **Licencia:** GNU General Public License v3.0 o posterior (`GPL-3.0-or-later`). Consulta el archivo [LICENSE](../LICENSE).

Instalador modular y genérico diseñado para que **cualquier institución educativa o laboratorio Linux** pueda desplegar en un servidor Debian 13 (incluso hardware reciclado o portátiles con 4–8 GB RAM y SSD) un controlador de dominio completo con gestión de aula en tiempo real.

## Qué puedes configurar al instalar
Al ejecutar `sudo ./install-server.sh`, el asistente pregunta (con autodetección de red y sugerencias):
- **Nombre del servidor** (ej. `dc01`, `srv-aula`, `ad01`)
- **Dominio AD y Workgroup** (ej. `aula.colegio.local` / `AULA`)
- **Interfaz, IP fija y segmento CIDR** (cualquier subred `/24`, `/23`, `/16`, calculando automáticamente máscara, broadcast, gateway, rango DHCP y zona inversa DNS)
- **Nomenclatura de equipos clientes** (prefijo sugerido como `LAB-`, `PC-`, `AULA-`, `ARCH-` + cantidad de estaciones, ej. `LAB-01` a `LAB-25`)
- **Grupo AD exento** de bloqueos de Aula Vigía (ej. `Docentes`)

## Módulos disponibles
- **Núcleo (marcados por defecto):**
  1. `01-base-samba-ad.sh`: Samba AD DC + DNS interno + carpetas compartidas (`wallpaper`, `profiles`, `Actividades`, `Instaladores`, `aula-inventory`) + `zram-tools` + `smartmontools`.
  2. `02-dhcp-ddns.sh`: ISC DHCP Server + cuenta `dhcpduser` + keytab + `dhcp-dyndns.sh` para registro automático DNS (A y PTR) de equipos del dominio.
  3. `03-cockpit-aula.sh`: Cockpit Web (`:9090`) + **Aula Vigía v2** (con `/opt/aula-libre/data/screens` en RAM `tmpfs 32M` para cuidar el SSD + apagado remoto con re-autenticación PAM) + **Políticas AD (GPO)** (wallpapers con vista previa, recursos Samba/NFS con `ro`/`rw`, `faillock`, bloqueo de suspensión).
- **Opcionales (desmarcados por defecto):**
  4. `04-opt-freeradius.sh`: FreeRADIUS 3.0 (`EAP` + `MSCHAP` + `ntlm_auth` contra Samba AD) para Wi-Fi Enterprise 802.1X.
  5. `05-opt-pihole.sh`: Pi-hole en el puerto `:5300` como `dns forwarder` de Samba AD.

## Uso en un equipo Debian 13 limpio
1. Configura una IP fija en la interfaz LAN del servidor.
2. Copia la carpeta `server-installer/` al servidor y ejecuta:
   ```bash
   cd server-installer
   sudo ./install-server.sh
   ```
3. Al terminar, el instalador genera `/opt/aula-libre/aula-cliente.conf` listo para usar junto al orquestador de clientes `aula.sh`.

## Respaldo externo
Desde tu equipo de administración, puedes sacar un respaldo completo de Samba AD + configuraciones + wallpapers hacia tu PC o USB usando `../backup-dc01.sh`.
