#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 00 (Multi-Distro): helpers de compatibilidad para Arch (pacman), Fedora (dnf), Debian/Kubuntu (apt) y openSUSE (zypper)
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
elif command -v zypper >/dev/null 2>&1; then
    AULA_PKG_MGR="zypper"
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
                    gwenview)    pkgs+=(gwenview) ;;
                    okular)      pkgs+=(okular) ;;
                    zram)        pkgs+=(zram-generator pacman-contrib) ;;
                    school_apps)
                        if pacman -Qq libreoffice-fresh >/dev/null 2>&1; then
                            pkgs+=(chromium firefox firefox-i18n-es-es libreoffice-fresh libreoffice-fresh-es ttf-liberation ttf-dejavu noto-fonts krita kolourpaint inkscape gimp vlc gwenview okular)
                        else
                            pkgs+=(chromium firefox firefox-i18n-es-es libreoffice-still libreoffice-still-es ttf-liberation ttf-dejavu noto-fonts krita kolourpaint inkscape gimp vlc gwenview okular)
                        fi
                        ;;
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
                    gwenview)    pkgs+=(gwenview) ;;
                    okular)      pkgs+=(okular) ;;
                    zram)        pkgs+=(zram-generator) ;;
                    school_apps) pkgs+=(chromium firefox firefox-langpacks libreoffice-writer libreoffice-calc libreoffice-impress libreoffice-langpack-es krita kolourpaint inkscape gimp vlc gwenview okular) ;;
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
                    gwenview)    pkgs+=(gwenview) ;;
                    okular)      pkgs+=(okular) ;;
                    zram)        pkgs+=(systemd-zram-generator) ;;
                    school_apps) pkgs+=(chromium firefox-esr firefox-esr-l10n-es-es libreoffice libreoffice-l10n-es krita kolourpaint inkscape gimp vlc gwenview okular) ;;
                    *)           pkgs+=("$item") ;;
                esac
                ;;
            zypper)
                case "$item" in
                    sddm)        pkgs+=(sddm) ;;
                    avahi)       pkgs+=(avahi nss-mdns) ;;
                    earlyoom)    pkgs+=(earlyoom) ;;
                    ethtool)     pkgs+=(ethtool) ;;
                    spectacle)   pkgs+=(spectacle) ;;
                    imagemagick) pkgs+=(ImageMagick) ;;
                    curl)        pkgs+=(curl) ;;
                    tk)          pkgs+=(python3-tk) ;;
                    ldap)        pkgs+=(python3-ldap3 python3-gssapi python3-cryptography) ;;
                    shares)      pkgs+=(cifs-utils nfs-client) ;;
                    ad_join)     pkgs+=(samba-client krb5-client sssd sssd-ad sssd-tools pam-config) ;;
                    gwenview)    pkgs+=(gwenview) ;;
                    okular)      pkgs+=(okular) ;;
                    zram)        pkgs+=(zram-generator) ;;
                    school_apps) pkgs+=(chromium MozillaFirefox MozillaFirefox-translations-common libreoffice libreoffice-l10n-es krita kolourpaint inkscape gimp vlc gwenview okular) ;;
                    *)           pkgs+=("$item") ;;
                esac
                ;;
            *)
                echo "[$(uname -n | cut -d. -f1)] ERROR: gestor de paquetes no soportado (requiere pacman, dnf, apt-get o zypper)." >&2
                return 1
                ;;
        esac
    done

    [ "${#pkgs[@]}" -eq 0 ] && return 0

    aula_pkg_unlock
    case "$AULA_PKG_MGR" in
        pacman)
            if ! pacman -S --noconfirm --needed "${pkgs[@]}" >/dev/null; then
                if [ -f /var/lib/pacman/db.lck ] && ! pgrep -x pacman >/dev/null 2>&1; then
                    aula_pkg_unlock
                    pacman -S --noconfirm --needed "${pkgs[@]}" >/dev/null
                else
                    return 1
                fi
            fi
            ;;
        dnf)
            dnf install -y --skip-unavailable "${pkgs[@]}" >/dev/null 2>&1 \
                || dnf install -y "${pkgs[@]}" >/dev/null
            ;;
        apt)
            if [ "$AULA_APT_UPDATED" = "0" ]; then
                DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=60 update -qq >/dev/null 2>&1 || true
                AULA_APT_UPDATED=1
            fi
            DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=60 install -y -qq "${pkgs[@]}" >/dev/null
            ;;
        zypper)
            if ! zypper --non-interactive --gpg-auto-import-keys install --no-recommends "${pkgs[@]}" >/dev/null 2>&1; then
                local _zp
                for _zp in "${pkgs[@]}"; do
                    aula_pkg_unlock
                    zypper --non-interactive --gpg-auto-import-keys install --no-recommends "$_zp" >/dev/null 2>&1 || true
                done
            fi
            ;;
    esac
}

aula_pkg_unlock() {
    # Detener PackageKit (Discover) que bloquea libalpm/zypp/dnf/dpkg sin aparecer como proceso principal
    systemctl is-active --quiet packagekit.service 2>/dev/null && systemctl stop packagekit.service >/dev/null 2>&1 || true
    local _w=0
    case "$AULA_PKG_MGR" in
        pacman)
            if [ -f /var/lib/pacman/db.lck ]; then
                while pgrep -x pacman >/dev/null 2>&1 && [ "$_w" -lt 60 ]; do sleep 2; _w=$((_w + 2)); done
                [ -f /var/lib/pacman/db.lck ] && ! pgrep -x pacman >/dev/null 2>&1 && rm -f /var/lib/pacman/db.lck
            fi
            ;;
        dnf)
            while pgrep -x 'dnf|dnf5' >/dev/null 2>&1 && [ "$_w" -lt 60 ]; do sleep 2; _w=$((_w + 2)); done
            if [ -f /var/cache/dnf/metadata_lock.pid ]; then
                local _dpid
                _dpid=$(tr -dc '0-9' < /var/cache/dnf/metadata_lock.pid 2>/dev/null || true)
                if [ -z "$_dpid" ] || ! kill -0 "$_dpid" 2>/dev/null; then
                    rm -f /var/cache/dnf/metadata_lock.pid
                fi
            fi
            ;;
        apt)
            while pgrep -x 'apt|apt-get|dpkg|unattended-upgr' >/dev/null 2>&1 && [ "$_w" -lt 60 ]; do sleep 2; _w=$((_w + 2)); done
            if ! pgrep -x 'apt|apt-get|dpkg|unattended-upgr' >/dev/null 2>&1; then
                rm -f /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock /var/cache/apt/archives/lock
                DEBIAN_FRONTEND=noninteractive dpkg --configure -a >/dev/null 2>&1 || true
            fi
            ;;
        zypper)
            while pgrep -x zypper >/dev/null 2>&1 && [ "$_w" -lt 60 ]; do sleep 2; _w=$((_w + 2)); done
            if [ -f /var/run/zypp.pid ]; then
                local _zpid
                _zpid=$(tr -dc '0-9' < /var/run/zypp.pid 2>/dev/null || true)
                if [ -z "$_zpid" ] || ! kill -0 "$_zpid" 2>/dev/null; then
                    rm -f /var/run/zypp.pid
                fi
            fi
            ;;
    esac
}

aula_pkg_upgrade() {
    echo "[$(uname -n | cut -d. -f1)] Actualizando paquetes del sistema (${AULA_PKG_MGR})..."
    aula_pkg_unlock
    case "$AULA_PKG_MGR" in
        pacman) pacman -Syu --noconfirm ;;
        dnf)    dnf upgrade -y ;;
        apt)    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=60 update && DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=60 upgrade -y ;;
        zypper)
            if grep -qi "tumbleweed" /etc/os-release 2>/dev/null; then
                zypper --non-interactive dup
            else
                zypper --non-interactive update
            fi
            ;;
        *)      echo "Gestor no soportado para actualización." >&2; return 1 ;;
    esac
}

aula_configure_nss_mdns() {
    [ -f /etc/nsswitch.conf ] || return 0
    if ! grep -qE '^hosts:.*mdns(4)?_minimal' /etc/nsswitch.conf; then
        local mod_name="mdns4_minimal"
        if [ "$AULA_PKG_MGR" = "pacman" ] || [ "$AULA_PKG_MGR" = "zypper" ]; then
            mod_name="mdns_minimal"
        fi
        sed -i -E "s/^hosts:[[:space:]]*mymachines[[:space:]]+/hosts: mymachines ${mod_name} [NOTFOUND=return] /; t; s/^hosts:[[:space:]]*files[[:space:]]+/hosts: files ${mod_name} [NOTFOUND=return] /" /etc/nsswitch.conf
    fi
}

# Limpieza de bloatware (Akonadi/KMail/juegos/chat/torrents) + suite escolar mínima
aula_debloat_and_school_apps() {
    local h
    h=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
    echo "[$h] === Limpiando bloatware (Akonadi/KDE PIM/extras) e instalando suite escolar ==="
    aula_pkg_unlock

    case "$AULA_PKG_MGR" in
        dnf)
            # Eliminar Akonadi (ahorra ~300 MB RAM + MariaDB por usuario) y apps innecesarias en aula
            dnf remove -y --noautoremove \
                'akonadi*' 'kmail*' 'korganizer*' 'kaddressbook*' 'kontact*' 'akregator*' 'merkuro*' \
                'kdepim*' neochat elisa-player dragon kamoso ktorrent krdc krfb \
                kmahjongg kmines kpat skanpage plasma-welcome mediawriter \
                kcolorchooser kmag kmousetool kmouth >/dev/null 2>&1 || true
            dnf autoremove -y >/dev/null 2>&1 || true
            ;;
        apt)
            DEBIAN_FRONTEND=noninteractive apt-get purge -y \
                'akonadi*' 'kmail*' 'korganizer*' 'kaddressbook*' 'kontact*' 'akregator*' \
                neochat elisa dragonplayer kamoso ktorrent krdc krfb \
                kmahjongg kmines kpat skanpage >/dev/null 2>&1 || true
            DEBIAN_FRONTEND=noninteractive apt-get autoremove -y >/dev/null 2>&1 || true
            ;;
        pacman)
            local -a rem=()
            local pkg
            for pkg in akonadi kmail korganizer kaddressbook kontact akregator merkuro neochat elisa dragon kamoso ktorrent krdc krfb kmahjongg kmines kpat; do
                pacman -Qq "$pkg" >/dev/null 2>&1 && rem+=("$pkg")
            done
            [ "${#rem[@]}" -gt 0 ] && pacman -Rns --noconfirm "${rem[@]}" >/dev/null 2>&1 || true
            ;;
        zypper)
            # 1. Quitar patrones de juegos/PIM sin cascada (para que zypper no los reinstale)
            local -a zpats=()
            local zpat
            for zpat in patterns-games-games patterns-kde-kde_games patterns-kde-kde_pim; do
                rpm -q "$zpat" >/dev/null 2>&1 && zpats+=("$zpat")
            done
            [ "${#zpats[@]}" -gt 0 ] && zypper --non-interactive remove "${zpats[@]}" >/dev/null 2>&1 || true

            # 2. Quitar Akonadi, KDE PIM, chat, juegos y utilidades innecesarias
            local -a zrem=()
            local zpkg
            for zpkg in akonadi akonadi-server akonadi-mime kmail kmailtransport korganizer kaddressbook kontact akregator kleopatra konversation neochat elisa dragonplayer kamoso ktorrent krdc krfb kmahjongg kmines kpat kreversi ksudoku kbounce kbreakout kdiamond kolf kshisen ksquares ktuberling skanpage skanlite; do
                rpm -q "$zpkg" >/dev/null 2>&1 && zrem+=("$zpkg")
            done
            [ "${#zrem[@]}" -gt 0 ] && zypper --non-interactive remove --clean-deps "${zrem[@]}" >/dev/null 2>&1 || true

            # 3. Bloquear patrones de juegos/PIM y Akonadi para que futuras actualizaciones no los reinstalen
            zypper --non-interactive addlock patterns-games-games patterns-kde-kde_games patterns-kde-kde_pim akonadi >/dev/null 2>&1 || true
            ;;
    esac

    # Desactivar inicio automático de Akonadi si quedara algún remanente
    rm -f /etc/xdg/autostart/org.kde.kalendarac.desktop /etc/xdg/autostart/akonadi*.desktop 2>/dev/null || true

    echo "[$h] Instalando suite escolar mínima (Konsole, Dolphin, Gwenview, Okular, LibreOffice, Krita)..."
    aula_pkg_install school_apps

    # Google Chrome vía Flatpak (si no está instalado nativamente ni por Flatpak)
    if ! command -v google-chrome >/dev/null 2>&1 && ! command -v google-chrome-stable >/dev/null 2>&1; then
        if command -v flatpak >/dev/null 2>&1; then
            flatpak remote-add --if-not-exists --system flathub https://flathub.org/repo/flathub.flatpakrepo >/dev/null 2>&1 || true
            if ! flatpak info --system com.google.Chrome >/dev/null 2>&1; then
                echo "[$h] Instalando Google Chrome (Flatpak)..."
                flatpak install -y --system flathub com.google.Chrome >/dev/null 2>&1 || echo "[$h] AVISO: no se pudo instalar Chrome Flatpak (revisa salida a flathub.org)."
            fi
        fi
    fi

    echo "[$h] ✔ Equipo limpio (sin Akonadi/bloatware) y con suite escolar lista."
}
EOF_PKG_HELPERS
}
