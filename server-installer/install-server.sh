#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Aula Libre — Instalador Modular de Servidor Escolar (Debian 13 / Trixie)
# Licencia: GNU General Public License v3.0 o posterior (ver archivo LICENSE)
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"
MODULES_DIR="${SCRIPT_DIR}/modules"
TEMPLATES_DIR="${SCRIPT_DIR}/templates"
export SCRIPT_DIR LIB_DIR MODULES_DIR TEMPLATES_DIR

# shellcheck source=/dev/null
source "${LIB_DIR}/ui.sh"

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    ui_err "Este instalador necesita privilegios de administrador."
    ui_info "Ejecútalo así:  sudo ./install-server.sh"
    exit 1
fi

ui_log_init

# ==============================================================================
# PASO 0: COMPROBACIÓN PREVIA DEL SISTEMA (VM / SERVIDOR FÍSICO)
# ==============================================================================
preflight_checks() {
    ui_banner
    ui_section "Paso 0/5" "Comprobación previa del sistema" \
        "Verificando sistema operativo, conectividad, recursos y herramientas básicas."

    if [ -r /etc/os-release ]; then
        # shellcheck source=/dev/null
        source /etc/os-release
        ui_info "Sistema detectado: ${C_WHITE}${PRETTY_NAME:-Linux}${C_RESET}"
        case "${ID:-}" in
            debian|ubuntu) ui_ok "Distribución compatible (${ID} ${VERSION_CODENAME:-})" ;;
            *) ui_warn "Este instalador está optimizado para Debian 13 (Trixie); continuarás bajo tu criterio." ;;
        esac
    fi

    local ram_mb disk_avail
    ram_mb=$(awk '/MemTotal/ {printf "%.0f", $2/1024}' /proc/meminfo 2>/dev/null || echo "0")
    disk_avail=$(df -h / | awk 'NR==2 {print $4}')
    ui_info "Memoria RAM: ${C_WHITE}${ram_mb} MB${C_RESET}  •  Espacio libre en '/': ${C_WHITE}${disk_avail}${C_RESET}"
    if [ "$ram_mb" -gt 0 ] && [ "$ram_mb" -lt 1800 ]; then
        ui_warn "Tienes menos de 2 GB de RAM; se recomienda al menos 2-4 GB (activaremos ZRAM)."
    fi

    # Instalar dependencias mínimas para el asistente (en Debian NetInst mínimo puede faltar python3 o curl)
    local missing_pre=()
    command -v python3 >/dev/null 2>&1 || missing_pre+=(python3)
    command -v ip >/dev/null 2>&1 || missing_pre+=(iproute2)
    command -v curl >/dev/null 2>&1 || missing_pre+=(curl)
    if [ "${#missing_pre[@]}" -gt 0 ]; then
        ui_warn "Faltan herramientas mínimas para el asistente: ${missing_pre[*]}"
        ui_run "Actualizando índices de paquetes (apt-get update)" apt-get update
        ui_run "Instalando herramientas base (${missing_pre[*]})" env DEBIAN_FRONTEND=noninteractive apt-get install -y "${missing_pre[@]}" ca-certificates
    else
        ui_ok "Herramientas base disponibles (python3, iproute2, curl)"
    fi

    # Comprobar acceso a repositorios / internet
    if curl -fsS --max-time 4 https://deb.debian.org >/dev/null 2>&1 || ping -c1 -W2 1.1.1.1 >/dev/null 2>&1; then
        ui_ok "Conectividad a internet verificada"
    else
        ui_warn "No se detectó salida a internet (asegúrate de tener repositorios APT accesibles)."
    fi

    echo ""
    ui_hint "Registro completo de esta instalación: ${INSTALL_LOG}"

    # Autodetectar red después de asegurar que iproute2 está disponible
    detect_network_defaults
}

# ==============================================================================
# VARIABLES GLOBALES Y CÁLCULO DE RED
# ==============================================================================
DC_HOSTNAME="${DC_HOSTNAME:-dc01}"
DOMAIN="${DOMAIN:-ad.colegio.lan}"
REALM="${DOMAIN^^}"
WORKGROUP="${WORKGROUP:-}"
AD_ADMIN_PASS="${AD_ADMIN_PASS:-}"
AD_PASS_AUTO="0"
AD_PWD_PROFILE="${AD_PWD_PROFILE:-school}"

NET_MODE="${NET_MODE:-single}"
WAN_IFACE="${WAN_IFACE:-}"
DEFAULT_WAN_IFACE=""
NET_IFACE="${NET_IFACE:-}"
SERVER_CIDR="${SERVER_CIDR:-}"
CONFIGURE_STATIC_IP="0"
GATEWAY="${GATEWAY:-}"
DHCP_START=""
DHCP_END=""
DNS_FORWARDER="${DNS_FORWARDER:-1.1.1.1}"

detect_network_defaults() {
    local def_iface def_cidr def_gw
    def_iface=$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}' || true)
    [ -z "$def_iface" ] && def_iface=$(ip -o link show 2>/dev/null | awk -F': ' '$2 != "lo" {print $2; exit}' | cut -d'@' -f1 || true)
    [ -z "$def_iface" ] && def_iface="eth0"
    def_cidr=$(ip -o -4 addr show dev "$def_iface" 2>/dev/null | awk '{print $4; exit}' || true)
    [ -z "$def_cidr" ] && def_cidr="192.168.10.10/24"
    def_gw=$(ip -o -4 route show to default 2>/dev/null | awk '{print $3; exit}' || true)

    DEFAULT_WAN_IFACE="$def_iface"
    NET_IFACE="${NET_IFACE:-$def_iface}"
    SERVER_CIDR="${SERVER_CIDR:-$def_cidr}"
    GATEWAY="${GATEWAY:-$def_gw}"
}

SCHOOL_NAME="${SCHOOL_NAME:-Laboratorio de Informática}"
HOST_PREFIX="${HOST_PREFIX:-LAB-}"
TOTAL_PCS="${TOTAL_PCS:-25}"
EXEMPT_GROUP="${EXEMPT_GROUP:-Docentes}"
ADMIN_USER="${ADMIN_USER:-}"
API_PORT="${API_PORT:-8765}"
ENABLE_API_TOKEN="${ENABLE_API_TOKEN:-0}"
PACMAN_CACHE_PORT="${PACMAN_CACHE_PORT:-8088}"

# Módulos: 1=Samba AD, 2=DHCP+DDNS, 3=Cockpit+Vigía+GPO, 4=FreeRADIUS (opt), 5=Pi-hole (opt), 6=Caché Pacman (opt)
MOD_1=1
MOD_2=1
MOD_3=1
MOD_4=0
MOD_5=0
MOD_6=0

compute_network_vars() {
    local cidr="$1"
    local gw_in="${2:-}"
    local py_out
    if ! py_out=$(python3 - "$cidr" "$gw_in" << 'PYNET'
import ipaddress, shlex, sys
cidr = sys.argv[1].strip()
gw_in = sys.argv[2].strip()
if "/" not in cidr:
    sys.stderr.write("Debes incluir la máscara CIDR (ej. /24 al final, como 192.168.10.10/24)\n")
    sys.exit(1)
try:
    iface = ipaddress.IPv4Interface(cidr)
except ValueError as exc:
    sys.stderr.write(f"Dirección o máscara inválida: {exc}\n")
    sys.exit(1)
net = iface.network
if net.prefixlen > 30:
    sys.stderr.write("La máscara CIDR es demasiado pequeña (usa /24, /23, /16, etc.)\n")
    sys.exit(1)
hosts = list(net.hosts())
gw = gw_in if gw_in else str(hosts[0])
start_idx = min(49, max(0, len(hosts) - 10))
end_idx = min(219, max(start_idx, len(hosts) - 2))
dhcp_start = str(hosts[start_idx])
dhcp_end = str(hosts[end_idx])
octs = str(net.network_address).split(".")
if net.prefixlen >= 24:
    rev_zone = f"{octs[2]}.{octs[1]}.{octs[0]}.in-addr.arpa"
elif net.prefixlen >= 16:
    rev_zone = f"{octs[1]}.{octs[0]}.in-addr.arpa"
else:
    rev_zone = f"{octs[0]}.in-addr.arpa"
for k, v in {
    "DC_IP": str(iface.ip),
    "NET_PREFIX": str(net.prefixlen),
    "SUBNET_ADDR": str(net.network_address),
    "NETMASK": str(net.netmask),
    "BROADCAST_ADDR": str(net.broadcast_address),
    "SUGGESTED_GW": gw,
    "SUGGESTED_DHCP_START": dhcp_start,
    "SUGGESTED_DHCP_END": dhcp_end,
    "REV_ZONE": rev_zone,
}.items():
    print(f"{k}={shlex.quote(v)}")
PYNET
    ); then
        return 1
    fi
    eval "$py_out"
    return 0
}

# ==============================================================================
# PASO 1: IDENTIDAD DEL SERVIDOR Y DOMINIO AD
# ==============================================================================
step_1_identity() {
    ui_section "Paso 1/5" "Identidad del Servidor y Dominio Active Directory" \
        "Define cómo se llamará el servidor y el dominio al que se unirán los equipos."

    while true; do
        ui_ask DC_HOSTNAME "Nombre corto del servidor" "$DC_HOSTNAME" \
            "Solo letras, números o guion (sin dominio). Ejemplos: dc01, srv-aula, ad01"
        DC_HOSTNAME="${DC_HOSTNAME%%.*}"
        DC_HOSTNAME="${DC_HOSTNAME,,}"
        if [[ "$DC_HOSTNAME" =~ ^[a-z][a-z0-9-]{0,14}$ ]]; then
            break
        fi
        ui_err "Nombre inválido. Usa letras/números/guion (máx. 15 caracteres), por ejemplo: dc01"
    done

    echo ""
    while true; do
        ui_ask DOMAIN "Dominio DNS / Active Directory" "$DOMAIN" \
            "Debe tener al menos un punto y NO terminar en '.local' (reservado para Avahi/mDNS). Ejemplos: ad.colegio.lan, aula.colegio.edu, ad.colegio.internal"
        DOMAIN="${DOMAIN,,}"
        if [[ "$DOMAIN" == *.local || "$DOMAIN" == "local" ]]; then
            ui_err "¡No uses '.local' para el dominio AD! '.local' está reservado para Avahi (mDNS), esencial para resolver equipos por nombre antes de unirlos al dominio."
            ui_hint "Usa mejor .lan, .edu o .internal (por ejemplo: ad.colegio.lan o aula.colegio.edu)."
            continue
        fi
        if [[ "$DOMAIN" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]]; then
            break
        fi
        ui_err "Dominio inválido. Ejemplo válido: ad.colegio.lan"
    done
    REALM="${DOMAIN^^}"

    echo ""
    local auto_wg
    auto_wg=$(printf '%s' "${DOMAIN%%.*}" | tr '[:lower:]' '[:upper:]' | cut -c1-15)
    [ -z "$WORKGROUP" ] && WORKGROUP="$auto_wg"
    while true; do
        ui_ask WORKGROUP "Nombre corto NetBIOS (Workgroup)" "$WORKGROUP" \
            "Se usa en inicios de sesión tipo ${auto_wg}\\usuario (máx. 15 caracteres sin puntos)"
        WORKGROUP="${WORKGROUP^^}"
        if [[ "$WORKGROUP" =~ ^[A-Z0-9_-]{1,15}$ ]]; then
            break
        fi
        ui_err "Workgroup inválido (1 a 15 caracteres alfanuméricos, sin puntos)."
    done

    # Contraseña de Administrator AD (solo si aún no hay dominio provisionado)
    if [ ! -f /var/lib/samba/private/sam.ldb ]; then
        echo ""
        ui_info "Contraseña para el administrador del dominio (${C_WHITE}Administrator@${REALM}${C_RESET}):"
        ui_hint "Samba AD exige mínimo 8 caracteres combinando mayúsculas, minúsculas, números o símbolos."
        printf '    %s[1]%s Escribir mi propia contraseña (recomendado)\n' "${C_CYAN}" "${C_RESET}"
        printf '    %s[2]%s Generar una contraseña segura automáticamente\n' "${C_CYAN}" "${C_RESET}"
        local pwd_opt=""
        ui_ask pwd_opt "Elige una opción (1 o 2)" "1"
        if [ "$pwd_opt" = "2" ]; then
            AD_ADMIN_PASS="$(ui_gen_password 16)"
            AD_PASS_AUTO="1"
            ui_ok "Contraseña segura generada automáticamente (se mostrará al finalizar la instalación)."
        else
            AD_PASS_AUTO="0"
            while true; do
                local p1="" p2=""
                printf '  %s?%s Contraseña de Administrator@%s: ' "${C_MAGENTA}" "${C_RESET}" "$REALM"
                IFS= read -rs p1; echo ""
                if ! ui_validate_ad_password "$p1"; then
                    ui_err "No cumple complejidad AD: mínimo 8 caracteres con mayúsculas, minúsculas y números/símbolos."
                    continue
                fi
                printf '  %s?%s Confirma la contraseña: ' "${C_MAGENTA}" "${C_RESET}"
                IFS= read -rs p2; echo ""
                if [ "$p1" != "$p2" ]; then
                    ui_err "Las contraseñas no coinciden. Intenta nuevamente."
                    continue
                fi
                AD_ADMIN_PASS="$p1"
                ui_ok "Contraseña administrativa validada."
                break
            done
        fi
    else
        ui_info "Ya existe un dominio en /var/lib/samba/private/sam.ldb (se conservará sin borrar usuarios)."
    fi

    # Perfil de política de contraseñas del dominio (Escolar vs Estricta)
    echo ""
    ui_info "Política de contraseñas para las cuentas de usuario del dominio:"
    printf '    %s[1]%s Escolar / Aula          %s(Recomendado: mín. 4 caracteres, palabras sencillas sin símbolos, nunca vencen, sin bloqueo)%s\n' "${C_CYAN}" "${C_RESET}" "${C_GRAY}" "${C_RESET}"
    printf '    %s[2]%s Estricta / Corporativa  %s(mín. 8 caracteres, complejidad obligatoria, vencen cada 90 días, bloqueo tras 5 intentos)%s\n' "${C_CYAN}" "${C_RESET}" "${C_GRAY}" "${C_RESET}"
    local pwd_prof_default="1"
    [ "$AD_PWD_PROFILE" = "strict" ] && pwd_prof_default="2"
    local pwd_prof_opt=""
    ui_ask pwd_prof_opt "Perfil de contraseñas (1 o 2)" "$pwd_prof_default"
    if [ "$pwd_prof_opt" = "2" ]; then
        AD_PWD_PROFILE="strict"
        ui_ok "Política seleccionada: Estricta / Corporativa (8+ caracteres, complejidad activa, 90 días, bloqueo 5 intentos)"
    else
        AD_PWD_PROFILE="school"
        ui_ok "Política seleccionada: Escolar / Aula (4+ caracteres, sin complejidad, no vencen, sin bloqueo)"
        ui_hint "Nota: Administrator mantiene siempre clave fuerte; podrás ajustar esta política luego en Cockpit → Directorio AD."
    fi
}

# ==============================================================================
# PASO 2: RED, INTERFAZ Y SEGMENTO IP
# ==============================================================================
step_2_network() {
    ui_section "Paso 2/5" "Red, Interfaz y Segmento LAN" \
        "Selecciona cómo se conecta el servidor a la red y su dirección IP fija."

    mapfile -t IFACES < <(ip -o link show | awk -F': ' '$2 != "lo" {print $2}' | cut -d'@' -f1)
    if [ "${#IFACES[@]}" -gt 0 ]; then
        ui_info "Interfaces de red detectadas en esta máquina:"
        local idx=1 default_idx=1 wan_default_idx=1 lan_default_idx=1
        for dev in "${IFACES[@]}"; do
            local st ip_cur role_tag=""
            st=$(cat "/sys/class/net/${dev}/operstate" 2>/dev/null || echo "unknown")
            ip_cur=$(ip -o -4 addr show dev "$dev" 2>/dev/null | awk '{print $4; exit}' || true)
            [ -z "$ip_cur" ] && ip_cur="sin IPv4"
            [ "$dev" = "$DEFAULT_WAN_IFACE" ] && role_tag=" ${C_GRAY}[salida a internet]${C_RESET}"
            local st_col="$C_GRAY"
            [ "$st" = "up" ] && st_col="$C_GREEN"
            printf '    %s[%d]%s %-14s %s(%-7s)%s  %-18s%s\n' "${C_CYAN}" "$idx" "${C_RESET}" "$dev" "$st_col" "${st^^}" "${C_RESET}" "$ip_cur" "$role_tag"
            [ "$dev" = "$NET_IFACE" ] && default_idx="$idx"
            [ "$dev" = "$DEFAULT_WAN_IFACE" ] && wan_default_idx="$idx"
            idx=$((idx + 1))
        done

        # Si hay 2 o más tarjetas, preguntar si es topología de 1 tarjeta (LAN plana) o 2 tarjetas (WAN + LAN con NAT)
        NET_MODE="single"
        WAN_IFACE=""
        if [ "${#IFACES[@]}" -ge 2 ]; then
            echo ""
            ui_info "Se detectaron ${#IFACES[@]} tarjetas de red. ¿Cómo va a trabajar este servidor?"
            printf '    %s[1]%s Una sola red LAN  %s(router externo da internet; ignorar la otra tarjeta)%s\n' "${C_CYAN}" "${C_RESET}" "${C_GRAY}" "${C_RESET}"
            printf '    %s[2]%s Dos tarjetas: WAN + LAN del aula  %s(internet/SSH por WAN y clientes con DHCP+NAT por LAN)%s\n' "${C_CYAN}" "${C_RESET}" "${C_GRAY}" "${C_RESET}"
            local mode_opt=""
            ui_ask mode_opt "Modo de red (1 o 2)" "2"
            if [ "$mode_opt" = "2" ]; then
                NET_MODE="dual"
            fi
        fi

        echo ""
        if [ "$NET_MODE" = "dual" ]; then
            while true; do
                local wan_sel=""
                ui_ask wan_sel "Número de tarjeta WAN (internet/SSH — NO se modificará)" "$wan_default_idx"
                if [[ "$wan_sel" =~ ^[0-9]+$ ]] && [ "$wan_sel" -ge 1 ] && [ "$wan_sel" -le "${#IFACES[@]}" ]; then
                    WAN_IFACE="${IFACES[$((wan_sel - 1))]}"
                    break
                fi
                ui_err "Elige un número entre 1 y ${#IFACES[@]}."
            done

            # Sugerir como LAN la primera tarjeta distinta de WAN
            lan_default_idx=1
            for i in "${!IFACES[@]}"; do
                if [ "${IFACES[$i]}" != "$WAN_IFACE" ]; then
                    lan_default_idx=$((i + 1))
                    break
                fi
            done

            while true; do
                local lan_sel=""
                ui_ask lan_sel "Número de tarjeta LAN del aula (clientes AD + DHCP + NAT)" "$lan_default_idx"
                if [[ "$lan_sel" =~ ^[0-9]+$ ]] && [ "$lan_sel" -ge 1 ] && [ "$lan_sel" -le "${#IFACES[@]}" ]; then
                    local cand="${IFACES[$((lan_sel - 1))]}"
                    if [ "$cand" = "$WAN_IFACE" ]; then
                        ui_err "La tarjeta LAN debe ser distinta de la WAN (${WAN_IFACE})."
                        continue
                    fi
                    NET_IFACE="$cand"
                    break
                fi
                ui_err "Elige un número entre 1 y ${#IFACES[@]}."
            done

            local detected_lan_cidr=""
            detected_lan_cidr=$(ip -o -4 addr show dev "$NET_IFACE" 2>/dev/null | awk '{print $4; exit}' || true)
            if [ -n "$detected_lan_cidr" ]; then
                SERVER_CIDR="$detected_lan_cidr"
            else
                SERVER_CIDR="10.0.0.1/24"
            fi
            ui_ok "Modo 2 tarjetas: WAN=${WAN_IFACE} (intacta)  •  LAN=${NET_IFACE}"
        else
            local sel_idx=""
            ui_ask sel_idx "Número de interfaz LAN a utilizar" "$default_idx"
            if [[ "$sel_idx" =~ ^[0-9]+$ ]] && [ "$sel_idx" -ge 1 ] && [ "$sel_idx" -le "${#IFACES[@]}" ]; then
                NET_IFACE="${IFACES[$((sel_idx - 1))]}"
                local detected_cidr
                detected_cidr=$(ip -o -4 addr show dev "$NET_IFACE" 2>/dev/null | awk '{print $4; exit}' || true)
                [ -n "$detected_cidr" ] && SERVER_CIDR="$detected_cidr"
            fi
            ui_ok "Interfaz seleccionada: ${NET_IFACE}"
        fi
    else
        ui_ask NET_IFACE "Nombre de la interfaz de red LAN" "$NET_IFACE"
        ui_ok "Interfaz seleccionada: ${NET_IFACE}"
    fi

    echo ""
    while true; do
        ui_ask SERVER_CIDR "IP fija y máscara CIDR del servidor en ${NET_IFACE}" "$SERVER_CIDR" \
            "Incluye el prefijo de red. Ejemplos: 10.0.0.1/24, 192.168.10.10/24"
        if compute_network_vars "$SERVER_CIDR" "$GATEWAY"; then
            break
        fi
        ui_err "Revisa el formato (debe ser IP/prefijo, por ejemplo 10.0.0.1/24)."
    done

    ui_ok "Segmento calculado: ${SUBNET_ADDR}/${NET_PREFIX}  •  Máscara: ${NETMASK}  •  Broadcast: ${BROADCAST_ADDR}"
    ui_hint "Zona DNS inversa calculada: ${REV_ZONE}"

    echo ""
    if [ "$NET_MODE" = "dual" ]; then
        GATEWAY="$DC_IP"
        ui_ok "Puerta de enlace para los clientes del aula: ${GATEWAY} (este servidor hará NAT hacia ${WAN_IFACE})"
    else
        ui_ask GATEWAY "Puerta de enlace (IP del router)" "${GATEWAY:-$SUGGESTED_GW}" \
            "IP del router que da salida a internet en este segmento."
    fi
    ui_ask DNS_FORWARDER "Servidor DNS externo (forwarder)" "$DNS_FORWARDER" \
        "Consultas externas cuando NO usas Pi-hole. Ejemplos: 1.1.1.1 (Cloudflare), 8.8.8.8 (Google)"

    echo ""
    if [ "$NET_MODE" = "dual" ]; then
        ui_hint "Tu conexión SSH/internet por ${WAN_IFACE} NO se tocará; ${NET_IFACE} quedará en ${DC_IP}/${NET_PREFIX} con NAT hacia ${WAN_IFACE}."
        if ui_confirm "¿Aplicar ahora la IP fija (${DC_IP}/${NET_PREFIX}) en ${NET_IFACE} y activar NAT hacia ${WAN_IFACE}?" "S"; then
            CONFIGURE_STATIC_IP="1"
            ui_ok "Se configurará ${NET_IFACE} (${DC_IP}/${NET_PREFIX}) sin alterar ${WAN_IFACE} y se activará NAT persistente."
        else
            CONFIGURE_STATIC_IP="0"
            ui_info "Se conservará la red actual (se configurará NAT igualmente si ya pusiste la IP manualmente)."
        fi
    else
        local cur_iface_ip=""
        cur_iface_ip=$(ip -o -4 addr show dev "$NET_IFACE" 2>/dev/null | awk '{print $4; exit}' || true)
        if [ -n "$cur_iface_ip" ] && [ "${cur_iface_ip%%/*}" != "$DC_IP" ]; then
            ui_warn "Atención: ${NET_IFACE} tiene hoy ${cur_iface_ip}, distinto de ${DC_IP}/${NET_PREFIX}."
            ui_hint "Si respondes 'N' (para no cortar SSH), DHCP quedará preconfigurado para ${SUBNET_ADDR}/${NET_PREFIX} y arrancará cuando asignes ${DC_IP}/${NET_PREFIX}."
        else
            ui_hint "En una VM con IP por DHCP del hipervisor (VirtualBox/Proxmox) puedes elegir 'N' si solo estás probando."
        fi
        if ui_confirm "¿Deseas que el instalador configure esta IP fija (${DC_IP}/${NET_PREFIX}) en ${NET_IFACE}?" "N"; then
            CONFIGURE_STATIC_IP="1"
            ui_warn "Se aplicará la IP fija ${DC_IP}/${NET_PREFIX} al iniciar la instalación (si usas SSH en otra IP, la sesión cambiará)."
        else
            CONFIGURE_STATIC_IP="0"
            ui_info "Se conservará la configuración de red actual del sistema."
        fi
    fi
}

# ==============================================================================
# PASO 3: LABORATORIO Y NOMENCLATURA DE EQUIPOS
# ==============================================================================
step_3_lab() {
    ui_section "Paso 3/5" "Datos del Laboratorio y Nomenclatura de Equipos" \
        "Personaliza el nombre del salón y cómo se llamarán los computadores clientes."

    ui_ask SCHOOL_NAME "Nombre de la institución o laboratorio" "$SCHOOL_NAME" \
        "Aparece en Cockpit (Aula Vigía) y en la pantalla de inicio de sesión."

    echo ""
    ui_ask HOST_PREFIX "Prefijo de nombres para las estaciones clientes" "$HOST_PREFIX" \
        "Sugerencias: LAB- (LAB-01..25), PC- (PC-01..25), AULA- (AULA-01..25), ARCH- (ARCH-01..25)"
    HOST_PREFIX="${HOST_PREFIX^^}"

    echo ""
    while true; do
        ui_ask TOTAL_PCS "Cantidad total de equipos en el salón" "$TOTAL_PCS" \
            "Ejemplo: 25 generará la cuadrícula ${HOST_PREFIX}01 hasta ${HOST_PREFIX}25"
        if [[ "$TOTAL_PCS" =~ ^[0-9]+$ ]] && [ "$TOTAL_PCS" -ge 1 ] && [ "$TOTAL_PCS" -le 200 ]; then
            break
        fi
        ui_err "Ingresa un número entre 1 y 200."
    done

    local last_n
    last_n=$(printf '%02d' "$TOTAL_PCS")
    ui_ok "Nomenclatura sugerida para unir equipos al dominio: ${HOST_PREFIX}01 a ${HOST_PREFIX}${last_n}"

    echo ""
    ui_ask EXEMPT_GROUP "Grupo AD exento de bloqueos (docentes)" "$EXEMPT_GROUP" \
        "Los miembros de este grupo nunca serán bloqueados ni monitoreados por Aula Vigía."
    ui_ask ADMIN_USER "Usuario docente/admin adicional (opcional)" "$ADMIN_USER" \
        "Déjalo vacío si solo usarás el grupo '${EXEMPT_GROUP}'."
    ui_ask API_PORT "Puerto del servidor REST Aula Vigía" "$API_PORT" \
        "Por defecto 8765 (debe coincidir con SERVER_URL en los equipos clientes)."

    echo ""
    ui_hint "Recomendado en producción: exige X-Aula-Token a los clientes (se distribuye con aula.sh opción 6)."
    if ui_confirm "¿Activar token de seguridad API (/etc/aula-vigia/token) en este servidor?" "N"; then
        ENABLE_API_TOKEN="1"
        ui_ok "Se generará /etc/aula-vigia/token (0600 root:root) en el Módulo 3."
    else
        ENABLE_API_TOKEN="0"
        ui_info "API en modo compatible (puedes activar el token luego desde aula.sh opción 6)."
    fi
}

# ==============================================================================
# PASO 4: SELECCIÓN INTERACTIVA DE MÓDULOS (NÚCLEO + OPCIONALES)
# ==============================================================================
step_4_modules() {
    while true; do
        ui_section "Paso 4/5" "Selección de Módulos a Instalar" \
            "Escribe el número (1-6) para activar/desactivar un módulo, o pulsa Enter para continuar."

        local s1 s2 s3 s4 s5 s6
        [ "$MOD_1" = "1" ] && s1="${C_GREEN}[✔ ACTIVO]  ${C_RESET}" || s1="${C_GRAY}[  apagado] ${C_RESET}"
        [ "$MOD_2" = "1" ] && s2="${C_GREEN}[✔ ACTIVO]  ${C_RESET}" || s2="${C_GRAY}[  apagado] ${C_RESET}"
        [ "$MOD_3" = "1" ] && s3="${C_GREEN}[✔ ACTIVO]  ${C_RESET}" || s3="${C_GRAY}[  apagado] ${C_RESET}"
        [ "$MOD_4" = "1" ] && s4="${C_GREEN}[✔ ACTIVO]  ${C_RESET}" || s4="${C_GRAY}[  apagado] ${C_RESET}"
        [ "$MOD_5" = "1" ] && s5="${C_GREEN}[✔ ACTIVO]  ${C_RESET}" || s5="${C_GRAY}[  apagado] ${C_RESET}"
        [ "$MOD_6" = "1" ] && s6="${C_GREEN}[✔ ACTIVO]  ${C_RESET}" || s6="${C_GRAY}[  apagado] ${C_RESET}"

        printf '  %s[1]%s %s %sNÚCLEO  %s  Samba AD DC + Avahi mDNS (*.local) + OUs + Shares + ZRAM + SMART\n' \
            "${C_CYAN}" "${C_RESET}" "$s1" "${C_BLUE}" "${C_RESET}"
        printf '  %s[2]%s %s %sNÚCLEO  %s  Servidor DHCP + DDNS automático a Samba AD\n' \
            "${C_CYAN}" "${C_RESET}" "$s2" "${C_BLUE}" "${C_RESET}"
        printf '      %s⚠ Si pruebas en una VM conectada a una red que YA tiene DHCP, desactiva [2].%s\n' "${C_YELLOW}" "${C_RESET}"
        printf '  %s[3]%s %s %sNÚCLEO  %s  Cockpit (:9090) + Aula Vigía (tmpfs SSD + WoL) + Políticas AD (GPO)\n' \
            "${C_CYAN}" "${C_RESET}" "$s3" "${C_BLUE}" "${C_RESET}"
        printf '  %s[4]%s %s %sOPCIONAL%s  FreeRADIUS 3.0 (autenticación Wi-Fi 802.1X contra Samba AD)\n' \
            "${C_CYAN}" "${C_RESET}" "$s4" "${C_MAGENTA}" "${C_RESET}"
        printf '  %s[5]%s %s %sOPCIONAL%s  Pi-hole (filtro de publicidad/dominios DNS en puerto :5300)\n' \
            "${C_CYAN}" "${C_RESET}" "$s5" "${C_MAGENTA}" "${C_RESET}"
        printf '  %s[6]%s %s %sOPCIONAL%s  Caché local de Pacman (nginx :%s — acelera pacman -Syu en el aula)\n' \
            "${C_CYAN}" "${C_RESET}" "$s6" "${C_MAGENTA}" "${C_RESET}" "$PACMAN_CACHE_PORT"

        echo ""
        printf '  %s?%s Número a alternar (1-6) o pulsa %sEnter%s para continuar: ' "${C_MAGENTA}" "${C_RESET}" "${C_GREEN}" "${C_RESET}"
        local choice=""
        IFS= read -r choice || true
        case "$choice" in
            1) MOD_1=$((1 - MOD_1)) ;;
            2) MOD_2=$((1 - MOD_2)) ;;
            3) MOD_3=$((1 - MOD_3)) ;;
            4) MOD_4=$((1 - MOD_4)) ;;
            5) MOD_5=$((1 - MOD_5)) ;;
            6) MOD_6=$((1 - MOD_6)) ;;
            ""|c|C)
                if [ $((MOD_1 + MOD_2 + MOD_3 + MOD_4 + MOD_5 + MOD_6)) -eq 0 ]; then
                    ui_err "Debes dejar al menos un módulo activo."
                    sleep 1
                    continue
                fi
                break
                ;;
            *) ui_warn "Opción no reconocida. Usa 1, 2, 3, 4, 5, 6 o Enter." ;;
        esac
    done

    # Si DHCP está activo, confirmar rango DHCP
    if [ "$MOD_2" = "1" ]; then
        echo ""
        ui_info "Configuración del rango DHCP (se evita automáticamente la IP del servidor ${DC_IP}):"
        ui_ask DHCP_START "Primera IP entregada por DHCP" "${DHCP_START:-$SUGGESTED_DHCP_START}"
        ui_ask DHCP_END "Última IP entregada por DHCP" "${DHCP_END:-$SUGGESTED_DHCP_END}"
    fi
}

# ==============================================================================
# CONFIGURACIÓN OPCIONAL DE IP FIJA EN DEBIAN 13 (1 TARJETA O 2 TARJETAS)
# ==============================================================================
apply_static_ip_if_requested() {
    [ "$CONFIGURE_STATIC_IP" = "1" ] || return 0
    ui_section "Red" "Aplicando dirección IP fija (${DC_IP}/${NET_PREFIX} en ${NET_IFACE})"

    if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
        local conn_name
        conn_name=$(nmcli -t -f NAME,DEVICE con show --active 2>/dev/null | awk -F: -v d="$NET_IFACE" '$2==d {print $1; exit}')
        if [ -z "$conn_name" ]; then
            conn_name=$(nmcli -t -f NAME,DEVICE con show 2>/dev/null | awk -F: -v d="$NET_IFACE" '$2==d {print $1; exit}')
        fi
        if [ -z "$conn_name" ]; then
            conn_name="aula-lan-${NET_IFACE}"
            ui_run "Creando perfil NetworkManager (${conn_name})" \
                nmcli con add type ethernet ifname "$NET_IFACE" con-name "$conn_name"
        fi
        if [ "$NET_MODE" = "dual" ]; then
            ui_run "Configurando IP fija LAN sin ruta por defecto en NetworkManager (${conn_name})" \
                nmcli con mod "$conn_name" ipv4.method manual ipv4.addresses "${DC_IP}/${NET_PREFIX}" ipv4.gateway "" ipv4.never-default yes ipv4.dns "127.0.0.1 ${DNS_FORWARDER}" connection.autoconnect yes
        else
            ui_run "Configurando IP fija en NetworkManager (${conn_name})" \
                nmcli con mod "$conn_name" ipv4.method manual ipv4.addresses "${DC_IP}/${NET_PREFIX}" ipv4.gateway "$GATEWAY" ipv4.dns "127.0.0.1 ${DNS_FORWARDER}" connection.autoconnect yes
        fi
        ui_run "Activando conexión ${conn_name}" nmcli con up "$conn_name"
        return 0
    fi

    if systemctl is-active --quiet systemd-networkd 2>/dev/null; then
        mkdir -p /etc/systemd/network
        if [ "$NET_MODE" = "dual" ]; then
            cat << EOF_NETD_DUAL > "/etc/systemd/network/10-aula-${NET_IFACE}.network"
[Match]
Name=${NET_IFACE}

[Network]
Address=${DC_IP}/${NET_PREFIX}
DNS=127.0.0.1
DNS=${DNS_FORWARDER}
EOF_NETD_DUAL
        else
            cat << EOF_NETD > "/etc/systemd/network/10-aula-${NET_IFACE}.network"
[Match]
Name=${NET_IFACE}

[Network]
Address=${DC_IP}/${NET_PREFIX}
Gateway=${GATEWAY}
DNS=127.0.0.1
DNS=${DNS_FORWARDER}
EOF_NETD
        fi
        ui_run "Reiniciando systemd-networkd" systemctl restart systemd-networkd
        return 0
    fi

    if [ -f /etc/network/interfaces ] && command -v ifup >/dev/null 2>&1; then
        cp -f /etc/network/interfaces "/etc/network/interfaces.bak.$(date +%s)"
        mkdir -p /etc/network/interfaces.d
        grep -qE '^source(-directory)?[[:space:]]+/etc/network/interfaces\.d' /etc/network/interfaces || echo "source /etc/network/interfaces.d/*" >> /etc/network/interfaces
        # Eliminar cualquier bloque previo de NET_IFACE sin dejar opciones huérfanas
        python3 - "$NET_IFACE" << 'PYIF'
import re, sys
iface = sys.argv[1]
path = "/etc/network/interfaces"
with open(path, "r", encoding="utf-8") as f:
    lines = f.readlines()
out = []
skip_stanza = False
for line in lines:
    stripped = line.strip()
    if skip_stanza:
        if stripped == "" or re.match(r"^(auto|allow-|iface|mapping|source|source-directory)\b", stripped):
            skip_stanza = False
        else:
            continue
    if re.match(rf"^(auto|allow-hotplug)\s+{re.escape(iface)}(\s|$)", stripped):
        continue
    if re.match(rf"^iface\s+{re.escape(iface)}\s+", stripped):
        skip_stanza = True
        continue
    out.append(line)
with open(path, "w", encoding="utf-8") as f:
    f.writelines(out)
PYIF
        if [ "$NET_MODE" = "dual" ]; then
            cat << EOF_IFUP_DUAL > "/etc/network/interfaces.d/50-aula-${NET_IFACE}"
auto ${NET_IFACE}
iface ${NET_IFACE} inet static
    address ${DC_IP}/${NET_PREFIX}
EOF_IFUP_DUAL
        else
            cat << EOF_IFUP > "/etc/network/interfaces.d/50-aula-${NET_IFACE}"
auto ${NET_IFACE}
iface ${NET_IFACE} inet static
    address ${DC_IP}/${NET_PREFIX}
    gateway ${GATEWAY}
    dns-nameservers 127.0.0.1 ${DNS_FORWARDER}
    dns-search ${DOMAIN}
EOF_IFUP
        fi
        ui_run "Aplicando interfaz ${NET_IFACE} (ifupdown)" bash -c "ifdown '${NET_IFACE}' 2>/dev/null || true; pkill -f '[d]hclient.*${NET_IFACE}' 2>/dev/null || true; ip addr flush dev '${NET_IFACE}' 2>/dev/null || true; ifup --force '${NET_IFACE}'"
    else
        ui_warn "No se detectó NetworkManager, systemd-networkd ni ifupdown; configura ${DC_IP}/${NET_PREFIX} manualmente."
    fi
}

# ==============================================================================
# NAT PERSISTENTE PARA TOPOLOGÍA DE 2 TARJETAS (LAN -> WAN)
# ==============================================================================
configure_dual_nic_nat() {
    [ "$NET_MODE" = "dual" ] && [ -n "$WAN_IFACE" ] || return 0
    ui_section "Red (NAT)" "Activando enrutamiento y NAT (${NET_IFACE} → ${WAN_IFACE})" \
        "Permite que los equipos clientes en ${SUBNET_ADDR}/${NET_PREFIX} salgan a internet a través de ${WAN_IFACE}."

    if ! command -v nft >/dev/null 2>&1; then
        ui_run "Instalando nftables para NAT persistente" env DEBIAN_FRONTEND=noninteractive apt-get install -y nftables
    fi

    ui_step "Activando IP forwarding persistente (/etc/sysctl.d/99-aula-nat.conf)"
    echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-aula-nat.conf
    sysctl -p /etc/sysctl.d/99-aula-nat.conf >> "$INSTALL_LOG" 2>&1
    ui_ok "IP forwarding activo (net.ipv4.ip_forward=1)"

    ui_step "Escribiendo reglas NAT en /etc/nftables.d/aula-nat.conf"
    mkdir -p /etc/nftables.d
    cat << EOF_NFT > /etc/nftables.d/aula-nat.conf
# Generado por Aula Libre Server Installer (NAT LAN -> WAN)
table ip aula_nat
delete table ip aula_nat
table ip aula_nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;
        ip saddr ${SUBNET_ADDR}/${NET_PREFIX} oifname "${WAN_IFACE}" masquerade
    }
}

table inet aula_forward
delete table inet aula_forward
table inet aula_forward {
    chain forward {
        type filter hook forward priority filter; policy accept;
        iifname "${NET_IFACE}" oifname "${WAN_IFACE}" accept
        iifname "${WAN_IFACE}" oifname "${NET_IFACE}" ct state established,related accept
    }
}
EOF_NFT

    if [ ! -f /etc/nftables.conf ]; then
        cat << 'EOF_NFT_MAIN' > /etc/nftables.conf
#!/usr/sbin/nft -f
flush ruleset
include "/etc/nftables.d/*.conf"
EOF_NFT_MAIN
        chmod 0755 /etc/nftables.conf
    elif ! grep -q '/etc/nftables.d/\*\.conf' /etc/nftables.conf; then
        echo 'include "/etc/nftables.d/*.conf"' >> /etc/nftables.conf
    fi

    ui_run "Habilitando y cargando reglas NAT en nftables" bash -c "systemctl enable nftables && nft -f /etc/nftables.conf"
    ui_ok "NAT activo y persistente: ${SUBNET_ADDR}/${NET_PREFIX} (${NET_IFACE}) → ${WAN_IFACE}"
}

# ==============================================================================
# PASO 5: RESUMEN EDITABLE Y CONFIRMACIÓN
# ==============================================================================
step_5_review_and_confirm() {
    while true; do
        local last_n mods_label=""
        last_n=$(printf '%02d' "$TOTAL_PCS")
        [ "$MOD_1" = "1" ] && mods_label+="Samba-AD "
        [ "$MOD_2" = "1" ] && mods_label+="DHCP+DDNS "
        [ "$MOD_3" = "1" ] && mods_label+="Cockpit+Vigía+GPO "
        [ "$MOD_4" = "1" ] && mods_label+="FreeRADIUS "
        [ "$MOD_5" = "1" ] && mods_label+="Pi-hole "
        [ "$MOD_6" = "1" ] && mods_label+="Caché-Pacman(:${PACMAN_CACHE_PORT}) "

        ui_section "Paso 5/5" "Resumen de Instalación" \
            "Revisa todo antes de modificar el sistema. Puedes editar cualquier sección."

        printf '  %s╭────────────────────────────────────────────────────────────────────%s\n' "${C_CYAN}" "${C_RESET}"
        ui_box_line "Institución" "${SCHOOL_NAME}"
        ui_box_line "Servidor FQDN" "${DC_HOSTNAME}.${DOMAIN}"
        ui_box_line "Dominio AD" "${REALM} (Workgroup: ${WORKGROUP})"
        ui_box_line "Política claves" "$([ "$AD_PWD_PROFILE" = "strict" ] && echo "Estricta (8+, compleja, 90d, bloqueo 5 intentos)" || echo "Escolar (4+, sencilla sin símbolos, no vencen, sin bloqueo)")"
        if [ "$NET_MODE" = "dual" ]; then
            ui_box_line "Modo de red" "2 tarjetas: WAN=${WAN_IFACE} (intacta) + LAN=${NET_IFACE} (NAT)"
            ui_box_line "Red LAN aula" "${NET_IFACE} → ${DC_IP}/${NET_PREFIX} (GW clientes: ${GATEWAY})"
        else
            ui_box_line "Interfaz / IP" "${NET_IFACE} → ${DC_IP}/${NET_PREFIX} (GW: ${GATEWAY})"
        fi
        ui_box_line "IP fija auto" "$([ "$CONFIGURE_STATIC_IP" = "1" ] && echo "Sí (se aplicará ahora)" || echo "No (conservar actual)")"
        if [ "$MOD_2" = "1" ]; then
            ui_box_line "Rango DHCP" "${DHCP_START} - ${DHCP_END} (Zona: ${REV_ZONE})"
        fi
        ui_box_line "Equipos clientes" "${HOST_PREFIX}01 .. ${HOST_PREFIX}${last_n} (${TOTAL_PCS} estaciones)"
        ui_box_line "Exentos Vigía" "Grupo '${EXEMPT_GROUP}'${ADMIN_USER:+ + usuario '${ADMIN_USER}'}"
        ui_box_line "Módulos" "${mods_label}"
        printf '  %s╰────────────────────────────────────────────────────────────────────%s\n' "${C_CYAN}" "${C_RESET}"

        echo ""
        printf '  %s[S]%s Iniciar instalación   %s[1]%s Identidad   %s[2]%s Red   %s[3]%s Lab   %s[4]%s Módulos   %s[0]%s Cancelar\n' \
            "${C_GREEN}" "${C_RESET}" "${C_CYAN}" "${C_RESET}" "${C_CYAN}" "${C_RESET}" \
            "${C_CYAN}" "${C_RESET}" "${C_CYAN}" "${C_RESET}" "${C_RED}" "${C_RESET}"
        echo ""
        local act=""
        ui_ask act "Acción" "S"
        case "$act" in
            s|S|si|SI|y|Y) return 0 ;;
            1) step_1_identity ;;
            2) step_2_network ;;
            3) step_3_lab ;;
            4) step_4_modules ;;
            0|q|Q) ui_warn "Instalación cancelada sin realizar cambios."; exit 0 ;;
            *) ui_warn "Elige S, 1, 2, 3, 4 o 0." ;;
        esac
    done
}

# ==============================================================================
# VERIFICACIÓN FINAL DE SALUD
# ==============================================================================
final_health_check() {
    ui_section "Verificación" "Comprobación final de servicios" \
        "Validando que cada componente instalado esté arriba y respondiendo."

    check_svc() {
        local svc="$1" label="$2"
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            ui_ok "${label} (${svc}: activo)"
        else
            ui_err "${label} (${svc}: INACTIVO — revisa: journalctl -u ${svc} -n 30)"
        fi
    }

    [ "$MOD_1" = "1" ] && {
        check_svc samba-ad-dc "Samba Active Directory DC"
        check_svc chrony "Servidor NTP (reloj AD y clientes DHCP)"
        check_svc avahi-daemon "Avahi mDNS (resolución *.local)"
        if host -t SRV "_ldap._tcp.${DOMAIN}" 127.0.0.1 >/dev/null 2>&1; then
            ui_ok "DNS interno AD resuelve _ldap._tcp.${DOMAIN}"
        else
            ui_warn "DNS _ldap._tcp.${DOMAIN} aún no respondió (revisa /etc/resolv.conf)"
        fi
    }
    [ "$MOD_2" = "1" ] && {
        if systemctl is-active --quiet isc-dhcp-server 2>/dev/null; then
            ui_ok "Servidor DHCP + DDNS (isc-dhcp-server: activo)"
        else
            local cur_dhcp_ips=""
            cur_dhcp_ips=$(ip -o -4 addr show dev "${NET_IFACE}" 2>/dev/null | awk '{print $4}' | tr '\n' ' ' | sed 's/ $//')
            if [ -z "$cur_dhcp_ips" ] || ! python3 -c 'import ipaddress,sys; net=ipaddress.ip_network(sys.argv[1],strict=False); sys.exit(0 if any(ipaddress.ip_interface(c).ip in net for c in sys.argv[2:]) else 1)' "${SUBNET_ADDR}/${NET_PREFIX}" $cur_dhcp_ips 2>/dev/null; then
                ui_warn "Servidor DHCP + DDNS (pendiente: ${NET_IFACE} tiene [${cur_dhcp_ips:-sin IPv4}]; arrancará al pasar a ${DC_IP}/${NET_PREFIX})"
            else
                ui_err "Servidor DHCP + DDNS (isc-dhcp-server: INACTIVO — revisa: journalctl -u isc-dhcp-server -n 30)"
            fi
        fi
    }
    [ "$MOD_3" = "1" ] && {
        check_svc cockpit.socket "Cockpit Web (:9090)"
        check_svc aula-vigia.service "Servidor REST Aula Vigía (:${API_PORT})"
        if curl -fsS --max-time 3 "http://127.0.0.1:${API_PORT}/api/config" >/dev/null 2>&1; then
            ui_ok "API REST responde correctamente en http://127.0.0.1:${API_PORT}/api/config"
        else
            ui_err "La API de Aula Vigía no respondió en :${API_PORT}"
        fi
        if mountpoint -q /opt/aula-libre/data/screens; then
            ui_ok "Capturas de pantalla montadas en RAM (tmpfs 32M — SSD protegido)"
        fi
    }
    [ "$MOD_4" = "1" ] && check_svc freeradius "FreeRADIUS 3.0 (802.1X)"
    [ "$MOD_5" = "1" ] && check_svc pihole-FTL "Pi-hole DNS (:5300)"
    [ "$MOD_6" = "1" ] && check_svc nginx "Caché local de Pacman (:${PACMAN_CACHE_PORT})"
    if [ "$NET_MODE" = "dual" ] && [ -n "$WAN_IFACE" ]; then
        if [ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null || echo 0)" = "1" ] && nft list table ip aula_nat >/dev/null 2>&1; then
            ui_ok "Enrutamiento + NAT activos (${NET_IFACE} → ${WAN_IFACE})"
        else
            ui_warn "NAT (${NET_IFACE} → ${WAN_IFACE}) no verificado — revisa: nft list ruleset"
        fi
    fi

    local last_n
    last_n=$(printf '%02d' "$TOTAL_PCS")
    echo ""
    printf '%s\n' "${C_GREEN}╭──────────────────────────────────────────────────────────────────────╮${C_RESET}"
    printf '%s\n' "${C_GREEN}│${C_RESET}  ${C_BOLD}${C_WHITE}✔ INSTALACIÓN DE AULA LIBRE COMPLETADA${C_RESET}                             ${C_GREEN}│${C_RESET}"
    printf '%s\n' "${C_GREEN}╰──────────────────────────────────────────────────────────────────────╯${C_RESET}"
    local cur_live_ip=""
    if [ "$NET_MODE" = "dual" ] && [ -n "$WAN_IFACE" ]; then
        cur_live_ip=$(ip -o -4 addr show dev "${WAN_IFACE}" 2>/dev/null | awk '{print $4; exit}' | cut -d/ -f1 || true)
        if [ -n "$cur_live_ip" ]; then
            ui_box_line "Panel Cockpit" "https://${cur_live_ip}:9090 (WAN)  •  https://${DC_IP}:9090 (LAN)"
        else
            ui_box_line "Panel Cockpit" "https://${DC_IP}:9090  (o https://${DC_HOSTNAME}.local:9090)"
        fi
    else
        cur_live_ip=$(ip -o -4 addr show dev "${NET_IFACE}" 2>/dev/null | awk '{print $4; exit}' | cut -d/ -f1 || true)
        if [ -n "$cur_live_ip" ] && [ "$cur_live_ip" != "$DC_IP" ]; then
            ui_box_line "Panel Cockpit" "https://${cur_live_ip}:9090  (o https://${DC_IP}:9090 al aplicar IP fija)"
        else
            ui_box_line "Panel Cockpit" "https://${DC_IP}:9090  (o https://${DC_HOSTNAME}.local:9090)"
        fi
    fi
    ui_box_line "API Aula Vigía" "http://${DC_IP}:${API_PORT}"
    ui_box_line "Dominio AD" "${REALM} (Admin: Administrator@${REALM})"
    if [ "$AD_PASS_AUTO" = "1" ] && [ -n "$AD_ADMIN_PASS" ]; then
        ui_box_line "Clave generada" "${AD_ADMIN_PASS}  (¡ANÓTALA AHORA!)"
    fi
    ui_box_line "Nombres equipos" "${HOST_PREFIX}01 .. ${HOST_PREFIX}${last_n}"
    ui_box_line "Config cliente" "/opt/aula-libre/aula-cliente.conf"
    ui_box_line "Log completo" "${INSTALL_LOG}"
    echo ""
    ui_info "Siguiente paso: entra a ${C_CYAN}https://${DC_IP}:9090${C_RESET}, activa 'Acceso administrativo' y abre ${C_WHITE}Políticas AD (GPO)${C_RESET} y ${C_WHITE}Aula Vigía v2${C_RESET}."
    echo ""
}

# ==============================================================================
# FLUJO PRINCIPAL
# ==============================================================================
preflight_checks
step_1_identity
step_2_network
step_3_lab
step_4_modules
step_5_review_and_confirm

export DC_HOSTNAME DOMAIN REALM WORKGROUP AD_ADMIN_PASS AD_PWD_PROFILE NET_MODE WAN_IFACE NET_IFACE SERVER_CIDR DC_IP NET_PREFIX \
       SUBNET_ADDR NETMASK BROADCAST_ADDR REV_ZONE GATEWAY DHCP_START DHCP_END \
       DNS_FORWARDER SCHOOL_NAME HOST_PREFIX TOTAL_PCS EXEMPT_GROUP ADMIN_USER API_PORT \
       ENABLE_API_TOKEN PACMAN_CACHE_PORT

apply_static_ip_if_requested
configure_dual_nic_nat

for mod in \
    "01-base-samba-ad.sh" \
    "02-dhcp-ddns.sh" \
    "03-cockpit-aula.sh" \
    "04-opt-freeradius.sh" \
    "05-opt-pihole.sh" \
    "06-opt-pacman-cache.sh"
do
    # shellcheck source=/dev/null
    source "${MODULES_DIR}/${mod}"
done

[ "$MOD_1" = "1" ] && run_mod_01_samba_ad
[ "$MOD_2" = "1" ] && run_mod_02_dhcp_ddns
[ "$MOD_3" = "1" ] && run_mod_03_cockpit_aula
[ "$MOD_4" = "1" ] && run_mod_04_freeradius
[ "$MOD_5" = "1" ] && run_mod_05_pihole
[ "$MOD_6" = "1" ] && run_mod_06_pacman_cache

# Generar archivo aula.conf sugerido para el orquestador cliente (aula.sh)
mkdir -p /opt/aula-libre
PAC_CACHE_LINE=""
[ "$MOD_6" = "1" ] && PAC_CACHE_LINE="http://${DC_IP}:${PACMAN_CACHE_PORT}"
cat << EOF_CLIENT_CONF > /opt/aula-libre/aula-cliente.conf
# Copia este archivo como 'aula.conf' junto a aula.sh en tu equipo de administración
SCHOOL_NAME="${SCHOOL_NAME}"
LAB_SUBTITLE="Laboratorio de Tecnología e Informática"
SDDM_THEME_ID="aula-libre"
DOMAIN="${DOMAIN}"
REALM="${REALM}"
DC_HOSTNAME="${DC_HOSTNAME}"
DC_FQDN="${DC_HOSTNAME}.${DOMAIN}"
SERVER_IP="${DC_IP}"
API_PORT="${API_PORT}"
SERVER_URL="http://${DC_IP}:${API_PORT}"
PACMAN_CACHE_URL="${PAC_CACHE_LINE}"
HOST_PREFIX="${HOST_PREFIX}"
EQUIPOS_TOTAL=${TOTAL_PCS}
USUARIO="estudiante"
DC_SSH_USER="${SUDO_USER:-root}"
TIMEZONE="America/Bogota"
KEYMAP_CONSOLE="la-latin1"
KEYMAP_X11="latam"
LOCALE="es_CO.UTF-8"
AGENTE_VER="2.5-gpo"
EOF_CLIENT_CONF
chmod 0644 /opt/aula-libre/aula-cliente.conf

final_health_check
unset AD_ADMIN_PASS
