#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# ORQUESTADOR PRINCIPAL AULA INEMMAC
# ==============================================================================

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
FILES_DIR="${SCRIPT_DIR}/files"

USUARIO="${USUARIO:-estudiante}"
EQUIPOS_TOTAL="${EQUIPOS_TOTAL:-25}"
SERVER_URL="${SERVER_URL:-http://192.168.0.10:8765}"
AGENTE_VER="${AGENTE_VER:-2.4-gpo}"

[ -r "${SCRIPT_DIR}/aula.conf" ] && source "${SCRIPT_DIR}/aula.conf"

export SSH_USER="${SSH_USER:-$USUARIO}"
export SERVER_URL AGENTE_VER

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
    "CONSOLA DE ADMINISTRACIÓN DEL LABORATORIO (INEM MAC)" \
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
    LISTA_EQUIPOS+=("ARCH-$i")
done

OBJETIVOS_RAW=$(gum choose --no-limit --cursor-prefix "[ ] " --selected-prefix "[✓] " \
    "TODOS (ARCH-01 a ARCH-${EQUIPOS_TOTAL})" \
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
