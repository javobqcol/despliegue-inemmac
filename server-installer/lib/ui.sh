#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Biblioteca de interfaz visual (colores ANSI, cajas, validaciones y logging) para Aula Libre

# Paleta de colores (se desactiva automáticamente si no hay TTY compatible)
if [ -t 1 ] && [ "${TERM:-dumb}" != "dumb" ]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RED=$'\033[1;31m'
    C_GREEN=$'\033[1;32m'
    C_YELLOW=$'\033[1;33m'
    C_BLUE=$'\033[1;34m'
    C_MAGENTA=$'\033[1;35m'
    C_CYAN=$'\033[1;36m'
    C_WHITE=$'\033[1;37m'
    C_GRAY=$'\033[0;90m'
else
    C_RESET="" C_BOLD="" C_DIM="" C_RED="" C_GREEN="" C_YELLOW=""
    C_BLUE="" C_MAGENTA="" C_CYAN="" C_WHITE="" C_GRAY=""
fi

INSTALL_LOG="${INSTALL_LOG:-/var/log/aula-libre-install.log}"

ui_log_init() {
    mkdir -p "$(dirname "$INSTALL_LOG")" 2>/dev/null || true
    touch "$INSTALL_LOG" 2>/dev/null || true
    chmod 0600 "$INSTALL_LOG" 2>/dev/null || true
    {
        echo "============================================================"
        echo "Aula Libre Server Installer — Inicio: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "============================================================"
    } >> "$INSTALL_LOG" 2>/dev/null || true
}

ui_banner() {
    clear 2>/dev/null || true
    printf '%s\n' "${C_CYAN}╭──────────────────────────────────────────────────────────────────────╮${C_RESET}"
    printf '%s\n' "${C_CYAN}│${C_RESET}  ${C_BOLD}${C_WHITE}AULA LIBRE — INSTALADOR MODULAR DE SERVIDOR ESCOLAR${C_RESET}                 ${C_CYAN}│${C_RESET}"
    printf '%s\n' "${C_CYAN}│${C_RESET}  ${C_GRAY}Debian 13 • Samba AD + DHCP/DDNS + Cockpit + Aula Vigía + GPO${C_RESET}       ${C_CYAN}│${C_RESET}"
    printf '%s\n' "${C_CYAN}│${C_RESET}  ${C_DIM}Software Libre bajo licencia GNU GPL v3 (GPL-3.0-or-later)${C_RESET}          ${C_CYAN}│${C_RESET}"
    printf '%s\n' "${C_CYAN}╰──────────────────────────────────────────────────────────────────────╯${C_RESET}"
    echo ""
}

ui_section() {
    local badge="$1"
    local title="$2"
    local subtitle="${3:-}"
    echo ""
    printf '%s\n' "${C_BLUE}━━━ ${C_CYAN}[${badge}]${C_BLUE} ${C_WHITE}${title}${C_BLUE} ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}"
    if [ -n "$subtitle" ]; then
        printf '  %s\n' "${C_GRAY}${subtitle}${C_RESET}"
    fi
    echo ""
}

ui_step() {
    local msg="$1"
    printf '  %s▶%s %s%s%s\n' "${C_CYAN}" "${C_RESET}" "${C_BOLD}" "$msg" "${C_RESET}"
    echo "[STEP] $(date '+%H:%M:%S') $msg" >> "$INSTALL_LOG" 2>/dev/null || true
}

ui_info() {
    printf '  %sℹ%s %s\n' "${C_BLUE}" "${C_RESET}" "$1"
    echo "[INFO] $1" >> "$INSTALL_LOG" 2>/dev/null || true
}

ui_ok() {
    printf '  %s✔%s %s%s%s\n' "${C_GREEN}" "${C_RESET}" "${C_GREEN}" "$1" "${C_RESET}"
    echo "[OK]   $1" >> "$INSTALL_LOG" 2>/dev/null || true
}

ui_warn() {
    printf '  %s⚠%s %s%s%s\n' "${C_YELLOW}" "${C_RESET}" "${C_YELLOW}" "$1" "${C_RESET}"
    echo "[WARN] $1" >> "$INSTALL_LOG" 2>/dev/null || true
}

ui_err() {
    printf '  %s✘%s %s%s%s\n' "${C_RED}" "${C_RESET}" "${C_RED}" "$1" "${C_RESET}" >&2
    echo "[ERR]  $1" >> "$INSTALL_LOG" 2>/dev/null || true
}

ui_hint() {
    printf '    %s%s%s\n' "${C_GRAY}" "$1" "${C_RESET}"
}

# Ejecuta un comando mostrando su descripción y guardando la salida detallada en el log
ui_run() {
    local desc="$1"
    shift
    ui_step "$desc"
    local safe_cmd="$*"
    safe_cmd="${safe_cmd//--adminpass=[^ ]*/--adminpass=***}"
    echo "+ ${safe_cmd}" >> "$INSTALL_LOG" 2>/dev/null || true
    if "$@" >> "$INSTALL_LOG" 2>&1; then
        ui_ok "$desc"
        return 0
    else
        local rc=$?
        ui_err "Falló: $desc (código $rc)"
        echo ""
        printf '  %sÚltimas líneas del registro (%s):%s\n' "${C_YELLOW}" "$INSTALL_LOG" "${C_RESET}"
        printf '%s\n' "${C_GRAY}  ------------------------------------------------------------${C_RESET}"
        tail -n 20 "$INSTALL_LOG" 2>/dev/null | sed 's/^/  | /' || true
        printf '%s\n' "${C_GRAY}  ------------------------------------------------------------${C_RESET}"
        return "$rc"
    fi
}

# Genera una contraseña segura compatible con Samba AD sin pipes que puedan fallar con pipefail
ui_gen_password() {
    local length="${1:-14}"
    python3 - "$length" << 'PYPASS'
import secrets, string, sys
n = max(10, int(sys.argv[1]))
pool = string.ascii_letters + string.digits
body = "".join(secrets.choice(pool) for _ in range(n - 4))
print(f"Au{body}9!")
PYPASS
}

# Pregunta de texto con ayuda contextual y valor por defecto resaltado
ui_ask() {
    local var_name="$1"
    local prompt="$2"
    local default_val="$3"
    local help_text="${4:-}"
    local answer=""

    if [ -n "$help_text" ]; then
        ui_hint "$help_text"
    fi
    printf '  %s?%s %s %s[%s]%s: ' "${C_MAGENTA}" "${C_RESET}" "$prompt" "${C_CYAN}" "$default_val" "${C_RESET}"
    IFS= read -r answer || true
    if [ -z "$answer" ]; then
        answer="$default_val"
    fi
    printf -v "$var_name" '%s' "$answer"
}

# Confirmación Sí/No con valor por defecto (S o N)
ui_confirm() {
    local prompt="$1"
    local default_ans="${2:-S}"
    local tag ans
    if [ "$default_ans" = "S" ]; then
        tag="S/n"
    else
        tag="s/N"
    fi
    printf '  %s?%s %s %s[%s]%s: ' "${C_MAGENTA}" "${C_RESET}" "$prompt" "${C_CYAN}" "$tag" "${C_RESET}"
    IFS= read -r ans || true
    ans="${ans:-$default_ans}"
    case "$ans" in
        s|S|si|SI|sí|SÍ|y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

# Valida complejidad mínima exigida por Samba AD (8+ caracteres y al menos 3 categorías)
ui_validate_ad_password() {
    local pwd="$1"
    if [ "${#pwd}" -lt 8 ]; then
        return 1
    fi
    local score=0
    [[ "$pwd" =~ [a-z] ]] && score=$((score + 1))
    [[ "$pwd" =~ [A-Z] ]] && score=$((score + 1))
    [[ "$pwd" =~ [0-9] ]] && score=$((score + 1))
    [[ "$pwd" =~ [^a-zA-Z0-9] ]] && score=$((score + 1))
    [ "$score" -ge 3 ]
}

ui_box_line() {
    local label="$1"
    local value="$2"
    printf '  %s│%s %-20s %s%s%s\n' "${C_CYAN}" "${C_RESET}" "${label}:" "${C_WHITE}" "$value" "${C_RESET}"
}
