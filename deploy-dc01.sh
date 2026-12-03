#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# DESPLIEGUE SEGURO DE ACTUALIZACIONES EN DC01 (Aula Vigía + Cockpit GPO)
# - Crea respaldo automático en DC01 antes de sobreescribir (/root/backup-aula-vigia-*.tar.gz)
# - Copia únicamente los 7 archivos actualizados
# - Ajusta permisos root:root y reinicia aula-vigia.service
# ==============================================================================

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SRC_ROOT="${SCRIPT_DIR}/dc01-aula-vigia-gpo"

DC01_HOST="${DC01_HOST:-192.168.0.10}"
DC01_USER="${DC01_USER:-jvelez}"

FILES=(
    "opt/aula-libre/server/vigia-server.py"
    "usr/share/cockpit/aula-vigia/index.html"
    "usr/share/cockpit/aula-vigia/style.css"
    "usr/share/cockpit/aula-vigia/app.js"
    "usr/share/cockpit/aula-vigia/poweroff-auth.py"
    "usr/share/cockpit/aula-gpo/index.html"
    "usr/share/cockpit/aula-gpo/style.css"
    "usr/share/cockpit/aula-gpo/app.js"
    "usr/share/cockpit/aula-gpo/backend.py"
)

for f in "${FILES[@]}"; do
    if [ ! -f "${SRC_ROOT}/${f}" ]; then
        echo "ERROR: falta archivo fuente: ${SRC_ROOT}/${f}" >&2
        exit 1
    fi
done

echo "============================================================"
echo "  DESPLIEGUE AL SERVIDOR DC01 (${DC01_USER}@${DC01_HOST})"
echo "============================================================"
echo "Se respaldarán primero los archivos actuales en DC01 y luego"
echo "se instalarán estos ${#FILES[@]} archivos actualizados:"
for f in "${FILES[@]}"; do
    echo "  - /${f}"
done
echo ""
read -r -p "¿Continuar con el despliegue en ${DC01_USER}@${DC01_HOST}? [s/N]: " RESP
case "$RESP" in
    s|S|si|SI|sí|SÍ|y|Y) ;;
    *) echo "Operación cancelada."; exit 0 ;;
esac

TMP_TAR=$(mktemp /tmp/aula_dc01_update.XXXXXX.tar.gz)
TMP_SH=$(mktemp /tmp/aula_dc01_install.XXXXXX.sh)
REMOTE_TAR="/tmp/aula_dc01_update_$$.tar.gz"
REMOTE_SH="/tmp/aula_dc01_install_$$.sh"
trap 'rm -f "$TMP_TAR" "$TMP_SH"' EXIT

cat <<EOF_REMOTE > "$TMP_SH"
#!/usr/bin/env bash
set -euo pipefail
trap 'rm -f "${REMOTE_TAR}" "${REMOTE_SH}"' EXIT

TS=\$(date +%Y%m%d-%H%M%S)
BK="/root/backup-aula-vigia-\${TS}.tar.gz"

echo "[DC01] Creando respaldo en \$BK..."
tar -czf "\$BK" --ignore-failed-read \
    /opt/aula-libre/server/vigia-server.py \
    /usr/share/cockpit/aula-vigia \
    /usr/share/cockpit/aula-gpo \
    /usr/local/share/cockpit/aula-vigia \
    /usr/local/share/cockpit/aula-gpo 2>/dev/null || true

echo "[DC01] Limpiando copias antiguas en /usr/local/share/cockpit (tienen prioridad sobre /usr/share)..."
rm -rf /usr/local/share/cockpit/aula-vigia /usr/local/share/cockpit/aula-gpo

echo "[DC01] Instalando archivos actualizados..."
tar -C / --no-same-owner -xzf "${REMOTE_TAR}"

chown root:root \
    /opt/aula-libre/server/vigia-server.py \
    /usr/share/cockpit/aula-vigia/index.html \
    /usr/share/cockpit/aula-vigia/style.css \
    /usr/share/cockpit/aula-vigia/app.js \
    /usr/share/cockpit/aula-vigia/poweroff-auth.py \
    /usr/share/cockpit/aula-gpo/index.html \
    /usr/share/cockpit/aula-gpo/style.css \
    /usr/share/cockpit/aula-gpo/app.js \
    /usr/share/cockpit/aula-gpo/backend.py

chmod 0755 \
    /opt/aula-libre/server/vigia-server.py \
    /usr/share/cockpit/aula-vigia/poweroff-auth.py \
    /usr/share/cockpit/aula-gpo/backend.py

chmod 0644 \
    /usr/share/cockpit/aula-vigia/index.html \
    /usr/share/cockpit/aula-vigia/style.css \
    /usr/share/cockpit/aula-vigia/app.js \
    /usr/share/cockpit/aula-gpo/index.html \
    /usr/share/cockpit/aula-gpo/style.css \
    /usr/share/cockpit/aula-gpo/app.js

echo "[DC01] Reiniciando aula-vigia.service..."
systemctl restart aula-vigia.service
systemctl is-active --quiet aula-vigia.service && echo "[DC01] ✔ aula-vigia.service activo y corriendo."
systemctl try-restart cockpit.service 2>/dev/null || true
echo "[DC01] ✔ Respaldo guardado en: \$BK"
echo "[DC01] (Para revertir: sudo tar -C / -xzf \$BK && sudo systemctl restart aula-vigia.service)"
EOF_REMOTE

echo "▶ Empaquetando archivos actualizados..."
tar -C "$SRC_ROOT" -czf "$TMP_TAR" "${FILES[@]}"

echo "▶ Subiendo paquete a ${DC01_USER}@${DC01_HOST}..."
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$TMP_TAR" "${DC01_USER}@${DC01_HOST}:${REMOTE_TAR}"
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$TMP_SH" "${DC01_USER}@${DC01_HOST}:${REMOTE_SH}"

echo "▶ Instalando y reiniciando en DC01 (te pedirá contraseña sudo)..."
ssh -t -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${DC01_USER}@${DC01_HOST}" "sudo bash '${REMOTE_SH}'"

echo ""
echo "✔ Despliegue en DC01 completado. Recarga Cockpit con Ctrl+Shift+R para ver los cambios."
