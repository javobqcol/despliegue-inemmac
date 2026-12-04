#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ==============================================================================
# RESPALDO EXTERNO COMPLETO DEL SERVIDOR AD (Samba AD + DHCP/DDNS + Vigía/GPO + Opcionales)
# Lee SERVER_IP, DC_SSH_USER y DOMAIN desde aula.conf (si existe).
# Descarga un único archivo .tar.gz a ./backups-dc01/ (o DEST_DIR) y limpia el servidor.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[ -r "${SCRIPT_DIR}/aula.conf" ] && source "${SCRIPT_DIR}/aula.conf"

SERVER_HOST="${DC01_HOST:-${SERVER_IP:-192.168.10.10}}"
SERVER_USER="${DC01_USER:-${DC_SSH_USER:-admin}}"
DOMAIN="${DOMAIN:-ad.colegio.lan}"
BASE_DN=$(printf '%s' "$DOMAIN" | awk -F'.' '{for(i=1;i<=NF;i++) printf "%sDC=%s", (i>1?",":""), $i}')
DEST_DIR="${DEST_DIR:-${SCRIPT_DIR}/backups-dc01}"

mkdir -p "$DEST_DIR"
TS=$(date +%Y%m%d-%H%M%S)
REMOTE_BUNDLE="/tmp/aula-server-backup-${TS}.tar.gz"
REMOTE_SH="/tmp/aula-make-backup-${TS}.sh"
LOCAL_BUNDLE="${DEST_DIR}/server-full-backup-${TS}.tar.gz"
TMP_SH=$(mktemp /tmp/aula_bk_script.XXXXXX.sh)
trap 'rm -f "$TMP_SH"' EXIT

cat <<EOF_REMOTE > "$TMP_SH"
#!/usr/bin/env bash
set -euo pipefail

STAGE="/tmp/aula-bk-stage-${TS}"
rm -rf "\$STAGE"
mkdir -p "\$STAGE/samba-ad-offline" "\$STAGE/ldap" "\$STAGE/configs"
trap 'rm -rf "\$STAGE" "${REMOTE_SH}"' EXIT

echo "[SERVER] 1/4 Generando respaldo oficial offline de Samba AD (sam.ldb + SYSVOL)..."
if command -v samba-tool >/dev/null 2>&1; then
    samba-tool domain backup offline --targetdir="\$STAGE/samba-ad-offline"
else
    echo "[SERVER] AVISO: samba-tool no encontrado, omitiendo backup offline de AD."
fi

echo "[SERVER] 2/4 Exportando OU=PoliticasLinux (LDAP: ${BASE_DN})..."
if command -v ldbsearch >/dev/null 2>&1 && [ -f /var/lib/samba/private/sam.ldb ]; then
    ldbsearch -H /var/lib/samba/private/sam.ldb -b "OU=PoliticasLinux,${BASE_DN}" \
        > "\$STAGE/ldap/OU-PoliticasLinux.ldif" 2>/dev/null || true
fi

echo "[SERVER] 3/4 Empaquetando configuraciones (Samba, DHCP/DDNS, Aula Vigía, Cockpit, RADIUS, Pi-hole, Wallpapers)..."
PATHS=(
    /etc/samba/smb.conf
    /etc/krb5.conf
    /etc/dhcp
    /etc/dhcpduser.keytab
    /etc/default/isc-dhcp-server
    /usr/local/bin/dhcp-dyndns.sh
    /opt/aula-libre/aula.conf
    /opt/aula-libre/policies
    /opt/aula-libre/server
    /opt/aula-libre/data/state.json
    /opt/aula-libre/data/macs.json
    /var/lib/aula-libre/inventory
    /etc/aula-vigia
    /etc/systemd/system/aula-vigia.service
    /usr/share/cockpit/aula-vigia
    /usr/share/cockpit/aula-gpo
    /usr/share/cockpit/aula-wifi-tls
    /srv/samba/wallpaper
    /etc/freeradius/3.0
    /etc/pihole/adlists.list
    /etc/pihole/pihole.toml
    /etc/pihole/custom.list
    /etc/pihole/setupVars.conf
    /etc/fstab
)

EXISTING=()
for p in "\${PATHS[@]}"; do
    [ -e "\$p" ] && EXISTING+=("\$p")
done

tar -czf "\$STAGE/configs/system-configs.tar.gz" \
    --exclude='__pycache__' \
    --exclude='*.pyc' \
    --exclude='*.bak' \
    --ignore-failed-read \
    "\${EXISTING[@]}" 2>/dev/null || true

echo "[SERVER] 4/4 Generando archivo final ${REMOTE_BUNDLE}..."
tar -czf "${REMOTE_BUNDLE}" -C "\$STAGE" .
chown "${SERVER_USER}:${SERVER_USER}" "${REMOTE_BUNDLE}"
chmod 0600 "${REMOTE_BUNDLE}"
ls -lh "${REMOTE_BUNDLE}"
EOF_REMOTE

echo "============================================================"
echo "  RESPALDO COMPLETO DEL SERVIDOR (${SERVER_USER}@${SERVER_HOST})"
echo "  Dominio:       ${DOMAIN}"
echo "  Destino local: ${LOCAL_BUNDLE}"
echo "============================================================"

scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$TMP_SH" "${SERVER_USER}@${SERVER_HOST}:${REMOTE_SH}"

ssh -t -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${SERVER_USER}@${SERVER_HOST}" "sudo bash '${REMOTE_SH}'"

echo "▶ Descargando respaldo a tu equipo..."
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${SERVER_USER}@${SERVER_HOST}:${REMOTE_BUNDLE}" "${LOCAL_BUNDLE}"

echo "▶ Limpiando archivo temporal en el servidor..."
ssh -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${SERVER_USER}@${SERVER_HOST}" "rm -f '${REMOTE_BUNDLE}'"

chmod 0600 "${LOCAL_BUNDLE}"
echo ""
echo "✔ Respaldo guardado localmente en:"
ls -lh "${LOCAL_BUNDLE}"
echo "  (Recomendado: copiar este archivo también a una memoria USB externa.)"
