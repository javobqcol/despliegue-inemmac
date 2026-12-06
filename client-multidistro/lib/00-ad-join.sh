#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 00 (AD Join Multi-Distro — SIN AUR/yay):
# Une un equipo Linux limpio (Arch, Fedora KDE o Debian/Kubuntu KDE — solo con sshd arriba)
# al dominio Samba AD usando paquetes 100% oficiales (net ads join + krb5 + sssd + mkhomedir).

payload_ad_join() {
cat << 'ADJOINSCRIPT'
set -e
EQ_SHORT=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
TARGET_EQ="${TARGET_EQ_NAME:-$EQ_SHORT}"
TARGET_EQ="${TARGET_EQ%%.*}"
TARGET_EQ_UP="${TARGET_EQ^^}"
DOMAIN="${DOMAIN:-ad.colegio.lan}"
REALM="${REALM:-${DOMAIN^^}}"
WORKGROUP="${WORKGROUP:-${DOMAIN%%.*}}"
WORKGROUP="${WORKGROUP^^}"
DC_FQDN="${DC_FQDN:-dc01.${DOMAIN}}"
SERVER_IP="${SERVER_IP:-192.168.10.10}"
AD_JOIN_USER="${AD_JOIN_USER:-Administrator}"
AD_JOIN_OU="${AD_JOIN_OU:-Computadores_laboratorio}"

echo "[$TARGET_EQ_UP] === Iniciando unión automática al dominio AD (${REALM}) en ${AULA_DISTRO_ID} (${AULA_PKG_MGR}) ==="

# 1. Instalar paquetes oficiales de unión AD según distro (sin AUR / sin yay)
aula_pkg_install ad_join avahi shares

# 2. Fijar hostname si el objetivo es un nombre válido (no una IP)
if ! [[ "$TARGET_EQ_UP" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "${EQ_SHORT^^}" != "$TARGET_EQ_UP" ] && [[ "$TARGET_EQ_UP" =~ ^[A-Z0-9][A-Z0-9-]{0,14}$ ]]; then
    echo "[$TARGET_EQ_UP] Ajustando hostname del equipo: ${EQ_SHORT} -> ${TARGET_EQ_UP}"
    hostnamectl set-hostname "$TARGET_EQ_UP" 2>/dev/null || printf '%s\n' "$TARGET_EQ_UP" > /etc/hostname
    EQ_SHORT="$TARGET_EQ_UP"
fi
HOST_NETBIOS="${EQ_SHORT%%.*}"
HOST_NETBIOS="${HOST_NETBIOS^^}"

# 3. Asegurar resolución del controlador de dominio y hora sincronizada (Kerberos exige <5 min desfase)
if ! grep -qE "[[:space:]]${DC_FQDN}([[:space:]]|$)" /etc/hosts; then
    echo "${SERVER_IP} ${DC_FQDN} ${DC_HOSTNAME:-dc01}" >> /etc/hosts
fi

if systemctl list-unit-files chronyd.service >/dev/null 2>&1; then
    mkdir -p /etc/chrony.d
    echo "server ${SERVER_IP} iburst prefer" > /etc/chrony.d/10-aula-ad.conf
    systemctl enable --now chronyd.service 2>/dev/null || true
    systemctl restart chronyd.service 2>/dev/null || true
else
    mkdir -p /etc/systemd/timesyncd.conf.d
    printf '[Time]\nNTP=%s\n' "$SERVER_IP" > /etc/systemd/timesyncd.conf.d/10-aula-ad.conf
    systemctl enable --now systemd-timesyncd 2>/dev/null || true
    systemctl restart systemd-timesyncd 2>/dev/null || true
fi

# Apuntar DNS al DC en NetworkManager si el dominio aún no resuelve
if ! python3 -c "import socket; socket.getaddrinfo('${DOMAIN}', 389)" >/dev/null 2>&1; then
    if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
        ACTIVE_CON=$(nmcli -t -f NAME,TYPE con show --active 2>/dev/null | awk -F: '$2 ~ /ethernet|wireless/ {print $1; exit}')
        if [ -n "$ACTIVE_CON" ]; then
            echo "[$HOST_NETBIOS] Apuntando DNS de NetworkManager ('${ACTIVE_CON}') al servidor AD ${SERVER_IP}..."
            nmcli con mod "$ACTIVE_CON" ipv4.ignore-auto-dns yes ipv4.dns "$SERVER_IP" ipv4.dns-search "$DOMAIN" 2>/dev/null || true
            nmcli con up "$ACTIVE_CON" >/dev/null 2>&1 || true
            sleep 2
        fi
    fi
fi

# 4. Escribir /etc/krb5.conf
cat << EOF_KRB5 > /etc/krb5.conf
[libdefaults]
    default_realm = ${REALM}
    dns_lookup_realm = false
    dns_lookup_kdc = true
    ticket_lifetime = 24h
    renew_lifetime = 7d
    forwardable = true
    rdns = false

[realms]
    ${REALM} = {
        kdc = ${DC_FQDN}
        admin_server = ${DC_FQDN}
        default_domain = ${DOMAIN}
    }

[domain_realm]
    .${DOMAIN} = ${REALM}
    ${DOMAIN} = ${REALM}
EOF_KRB5
chmod 0644 /etc/krb5.conf

# 5. Escribir /etc/samba/smb.conf mínimo de miembro de dominio
mkdir -p /etc/samba
cat << EOF_SMB > /etc/samba/smb.conf
[global]
    workgroup = ${WORKGROUP}
    realm = ${REALM}
    security = ADS
    kerberos method = secrets and keytab
    winbind refresh tickets = yes
    idmap config * : backend = tdb
    idmap config * : range = 3000-7999
    idmap config ${WORKGROUP} : backend = rid
    idmap config ${WORKGROUP} : range = 10000-999999
EOF_SMB
chmod 0644 /etc/samba/smb.conf

# 6. Unir al dominio con 'net ads join' si aún no está unido
ALREADY_JOINED=0
if [ -s /etc/krb5.keytab ] && net ads testjoin >/dev/null 2>&1; then
    ALREADY_JOINED=1
    echo "[$HOST_NETBIOS] ✔ El equipo ya está unido correctamente al dominio ${REALM}."
fi

if [ "$ALREADY_JOINED" = "0" ]; then
    if [ -n "${AD_PASS_FILE:-}" ] && [ -r "${AD_PASS_FILE}" ]; then
        AD_JOIN_PASS=$(cat "${AD_PASS_FILE}")
        rm -f "${AD_PASS_FILE}"
    fi
    if [ -z "${AD_JOIN_PASS:-}" ]; then
        echo "[$HOST_NETBIOS] ERROR: no se recibió la contraseña de ${AD_JOIN_USER}@${REALM}." >&2
        exit 1
    fi
    echo "[$HOST_NETBIOS] Ejecutando 'net ads join' hacia ${REALM} (OU=${AD_JOIN_OU})..."
    AUTH_FILE="/dev/shm/.aula_smb_auth_$$"
    (
        umask 077
        printf 'username = %s\npassword = %s\ndomain = %s\n' "$AD_JOIN_USER" "$AD_JOIN_PASS" "$WORKGROUP" > "$AUTH_FILE"
    )
    JOIN_OK=0
    if [ -n "$AD_JOIN_OU" ]; then
        if net --authentication-file="$AUTH_FILE" ads join createcomputer="${AD_JOIN_OU}" -S "$DC_FQDN"; then
            JOIN_OK=1
        else
            echo "[$HOST_NETBIOS] AVISO: no se pudo unir en OU=${AD_JOIN_OU}; reintentando en contenedor Computers..."
        fi
    fi
    if [ "$JOIN_OK" = "0" ]; then
        net --authentication-file="$AUTH_FILE" ads join -S "$DC_FQDN"
    fi
    rm -f "$AUTH_FILE"
    chmod 0600 /etc/krb5.keytab 2>/dev/null || true
    echo "[$HOST_NETBIOS] ✔ Unión Active Directory completada y /etc/krb5.keytab generado."
fi
unset AD_JOIN_PASS

# 7. Configurar /etc/sssd/sssd.conf
mkdir -p /etc/sssd
EQ_NETBIOS=$(printf '%s' "${TARGET_EQ}" | cut -d. -f1 | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9_-')
cat << EOF_SSSD > /etc/sssd/sssd.conf
[sssd]
domains = ${DOMAIN}
config_file_version = 2
services = nss, pam

[domain/${DOMAIN}]
ad_domain = ${DOMAIN}
# Fijar DC explícito evita que c-ares 1.34+ (RFC 3597) rechace respuestas SRV del DNS interno de Samba AD
ad_server = ${DC_FQDN}
krb5_server = ${DC_FQDN}
krb5_realm = ${REALM}
realmd_tags = manages-system joined-with-samba
cache_credentials = True
id_provider = ad
krb5_store_password_if_offline = True
default_shell = /bin/bash
ldap_id_mapping = True
use_fully_qualified_names = False
fallback_homedir = /home/%u
access_provider = ad
ad_gpo_access_control = permissive
# Respetar estación permitida en AD (userWorkstations): vacío = cualquier PC; si tiene valor, exige coincidir con este equipo
ad_access_filter = (|(!(userWorkstations=*))(userWorkstations=${EQ_NETBIOS})(userWorkstations=*,${EQ_NETBIOS})(userWorkstations=${EQ_NETBIOS},*)(userWorkstations=*,${EQ_NETBIOS},*))
EOF_SSSD
chown root:root /etc/sssd/sssd.conf
chmod 0600 /etc/sssd/sssd.conf

# 8. Configurar PAM y NSS según la distribución
case "$AULA_PKG_MGR" in
    dnf)
        # Fedora: método oficial con authselect + oddjobd/mkhomedir (100% compatible con SELinux)
        if command -v authselect >/dev/null 2>&1; then
            authselect select sssd with-mkhomedir --force >/dev/null 2>&1 || true
        fi
        systemctl enable --now oddjobd.service 2>/dev/null || true
        ;;
    apt)
        # Debian/Kubuntu: pam-auth-update oficial
        if command -v pam-auth-update >/dev/null 2>&1; then
            DEBIAN_FRONTEND=noninteractive pam-auth-update --enable sss mkhomedir >/dev/null 2>&1 || true
        fi
        ;;
    zypper)
        # openSUSE (Tumbleweed / Leap): pam-config oficial
        if command -v pam-config >/dev/null 2>&1; then
            pam-config --add --sss >/dev/null 2>&1 || true
            pam-config --add --mkhomedir >/dev/null 2>&1 || true
            pam-config --update >/dev/null 2>&1 || true
        fi
        ;;
    pacman)
        if [ -f /etc/pam.d/system-auth ]; then
            cp -n /etc/pam.d/system-auth /etc/pam.d/system-auth.pre-aula-ad 2>/dev/null || true
            python3 - << 'PYPAM_ARCH'
import re
from pathlib import Path

p = Path("/etc/pam.d/system-auth")
lines = p.read_text(encoding="utf-8").splitlines()
has_sss = any("pam_sss.so" in l for l in lines)
out = []
added_auth = added_acct = added_pass = added_sess = False

if has_sss:
    for line in lines:
        s = line.strip()
        if s.startswith("auth") and "pam_unix.so" in s and re.search(r"\[success=1\b", s):
            line = re.sub(r"\[success=1\s+default=bad\]", "[success=2 default=ignore]", line)
            line = re.sub(r"\[success=1\b", "[success=2", line)
        elif s.startswith("auth") and "pam_sss.so" in s and "sufficient" in s:
            line = "auth       [success=1 default=bad]     pam_sss.so           forward_pass"
        out.append(line)
else:
    for line in lines:
        s = line.strip()
        if not added_auth and s.startswith("auth") and "pam_unix.so" in s:
            if re.search(r"\[success=1\b", s):
                fixed = re.sub(r"\[success=1\s+default=bad\]", "[success=2 default=ignore]", line)
                fixed = re.sub(r"\[success=1\b", "[success=2", fixed)
                out.append(fixed)
                out.append("auth       [success=1 default=bad]     pam_sss.so           forward_pass")
            else:
                out.append(line.replace("required", "sufficient") if "required" in s else line)
                out.append("auth       sufficient                  pam_sss.so forward_pass")
            added_auth = True
            continue
        if not added_acct and s.startswith("account") and "pam_unix.so" in s:
            out.append(line)
            out.append("account    [default=bad success=ok user_unknown=ignore authinfo_unavail=ignore] pam_sss.so")
            added_acct = True
            continue
        if not added_pass and s.startswith("password") and "pam_unix.so" in s:
            out.append(line)
            out.append("password   sufficient                  pam_sss.so use_authtok")
            added_pass = True
            continue
        if not added_sess and s.startswith("session") and "pam_unix.so" in s:
            out.append(line)
            out.append("session    optional                    pam_sss.so")
            added_sess = True
            continue
        out.append(line)

if not any("pam_mkhomedir.so" in l for l in out):
    out.append("session    required                    pam_mkhomedir.so skel=/etc/skel umask=0077")
p.write_text("\n".join(out) + "\n", encoding="utf-8")
PYPAM_ARCH
        fi
        ;;
esac

if [ -f /etc/nsswitch.conf ]; then
    cp -n /etc/nsswitch.conf /etc/nsswitch.conf.pre-aula-ad 2>/dev/null || true
    for db in passwd group shadow; do
        if grep -qE "^${db}:" /etc/nsswitch.conf && ! grep -qE "^${db}:.*\bsss\b" /etc/nsswitch.conf; then
            sed -i -E "s/^(${db}:.*)$/\1 sss/" /etc/nsswitch.conf
        fi
    done
fi
aula_configure_nss_mdns
aula_selinux_relabel /etc/sssd /etc/krb5.conf /etc/krb5.keytab /etc/samba /etc/nsswitch.conf

# 9. Activar SSSD y verificar ticket Kerberos + resolución AD
systemctl disable --now smb nmb winbind smbd nmbd 2>/dev/null || true
systemctl enable --now sssd.service
systemctl restart sssd.service
sleep 2

_JOIN_CC="/tmp/krb5cc_aula_join_$$"
if KRB5CCNAME="FILE:${_JOIN_CC}" kinit -k "${HOST_NETBIOS}\$@${REALM}" >/dev/null 2>&1; then
    KRB5CCNAME="FILE:${_JOIN_CC}" kdestroy >/dev/null 2>&1 || true
    rm -f "$_JOIN_CC"
    echo "[$HOST_NETBIOS] ✔ Ticket Kerberos de máquina (${HOST_NETBIOS}\$@${REALM}) verificado."
else
    rm -f "$_JOIN_CC"
    echo "[$HOST_NETBIOS] AVISO: kinit de máquina aún no validó (revisa DNS/hora tras reiniciar)."
fi

if getent group "domain users" >/dev/null 2>&1 || id Administrator >/dev/null 2>&1; then
    echo "[$HOST_NETBIOS] ✔ SSSD resolviendo usuarios y grupos de Active Directory (${DOMAIN})."
else
    echo "[$HOST_NETBIOS] AVISO: SSSD inició pero aún no resolvió 'domain users' (puede requerir reinicio)."
fi
ADJOINSCRIPT
}
