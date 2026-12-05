#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ==============================================================================
# DESPLIEGUE SEGURO DE ACTUALIZACIONES AL SERVIDOR (Aula Vigía + Cockpit GPO)
# - Lee SERVER_IP y DC_SSH_USER desde aula.conf (si existe)
# - Toma las plantillas limpias desde server-installer/templates/
# - Crea respaldo automático en el servidor (/root/backup-aula-vigia-*.tar.gz)
# - Ajusta permisos root:root y reinicia aula-vigia.service + cockpit.service
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
[ -r "${SCRIPT_DIR}/aula.conf" ] && source "${SCRIPT_DIR}/aula.conf"

SRC_TPL="${SCRIPT_DIR}/server-installer/templates"
SERVER_HOST="${DC01_HOST:-${SERVER_IP:-192.168.10.10}}"
SERVER_USER="${DC01_USER:-${DC_SSH_USER:-admin}}"

REQUIRED_TPLS=(
    "vigia-server.py"
    "cockpit/aula-vigia/index.html"
    "cockpit/aula-vigia/style.css"
    "cockpit/aula-vigia/app.js"
    "cockpit/aula-vigia/poweroff-auth.py"
    "cockpit/aula-gpo/index.html"
    "cockpit/aula-gpo/style.css"
    "cockpit/aula-gpo/app.js"
    "cockpit/aula-gpo/backend.py"
    "cockpit/aula-ad/index.html"
    "cockpit/aula-ad/style.css"
    "cockpit/aula-ad/app.js"
    "cockpit/aula-ad/manifest.json"
    "cockpit/aula-ad/backend.py"
    "cockpit/aula-wifi-tls/index.html"
    "cockpit/aula-wifi-tls/style.css"
    "cockpit/aula-wifi-tls/app.js"
    "cockpit/aula-wifi-tls/manifest.json"
    "cockpit/aula-wifi-tls/backend.py"
)

for f in "${REQUIRED_TPLS[@]}"; do
    if [ ! -f "${SRC_TPL}/${f}" ]; then
        echo "ERROR: falta archivo fuente: ${SRC_TPL}/${f}" >&2
        exit 1
    fi
done

echo "============================================================"
echo "  DESPLIEGUE AL SERVIDOR (${SERVER_USER}@${SERVER_HOST})"
echo "============================================================"
echo "Se respaldarán primero los archivos actuales en el servidor y luego"
echo "se instalarán ${#REQUIRED_TPLS[@]} archivos actualizados (Vigía + Cockpit GPO)."
echo ""
read -r -p "¿Continuar con el despliegue en ${SERVER_USER}@${SERVER_HOST}? [s/N]: " RESP
case "$RESP" in
    s|S|si|SI|sí|SÍ|y|Y) ;;
    *) echo "Operación cancelada."; exit 0 ;;
esac

STAGE=$(mktemp -d /tmp/aula_srv_stage.XXXXXX)
TMP_TAR=$(mktemp /tmp/aula_srv_update.XXXXXX.tar.gz)
TMP_SH=$(mktemp /tmp/aula_srv_install.XXXXXX.sh)
REMOTE_TAR="/tmp/aula_srv_update_$$.tar.gz"
REMOTE_SH="/tmp/aula_srv_install_$$.sh"
trap 'rm -rf "$STAGE" "$TMP_TAR" "$TMP_SH"' EXIT

mkdir -p \
    "${STAGE}/opt/aula-libre/server" \
    "${STAGE}/usr/share/cockpit/aula-vigia" \
    "${STAGE}/usr/share/cockpit/aula-gpo" \
    "${STAGE}/usr/share/cockpit/aula-ad" \
    "${STAGE}/usr/share/cockpit/aula-wifi-tls"

cp "${SRC_TPL}/vigia-server.py" "${STAGE}/opt/aula-libre/server/"
cp "${SRC_TPL}/cockpit/aula-vigia/"{index.html,style.css,app.js,poweroff-auth.py} "${STAGE}/usr/share/cockpit/aula-vigia/"
cp "${SRC_TPL}/cockpit/aula-gpo/"{index.html,style.css,app.js,backend.py} "${STAGE}/usr/share/cockpit/aula-gpo/"
cp "${SRC_TPL}/cockpit/aula-ad/"{index.html,style.css,app.js,manifest.json,backend.py} "${STAGE}/usr/share/cockpit/aula-ad/"
cp "${SRC_TPL}/cockpit/aula-wifi-tls/"{index.html,style.css,app.js,manifest.json,backend.py} "${STAGE}/usr/share/cockpit/aula-wifi-tls/"

cat <<EOF_REMOTE > "$TMP_SH"
#!/usr/bin/env bash
set -euo pipefail
trap 'rm -f "${REMOTE_TAR}" "${REMOTE_SH}"' EXIT

TS=\$(date +%Y%m%d-%H%M%S)
BK="/root/backup-aula-vigia-\${TS}.tar.gz"

echo "[SERVER] Creando respaldo en \$BK..."
tar -czf "\$BK" --ignore-failed-read \
    /opt/aula-libre/server/vigia-server.py \
    /usr/share/cockpit/aula-vigia \
    /usr/share/cockpit/aula-gpo \
    /usr/local/share/cockpit/aula-vigia \
    /usr/local/share/cockpit/aula-gpo 2>/dev/null || true

echo "[SERVER] Limpiando copias antiguas en /usr/local/share/cockpit..."
rm -rf /usr/local/share/cockpit/aula-vigia /usr/local/share/cockpit/aula-gpo /usr/local/share/cockpit/aula-ad

echo "[SERVER] Instalando archivos actualizados..."
if command -v freeradius >/dev/null 2>&1; then
    tar -C / --no-same-owner -xzf "${REMOTE_TAR}"
    chown -R root:root /usr/share/cockpit/aula-wifi-tls
    chmod 0644 /usr/share/cockpit/aula-wifi-tls/{index.html,style.css,app.js,manifest.json}
    chmod 0755 /usr/share/cockpit/aula-wifi-tls/backend.py
else
    tar -C / --no-same-owner --exclude='usr/share/cockpit/aula-wifi-tls*' -xzf "${REMOTE_TAR}"
fi

chown root:root \
    /opt/aula-libre/server/vigia-server.py \
    /usr/share/cockpit/aula-vigia/index.html \
    /usr/share/cockpit/aula-vigia/style.css \
    /usr/share/cockpit/aula-vigia/app.js \
    /usr/share/cockpit/aula-vigia/poweroff-auth.py \
    /usr/share/cockpit/aula-gpo/index.html \
    /usr/share/cockpit/aula-gpo/style.css \
    /usr/share/cockpit/aula-gpo/app.js \
    /usr/share/cockpit/aula-gpo/backend.py \
    /usr/share/cockpit/aula-ad/index.html \
    /usr/share/cockpit/aula-ad/style.css \
    /usr/share/cockpit/aula-ad/app.js \
    /usr/share/cockpit/aula-ad/manifest.json \
    /usr/share/cockpit/aula-ad/backend.py

chmod 0755 \
    /opt/aula-libre/server/vigia-server.py \
    /usr/share/cockpit/aula-vigia/poweroff-auth.py \
    /usr/share/cockpit/aula-gpo/backend.py \
    /usr/share/cockpit/aula-ad/backend.py

chmod 0644 \
    /usr/share/cockpit/aula-vigia/index.html \
    /usr/share/cockpit/aula-vigia/style.css \
    /usr/share/cockpit/aula-vigia/app.js \
    /usr/share/cockpit/aula-gpo/index.html \
    /usr/share/cockpit/aula-gpo/style.css \
    /usr/share/cockpit/aula-gpo/app.js \
    /usr/share/cockpit/aula-ad/index.html \
    /usr/share/cockpit/aula-ad/style.css \
    /usr/share/cockpit/aula-ad/app.js \
    /usr/share/cockpit/aula-ad/manifest.json

echo "[SERVER] Reiniciando aula-vigia.service..."
systemctl restart aula-vigia.service
systemctl is-active --quiet aula-vigia.service && echo "[SERVER] ✔ aula-vigia.service activo y corriendo."
systemctl try-restart cockpit.service 2>/dev/null || true
echo "[SERVER] ✔ Respaldo guardado en: \$BK"
echo "[SERVER] (Para revertir: sudo tar -C / -xzf \$BK && sudo systemctl restart aula-vigia.service)"
EOF_REMOTE

echo "▶ Empaquetando archivos actualizados..."
tar -C "$STAGE" -czf "$TMP_TAR" opt usr

echo "▶ Subiendo paquete a ${SERVER_USER}@${SERVER_HOST}..."
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$TMP_TAR" "${SERVER_USER}@${SERVER_HOST}:${REMOTE_TAR}"
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$TMP_SH" "${SERVER_USER}@${SERVER_HOST}:${REMOTE_SH}"

echo "▶ Instalando y reiniciando en el servidor (te pedirá contraseña sudo)..."
ssh -t -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${SERVER_USER}@${SERVER_HOST}" "sudo bash '${REMOTE_SH}'"

echo ""
echo "✔ Despliegue completado. Recarga Cockpit con Ctrl+Shift+R para ver los cambios."
