#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 02: payload_gpo (PAM SDDM + kde-gpo-sync.py + XDG_CONFIG_DIRS + KWallet/Chrome)

payload_gpo() {
cat << 'GPOSCRIPT'
set -e
EQ_NAME=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
DOMAIN="${DOMAIN:-ad.colegio.lan}"
REALM="${REALM:-${DOMAIN^^}}"
DC_FQDN="${DC_FQDN:-dc01.${DOMAIN}}"
echo "[$EQ_NAME] Aplicando políticas KDE (GPO) y desactivando KWallet..."
mkdir -p /etc/xdg /etc/skel/.config /etc/skel/.var/app/com.google.Chrome/config /etc/opt/chrome/policies/managed /etc/chromium/policies/managed
find /etc/opt/chrome /etc/chromium -type d -exec chmod 755 {} +

rm -f /etc/xdg/kdeglobals /etc/xdg/plasmashellrc

cat << 'EOF_WALLET' > /etc/xdg/kwalletrc
[Wallet]
Enabled=false
First Use=false
EOF_WALLET

printf '%s\n' "--password-store=basic" > /etc/skel/.var/app/com.google.Chrome/config/chrome-flags.conf
printf '%s\n' "--password-store=basic" > /etc/skel/.config/chromium-flags.conf
printf '%s\n' "--password-store=basic" > /etc/skel/.config/chrome-flags.conf

if command -v flatpak >/dev/null 2>&1; then
  flatpak override --system \
    --no-talk-name=org.kde.kwalletd5 \
    --no-talk-name=org.kde.kwalletd6 \
    --filesystem=/etc/opt/chrome/policies:ro \
    com.google.Chrome 2>/dev/null || true
fi

for hdir in /home/*; do
  [ -d "$hdir" ] || continue
  uname_h=$(basename "$hdir")
  uid_h=$(id -u "$uname_h" 2>/dev/null || echo 0)
  if [ "$uid_h" -ge 1000 ]; then
    gid_h=$(id -g "$uname_h")
    mkdir -p "$hdir/.var/app/com.google.Chrome/config" "$hdir/.config"
    printf '%s\n' "--password-store=basic" > "$hdir/.var/app/com.google.Chrome/config/chrome-flags.conf"
    printf '%s\n' "--password-store=basic" > "$hdir/.config/chromium-flags.conf"
    printf '%s\n' "--password-store=basic" > "$hdir/.config/chrome-flags.conf"
    cp -f /etc/xdg/kwalletrc "$hdir/.config/kwalletrc"
    chown -R "$uid_h:$gid_h" "$hdir/.var" "$hdir/.config/kwalletrc" "$hdir/.config/chromium-flags.conf" "$hdir/.config/chrome-flags.conf" 2>/dev/null || true
  fi
done

install -dm755 /usr/local/bin /etc/profile.d /etc/kde-gpo /var/cache/kde-gpo /run/kde-gpo
chmod 0750 /etc/kde-gpo
chmod 0700 /var/cache/kde-gpo

cat << EOF_KDEGPO_CONF > /etc/kde-gpo/gpo.conf
LDAP_SERVER="${DC_FQDN}"
DOMAIN="${DOMAIN}"
REALM="${REALM}"
EOF_KDEGPO_CONF
chmod 0640 /etc/kde-gpo/gpo.conf

if ! python3 -c "import ldap3, gssapi, cryptography" 2>/dev/null; then
  echo "[$EQ_NAME] Instalando dependencias Python para GPO LDAP (${AULA_PKG_MGR})..."
  aula_pkg_install ldap
fi

if [ -f /tmp/kde-gpo-sync.py ]; then
  install -m 0755 -o root -g root /tmp/kde-gpo-sync.py /usr/local/bin/kde-gpo-sync.py
  rm -f /tmp/kde-gpo-sync.py
elif [ ! -x /usr/local/bin/kde-gpo-sync.py ]; then
  echo "[$EQ_NAME] ERROR: no se encontró /tmp/kde-gpo-sync.py" >&2
  exit 1
fi

cat << 'EOF_PAM_GPO' > /etc/pam.d/kde-gpo
session    optional   pam_exec.so seteuid /usr/local/bin/kde-gpo-sync.py
EOF_PAM_GPO
chmod 0644 /etc/pam.d/kde-gpo

if [ ! -f /etc/pam.d/sddm ] && [ -f /usr/lib/pam.d/sddm ]; then
  install -m 0644 -o root -g root /usr/lib/pam.d/sddm /etc/pam.d/sddm
fi
if [ -f /etc/pam.d/sddm ]; then
  sed -i 's/^[[:space:]]*@*include[[:space:]]\+kde-gpo/session include kde-gpo/' /etc/pam.d/sddm
  if ! grep -qE '^[[:space:]]*session[[:space:]]+include[[:space:]]+kde-gpo' /etc/pam.d/sddm; then
    echo "session include kde-gpo" >> /etc/pam.d/sddm
  fi
fi

cat << 'EOF_XDG' > /etc/profile.d/kde-gpo.sh
case ":${XDG_CONFIG_DIRS:-/etc/xdg}:" in
    *":/run/aula-gpo-ad/xdg/$USER:"*) ;;
    *) export XDG_CONFIG_DIRS="/run/aula-gpo-ad/xdg/$USER:${XDG_CONFIG_DIRS:-/etc/xdg}" ;;
esac
case ":${XDG_CONFIG_DIRS:-/etc/xdg}:" in
    *":/run/kde-gpo/$USER:"*) ;;
    *) export XDG_CONFIG_DIRS="/run/kde-gpo/$USER:${XDG_CONFIG_DIRS:-/etc/xdg}" ;;
esac
EOF_XDG
chmod 0644 /etc/profile.d/kde-gpo.sh

install -dm755 /etc/xdg/plasma-workspace/env
cp -f /etc/profile.d/kde-gpo.sh /etc/xdg/plasma-workspace/env/kde-gpo.sh
chmod 0644 /etc/xdg/plasma-workspace/env/kde-gpo.sh

aula_selinux_relabel /usr/local/bin/kde-gpo-sync.py /etc/pam.d/kde-gpo /etc/pam.d/sddm /etc/xdg/plasma-workspace/env/kde-gpo.sh /etc/profile.d/kde-gpo.sh
echo "[$EQ_NAME] ✔ Políticas KDE y bloqueo de KWallet aplicados (${AULA_DISTRO_ID})."
GPOSCRIPT
}
