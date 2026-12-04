#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ==============================================================================
# AULA LIBRE — DESPLEGADOR WI-FI 802.1X EAP-TLS (CERTIFICADOS POR EQUIPO)
# - Aislado de ../aula.sh (comparte ../aula.conf y clave SSH ~/.ssh/aula_libre_ed25519)
# - Obtiene (o emite automáticamente en el servidor) ca.pem + <EQUIPO>.crt/.key
# - Configura NetworkManager con EAP-TLS disponible desde SDDM (sin interface-name fijo)
# - Incluye AUTO-ROLLBACK: si el portátil no logra ping al servidor por TLS en 20s,
#   restaura automáticamente la conexión PEAP anterior para jamás perder red.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
[ -r "${REPO_ROOT}/aula.conf" ] && source "${REPO_ROOT}/aula.conf"

SCHOOL_NAME="${SCHOOL_NAME:-Laboratorio de Informática}"
SERVER_IP="${SERVER_IP:-192.168.10.10}"
DC_SSH_USER="${DC_SSH_USER:-admin}"
HOST_PREFIX="${HOST_PREFIX:-LAB-}"
EQUIPOS_TOTAL="${EQUIPOS_TOTAL:-25}"
USUARIO="${USUARIO:-estudiante}"
SSH_USER="${SSH_USER:-$USUARIO}"
SSH_KEY_FILE="${SSH_KEY_FILE:-$HOME/.ssh/aula_libre_ed25519}"

for cmd in ssh scp gum; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: falta '$cmd' en tu equipo de administración." >&2
        exit 1
    fi
done

gum style \
    --border rounded \
    --margin "1 2" \
    --padding "1 3" \
    --border-foreground 45 \
    "WI-FI 802.1X EAP-TLS (CERTIFICADOS) — ${SCHOOL_NAME}" \
    "Migra equipos de usuario/clave compartida a certificado individual (con auto-rollback)"

SSID=$(gum input --placeholder "Ej: aula_wifi_5G" --prompt "Nombre exacto del SSID Wi-Fi: ")
SSID=$(printf '%s' "$SSID" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
if [ -z "$SSID" ]; then
    echo "SSID vacío. Cancelado."
    exit 1
fi

LISTA_EQUIPOS=()
for i in $(seq -w 1 "$EQUIPOS_TOTAL"); do
    LISTA_EQUIPOS+=("${HOST_PREFIX}${i}")
done
LAST_EQ=$(printf '%02d' "$EQUIPOS_TOTAL")

OBJETIVOS_RAW=$(gum choose --no-limit --cursor-prefix "[ ] " --selected-prefix "[✓] " \
    "+ Ingresar IP o hostname manual (ej. arch-26)" \
    "TODOS (${HOST_PREFIX}01 a ${HOST_PREFIX}${LAST_EQ})" \
    "${LISTA_EQUIPOS[@]}" || true)

if [ -z "$OBJETIVOS_RAW" ]; then
    echo "No seleccionaste ningún equipo. Saliendo."
    exit 1
fi

OBJETIVOS=()
if grep -q "^+ Ingresar IP" <<< "$OBJETIVOS_RAW"; then
    MANUAL_HOST=$(gum input --placeholder "Ej: arch-26 o 192.168.10.55" --prompt "Equipo destino: ")
    MANUAL_HOST=$(printf '%s' "$MANUAL_HOST" | tr -d '[:space:]')
    [ -z "$MANUAL_HOST" ] && { echo "Host vacío."; exit 1; }
    MANUAL_USER=$(gum input --placeholder "${SSH_USER} (Enter = ${SSH_USER})" --prompt "Usuario SSH con sudo [${SSH_USER}]: ")
    [ -n "$MANUAL_USER" ] && SSH_USER="$MANUAL_USER"
    OBJETIVOS+=("$MANUAL_HOST")
elif grep -q "^TODOS " <<< "$OBJETIVOS_RAW"; then
    OBJETIVOS=("${LISTA_EQUIPOS[@]}")
else
    mapfile -t OBJETIVOS <<< "$OBJETIVOS_RAW"
fi

REMOVE_OLD="0"
if gum confirm "¿Eliminar el perfil Wi-Fi PEAP anterior tras verificar conexión exitosa por EAP-TLS?"; then
    REMOVE_OLD="1"
fi

gum style --border normal --padding "0 2" --border-foreground 45 \
    "Servidor FreeRADIUS/PKI: ${DC_SSH_USER}@${SERVER_IP}" \
    "SSID Wi-Fi:              ${SSID}" \
    "Equipos destino (${#OBJETIVOS[@]}):  ${OBJETIVOS[*]}" \
    "Borrar perfil PEAP tras éxito: $([ "$REMOVE_OLD" = "1" ] && echo "SÍ (solo si ping al servidor pasa)" || echo "NO (conservar respaldo)")"

if ! gum confirm "¿Continuar con el despliegue de certificados EAP-TLS?"; then
    echo "Cancelado."
    exit 0
fi

# 1. Preparar y descargar certificados desde la PKI de FreeRADIUS en el servidor (en RAM /dev/shm)
TMP_BASE="/dev/shm"
[ -d "$TMP_BASE" ] && [ -w "$TMP_BASE" ] || TMP_BASE="/tmp"
LOCAL_STAGE=$(mktemp -d "${TMP_BASE}/aula_tls_stage.XXXXXX")
chmod 0700 "$LOCAL_STAGE"
trap 'rm -rf "$LOCAL_STAGE"; unset CLAVE_COMUN' EXIT INT TERM

CN_LIST=()
for eq in "${OBJETIVOS[@]}"; do
    cn="${eq%%.*}"
    CN_LIST+=("${cn^^}")
done

REM_BUNDLE="/tmp/aula_tls_bundle_$$.tar.gz"
REM_PACK="/tmp/aula_tls_pack_$$.sh"
LOCAL_PACK="${LOCAL_STAGE}/pack.sh"

cat << EOF_PACK > "$LOCAL_PACK"
#!/usr/bin/env bash
set -euo pipefail
PKI="/etc/freeradius/3.0/certs/aula-pki"
BACKEND="/usr/share/cockpit/aula-wifi-tls/backend.py"
if [ ! -f "\$PKI/ca.pem" ]; then
    echo "ERROR: La PKI no está inicializada en \$PKI. Entra primero a Cockpit -> Wi-Fi 802.1X y pulsa 'Inicializar PKI completa'." >&2
    exit 1
fi
STAGE="/tmp/aula_tls_srv_$$"
rm -rf "\$STAGE" && mkdir -p "\$STAGE"
trap 'rm -rf "\$STAGE" "${REM_PACK}"' EXIT
cp -f "\$PKI/ca.pem" "\$STAGE/ca.pem"
for cn in ${CN_LIST[*]}; do
    if [ ! -f "\$PKI/issued/\${cn}.crt" ] || [ ! -f "\$PKI/issued/\${cn}.key" ]; then
        echo "[SERVER] Emitiendo certificado nuevo (10 años) para \${cn}..."
        python3 "\$BACKEND" issue "{\"cn\":\"\${cn}\",\"days\":3650}" >/dev/null
    fi
    cp -f "\$PKI/issued/\${cn}.crt" "\$STAGE/\${cn}.crt"
    cp -f "\$PKI/issued/\${cn}.key" "\$STAGE/\${cn}.key"
done
tar -czf "${REM_BUNDLE}" -C "\$STAGE" .
chown "${DC_SSH_USER}:${DC_SSH_USER}" "${REM_BUNDLE}"
chmod 0600 "${REM_BUNDLE}"
EOF_PACK

echo ""
echo "▶ Conectando al servidor ${DC_SSH_USER}@${SERVER_IP} para empaquetar certificados..."
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "$LOCAL_PACK" "${DC_SSH_USER}@${SERVER_IP}:${REM_PACK}"
ssh -t -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${DC_SSH_USER}@${SERVER_IP}" "sudo bash '${REM_PACK}'"
scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${DC_SSH_USER}@${SERVER_IP}:${REM_BUNDLE}" "${LOCAL_STAGE}/bundle.tar.gz"
ssh -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
    "${DC_SSH_USER}@${SERVER_IP}" "rm -f '${REM_BUNDLE}'" >/dev/null 2>&1 || true

mkdir -p "${LOCAL_STAGE}/certs"
tar -xzf "${LOCAL_STAGE}/bundle.tar.gz" -C "${LOCAL_STAGE}/certs"
echo "✔ Certificados descargados en memoria RAM temporal (${#CN_LIST[@]} equipo(s))."

# 2. Pedir contraseña sudo de los equipos clientes
echo ""
printf "Contraseña de '%s' en los equipos clientes: " "$SSH_USER"
IFS= read -rs CLAVE_COMUN
echo ""
[ -z "$CLAVE_COMUN" ] && { echo "Contraseña vacía. Cancelado."; exit 1; }

SSH_OPTS=(-o ConnectTimeout=6 -o StrictHostKeyChecking=accept-new)
[ -r "$SSH_KEY_FILE" ] && SSH_OPTS+=(-i "$SSH_KEY_FILE" -o PreferredAuthentications=publickey,password)

run_auth() {
    if command -v sshpass >/dev/null 2>&1; then
        SSHPASS="$CLAVE_COMUN" sshpass -e "$@"
    else
        "$@"
    fi
}

EXITOSOS=()
FALLIDOS=()

for eq in "${OBJETIVOS[@]}"; do
    cn="${eq%%.*}"
    cn="${cn^^}"
    if getent hosts "$eq" >/dev/null 2>&1 || [[ "$eq" == *.* ]]; then
        target_host="$eq"
    else
        target_host="$(echo "$eq" | tr '[:upper:]' '[:lower:]').local"
    fi

    echo ""
    echo "▶ [${cn}] Instalando certificados EAP-TLS en ${target_host}..."
    if ! run_auth scp "${SSH_OPTS[@]}" \
        "${LOCAL_STAGE}/certs/ca.pem" \
        "${LOCAL_STAGE}/certs/${cn}.crt" \
        "${LOCAL_STAGE}/certs/${cn}.key" \
        "${SSH_USER}@${target_host}:/tmp/"; then
        echo "✘ [${cn}] Falló copia SCP hacia ${target_host}." >&2
        FALLIDOS+=("$cn")
        continue
    fi

    REMOTE_SCRIPT="${LOCAL_STAGE}/apply_${cn}.sh"
    cat << EOF_CLIENT > "$REMOTE_SCRIPT"
#!/usr/bin/env bash
set -euo pipefail
CN="${cn}"
SSID="${SSID}"
SERVER_IP="${SERVER_IP}"
REMOVE_OLD="${REMOVE_OLD}"
CERT_DIR="/etc/NetworkManager/certs"

mkdir -p "\$CERT_DIR"
chmod 0755 "\$CERT_DIR"
install -m 0644 -o root -g root /tmp/ca.pem "\$CERT_DIR/aula-ca.pem"
install -m 0644 -o root -g root "/tmp/\${CN}.crt" "\$CERT_DIR/\${CN}.crt"
install -m 0600 -o root -g root "/tmp/\${CN}.key" "\$CERT_DIR/\${CN}.key"
rm -f /tmp/ca.pem "/tmp/\${CN}.crt" "/tmp/\${CN}.key"

if command -v restorecon >/dev/null 2>&1; then
    restorecon -RF "\$CERT_DIR" 2>/dev/null || true
fi

# Detectar perfiles previos para este mismo SSID (respaldo en caso de rollback)
OLD_CON=\$(nmcli -t -f NAME,TYPE con show | awk -F: '\$2=="802-11-wireless" {print \$1}' | while read -r n; do
    s=\$(nmcli -g 802-11-wireless.ssid con show "\$n" 2>/dev/null || true)
    if [ "\$s" = "\$SSID" ] && [ "\$n" != "\${SSID}-TLS" ]; then
        echo "\$n"
        break
    fi
done || true)

[ -n "\$OLD_CON" ] && nmcli con mod "\$OLD_CON" connection.autoconnect-priority 0 2>/dev/null || true
nmcli con delete "\${SSID}-TLS" >/dev/null 2>&1 || true

# Crear conexión EAP-TLS disponible para TODOS los usuarios desde SDDM (sin interface-name fijo)
nmcli con add type wifi con-name "\${SSID}-TLS" ssid "\$SSID" \
    autoconnect yes \
    connection.autoconnect-priority 20 \
    connection.permissions "" \
    wifi-sec.key-mgmt wpa-eap \
    802-1x.eap tls \
    802-1x.identity "\$CN" \
    802-1x.ca-cert "\$CERT_DIR/aula-ca.pem" \
    802-1x.client-cert "\$CERT_DIR/\${CN}.crt" \
    802-1x.private-key "\$CERT_DIR/\${CN}.key" >/dev/null

# Cambio seguro en segundo plano con auto-rollback si no responde el servidor en 20s
cat << 'EOF_SW' > /tmp/aula_wifi_switch.sh
#!/usr/bin/env bash
SSID="\$1"; OLD_CON="\$2"; SERVER_IP="\$3"; REMOVE_OLD="\$4"
sleep 2
nmcli con up "\${SSID}-TLS" >/dev/null 2>&1 || true
OK=0
for _i in 1 2 3 4 5 6 7 8 9 10; do
    if ping -c 1 -W 2 "\$SERVER_IP" >/dev/null 2>&1; then
        OK=1
        break
    fi
    sleep 2
done
if [ "\$OK" = "1" ]; then
    logger "[aula-wifi-tls] ✔ Conectado a \${SSID}-TLS y ping a \${SERVER_IP} verificado."
    if [ "\$REMOVE_OLD" = "1" ] && [ -n "\$OLD_CON" ]; then
        nmcli con delete "\$OLD_CON" >/dev/null 2>&1 || true
        logger "[aula-wifi-tls] Perfil PEAP anterior '\$OLD_CON' eliminado."
    fi
else
    logger "[aula-wifi-tls] ⚠ Falló conexión EAP-TLS; aplicando AUTO-ROLLBACK a '\$OLD_CON'."
    nmcli con delete "\${SSID}-TLS" >/dev/null 2>&1 || true
    if [ -n "\$OLD_CON" ]; then
        nmcli con mod "\$OLD_CON" connection.autoconnect-priority 10 >/dev/null 2>&1 || true
        nmcli con up "\$OLD_CON" >/dev/null 2>&1 || true
    fi
fi
rm -f /tmp/aula_wifi_switch.sh
EOF_SW
chmod 0700 /tmp/aula_wifi_switch.sh
nohup /tmp/aula_wifi_switch.sh "\$SSID" "\$OLD_CON" "\$SERVER_IP" "\$REMOVE_OLD" >/dev/null 2>&1 </dev/null &
echo "[\$CN] ✔ Certificados instalados y cambio a '\${SSID}-TLS' lanzado (con auto-rollback de 20s)."
EOF_CLIENT

    REM_AP="/tmp/aula_tls_apply_$$.sh"
    run_auth scp "${SSH_OPTS[@]}" "$REMOTE_SCRIPT" "${SSH_USER}@${target_host}:${REM_AP}"
    if printf '%s\n' "$CLAVE_COMUN" | run_auth ssh -T "${SSH_OPTS[@]}" "${SSH_USER}@${target_host}" \
        "IFS= read -r _P; printf '%s\n' \"\$_P\" | sudo -S -p '' -v >/dev/null 2>&1; unset _P; sudo -n bash '${REM_AP}'; rm -f '${REM_AP}'"; then
        EXITOSOS+=("$cn")
    else
        FALLIDOS+=("$cn")
    fi
done

echo ""
gum style --border rounded --padding "1 3" --border-foreground 46 \
    "RESUMEN DESPLIEGUE WI-FI EAP-TLS" \
    "✔ Desplegados (${#EXITOSOS[@]}/${#OBJETIVOS[@]}): ${EXITOSOS[*]:-Ninguno}" \
    "✘ Fallidos (${#FALLIDOS[@]}/${#OBJETIVOS[@]}): ${FALLIDOS[*]:-Ninguno}" \
    "" \
    "Espera ~15 segundos y verifica en el cliente con: nmcli con show --active"
