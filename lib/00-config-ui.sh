#!/usr/bin/env bash
# Módulo 00: Configuración, menú de selección (OBJETIVOS / ACCIONES) y captura de clave común

CONFIG_FILE="${SCRIPT_DIR}/aula.conf"
if [ -f "$CONFIG_FILE" ]; then
    # shellcheck source=/dev/null
    source "$CONFIG_FILE"
fi

SERVER_IP="${SERVER_IP:-192.168.0.10}"
USUARIO="${USUARIO:-estudiante}"
EQUIPOS_TOTAL="${EQUIPOS_TOTAL:-25}"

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
    "6. Apagar equipos seleccionados")

if [ -z "$ACCIONES" ]; then
    gum style --foreground 196 "No seleccionaste ninguna tarea. Saliendo."
    return 1 2>/dev/null || exit 1
fi

LISTA_EQUIPOS=()
for i in $(seq -w 1 "$EQUIPOS_TOTAL"); do
    LISTA_EQUIPOS+=("ARCH-$i")
done

OBJETIVOS_RAW=$(gum choose --no-limit --cursor-prefix "[ ] " --selected-prefix "[✓] " \
    "TODOS (ARCH-01 a ARCH-${EQUIPOS_TOTAL})" \
    "${LISTA_EQUIPOS[@]}")

if [ -z "$OBJETIVOS_RAW" ]; then
    gum style --foreground 196 "No seleccionaste ningún equipo. Saliendo."
    return 1 2>/dev/null || exit 1
fi

if grep -q "^TODOS " <<< "$OBJETIVOS_RAW"; then
    OBJETIVOS=("${LISTA_EQUIPOS[@]}")
else
    mapfile -t OBJETIVOS <<< "$OBJETIVOS_RAW"
fi

RESUMEN_TAREAS=$(sed 's/^/ /' <<< "$ACCIONES")
gum style --border normal --padding "0 2" --border-foreground 63 \
    "Tareas elegidas:" \
    "$RESUMEN_TAREAS" \
    "" \
    "Equipos destino (${#OBJETIVOS[@]}): ${OBJETIVOS[*]}"

if ! gum confirm "¿Confirmas ejecutar estas tareas en los equipos seleccionados?"; then
    gum style --foreground 214 "Operación cancelada."
    return 1 2>/dev/null || exit 1
fi
