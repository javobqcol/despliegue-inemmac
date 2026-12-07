#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 06 (Opcional): payload_software_aula (Navegadores + Ofimática ES + Gráficos KDE/Vectorial + Multimedia)

payload_software_aula() {
cat << 'SOFTWARESCRIPT'
set -e
EQ_NAME=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
echo "[$EQ_NAME] Instalando suite de software de aula (Chromium, Firefox ES, LibreOffice ES, Krita, KolourPaint, Inkscape, GIMP, VLC)..."

if pacman -Qq libreoffice-fresh >/dev/null 2>&1; then
    LO_PKGS=(libreoffice-fresh libreoffice-fresh-es)
else
    LO_PKGS=(libreoffice-still libreoffice-still-es)
fi

pacman -S --noconfirm --needed \
    chromium \
    firefox firefox-i18n-es-es \
    "${LO_PKGS[@]}" \
    ttf-liberation ttf-dejavu noto-fonts \
    krita kolourpaint inkscape gimp \
    vlc gwenview okular

# Asegurar que Chromium y Chrome nunca pidan Cartera de KDE (KWallet)
mkdir -p /etc/skel/.config /etc/chromium/policies/managed /etc/opt/chrome/policies/managed /etc/firefox/policies
chmod 0755 /etc/chromium /etc/chromium/policies /etc/chromium/policies/managed /etc/opt/chrome /etc/opt/chrome/policies /etc/opt/chrome/policies/managed /etc/firefox /etc/firefox/policies 2>/dev/null || true
printf '%s\n' "--password-store=basic" > /etc/skel/.config/chromium-flags.conf
printf '%s\n' "--password-store=basic" > /etc/skel/.config/chrome-flags.conf

for hdir in /home/*; do
    [ -d "$hdir" ] || continue
    uname_h=$(basename "$hdir")
    uid_h=$(id -u "$uname_h" 2>/dev/null || echo 0)
    if [ "$uid_h" -ge 1000 ]; then
        gid_h=$(id -g "$uname_h")
        mkdir -p "$hdir/.config"
        printf '%s\n' "--password-store=basic" > "$hdir/.config/chromium-flags.conf"
        printf '%s\n' "--password-store=basic" > "$hdir/.config/chrome-flags.conf"
        chown "$uid_h:$gid_h" "$hdir/.config/chromium-flags.conf" "$hdir/.config/chrome-flags.conf" 2>/dev/null || true
    fi
done

echo "[$EQ_NAME] ✔ Suite de software de aula instalada (100% compatible con GPO de navegadores)."
SOFTWARESCRIPT
}
