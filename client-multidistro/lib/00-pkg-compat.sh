#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 00 (Multi-Distro): helpers de compatibilidad para Arch (pacman), Fedora (dnf) y Debian/Kubuntu (apt)
# Se inyecta al inicio del script remoto para que los módulos 01..04 funcionen sin depender de una sola distro.

payload_pkg_helpers() {
cat << 'EOF_PKG_HELPERS'
# --- Detección automática de distribución y gestor de paquetes ---
AULA_DISTRO_ID="unknown"
AULA_PKG_MGR=""
if [ -r /etc/os-release ]; then
    # shellcheck source=/dev/null
    source /etc/os-release
    AULA_DISTRO_ID="${ID:-unknown}"
fi

if command -v pacman >/dev/null 2>&1; then
    AULA_PKG_MGR="pacman"
elif command -v dnf >/dev/null 2>&1; then
    AULA_PKG_MGR="dnf"
elif command -v apt-get >/dev/null 2>&1; then
    AULA_PKG_MGR="apt"
fi

_AULA_H=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
echo "[$_AULA_H] Distro detectada: ${PRETTY_NAME:-$AULA_DISTRO_ID} (gestor: ${AULA_PKG_MGR:-desconocido})"

AULA_APT_UPDATED=0

aula_selinux_relabel() {
    if command -v restorecon >/dev/null 2>&1; then
        restorecon -RF "$@" >/dev/null 2>&1 || true
    fi
}

# Traduce nombres lógicos de paquetes a los reales de cada distro e instala de forma idempotente
aula_pkg_install() {
    local -a pkgs=()
    local item
    for item in "$@"; do
        case "$AULA_PKG_MGR" in
            pacman)
                case "$item" in
                    sddm)        pkgs+=(sddm sddm-kcm) ;;
                    avahi)       pkgs+=(avahi nss-mdns) ;;
                    earlyoom)    pkgs+=(earlyoom) ;;
                    ethtool)     pkgs+=(ethtool) ;;
                    spectacle)   pkgs+=(spectacle) ;;
                    imagemagick) pkgs+=(imagemagick) ;;
                    curl)        pkgs+=(curl) ;;
                    tk)          pkgs+=(tk) ;;
                    ldap)        pkgs+=(python-ldap3 python-gssapi python-cryptography) ;;
                    shares)      pkgs+=(cifs-utils nfs-utils) ;;
                    ad_join)     pkgs+=(samba krb5 sssd openldap cyrus-sasl-gssapi) ;;
                    *)           pkgs+=("$item") ;;
                esac
                ;;
            dnf)
                case "$item" in
                    sddm)        pkgs+=(sddm sddm-kcm) ;;
                    avahi)       pkgs+=(avahi nss-mdns) ;;
                    earlyoom)    pkgs+=(earlyoom) ;;
                    ethtool)     pkgs+=(ethtool) ;;
                    spectacle)   pkgs+=(spectacle) ;;
                    imagemagick) pkgs+=(ImageMagick) ;;
                    curl)        pkgs+=(curl) ;;
                    tk)          pkgs+=(python3-tkinter) ;;
                    ldap)        pkgs+=(python3-ldap3 python3-gssapi python3-cryptography) ;;
                    shares)      pkgs+=(cifs-utils nfs-utils) ;;
                    ad_join)     pkgs+=(samba-common-tools krb5-workstation sssd sssd-ad sssd-tools oddjob oddjob-mkhomedir authselect) ;;
                    *)           pkgs+=("$item") ;;
                esac
                ;;
            apt)
                case "$item" in
                    sddm)        pkgs+=(sddm kde-config-sddm) ;;
                    avahi)       pkgs+=(avahi-daemon libnss-mdns) ;;
                    earlyoom)    pkgs+=(earlyoom) ;;
                    ethtool)     pkgs+=(ethtool) ;;
                    spectacle)   pkgs+=(kde-spectacle) ;;
                    imagemagick) pkgs+=(imagemagick) ;;
                    curl)        pkgs+=(curl) ;;
                    tk)          pkgs+=(python3-tk) ;;
                    ldap)        pkgs+=(python3-ldap3 python3-gssapi python3-cryptography) ;;
                    shares)      pkgs+=(cifs-utils nfs-common) ;;
                    ad_join)     pkgs+=(samba-common-bin krb5-user sssd sssd-ad sssd-tools libpam-sss libnss-sss) ;;
                    *)           pkgs+=("$item") ;;
                esac
                ;;
            *)
                echo "[$(uname -n | cut -d. -f1)] ERROR: gestor de paquetes no soportado (requiere pacman, dnf o apt-get)." >&2
                return 1
                ;;
        esac
    done

    [ "${#pkgs[@]}" -eq 0 ] && return 0

    case "$AULA_PKG_MGR" in
        pacman)
            if [ -f /var/lib/pacman/db.lck ]; then
                local _w=0
                while pgrep -x pacman >/dev/null 2>&1 && [ "$_w" -lt 30 ]; do sleep 2; _w=$((_w + 2)); done
                [ -f /var/lib/pacman/db.lck ] && ! pgrep -x pacman >/dev/null 2>&1 && rm -f /var/lib/pacman/db.lck
            fi
            pacman -S --noconfirm --needed "${pkgs[@]}" >/dev/null
            ;;
        dnf)
            dnf install -y --skip-unavailable "${pkgs[@]}" >/dev/null 2>&1 \
                || dnf install -y "${pkgs[@]}" >/dev/null
            ;;
        apt)
            if [ "$AULA_APT_UPDATED" = "0" ]; then
                DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
                AULA_APT_UPDATED=1
            fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}" >/dev/null
            ;;
    esac
}

aula_pkg_upgrade() {
    echo "[$(uname -n | cut -d. -f1)] Actualizando paquetes del sistema (${AULA_PKG_MGR})..."
    case "$AULA_PKG_MGR" in
        pacman) pacman -Syu --noconfirm ;;
        dnf)    dnf upgrade -y ;;
        apt)    DEBIAN_FRONTEND=noninteractive apt-get update && DEBIAN_FRONTEND=noninteractive apt-get upgrade -y ;;
        *)      echo "Gestor no soportado para actualización." >&2; return 1 ;;
    esac
}

aula_configure_nss_mdns() {
    [ -f /etc/nsswitch.conf ] || return 0
    if ! grep -qE '^hosts:.*mdns(4)?_minimal' /etc/nsswitch.conf; then
        local mod_name="mdns4_minimal"
        [ "$AULA_PKG_MGR" = "pacman" ] && mod_name="mdns_minimal"
        sed -i -E "s/^hosts:[[:space:]]*mymachines[[:space:]]+/hosts: mymachines ${mod_name} [NOTFOUND=return] /; t; s/^hosts:[[:space:]]*files[[:space:]]+/hosts: files ${mod_name} [NOTFOUND=return] /" /etc/nsswitch.conf
    fi
}
EOF_PKG_HELPERS
}
