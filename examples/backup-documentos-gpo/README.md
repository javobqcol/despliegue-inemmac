# Ejemplo opcional: Respaldo silencioso de `~/Documentos` con la GPO de Scripts de inicio de sesión

Este directorio es un **ejemplo independiente** de cómo aprovechar la GPO genérica **Scripts de inicio de sesión (Autostart / Usuario)** de Aula Libre sin modificar el instalador base.

Cada institución organiza sus cuentas y carpetas a su manera; aquí se muestra un patrón completo basado en **Samba AD + Kerberos** (sin servicios extra en los clientes, sin exponer tokens y sin reiniciar Samba):

## Cómo funciona

1. **Buzón privado por usuario en Samba (`[Backups]`):**
   - Usa `path = /srv/samba/backups/buzon/%U` y `browseable = no`.
   - Un gancho `root preexec` (`/usr/local/sbin/prep-backup-buzon.sh`) crea la carpeta de cada usuario con permisos `0700` y su UID/GID real de Samba (`wbinfo -i`). Ningún estudiante puede ver ni tocar el respaldo de otro.
   - Se aplica en vivo con `smbcontrol all reload-config` (sin cortar sesiones).
2. **Clasificador rotativo en el servidor (`/usr/local/sbin/ordenar-backups.sh` + cron cada 5 min):**
   - Valida que el archivo no supere 100 MB y tenga cabecera gzip válida (`1f8b`).
   - Mueve el archivo a `/srv/samba/backups/archivo/` (`0750 root:root`) manteniendo **2 copias rotativas** (`actual.tar.gz` y `anterior.tar.gz`).
   - Trae un ejemplo de clasificación por patrón `<grado><grupo>-<puesto>` (`705-01` → `Grado_07/705/705-01/`) fácilmente editable en 4 líneas.
3. **Script de inicio de sesión en el cliente (gestionado desde Cockpit GPO):**
   - Corre automáticamente con `nice -n 19` e `ionice -c 3` (prioridad mínima de CPU y disco) y se detiene al cerrar sesión.
   - Espera un intervalo aleatorio inicial (45–164 s) para no saturar el Wi-Fi al iniciar la clase.
   - Calcula una firma SHA-256 de `~/Documentos` (excluyendo videos, ISOs y archivos >25 MB); si nada cambió, **no comprime ni sube nada**.
   - Si hubo cambios, sube de forma atómica (`.part` → `.tar.gz`) usando `smbclient` con el ticket Kerberos de la sesión y reintenta silenciosamente cada 20 minutos.

## Instalación rápida

Desde el equipo administrador (con `aula.conf` configurado):

```bash
./examples/backup-documentos-gpo/instalar-backup-buzon.sh
```

También puedes pasar el ID de otra GPO de usuario como parámetro:

```bash
./examples/backup-documentos-gpo/instalar-backup-buzon.sh mi-otra-gpo-usuario
```

> **Requisitos previos:** haber actualizado el servidor con `./deploy-dc01.sh` y los equipos cliente con el módulo `5.` (GPO AD) de `./aula.sh` (los portátiles con KDE Plasma ya incluyen `smbclient` vía `kio-extras`; en otros escritorios instala `smbclient`).
