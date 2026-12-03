#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ==============================================================================
# AULA LIBRE — ORQUESTADOR PRINCIPAL DE EQUIPOS DEL LABORATORIO
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
FILES_DIR="${SCRIPT_DIR}/files"

# Valores por defecto genéricos (se sobreescriben al cargar aula.conf)
SCHOOL_NAME="${SCHOOL_NAME:-Laboratorio de Informática}"
LAB_SUBTITLE="${LAB_SUBTITLE:-Laboratorio de Tecnología e Informática}"
DOMAIN="${DOMAIN:-aula.colegio.local}"
REALM="${REALM:-}"
DC_HOSTNAME="${DC_HOSTNAME:-dc01}"
DC_FQDN="${DC_FQDN:-}"
SERVER_IP="${SERVER_IP:-192.168.10.10}"
API_PORT="${API_PORT:-8765}"
SERVER_URL="${SERVER_URL:-}"
HOST_PREFIX="${HOST_PREFIX:-LAB-}"
EQUIPOS_TOTAL="${EQUIPOS_TOTAL:-25}"
USUARIO="${USUARIO:-estudiante}"
TIMEZONE="${TIMEZONE:-America/Bogota}"
KEYMAP_CONSOLE="${KEYMAP_CONSOLE:-la-latin1}"
KEYMAP_X11="${KEYMAP_X11:-latam}"
LOCALE="${LOCALE:-es_CO.UTF-8}"
SDDM_THEME_ID="${SDDM_THEME_ID:-aula-libre}"
AGENTE_VER="${AGENTE_VER:-2.5-gpo}"

if [ -r "${SCRIPT_DIR}/aula.conf" ]; then
    # shellcheck source=/dev/null
    source "${SCRIPT_DIR}/aula.conf"
else
    echo "AVISO: no existe '${SCRIPT_DIR}/aula.conf'. Usando valores genéricos por defecto." >&2
    echo "       Copia 'aula.conf.example' a 'aula.conf' para configurar tu institución." >&2
fi

DOMAIN="${DOMAIN,,}"
REALM="${REALM:-${DOMAIN^^}}"
DC_FQDN="${DC_FQDN:-${DC_HOSTNAME}.${DOMAIN}}"
SERVER_URL="${SERVER_URL:-http://${SERVER_IP}:${API_PORT}}"
SSH_USER="${SSH_USER:-$USUARIO}"

export SCHOOL_NAME LAB_SUBTITLE DOMAIN REALM DC_HOSTNAME DC_FQDN \
       SERVER_IP API_PORT SERVER_URL HOST_PREFIX EQUIPOS_TOTAL \
       USUARIO SSH_USER TIMEZONE KEYMAP_CONSOLE KEYMAP_X11 LOCALE \
       SDDM_THEME_ID AGENTE_VER

for mod in \
    "00-config-ui.sh" \
    "01-base-sddm.sh" \
    "02-gpo-kde.sh" \
    "03-vigia.sh" \
    "04-gpo-ad.sh" \
    "05-ssh-runner.sh"
do
    # shellcheck source=/dev/null
    source "${LIB_DIR}/${mod}"
done

check_deps

if ! command -v gum >/dev/null 2>&1; then
    echo "Instalando gum..."
    sudo pacman -S --noconfirm gum
fi

gum style \
    --border rounded \
    --margin "1 2" \
    --padding "1 3" \
    --border-foreground 212 \
    "CONSOLA DE ADMINISTRACIÓN — ${SCHOOL_NAME}" \
    "Usa ↑/↓ para moverte • Espacio o x para marcar • Enter para confirmar"

ACCIONES=$(gum choose --no-limit --cursor-prefix "[ ] " --selected-prefix "[✓] " \
    "1. Aplicar configuración base del laboratorio" \
    "2. Aplicar políticas KDE (GPO) a usuarios de dominio" \
    "3. Instalar monitor de pantallas en vivo (Aula Vigía)" \
    "7. Sincronizar GPO AD e inventario (Cockpit)" \
    "4. Actualizar paquetes del sistema (pacman -Syu)" \
    "5. Reiniciar equipos seleccionados" \
    "6. Apagar equipos seleccionados" || true)

if [ -z "$ACCIONES" ]; then
    gum style --foreground 196 "No seleccionaste ninguna tarea. Saliendo."
    exit 1
fi

LISTA_EQUIPOS=()
for i in $(seq -w 1 "$EQUIPOS_TOTAL"); do
    LISTA_EQUIPOS+=("${HOST_PREFIX}${i}")
done

LAST_EQ=$(printf '%02d' "$EQUIPOS_TOTAL")
OBJETIVOS_RAW=$(gum choose --no-limit --cursor-prefix "[ ] " --selected-prefix "[✓] " \
    "TODOS (${HOST_PREFIX}01 a ${HOST_PREFIX}${LAST_EQ})" \
    "${LISTA_EQUIPOS[@]}" || true)

if [ -z "$OBJETIVOS_RAW" ]; then
    gum style --foreground 196 "No seleccionaste ningún equipo. Saliendo."
    exit 1
fi

if grep -q "^TODOS " <<< "$OBJETIVOS_RAW"; then
    OBJETIVOS=("${LISTA_EQUIPOS[@]}")
else
    mapfile -t OBJETIVOS <<< "$OBJETIVOS_RAW"
fi

RESUMEN_TAREAS=$(sed 's/^/  /' <<< "$ACCIONES")
gum style --border normal --padding "0 2" --border-foreground 63 \
    "Servidor: ${SERVER_URL} (${DOMAIN})" \
    "Tareas elegidas:" \
    "$RESUMEN_TAREAS" \
    "" \
    "Equipos destino (${#OBJETIVOS[@]}): ${OBJETIVOS[*]}"

if ! gum confirm "¿Confirmas ejecutar estas tareas en los equipos seleccionados?"; then
    gum style --foreground 214 "Operación cancelada."
    exit 0
fi

printf "Contraseña de '%s' (una sola vez): " "$SSH_USER"
IFS= read -rs CLAVE_COMUN
echo ""
if [ -z "$CLAVE_COMUN" ]; then
    echo "Contraseña vacía. Cancelado."
    exit 1
fi

TMP_BASE="/dev/shm"
[ -d "$TMP_BASE" ] && [ -w "$TMP_BASE" ] || TMP_BASE="/tmp"
SCRIPT_FINAL=$(mktemp "${TMP_BASE}/aula_script.XXXXXX")
chmod 0700 "$SCRIPT_FINAL"
trap 'rm -f "$SCRIPT_FINAL"; unset CLAVE_COMUN' EXIT INT TERM

# Inyectar configuración general de forma segura al inicio del script remoto
{
    printf '#!/usr/bin/env bash\n'
    printf 'export SCHOOL_NAME=%q\n' "$SCHOOL_NAME"
    printf 'export LAB_SUBTITLE=%q\n' "$LAB_SUBTITLE"
    printf 'export DOMAIN=%q\n' "$DOMAIN"
    printf 'export REALM=%q\n' "$REALM"
    printf 'export DC_HOSTNAME=%q\n' "$DC_HOSTNAME"
    printf 'export DC_FQDN=%q\n' "$DC_FQDN"
    printf 'export SERVER_IP=%q\n' "$SERVER_IP"
    printf 'export SERVER_URL=%q\n' "$SERVER_URL"
    printf 'export HOST_PREFIX=%q\n' "$HOST_PREFIX"
    printf 'export TIMEZONE=%q\n' "$TIMEZONE"
    printf 'export KEYMAP_CONSOLE=%q\n' "$KEYMAP_CONSOLE"
    printf 'export KEYMAP_X11=%q\n' "$KEYMAP_X11"
    printf 'export LOCALE=%q\n' "$LOCALE"
    printf 'export SDDM_THEME_ID=%q\n' "$SDDM_THEME_ID"
    printf 'export AGENTE_VER=%q\n' "$AGENTE_VER"
} > "$SCRIPT_FINAL"

while IFS= read -r linea; do
    case "$linea" in
        1.*) payload_base >> "$SCRIPT_FINAL" ;;
        2.*) payload_gpo >> "$SCRIPT_FINAL" ;;
        3.*) payload_vigia >> "$SCRIPT_FINAL" ;;
        7.*) payload_gpo_ad >> "$SCRIPT_FINAL" ;;
        4.*) echo 'echo "Actualizando sistema..."; pacman -Syu --noconfirm' >> "$SCRIPT_FINAL" ;;
        5.*) echo 'echo "Reiniciando equipo..."; nohup reboot >/dev/null 2>&1 &' >> "$SCRIPT_FINAL" ;;
        6.*) echo 'echo "Apagando equipo..."; nohup poweroff >/dev/null 2>&1 &' >> "$SCRIPT_FINAL" ;;
    esac
done <<< "$ACCIONES"

EXITOSOS=()
FALLIDOS=()

for EQ in "${OBJETIVOS[@]}"; do
    if getent hosts "$EQ" >/dev/null 2>&1; then
        TARGET_HOST="$EQ"
    else
        TARGET_HOST="$(echo "$EQ" | tr '[:upper:]' '[:lower:]').local"
    fi

    echo ""
    if run_on_host "$TARGET_HOST" "$SCRIPT_FINAL" "$CLAVE_COMUN" "$ACCIONES" "$FILES_DIR"; then
        EXITOSOS+=("$EQ")
    else
        FALLIDOS+=("$EQ")
    fi
done

gum style --border rounded --padding "1 3" --border-foreground 46 \
    "RESUMEN DE EJECUCIÓN" \
    "✔ Completados (${#EXITOSOS[@]}/${#OBJETIVOS[@]}): ${EXITOSOS[*]:-Ninguno}" \
    "✘ Fallidos (${#FALLIDOS[@]}/${#OBJETIVOS[@]}): ${FALLIDOS[*]:-Ninguno}"
