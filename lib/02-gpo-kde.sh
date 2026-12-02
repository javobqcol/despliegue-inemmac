#!/usr/bin/env bash
# Módulo 02: payload_gpo_kde (PAM session kde-gpo-sync, kwallet off, permisos 0750/0640)

payload_gpo_kde() {
cat << 'GPODESCRIPT'
set -e
EQUIPO=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
echo "[$EQUIPO] Aplicando políticas KDE (GPO) y desactivando KWallet..."

if [ ! -f /tmp/kde-gpo-sync.py ]; then
    echo "[$EQUIPO] ERROR: no se encontró /tmp/kde-gpo-sync.py" >&2
    exit 1
fi

pacman -S --noconfirm --needed python-ldap3 python-gssapi python-cryptography krb5 kio-extras >/dev/null

install -m 0755 -o root -g root /tmp/kde-gpo-sync.py /usr/local/bin/kde-gpo-sync.py
rm -f /tmp/kde-gpo-sync.py

mkdir -p /etc/kde-gpo /var/cache/kde-gpo /run/kde-gpo /etc/opt/chrome/policies/managed
chown root:root /etc/kde-gpo /var/cache/kde-gpo /run/kde-gpo
chmod 0750 /etc/kde-gpo
chmod 0700 /var/cache/kde-gpo
chmod 0755 /run/kde-gpo
find /etc/opt/chrome -type d -exec chmod 755 {} +

cat << 'EOF_PAM_GPO' > /etc/pam.d/kde-gpo
session    optional   pam_exec.so seteuid /usr/local/bin/kde-gpo-sync.py
EOF_PAM_GPO
chmod 0644 /etc/pam.d/kde-gpo

for svc in sddm plasma-login-manager systemd-user; do
    PAM_FILE="/etc/pam.d/$svc"
    if [ -f "$PAM_FILE" ] && ! grep -q "kde-gpo" "$PAM_FILE"; then
        printf '\n@include kde-gpo\n' >> "$PAM_FILE"
    fi
done

cat << 'EOF_KWALLET' > /etc/xdg/kwalletrc
[Wallet]
Enabled=false
First Use=false
Prompt on open=false
Leave Manager Running=false
EOF_KWALLET
chmod 0644 /etc/xdg/kwalletrc

while IFS=: read -r uname _ uid _ _ uhome _; do
    if [[ "$uid" =~ ^[0-9]+$ ]] && [ "$uid" -ge 10000 ] && [ -n "$uhome" ] && [ -d "$uhome" ]; then
        mkdir -p "$uhome/.config"
        cat << 'EOF_UKWALLET' > "$uhome/.config/kwalletrc"
[Wallet]
Enabled=false
First Use=false
EOF_UKWALLET
        chown -R "$uname" "$uhome/.config" 2>/dev/null || true
    fi
done < <(getent passwd)

echo "[$EQUIPO] ✔ Políticas KDE (GPO) y desactivación de KWallet configuradas."
GPODESCRIPT
}
