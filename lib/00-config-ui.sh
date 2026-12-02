#!/usr/bin/env bash
# Módulo 00: configuración global, validación de entorno y selección interactiva

SERVER_URL="${SERVER_URL:-http://192.168.0.10:8765}"
AGENTE_VER="${AGENTE_VER:-2.4-gpo}"
[ -r "${SCRIPT_DIR:-.}/aula.conf" ] && source "${SCRIPT_DIR:-.}/aula.conf"
export SERVER_URL AGENTE_VER

check_deps() {
    local faltan=()
    for cmd in ssh scp whiptail; do
        command -v "$cmd" >/dev/null 2>&1 || faltan+=("$cmd")
    done
    if [ ${#faltan[@]} -gt 0 ]; then
        echo "ERROR: faltan comandos requeridos en el equipo de control: ${faltan[*]}" >&2
        return 1
    fi
}

elegir_tareas() {
    local seleccion
    seleccion=$(whiptail --title "CONSOLA DE ADMINISTRACIÓN DEL LABORATORIO (INEM MAC)" \
        --checklist "Usa ↑/↓ para moverte • Espacio o x para marcar • Enter para confirmar" \
        20 78 7 \
        "1." "Aplicar configuración base del laboratorio" OFF \
        "2." "Aplicar políticas KDE (GPO) a usuarios de dominio" OFF \
        "3." "Instalar monitor de pantallas en vivo (Aula Vigía)" OFF \
        "7." "Sincronizar GPO AD e inventario (Cockpit)" OFF \
        "4." "Actualizar paquetes del sistema (pacman -Syu)" OFF \
        "5." "Reiniciar equipos seleccionados" OFF \
        3>&1 1>&2 2>&3) || return 1

    printf '%s\n' "$seleccion" | tr -d '"' | tr ' ' '\n' | sed '/^$/d'
}

elegir_hosts() {
    local -a items=()
    local h
    for h in "${HOSTS[@]}"; do
        items+=("$h" "Nodo del laboratorio" OFF)
    done

    local seleccion
    seleccion=$(whiptail --title "SELECCIÓN DE EQUIPOS DESTINO" \
        --checklist "Elige uno o más equipos del laboratorio" \
        22 72 12 \
        "${items[@]}" \
        3>&1 1>&2 2>&3) || return 1

    printf '%s\n' "$seleccion" | tr -d '"' | tr ' ' '\n' | sed '/^$/d'
}
