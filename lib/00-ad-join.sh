#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 00 (AD Join — Arch oficial, SIN AUR/yay):
# Une un equipo Arch Linux recién instalado (solo con sshd arriba) al dominio Samba AD
# usando únicamente paquetes oficiales: samba (net ads join), krb5, sssd, cifs-utils,
# openldap, cyrus-sasl-gssapi y pam_mkhomedir.so (sin realmd, adcli ni oddjob).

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

echo "[$TARGET_EQ_UP] === Iniciando unión automática al dominio AD (${REALM}) sin AUR/yay ==="

# 1. Instalar únicamente paquetes oficiales de Arch (cero yay / cero AUR)
_aula_clean_pacman_lock 2>/dev/null || true
pacman -S --noconfirm --needed samba krb5 sssd cifs-utils openldap cyrus-sasl-gssapi avahi nss-mdns >/dev/null

# 2. Fijar hostname del equipo (ej. ARCH-25)
if [ "${EQ_SHORT^^}" != "$TARGET_EQ_UP" ] && [[ "$TARGET_EQ_UP" =~ ^[A-Z0-9][A-Z0-9-]{0,14}$ ]]; then
    echo "[$TARGET_EQ_UP] Ajustando hostname del equipo: ${EQ_SHORT} -> ${TARGET_EQ_UP}"
    hostnamectl set-hostname "$TARGET_EQ_UP" 2>/dev/null || printf '%s\n' "$TARGET_EQ_UP" > /etc/hostname
fi

# 3. Asegurar resolución del controlador de dominio y sincronización horaria (Kerberos exige <5 min desfase)
if ! grep -qE "[[:space:]]${DC_FQDN}([[:space:]]|$)" /etc/hosts; then
    echo "${SERVER_IP} ${DC_FQDN} ${DC_HOSTNAME:-dc01}" >> /etc/hosts
fi

# Configurar NTP apuntando al DC para evitar error de reloj Kerberos (KRB5KRB_AP_ERR_SKEW)
mkdir -p /etc/systemd/timesyncd.conf.d
cat << EOF_NTP > /etc/systemd/timesyncd.conf.d/10-aula-ad.conf
[Time]
NTP=${SERVER_IP}
EOF_NTP
systemctl enable --now systemd-timesyncd 2>/dev/null || true
systemctl restart systemd-timesyncd 2>/dev/null || true

# Configurar DNS hacia el servidor AD en NetworkManager si el dominio aún no resuelve
if ! getent hosts "$DC_FQDN" >/dev/null 2>&1 || ! python3 -c "import socket; socket.getaddrinfo('${DOMAIN}', 389)" >/dev/null 2>&1; then
    if command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager 2>/dev/null; then
        ACTIVE_CON=$(nmcli -t -f NAME,TYPE con show --active 2>/dev/null | awk -F: '$2 ~ /ethernet|wireless/ {print $1; exit}')
        if [ -n "$ACTIVE_CON" ]; then
            echo "[$TARGET_EQ_UP] Apuntando DNS de NetworkManager ('${ACTIVE_CON}') al servidor AD ${SERVER_IP}..."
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

# 5. Escribir /etc/samba/smb.conf mínimo de miembro de dominio (para que 'net ads join' genere /etc/krb5.keytab)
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

# 6. Unir al dominio con 'net ads join' si aún no está unido (o si no hay keytab válido)
ALREADY_JOINED=0
if [ -s /etc/krb5.keytab ] && net ads testjoin >/dev/null 2>&1; then
    ALREADY_JOINED=1
    echo "[$TARGET_EQ_UP] ✔ El equipo ya está unido correctamente al dominio ${REALM}."
fi

if [ "$ALREADY_JOINED" = "0" ]; then
    if [ -n "${AD_PASS_FILE:-}" ] && [ -r "${AD_PASS_FILE}" ]; then
        AD_JOIN_PASS=$(cat "${AD_PASS_FILE}")
        rm -f "${AD_PASS_FILE}"
    fi
    if [ -z "${AD_JOIN_PASS:-}" ]; then
        echo "[$TARGET_EQ_UP] ERROR: no se recibió la contraseña de ${AD_JOIN_USER}@${REALM}." >&2
        exit 1
    fi
    echo "[$TARGET_EQ_UP] Ejecutando 'net ads join' hacia ${REALM} (OU=${AD_JOIN_OU})..."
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
            echo "[$TARGET_EQ_UP] AVISO: no se pudo unir en OU=${AD_JOIN_OU}; reintentando en contenedor Computers por defecto..."
        fi
    fi
    if [ "$JOIN_OK" = "0" ]; then
        net --authentication-file="$AUTH_FILE" ads join -S "$DC_FQDN"
    fi
    rm -f "$AUTH_FILE"
    chmod 0600 /etc/krb5.keytab 2>/dev/null || true
    echo "[$TARGET_EQ_UP] ✔ Unión Active Directory completada y /etc/krb5.keytab generado."
fi
unset AD_JOIN_PASS

# 7. Configurar /etc/sssd/sssd.conf (idéntico al esquema de producción: UIDs >= 10000, /home/%u, sin FQDN)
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

# 8. Configurar /etc/nsswitch.conf (añadir sss a passwd, group, shadow y mdns a hosts)
if [ -f /etc/nsswitch.conf ]; then
    cp -n /etc/nsswitch.conf /etc/nsswitch.conf.pre-aula-ad 2>/dev/null || true
    for db in passwd group shadow; do
        if grep -qE "^${db}:" /etc/nsswitch.conf && ! grep -qE "^${db}:.*\bsss\b" /etc/nsswitch.conf; then
            sed -i -E "s/^(${db}:.*)$/\1 sss/" /etc/nsswitch.conf
        fi
    done
    if ! grep -qE '^hosts:.*mdns(_minimal|4_minimal)' /etc/nsswitch.conf; then
        sed -i -E 's/^hosts:[[:space:]]*mymachines[[:space:]]+/hosts: mymachines mdns_minimal [NOTFOUND=return] /; t; s/^hosts:[[:space:]]*files[[:space:]]+/hosts: files mdns_minimal [NOTFOUND=return] /' /etc/nsswitch.conf
    fi
fi

# 9. Configurar PAM en Arch (/etc/pam.d/system-auth) para pam_sss.so + auto-creación de /home (pam_mkhomedir.so)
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
    # Reparar el salto [success=1 default=bad] en pam_unix.so si pam_sss.so quedó insertado antes de pam_faillock authfail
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
                # Arch pambase usa [success=1 default=bad] antes de pam_faillock authfail; al insertar pam_sss.so debe saltar 2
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

# 10. Activar SSSD y verificar resolución AD + ticket Kerberos de máquina
systemctl disable --now smb nmb winbind 2>/dev/null || true
systemctl enable --now sssd.service
systemctl restart sssd.service
sleep 2

_JOIN_CC="/tmp/krb5cc_aula_join_$$"
if KRB5CCNAME="FILE:${_JOIN_CC}" kinit -k "${TARGET_EQ_UP}\$@${REALM}" >/dev/null 2>&1; then
    KRB5CCNAME="FILE:${_JOIN_CC}" kdestroy >/dev/null 2>&1 || true
    rm -f "$_JOIN_CC"
    echo "[$TARGET_EQ_UP] ✔ Ticket Kerberos de máquina (${TARGET_EQ_UP}\$@${REALM}) verificado."
else
    rm -f "$_JOIN_CC"
    echo "[$TARGET_EQ_UP] AVISO: kinit de máquina aún no validó (revisa DNS/hora tras reiniciar)."
fi

if getent group "domain users" >/dev/null 2>&1 || id Administrator >/dev/null 2>&1; then
    echo "[$TARGET_EQ_UP] ✔ SSSD resolviendo usuarios y grupos de Active Directory (${DOMAIN})."
else
    echo "[$TARGET_EQ_UP] AVISO: SSSD inició pero aún no resolvió 'domain users' (puede requerir reinicio)."
fi
ADJOINSCRIPT
}
