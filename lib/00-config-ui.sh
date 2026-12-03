#!/usr/bin/env bash
# Módulo 00: configuración global y validación de dependencias en el equipo de control

SERVER_URL="${SERVER_URL:-http://192.168.0.10:8765}"
AGENTE_VER="${AGENTE_VER:-2.4-gpo}"
[ -r "${SCRIPT_DIR:-.}/aula.conf" ] && source "${SCRIPT_DIR:-.}/aula.conf"
export SERVER_URL AGENTE_VER

check_deps() {
    local faltan=()
    for cmd in ssh scp; do
        command -v "$cmd" >/dev/null 2>&1 || faltan+=("$cmd")
    done
    if [ ${#faltan[@]} -gt 0 ]; then
        echo "ERROR: faltan comandos requeridos en el equipo de control: ${faltan[*]}" >&2
        return 1
    fi
}
