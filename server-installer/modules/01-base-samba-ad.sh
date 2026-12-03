#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 01 (Núcleo): Debian base, ZRAM, SMART, Samba AD DC, shares y zona inversa DNS

run_mod_01_samba_ad() {
    echo ""
    echo "============================================================"
    echo "  [1/5] BASE DEL SISTEMA + SAMBA AD DC + SHARES"
    echo "============================================================"

    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y \
        samba samba-dsdb-modules samba-vfs-modules winbind \
        libpam-winbind libnss-winbind krb5-user krb5-config \
        ldb-tools smbclient dnsutils acl attr \
        zram-tools smartmontools curl python3 whiptail

    # Configurar ZRAM (ideal en portátiles servidor con 4-8 GB RAM y SSD económico)
    if [ -f /etc/default/zramswap ]; then
        cat << 'EOF_ZRAM' > /etc/default/zramswap
ALGO=lz4
PERCENT=50
PRIORITY=100
EOF_ZRAM
        systemctl enable --now zramswap.service 2>/dev/null || true
    fi

    # Hostname y /etc/hosts
    hostnamectl set-hostname "${DC_HOSTNAME}.${DOMAIN}"
    if ! grep -qE "^${DC_IP}[[:space:]]+${DC_HOSTNAME}\.${DOMAIN}" /etc/hosts; then
        sed -i "/[[:space:]]${DC_HOSTNAME}\.${DOMAIN}/d" /etc/hosts
        echo "${DC_IP} ${DC_HOSTNAME}.${DOMAIN} ${DC_HOSTNAME}" >> /etc/hosts
    fi

    # Liberar puerto 53 (desactivar systemd-resolved si está activo)
    if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
        systemctl disable --now systemd-resolved
        rm -f /etc/resolv.conf
    fi

    # Detener servicios Samba clásicos antes de AD DC
    systemctl stop smbd nmbd winbind 2>/dev/null || true
    systemctl disable smbd nmbd winbind 2>/dev/null || true
    systemctl unmask samba-ad-dc 2>/dev/null || true

    # Provisionar dominio SOLO si aún no existe sam.ldb (seguro para re-ejecuciones)
    if [ ! -f /var/lib/samba/private/sam.ldb ]; then
        echo ""
        echo "▶ Provisionando dominio Active Directory (${REALM})..."
        rm -f /etc/samba/smb.conf
        local admin_pass
        while true; do
            read -r -s -p "Contraseña para Administrator@${REALM} (mín. 8 caracteres, mayús/minús/número): " admin_pass
            echo ""
            [ "${#admin_pass}" -ge 8 ] && break
            echo "La contraseña debe tener al menos 8 caracteres."
        done

        samba-tool domain provision \
            --server-role=dc \
            --use-rfc2307 \
            --dns-backend=SAMBA_INTERNAL \
            --realm="${REALM}" \
            --domain="${WORKGROUP}" \
            --adminpass="${admin_pass}" \
            --option="dns forwarder = ${DNS_FORWARDER}"
        unset admin_pass
    else
        echo "▶ Dominio Samba AD ya existente (/var/lib/samba/private/sam.ldb); conservando base actual."
    fi

    # Kerberos
    cp -f /var/lib/samba/private/krb5.conf /etc/krb5.conf

    # Crear directorios de recursos compartidos
    mkdir -p \
        /srv/samba/wallpaper \
        /srv/samba/perfiles \
        /srv/samba/actividades \
        /srv/samba/instaladores \
        /var/lib/aula-libre/inventory \
        "/var/lib/samba/sysvol/${DOMAIN}/linux-policies/policies"

    chmod 0755 /srv/samba /srv/samba/wallpaper /srv/samba/instaladores
    chmod 0775 /srv/samba/actividades /var/lib/aula-libre/inventory
    chmod 1770 /srv/samba/perfiles

    # Configurar /etc/samba/smb.conf (respaldando si existía)
    [ -f /etc/samba/smb.conf ] && cp -f /etc/samba/smb.conf "/etc/samba/smb.conf.pre-installer.$(date +%s)"
    cat << EOF_SMB > /etc/samba/smb.conf
[global]
    # --- Configuración Base del AD DC ---
    dns forwarder = ${DNS_FORWARDER}
    netbios name = ${DC_HOSTNAME^^}
    realm = ${REALM}
    server role = active directory domain controller
    workgroup = ${WORKGROUP}
    idmap_ldb:use rfc2307 = yes
    idmap_ldb:use xidmap = yes

    # --- Soporte de ACLs y DFS ---
    vfs objects = dfs_samba4 acl_xattr
    map acl inherit = yes
    store dos attributes = yes

    # --- Optimización para Wi-Fi y Latencia ---
    socket options = TCP_NODELAY
    deadtime = 0
    keepalive = 300

    # --- Compatibilidad de Bloqueos ---
    posix locking = no
    strict locking = no
    oplocks = yes

[netlogon]
    path = /var/lib/samba/sysvol/${DOMAIN}/scripts
    read only = No

[sysvol]
    path = /var/lib/samba/sysvol
    read only = No

[wallpaper]
    comment = Wallpaper de Escritorio del Dominio
    path = /srv/samba/wallpaper
    read only = yes
    browseable = yes
    guest ok = no
    valid users = @"Domain Users" @"Domain Computers"

[profiles]
    comment = Perfiles móviles y redirección de carpetas
    path = /srv/samba/perfiles
    read only = no
    browseable = yes
    guest ok = no
    valid users = @"Domain Users"
    invalid users = root
    admin users = @"Domain Admins"
    veto files = /.DS_Store/.Trashes/._*/
    delete veto files = yes

[Actividades]
    comment = Carpeta de trabajos de alumnos
    path = /srv/samba/actividades
    read only = no
    browseable = yes
    valid users = @"Domain Users"

[Instaladores]
    comment = Repositorio de Software para el Dominio
    path = /srv/samba/instaladores
    read only = yes
    browseable = yes
    guest ok = no
    valid users = @"Domain Users" @"Domain Computers"

[aula-inventory]
    path = /var/lib/aula-libre/inventory
    read only = no
    browsable = no
    valid users = @"${WORKGROUP}\Domain Computers", @"${WORKGROUP}\Domain Admins"
    create mask = 0664
EOF_SMB

    # Resolver DNS local apuntando a Samba AD
    cat << EOF_RESOLV > /etc/resolv.conf
search ${DOMAIN}
nameserver 127.0.0.1
EOF_RESOLV

    systemctl enable --now samba-ad-dc
    sleep 3

    # Aviso para crear la zona DNS inversa si aún no existe
    if ! samba-tool dns zonelist 127.0.0.1 -U Administrator --no-pass 2>/dev/null | grep -q "${REV_ZONE}"; then
        echo "▶ Nota: si necesitas crear la zona inversa DNS (${REV_ZONE}), ejecútalo con:"
        echo "  samba-tool dns zonecreate 127.0.0.1 ${REV_ZONE} -U Administrator"
    fi

    echo "✔ Módulo 01 completado: Samba AD DC activo en ${DC_IP} (${REALM})."
}
