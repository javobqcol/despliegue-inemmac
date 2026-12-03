#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Aula Libre — Instalador Modular de Servidor Escolar (Debian 13 / Trixie)
# Licencia: GNU General Public License v3.0 o posterior (ver archivo LICENSE)
set -euo pipefail

if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "ERROR: ejecuta este instalador como root (sudo ./install-server.sh)." >&2
    exit 1
fi

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
MODULES_DIR="${SCRIPT_DIR}/modules"
TEMPLATES_DIR="${SCRIPT_DIR}/templates"
export SCRIPT_DIR MODULES_DIR TEMPLATES_DIR

# Autodetección básica de red actual para ofrecer valores sugeridos sensatos
DEFAULT_IFACE=$(ip -o -4 route show to default 2>/dev/null | awk '{print $5; exit}' || true)
[ -z "$DEFAULT_IFACE" ] && DEFAULT_IFACE=$(ip -o -4 addr show scope global 2>/dev/null | awk '{print $2; exit}' || echo "eth0")
DEFAULT_CIDR=$(ip -o -4 addr show dev "$DEFAULT_IFACE" 2>/dev/null | awk '{print $4; exit}' || echo "192.168.10.10/24")
DEFAULT_GW=$(ip -o -4 route show to default 2>/dev/null | awk '{print $3; exit}' || true)

DC_HOSTNAME="${DC_HOSTNAME:-dc01}"
DOMAIN="${DOMAIN:-aula.colegio.local}"
NET_IFACE="${NET_IFACE:-$DEFAULT_IFACE}"
SERVER_CIDR="${SERVER_CIDR:-$DEFAULT_CIDR}"
DNS_FORWARDER="${DNS_FORWARDER:-1.1.1.1}"
SCHOOL_NAME="${SCHOOL_NAME:-Laboratorio de Informática}"
HOST_PREFIX="${HOST_PREFIX:-LAB-}"
TOTAL_PCS="${TOTAL_PCS:-25}"
EXEMPT_GROUP="${EXEMPT_GROUP:-Docentes}"
ADMIN_USER="${ADMIN_USER:-}"
API_PORT="${API_PORT:-8765}"

echo "============================================================"
echo "  AULA LIBRE — INSTALADOR MODULAR DE SERVIDOR (GPL v3)"
echo "============================================================"
echo "Presiona Enter para aceptar el valor sugerido entre [corchetes]."
echo ""

echo "--- 1. Identidad del Servidor y Dominio Active Directory ---"
read -r -p "Nombre corto del servidor (ej. dc01, srv-aula) [${DC_HOSTNAME}]: " inp; DC_HOSTNAME="${inp:-$DC_HOSTNAME}"
DC_HOSTNAME="${DC_HOSTNAME%%.*}"
read -r -p "Dominio DNS / Active Directory (ej. aula.colegio.local) [${DOMAIN}]: " inp; DOMAIN="${inp:-$DOMAIN}"
DOMAIN="${DOMAIN,,}"
REALM="${DOMAIN^^}"
DEFAULT_WG=$(printf '%s' "${DOMAIN%%.*}" | tr '[:lower:]' '[:upper:]' | cut -c1-15)
WORKGROUP="${WORKGROUP:-$DEFAULT_WG}"
read -r -p "Workgroup NetBIOS (máx. 15 caracteres) [${WORKGROUP}]: " inp; WORKGROUP="${inp:-$WORKGROUP}"
WORKGROUP="${WORKGROUP^^}"

echo ""
echo "--- 2. Red y Segmento LAN ---"
read -r -p "Interfaz de red LAN [${NET_IFACE}]: " inp; NET_IFACE="${inp:-$NET_IFACE}"
read -r -p "IP fija y máscara CIDR del servidor (ej. 192.168.10.10/24) [${SERVER_CIDR}]: " inp; SERVER_CIDR="${inp:-$SERVER_CIDR}"

# Calcular automáticamente subred, máscara, broadcast y rango DHCP sugerido con Python ipaddress
eval "$(python3 - "$SERVER_CIDR" "${DEFAULT_GW:-}" << 'PYNET'
import ipaddress, shlex, sys
cidr = sys.argv[1].strip()
gw_in = sys.argv[2].strip()
try:
    iface = ipaddress.IPv4Interface(cidr)
except ValueError as exc:
    sys.stderr.write(f"ERROR: IP/CIDR inválida ({cidr}): {exc}\n")
    sys.exit(1)
net = iface.network
hosts = list(net.hosts())
gw = gw_in if gw_in else (str(hosts[0]) if hosts else str(iface.ip))
# Sugerir rango DHCP seguro evitando IP del servidor y gateway
start_idx = min(49, max(0, len(hosts) - 10))
end_idx = min(219, max(start_idx, len(hosts) - 2))
dhcp_start = str(hosts[start_idx]) if hosts else str(iface.ip)
dhcp_end = str(hosts[end_idx]) if hosts else str(iface.ip)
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
)"

GATEWAY="${GATEWAY:-$SUGGESTED_GW}"
DHCP_START="${DHCP_START:-$SUGGESTED_DHCP_START}"
DHCP_END="${DHCP_END:-$SUGGESTED_DHCP_END}"

echo "   -> Segmento detectado: ${SUBNET_ADDR}/${NET_PREFIX} (máscara ${NETMASK}, broadcast ${BROADCAST_ADDR})"
read -r -p "Puerta de enlace / router [${GATEWAY}]: " inp; GATEWAY="${inp:-$GATEWAY}"
read -r -p "Inicio rango DHCP [${DHCP_START}]: " inp; DHCP_START="${inp:-$DHCP_START}"
read -r -p "Fin rango DHCP [${DHCP_END}]: " inp; DHCP_END="${inp:-$DHCP_END}"
read -r -p "DNS forwarder externo (si no instalas Pi-hole) [${DNS_FORWARDER}]: " inp; DNS_FORWARDER="${inp:-$DNS_FORWARDER}"

echo ""
echo "--- 3. Laboratorio y Nomenclatura de Equipos ---"
echo "   Sugerencia de nombres: usa un prefijo corto + guion (ej. LAB-, PC-, AULA-, ARCH-)"
echo "   Los equipos del salón deberán nombrarse ${HOST_PREFIX}01, ${HOST_PREFIX}02, ..., ${HOST_PREFIX}${TOTAL_PCS}."
read -r -p "Nombre de la institución / laboratorio [${SCHOOL_NAME}]: " inp; SCHOOL_NAME="${inp:-$SCHOOL_NAME}"
read -r -p "Prefijo de nombres para los equipos clientes [${HOST_PREFIX}]: " inp; HOST_PREFIX="${inp:-$HOST_PREFIX}"
HOST_PREFIX="${HOST_PREFIX^^}"
read -r -p "Cantidad total de equipos clientes [${TOTAL_PCS}]: " inp; TOTAL_PCS="${inp:-$TOTAL_PCS}"
read -r -p "Grupo AD exento de bloqueos de Aula Vigía [${EXEMPT_GROUP}]: " inp; EXEMPT_GROUP="${inp:-$EXEMPT_GROUP}"
read -r -p "Usuario docente/administrador adicional exento (opcional, vacío=ninguno) [${ADMIN_USER}]: " inp; ADMIN_USER="${inp:-$ADMIN_USER}"
read -r -p "Puerto API REST de Aula Vigía [${API_PORT}]: " inp; API_PORT="${inp:-$API_PORT}"

export DC_HOSTNAME DOMAIN REALM WORKGROUP NET_IFACE SERVER_CIDR DC_IP NET_PREFIX \
       SUBNET_ADDR NETMASK BROADCAST_ADDR REV_ZONE GATEWAY DHCP_START DHCP_END \
       DNS_FORWARDER SCHOOL_NAME HOST_PREFIX TOTAL_PCS EXEMPT_GROUP ADMIN_USER API_PORT

# Selección interactiva de módulos (Núcleo + Opcionales)
SELECTED=""
if command -v whiptail >/dev/null 2>&1; then
    SELECTED=$(whiptail --title "AULA LIBRE — SELECCIÓN DE MÓDULOS DEL SERVIDOR" \
        --checklist "Espacio para marcar/desmarcar • Enter para continuar" 18 78 5 \
        "1" "[NÚCLEO]   Samba AD DC + Shares + ZRAM + SMART" ON \
        "2" "[NÚCLEO]   Servidor DHCP + DDNS automático a Samba AD" ON \
        "3" "[NÚCLEO]   Cockpit + Aula Vigía (tmpfs SSD) + Políticas AD (GPO)" ON \
        "4" "[OPCIONAL] FreeRADIUS (Wi-Fi 802.1X contra Samba AD)" OFF \
        "5" "[OPCIONAL] Pi-hole (Filtro DNS en puerto :5300)" OFF \
        3>&1 1>&2 2>&3) || { echo "Instalación cancelada."; exit 0; }
    SELECTED=$(printf '%s\n' "$SELECTED" | tr -d '"')
else
    echo ""
    echo "Elige los módulos a instalar:"
    for pair in \
        "1:N:Samba AD DC + Shares + ZRAM + SMART (NÚCLEO):S" \
        "2:N:Servidor DHCP + DDNS automático (NÚCLEO):S" \
        "3:N:Cockpit + Aula Vigía (tmpfs) + Políticas AD GPO (NÚCLEO):S" \
        "4:O:FreeRADIUS contra Samba AD (OPCIONAL):N" \
        "5:O:Pi-hole en puerto :5300 (OPCIONAL):N"
    do
        IFS=':' read -r num _kind label def <<< "$pair"
        read -r -p "  ¿Instalar [${num}] ${label}? [${def}]: " ans
        ans="${ans:-$def}"
        case "$ans" in s|S|y|Y|si|SI) SELECTED="${SELECTED} ${num}" ;; esac
    done
fi

if [ -z "${SELECTED// /}" ]; then
    echo "No seleccionaste ningún módulo. Saliendo."
    exit 0
fi

LAST_NUM=$(printf '%02d' "$TOTAL_PCS")
echo ""
echo "============================================================"
echo "  RESUMEN DE INSTALACIÓN"
echo "============================================================"
echo "  Institución: ${SCHOOL_NAME}"
echo "  Servidor:    ${DC_HOSTNAME}.${DOMAIN} (${DC_IP}/${NET_PREFIX} en ${NET_IFACE})"
echo "  Dominio AD:  ${REALM} (Workgroup: ${WORKGROUP})"
echo "  Segmento:    ${SUBNET_ADDR}/${NET_PREFIX} • GW: ${GATEWAY}"
echo "  Rango DHCP:  ${DHCP_START} - ${DHCP_END} (Zona inversa: ${REV_ZONE})"
echo "  Equipos:     ${HOST_PREFIX}01 a ${HOST_PREFIX}${LAST_NUM} (${TOTAL_PCS} estaciones)"
echo "  Exentos:     Grupo '${EXEMPT_GROUP}'${ADMIN_USER:+ + usuario '${ADMIN_USER}'}"
echo "  Módulos:    ${SELECTED}"
echo "============================================================"
read -r -p "¿Confirmas iniciar la instalación? [s/N]: " CONF
case "$CONF" in
    s|S|si|SI|sí|SÍ|y|Y) ;;
    *) echo "Operación cancelada."; exit 0 ;;
esac

for mod in \
    "01-base-samba-ad.sh" \
    "02-dhcp-ddns.sh" \
    "03-cockpit-aula.sh" \
    "04-opt-freeradius.sh" \
    "05-opt-pihole.sh"
do
    # shellcheck source=/dev/null
    source "${MODULES_DIR}/${mod}"
done

for m in $SELECTED; do
    case "$m" in
        1) run_mod_01_samba_ad ;;
        2) run_mod_02_dhcp_ddns ;;
        3) run_mod_03_cockpit_aula ;;
        4) run_mod_04_freeradius ;;
        5) run_mod_05_pihole ;;
    esac
done

# Generar archivo aula.conf sugerido para el orquestador cliente (aula.sh)
mkdir -p /opt/aula-libre
cat << EOF_CLIENT_CONF > /opt/aula-libre/aula-cliente.conf
# Copia este archivo como 'aula.conf' junto a aula.sh en tu equipo de administración
SERVER_URL="http://${DC_IP}:${API_PORT}"
EQUIPOS_TOTAL=${TOTAL_PCS}
HOST_PREFIX="${HOST_PREFIX}"
USUARIO="estudiante"
EOF_CLIENT_CONF
chmod 0644 /opt/aula-libre/aula-cliente.conf

echo ""
echo "============================================================"
echo "  ✔ INSTALACIÓN DEL SERVIDOR FINALIZADA"
echo "============================================================"
echo "  - Cockpit Web:      https://${DC_IP}:9090"
echo "  - Aula Vigía API:   http://${DC_IP}:${API_PORT}/api/config"
echo "  - Nombres equipos:  ${HOST_PREFIX}01 .. ${HOST_PREFIX}${LAST_NUM}"
echo "  - Config cliente:   /opt/aula-libre/aula-cliente.conf"
echo "  - Salud SSD:        sudo smartctl -H /dev/sda"
echo "============================================================"
