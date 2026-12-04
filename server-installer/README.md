# Aula Libre — Instalador Modular de Servidor Escolar (Debian 13)

> **Licencia:** GNU General Public License v3.0 o posterior (`GPL-3.0-or-later`). Consulta el archivo [LICENSE](../LICENSE).

Instalador modular y genérico diseñado para que **cualquier institución educativa o laboratorio Linux** pueda desplegar en un servidor Debian 13 (incluso hardware reciclado o portátiles con 4–8 GB RAM y SSD) un controlador de dominio completo con gestión de aula en tiempo real.

## Qué puedes configurar en el asistente guiado (5 pasos)
Al ejecutar `sudo ./install-server.sh`, un asistente interactivo en colores te guía paso a paso con validaciones en vivo, explicaciones y valores sugeridos:
- **Paso 0 (Pre-vuelo):** verifica Debian, RAM, espacio libre, internet e instala automáticamente herramientas mínimas (`python3`, `iproute2`, `curl`) si faltan en un Debian NetInst limpio.
- **Paso 1 (Identidad y AD):** nombre corto del servidor (`dc01`), dominio DNS/AD (`ad.colegio.lan` — **nunca `.local`**, reservado para Avahi/mDNS), Workgroup NetBIOS y contraseña de `Administrator` (propia con validación de complejidad AD o generada automáticamente).
- **Paso 2 (Red):** lista numerada de interfaces detectadas con estado UP/DOWN e IP actual, cálculo automático de máscara, broadcast, gateway, rango DHCP y zona DNS inversa para cualquier CIDR (`/24`, `/23`, `/16`), y **opción de aplicar IP fija automáticamente** (`NetworkManager`, `systemd-networkd` o `ifupdown`).
- **Paso 3 (Laboratorio):** nombre de la institución, prefijo sugerido de clientes (`LAB-`, `PC-`, `AULA-`, `ARCH-`), cantidad de equipos, grupo exento (`Docentes`) y puerto REST (`8765`).
- **Paso 4 (Módulos):** menú interactivo para activar/desactivar cada módulo (incluye aviso para desactivar DHCP si pruebas en una VM conectada a una red que ya tiene router DHCP).
- **Paso 5 (Resumen editable):** tabla final donde puedes corregir cualquier sección (`[1]`–`[4]`) antes de tocar el sistema.

## Módulos disponibles
- **Núcleo (activos por defecto):**
  1. `01-base-samba-ad.sh`: Samba AD DC (sin preguntas interactivas de Kerberos) + **Avahi mDNS (`avahi-daemon` + `libnss-mdns`)** para descubrir clientes `*.local` antes de unirlos al dominio + limpieza de `127.0.1.1` + DNS interno + creación automática de OUs base (`Computadores_laboratorio`, `Grupos`, `Docentes`, `PoliticasLinux`), grupo `Docentes` y zona DNS inversa + carpetas compartidas (`wallpaper`, `profiles`, `Actividades`, `Instaladores`, `aula-inventory`) + `zram-tools` + `smartmontools`.
  2. `02-dhcp-ddns.sh`: ISC DHCP Server + cuenta `dhcpduser` + keytab + `dhcp-dyndns.sh` + excepción AppArmor para registro automático DNS (A y PTR). *(Opcional desactivarlo en VMs de prueba si tu red ya tiene DHCP).*
  3. `03-cockpit-aula.sh`: Cockpit Web (`:9090`) + **Aula Vigía v2** (con `/opt/aula-libre/data/screens` en RAM `tmpfs 32M` para cuidar el SSD + apagado remoto con re-autenticación PAM) + **Políticas AD (GPO)** (wallpapers con vista previa, recursos Samba/NFS con `ro`/`rw`, `faillock`, bloqueo de suspensión).
- **Opcionales (desactivados por defecto):**
  4. `04-opt-freeradius.sh`: FreeRADIUS 3.0 (`EAP` + `MSCHAP` + `ntlm_auth` contra Samba AD) para Wi-Fi Enterprise 802.1X.
  5. `05-opt-pihole.sh`: Pi-hole en el puerto `:5300` como `dns forwarder` de Samba AD.
  6. `06-opt-pacman-cache.sh`: Caché local de paquetes Arch Linux (`nginx` en puerto `:8088`, tope 8 GB / 30 días) para descargar actualizaciones una sola vez para todo el salón.

## Uso en un equipo o VM Debian 13 limpio
1. Copia la carpeta `server-installer/` al servidor (o clona el repositorio) y ejecuta:
   ```bash
   cd server-installer
   sudo ./install-server.sh
   ```
2. Sigue los 5 pasos guiados. Todo el detalle técnico se guarda en `/var/log/aula-libre-install.log` (y si algo falla, verás las últimas 20 líneas directamente en pantalla).
3. Al terminar, el instalador ejecuta una **comprobación final de salud** de cada servicio y genera `/opt/aula-libre/aula-cliente.conf` listo para usar junto al orquestador de clientes `aula.sh`.

## Respaldo y restauración externa
- **Respaldo completo:** ejecuta `../backup-dc01.sh` desde tu PC para descargar Samba AD offline + configuraciones + wallpapers en un único `.tar.gz`.
- **Restauración ante desastres:** ejecuta `../restore-server.sh` para restaurar configuraciones (sin sobreescribir `/etc/fstab`) y opcionalmente la base completa de Samba AD en el mismo servidor o en un equipo de reemplazo.
