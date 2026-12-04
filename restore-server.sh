#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ==============================================================================
# RESTAURACIÓN COMPLETA DEL SERVIDOR AD (Compañero de backup-dc01.sh)
# Restaura configuraciones (Samba, DHCP/DDNS, Aula Vigía, Cockpit GPO, Wallpapers,
# FreeRADIUS, Pi-hole) y opcionalmente la base offline de Samba AD (sam.ldb + SYSVOL).
# Nunca sobreescribe /etc/fstab para evitar dañar UUIDs de disco en otro hardware.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[ -r "${SCRIPT_DIR}/aula.conf" ] && source "${SCRIPT_DIR}/aula.conf"

SERVER_HOST="${DC01_HOST:-${SERVER_IP:-192.168.10.10}}"
SERVER_USER="${DC01_USER:-${DC_SSH_USER:-admin}}"
DC_HOSTNAME="${DC_HOSTNAME:-dc01}"
BACKUP_DIR="${BACKUP_DIR:-${SCRIPT_DIR}/backups-dc01}"

# Colores ANSI (si hay TTY)
if [ -t 1 ]; then
    C_RST=$'\033[0m'; C_CYAN=$'\033[1;36m'; C_GREEN=$'\033[1;32m'
    C_YELLOW=$'\033[1;33m'; C_RED=$'\033[1;31m'; C_WHITE=$'\033[1;37m'
else
    C_RST="" C_CYAN="" C_GREEN="" C_YELLOW="" C_RED="" C_WHITE=""
fi

printf '%s\n' "${C_CYAN}╭──────────────────────────────────────────────────────────────────────╮${C_RESET:-$C_RST}"
printf '%s\n' "${C_CYAN}│${C_RST}  ${C_WHITE}AULA LIBRE — RESTAURACIÓN DE RESPALDO DEL SERVIDOR AD${C_RST}              ${C_CYAN}│${C_RST}"
printf '%s\n' "${C_CYAN}╰──────────────────────────────────────────────────────────────────────╯${C_RST}"
echo ""

BACKUP_FILE="${1:-}"
if [ -z "$BACKUP_FILE" ]; then
    mapfile -t FOUND_BKS < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name "*.tar.gz" 2>/dev/null | sort -r)
    if [ "${#FOUND_BKS[@]}" -eq 0 ]; then
        printf '%s✘ No se encontraron respaldos .tar.gz en %s%s\n' "$C_RED" "$BACKUP_DIR" "$C_RST" >&2
        echo "Uso: ./restore-server.sh /ruta/al/server-full-backup-YYYYMMDD-HHMMSS.tar.gz"
        exit 1
    fi
    echo "Respaldos disponibles en ${BACKUP_DIR}:"
    idx=1
    for f in "${FOUND_BKS[@]}"; do
        sz=$(du -h "$f" | awk '{print $1}')
        printf '  %s[%d]%s %s (%s)\n' "$C_CYAN" "$idx" "$C_RST" "$(basename "$f")" "$sz"
        idx=$((idx + 1))
    done
    echo ""
    read -r -p "Elige el número de respaldo a restaurar [1]: " sel
    sel="${sel:-1}"
    if ! [[ "$sel" =~ ^[0-9]+$ ]] || [ "$sel" -lt 1 ] || [ "$sel" -gt "${#FOUND_BKS[@]}" ]; then
        printf '%s✘ Selección inválida.%s\n' "$C_RED" "$C_RST" >&2
        exit 1
    fi
    BACKUP_FILE="${FOUND_BKS[$((sel - 1))]}"
fi

if [ ! -r "$BACKUP_FILE" ]; then
    printf '%s✘ No se puede leer el archivo: %s%s\n' "$C_RED" "$BACKUP_FILE" "$C_RST" >&2
    exit 1
fi

echo "▶ Verificando integridad del archivo $(basename "$BACKUP_FILE")..."
TAR_LIST=$(tar -tzf "$BACKUP_FILE")
HAS_AD_BK=0
HAS_CFG_BK=0
grep -qE 'samba-ad-offline/.*\.tar\.bz2$' <<< "$TAR_LIST" && HAS_AD_BK=1
grep -qE 'configs/system-configs\.tar\.gz$' <<< "$TAR_LIST" && HAS_CFG_BK=1

printf '  %s✔ Archivo íntegro%s  (Backup Samba AD: %s  •  Configuraciones: %s)\n' \
    "$C_GREEN" "$C_RST" \
    "$([ "$HAS_AD_BK" = "1" ] && echo "SÍ" || echo "NO")" \
    "$([ "$HAS_CFG_BK" = "1" ] && echo "SÍ" || echo "NO")"

echo ""
read -r -p "IP o hostname del servidor destino [${SERVER_HOST}]: " inp_host
[ -n "$inp_host" ] && SERVER_HOST="$inp_host"
read -r -p "Usuario SSH con sudo en ${SERVER_HOST} [${SERVER_USER}]: " inp_user
[ -n "$inp_user" ] && SERVER_USER="$inp_user"

RESTORE_AD="0"
if [ "$HAS_AD_BK" = "1" ]; then
    echo ""
    printf '%s⚠ Restaurar la base offline de Samba AD reemplazará /var/lib/samba (usuarios, equipos, GPOs y SYSVOL).%s\n' "$C_YELLOW" "$C_RST"
    read -r -p "¿Deseas restaurar TAMBIÉN la base de Active Directory (samba-ad-offline)? [s/N]: " ans_ad
    case "$ans_ad" in
        s|S|si|SI|sí|SÍ|y|Y)
            RESTORE_AD="1"
            read -r -p "Nombre corto del servidor DC al restaurar [${DC_HOSTNAME}]: " inp_dc
            [ -n "$inp_dc" ] && DC_HOSTNAME="$inp_dc"
            ;;
    esac
fi

echo ""
printf '%sRESUMEN DE RESTAURACIÓN:%s\n' "$C_YELLOW" "$C_RST"
echo "  • Respaldo:       $(basename "$BACKUP_FILE")"
echo "  • Destino:        ${SERVER_USER}@${SERVER_HOST}"
echo "  • Configuraciones: $([ "$HAS_CFG_BK" = "1" ] && echo "SÍ (sin sobreescribir /etc/fstab)" || echo "NO")"
echo "  • Base Samba AD:   $([ "$RESTORE_AD" = "1" ] && echo "SÍ (DC=${DC_HOSTNAME})" || echo "NO (solo configuraciones)")"
echo ""
read -r -p "Escribe RESTAURAR en mayúsculas para confirmar: " CONF
if [ "$CONF" != "RESTAURAR" ]; then
    echo "Operación cancelada sin cambios."
    exit 0
fi

TS=$(date +%Y%m%d-%H%M%S)
REMOTE_BUNDLE="/tmp/aula-restore-bundle-${TS}.tar.gz"
REMOTE_SH="/tmp/aula-do-restore-${TS}.sh"
TMP_SH=$(mktemp /tmp/aula_restore_script.XXXXXX.sh)
trap 'rm -f "$TMP_SH"' EXIT

cat << EOF_REMOTE > "$TMP_SH"
#!/usr/bin/env bash
set -euo pipefail

STAGE="/tmp/aula-restore-stage-${TS}"
PRE_BK="/root/pre-restore-safety-${TS}.tar.gz"
trap 'rm -rf "\$STAGE" "${REMOTE_BUNDLE}" "${REMOTE_SH}"' EXIT

mkdir -p "\$STAGE"
echo "[SERVER] 1/5 Creando respaldo de seguridad previo en \$PRE_BK..."
tar -czf "\$PRE_BK" --ignore-failed-read \
    /etc/samba /etc/dhcp /opt/aula-libre /etc/aula-vigia \
    /usr/share/cockpit/aula-vigia /usr/share/cockpit/aula-gpo 2>/dev/null || true

echo "[SERVER] 2/5 Extrayendo paquete de respaldo..."
tar -xzf "${REMOTE_BUNDLE}" -C "\$STAGE"

echo "[SERVER] 3/5 Deteniendo servicios afectados..."
for svc in aula-vigia.service isc-dhcp-server freeradius samba-ad-dc; do
    systemctl stop "\$svc" 2>/dev/null || true
done

if [ "${RESTORE_AD}" = "1" ]; then
    AD_TAR=\$(find "\$STAGE/samba-ad-offline" -maxdepth 1 -type f -name '*.tar.bz2' | head -n1 || true)
    if [ -n "\$AD_TAR" ] && command -v samba-tool >/dev/null 2>&1; then
        echo "[SERVER] 4/5 Restaurando base Active Directory desde \$(basename "\$AD_TAR")..."
        NEW_SAMBA_DIR="/var/lib/samba.restored.${TS}"
        rm -rf "\$NEW_SAMBA_DIR"
        samba-tool domain backup restore \
            --backup-file="\$AD_TAR" \
            --targetdir="\$NEW_SAMBA_DIR" \
            --newservername="${DC_HOSTNAME^^}"
        [ -d /var/lib/samba ] && mv /var/lib/samba "/var/lib/samba.pre-restore.${TS}"
        mv "\$NEW_SAMBA_DIR" /var/lib/samba
        echo "[SERVER] ✔ Base Samba AD restaurada (anterior guardada en /var/lib/samba.pre-restore.${TS})."
    else
        echo "[SERVER] AVISO: no se encontró samba-tool o el .tar.bz2 de AD; omitiendo restauración AD."
    fi
else
    echo "[SERVER] 4/5 Omitiendo restauración de base Samba AD (solo configuraciones)."
fi

if [ -f "\$STAGE/configs/system-configs.tar.gz" ]; then
    echo "[SERVER] Restaurando configuraciones (sin sobreescribir /etc/fstab)..."
    # Guardar fstab del backup como referencia en /root sin tocar /etc/fstab real
    tar -xzf "\$STAGE/configs/system-configs.tar.gz" -O etc/fstab > "/root/restored-fstab-${TS}.ref" 2>/dev/null || true
    tar -C / -xzf "\$STAGE/configs/system-configs.tar.gz" --exclude='etc/fstab' --exclude='./etc/fstab'
    rm -rf /usr/local/share/cockpit/aula-vigia /usr/local/share/cockpit/aula-gpo
    [ -f /etc/aula-vigia/token ] && chown root:root /etc/aula-vigia/token && chmod 0600 /etc/aula-vigia/token
fi

echo "[SERVER] 5/5 Ajustando permisos SYSVOL y reiniciando servicios..."
if command -v samba-tool >/dev/null 2>&1 && [ -f /var/lib/samba/private/sam.ldb ]; then
    samba-tool ntacl sysvolreset 2>/dev/null || true
fi
mkdir -p /opt/aula-libre/data/screens
systemctl daemon-reload
for svc in avahi-daemon samba-ad-dc isc-dhcp-server cockpit.socket aula-vigia.service; do
    if systemctl list-unit-files "\$svc" >/dev/null 2>&1; then
        systemctl restart "\$svc" 2>/dev/null || true
    fi
done
systemctl try-restart freeradius pihole-FTL cockpit.service 2>/dev/null || true

echo ""
echo "[SERVER] Estado final de servicios:"
for svc in samba-ad-dc isc-dhcp-server cockpit.socket aula-vigia.service avahi-daemon; do
    if systemctl is-active --quiet "\$svc" 2>/dev/null; then
        echo "  ✔ \$svc: activo"
    else
        echo "  ⚠ \$svc: inactivo o no instalado"
    fi
done
echo "[SERVER] Respaldo de seguridad previo guardado en: \$PRE_BK"
EOF_REMOTE

echo "▶ Subiendo respaldo a ${SERVER_USER}@${SERVER_HOST}..."
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$BACKUP_FILE" "${SERVER_USER}@${SERVER_HOST}:${REMOTE_BUNDLE}"
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$TMP_SH" "${SERVER_USER}@${SERVER_HOST}:${REMOTE_SH}"

echo "▶ Ejecutando restauración en el servidor (pedirá contraseña sudo)..."
ssh -t -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${SERVER_USER}@${SERVER_HOST}" "sudo bash '${REMOTE_SH}'"

echo ""
printf '%s✔ Restauración finalizada.%s\n' "$C_GREEN" "$C_RST"
