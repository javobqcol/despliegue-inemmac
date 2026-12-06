#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ==============================================================================
# AULA LIBRE — ORQUESTADOR CLIENTE MULTI-DISTRO (EXPERIMENTAL / BETA)
# Soporta clientes Linux con KDE Plasma 6 en:
#   • Arch Linux / EndeavourOS (pacman)
#   • Fedora KDE Spin (dnf + SELinux restorecon)
#   • Debian 13 KDE / Kubuntu (apt)
#   • openSUSE Leap 16 / Tumbleweed KDE (zypper + pam-config + SELinux)
#
# Completamente aislado de ../aula.sh (producción Arch intacta).
# Comparte ../aula.conf, ../aula.token y ../files/ automáticamente.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
FILES_DIR="${REPO_ROOT}/files"
export SCRIPT_DIR REPO_ROOT LIB_DIR FILES_DIR

# Valores por defecto genéricos (se sobreescriben al cargar ../aula.conf)
SCHOOL_NAME="${SCHOOL_NAME:-Laboratorio de Informática}"
LAB_SUBTITLE="${LAB_SUBTITLE:-Laboratorio de Tecnología e Informática}"
DOMAIN="${DOMAIN:-ad.colegio.lan}"
REALM="${REALM:-}"
DC_HOSTNAME="${DC_HOSTNAME:-dc01}"
DC_FQDN="${DC_FQDN:-}"
SERVER_IP="${SERVER_IP:-192.168.10.10}"
API_PORT="${API_PORT:-8765}"
SERVER_URL="${SERVER_URL:-}"
HOST_PREFIX="${HOST_PREFIX:-LAB-}"
EQUIPOS_TOTAL="${EQUIPOS_TOTAL:-25}"
USUARIO="${USUARIO:-estudiante}"
DC_SSH_USER="${DC_SSH_USER:-admin}"
TIMEZONE="${TIMEZONE:-America/Bogota}"
KEYMAP_CONSOLE="${KEYMAP_CONSOLE:-la-latin1}"
KEYMAP_X11="${KEYMAP_X11:-latam}"
LOCALE="${LOCALE:-es_CO.UTF-8}"
SDDM_THEME_ID="${SDDM_THEME_ID:-aula-libre}"
AGENTE_VER="${AGENTE_VER:-2.5-gpo-md}"
PACMAN_CACHE_URL="${PACMAN_CACHE_URL:-}"

if [ -r "${SCRIPT_DIR}/aula.conf" ]; then
    # shellcheck source=/dev/null
    source "${SCRIPT_DIR}/aula.conf"
elif [ -r "${REPO_ROOT}/aula.conf" ]; then
    # shellcheck source=/dev/null
    source "${REPO_ROOT}/aula.conf"
else
    echo "AVISO: no existe '${REPO_ROOT}/aula.conf'. Usando valores genéricos por defecto." >&2
fi

DOMAIN="${DOMAIN,,}"
REALM="${REALM:-${DOMAIN^^}}"
DC_FQDN="${DC_FQDN:-${DC_HOSTNAME}.${DOMAIN}}"
SERVER_URL="${SERVER_URL:-http://${SERVER_IP}:${API_PORT}}"
SSH_USER="${SSH_USER:-$USUARIO}"

export SCHOOL_NAME LAB_SUBTITLE DOMAIN REALM DC_HOSTNAME DC_FQDN \
       SERVER_IP API_PORT SERVER_URL HOST_PREFIX EQUIPOS_TOTAL \
       USUARIO SSH_USER DC_SSH_USER TIMEZONE KEYMAP_CONSOLE KEYMAP_X11 LOCALE \
       SDDM_THEME_ID AGENTE_VER PACMAN_CACHE_URL

for mod in \
    "00-pkg-compat.sh" \
    "00-ad-join.sh" \
    "01-base-sddm.sh" \
    "02-gpo-kde.sh" \
    "03-vigia.sh" \
    "04-gpo-ad.sh" \
    "05-ssh-runner.sh"
do
    # shellcheck source=/dev/null
    source "${LIB_DIR}/${mod}"
done

# Verificar dependencias locales en el equipo administrador (sin asumir solo pacman)
for cmd in ssh scp; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "ERROR: falta '$cmd' en tu equipo de administración." >&2
        exit 1
    fi
done
if ! command -v gum >/dev/null 2>&1; then
    echo "ERROR: falta 'gum' para el menú interactivo." >&2
    echo "  Arch:   sudo pacman -S gum" >&2
    echo "  Fedora: sudo dnf install gum" >&2
    echo "  Debian: https://github.com/charmbracelet/gum" >&2
    exit 1
fi

gum style \
    --border rounded \
    --margin "1 2" \
    --padding "1 3" \
    --border-foreground 39 \
    "CONSOLA MULTI-DISTRO (BETA) — ${SCHOOL_NAME}" \
    "Arch (pacman) • Fedora KDE (dnf) • Debian/Kubuntu KDE (apt) • openSUSE KDE (zypper)" \
    "Usa ↑/↓ para moverte • Espacio o x para marcar • Enter para confirmar"

ACCIONES=$(gum choose --no-limit --cursor-prefix "[ ] " --selected-prefix "[✓] " \
    "0. Unir equipo al dominio Active Directory (sin AUR/yay)" \
    "1. Aplicar configuración base y rendimiento (SDDM, Avahi, ZRAM zstd, Btrfs, I/O, WoL)" \
    "2. Aplicar políticas KDE (GPO) a usuarios de dominio" \
    "3. Instalar monitor de pantallas en vivo (Aula Vigía)" \
    "4. Sincronizar GPO AD e inventario (Cockpit)" \
    "5. Limpiar bloatware (Akonadi/KMail/extras) + suite escolar (Chromium, Firefox, LibreOffice, Krita, Inkscape)" \
    "6. Instalar clave SSH (ed25519) para conexión rápida" \
    "7. Sincronizar token de seguridad API (X-Aula-Token)" \
    "8. Actualizar paquetes del sistema (pacman / dnf / apt / zypper)" \
    "9. Reiniciar equipos seleccionados" \
    "10. Apagar equipos seleccionados" || true)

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
    "+ Ingresar IP o hostname manual (ej. VM Fedora KDE)" \
    "TODOS (${HOST_PREFIX}01 a ${HOST_PREFIX}${LAST_EQ})" \
    "${LISTA_EQUIPOS[@]}" || true)

if [ -z "$OBJETIVOS_RAW" ]; then
    gum style --foreground 196 "No seleccionaste ningún equipo. Saliendo."
    exit 1
fi

OBJETIVOS=()
MANUAL_MODE=0
if grep -q "^+ Ingresar IP" <<< "$OBJETIVOS_RAW"; then
    MANUAL_MODE=1
    MANUAL_HOST=$(gum input --placeholder "Ej: 192.168.80.130 o fedora-vm.local" --prompt "Equipo destino: ")
    MANUAL_HOST=$(printf '%s' "$MANUAL_HOST" | tr -d '[:space:]')
    if [ -z "$MANUAL_HOST" ]; then
        echo "Host vacío. Cancelado."
        exit 1
    fi
    MANUAL_USER=$(gum input --placeholder "${SSH_USER} (Enter = ${SSH_USER})" --prompt "Usuario SSH con sudo en ${MANUAL_HOST} [${SSH_USER}]: ")
    [ -n "$MANUAL_USER" ] && SSH_USER="$MANUAL_USER"
    export SSH_USER
    OBJETIVOS+=("$MANUAL_HOST")
elif grep -q "^TODOS " <<< "$OBJETIVOS_RAW"; then
    OBJETIVOS=("${LISTA_EQUIPOS[@]}")
else
    mapfile -t OBJETIVOS <<< "$OBJETIVOS_RAW"
fi

RESUMEN_TAREAS=$(sed 's/^/  /' <<< "$ACCIONES")
gum style --border normal --padding "0 2" --border-foreground 39 \
    "Modo: Multi-Distro (Arch / Fedora / Debian-Kubuntu / openSUSE KDE)" \
    "Servidor: ${SERVER_URL} (${DOMAIN})" \
    "Usuario SSH: ${SSH_USER}" \
    "Tareas elegidas:" \
    "$RESUMEN_TAREAS" \
    "" \
    "Equipos destino (${#OBJETIVOS[@]}): ${OBJETIVOS[*]}"

if ! gum confirm "¿Confirmas ejecutar estas tareas en los equipos seleccionados?"; then
    gum style --foreground 214 "Operación cancelada."
    exit 0
fi

# Si eligió sincronizar token API (7.) y no existe ../aula.token localmente, obtenerlo/generarlo desde el servidor
if grep -q "^7\." <<< "$ACCIONES" && [ ! -s "${REPO_ROOT}/aula.token" ]; then
    echo ""
    echo "▶ No se encontró '${REPO_ROOT}/aula.token' localmente."
    if gum confirm "¿Deseas obtener (o generar si no existe) /etc/aula-vigia/token desde ${DC_SSH_USER}@${SERVER_IP}?"; then
        echo "▶ Conectando a ${DC_SSH_USER}@${SERVER_IP} (te pedirá contraseña SSH y sudo del servidor)..."
        REM_TOK="/tmp/aula_tok_dl_$$.tmp"
        if ssh -t -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
            "${DC_SSH_USER}@${SERVER_IP}" \
            "sudo bash -c 'mkdir -p /etc/aula-vigia && chmod 0750 /etc/aula-vigia; [ -s /etc/aula-vigia/token ] || (python3 -c \"import secrets; print(secrets.token_hex(24))\" > /etc/aula-vigia/token && chown root:root /etc/aula-vigia/token && chmod 0600 /etc/aula-vigia/token); install -m 0600 -o ${DC_SSH_USER} -g ${DC_SSH_USER} /etc/aula-vigia/token ${REM_TOK}'" \
            && scp -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
                "${DC_SSH_USER}@${SERVER_IP}:${REM_TOK}" "${REPO_ROOT}/aula.token"; then
            ssh -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
                "${DC_SSH_USER}@${SERVER_IP}" "rm -f '${REM_TOK}'" >/dev/null 2>&1 || true
            chmod 0600 "${REPO_ROOT}/aula.token"
            echo "✔ Token guardado en '${REPO_ROOT}/aula.token' (permisos 0600, ignorado en Git)."
        else
            ssh -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
                "${DC_SSH_USER}@${SERVER_IP}" "rm -f '${REM_TOK}'" >/dev/null 2>&1 || true
            rm -f "${REPO_ROOT}/aula.token"
            echo "✘ No se pudo obtener el token desde el servidor. Cancelando." >&2
            exit 1
        fi
    else
        echo "Coloca el token en '${REPO_ROOT}/aula.token' (chmod 0600) y vuelve a ejecutar."
        exit 1
    fi
fi

AD_JOIN_USER="Administrator"
AD_JOIN_OU="Computadores_laboratorio"
AD_JOIN_PASS=""
if grep -q "^0\." <<< "$ACCIONES"; then
    echo ""
    echo "▶ Credenciales de Active Directory para unir los equipos a ${REALM}:"
    AD_JOIN_USER=$(gum input --placeholder "Administrator (pulsa Enter para usar Administrator)" --prompt "Usuario AD [Administrator]: ")
    AD_JOIN_USER="${AD_JOIN_USER:-Administrator}"
    AD_JOIN_OU=$(gum input --placeholder "Computadores_laboratorio (pulsa Enter para dejar por defecto)" --prompt "OU destino [Computadores_laboratorio]: ")
    AD_JOIN_OU="${AD_JOIN_OU:-Computadores_laboratorio}"
    printf "Contraseña de '%s@%s': " "$AD_JOIN_USER" "$REALM"
    IFS= read -rs AD_JOIN_PASS
    echo ""
    if [ -z "$AD_JOIN_PASS" ]; then
        echo "Contraseña AD vacía. Cancelado."
        exit 1
    fi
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
SCRIPT_FINAL=$(mktemp "${TMP_BASE}/aula_md_script.XXXXXX")
chmod 0700 "$SCRIPT_FINAL"
trap 'rm -f "$SCRIPT_FINAL"; unset CLAVE_COMUN AD_JOIN_PASS' EXIT INT TERM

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
    printf 'export PACMAN_CACHE_URL=%q\n' "$PACMAN_CACHE_URL"
    printf 'export AD_JOIN_USER=%q\n' "$AD_JOIN_USER"
    printf 'export AD_JOIN_OU=%q\n' "$AD_JOIN_OU"
} > "$SCRIPT_FINAL"

# Inyectar capa de compatibilidad multi-distro (pacman / dnf / apt + SELinux)
payload_pkg_helpers >> "$SCRIPT_FINAL"

HAS_REMOTE_PAYLOAD=0
INSTALL_SSH_KEY=0
while IFS= read -r linea; do
    case "$linea" in
        0.*) payload_ad_join >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        1.*) payload_base >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        2.*) payload_gpo >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        3.*) payload_vigia >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        4.*) payload_gpo_ad >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        5.*) echo 'aula_debloat_and_school_apps' >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        6.*) INSTALL_SSH_KEY=1 ;;
        7.*)
            cat << 'EOF_TOK_INST' >> "$SCRIPT_FINAL"
_HSHORT=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
if [ -f /tmp/aula.token ]; then
    mkdir -p /etc/aula-vigia
    chmod 0755 /etc/aula-vigia
    install -m 0600 -o root -g root /tmp/aula.token /etc/aula-vigia/token
    aula_selinux_relabel /etc/aula-vigia
    echo "[$_HSHORT] ✔ Token de seguridad API (/etc/aula-vigia/token) instalado (0600 root:root)."
elif [ -s /etc/aula-vigia/token ]; then
    chown root:root /etc/aula-vigia/token && chmod 0600 /etc/aula-vigia/token
    echo "[$_HSHORT] ✔ Token de seguridad API (/etc/aula-vigia/token) ya instalado (0600 root:root)."
else
    echo "[$_HSHORT] ✘ No se recibió /tmp/aula.token." >&2
    exit 1
fi
EOF_TOK_INST
            HAS_REMOTE_PAYLOAD=1
            ;;
        8.*) echo 'aula_pkg_upgrade' >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        9.*) echo 'echo "Reiniciando equipo..."; nohup reboot >/dev/null 2>&1 &' >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
        10.*) echo 'echo "Apagando equipo..."; nohup poweroff >/dev/null 2>&1 &' >> "$SCRIPT_FINAL"; HAS_REMOTE_PAYLOAD=1 ;;
    esac
done <<< "$ACCIONES"

EXITOSOS=()
FALLIDOS=()

resolve_target_host() {
    local eq="$1"
    if [[ "$eq" == *.* ]]; then
        printf '%s' "$eq"
        return 0
    fi
    local eq_low fqdn dc_ip_ans
    eq_low=$(printf '%s' "$eq" | tr '[:upper:]' '[:lower:]')
    fqdn="${eq_low}.${DOMAIN}"

    # 1. Prioridad: DNS real del dominio Active Directory (FQDN)
    if [ -n "${DOMAIN:-}" ] && getent ahostsv4 "$fqdn" >/dev/null 2>&1; then
        printf '%s' "$fqdn"
        return 0
    fi
    # 2. Nombre corto si el sistema ya resuelve por search domain o /etc/hosts
    if getent ahostsv4 "$eq" >/dev/null 2>&1; then
        printf '%s' "$eq"
        return 0
    fi
    # 3. Consulta DNS directa al controlador de dominio (SERVER_IP)
    if [ -n "${DOMAIN:-}" ] && [ -n "${SERVER_IP:-}" ]; then
        if command -v dig >/dev/null 2>&1; then
            dc_ip_ans=$(dig +short +time=2 +tries=1 "@${SERVER_IP}" "$fqdn" A 2>/dev/null | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n1 || true)
        elif command -v host >/dev/null 2>&1; then
            dc_ip_ans=$(host -W 2 -t A "$fqdn" "$SERVER_IP" 2>/dev/null | awk '/has address/ {print $NF; exit}' || true)
        fi
        if [ -n "${dc_ip_ans:-}" ]; then
            printf '%s' "$dc_ip_ans"
            return 0
        fi
    fi
    # 4. Último recurso: Avahi mDNS (.local) solo para equipos nuevos aún fuera del dominio
    printf '%s.local' "$eq_low"
}

for EQ in "${OBJETIVOS[@]}"; do
    TARGET_HOST="$(resolve_target_host "$EQ")"

    echo ""
    HOST_OK=1
    if [ "$INSTALL_SSH_KEY" = "1" ]; then
        install_ssh_key_on_host "$TARGET_HOST" "$CLAVE_COMUN" || HOST_OK=0
    fi
    if [ "$HOST_OK" = "1" ] && [ "$HAS_REMOTE_PAYLOAD" = "1" ]; then
        run_on_host "$TARGET_HOST" "$SCRIPT_FINAL" "$CLAVE_COMUN" "$ACCIONES" "$FILES_DIR" "$EQ" || HOST_OK=0
    fi
    if [ "$HOST_OK" = "1" ]; then
        EXITOSOS+=("$EQ")
    else
        FALLIDOS+=("$EQ")
    fi
done

gum style --border rounded --padding "1 3" --border-foreground 46 \
    "RESUMEN DE EJECUCIÓN (MULTI-DISTRO)" \
    "✔ Completados (${#EXITOSOS[@]}/${#OBJETIVOS[@]}): ${EXITOSOS[*]:-Ninguno}" \
    "✘ Fallidos (${#FALLIDOS[@]}/${#OBJETIVOS[@]}): ${FALLIDOS[*]:-Ninguno}"
