#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 01 (Núcleo): Debian base, ZRAM, SMART, Samba AD DC, OUs base, shares y zona inversa DNS

run_mod_01_samba_ad() {
    ui_section "Módulo 1/5" "Base del Sistema + Samba Active Directory DC" \
        "Instalando Samba AD, DNS interno, Kerberos, carpetas compartidas, ZRAM y SMART."

    export DEBIAN_FRONTEND=noninteractive

    # Preconfigurar Kerberos para evitar pantallas interactivas azules durante apt-get
    if command -v debconf-set-selections >/dev/null 2>&1; then
        {
            echo "krb5-config krb5-config/default_realm string ${REALM}"
            echo "krb5-config krb5-config/kerberos_servers string ${DC_HOSTNAME}.${DOMAIN}"
            echo "krb5-config krb5-config/admin_server string ${DC_HOSTNAME}.${DOMAIN}"
        } | debconf-set-selections 2>/dev/null || true
    fi

    ui_run "Actualizando lista de paquetes APT" apt-get update
    ui_run "Instalando Samba AD DC, Winbind, Kerberos, Chrony NTP, Avahi (mDNS), ZRAM y SMART" \
        apt-get install -y \
        samba samba-dsdb-modules samba-vfs-modules winbind \
        libpam-winbind libnss-winbind krb5-user krb5-config \
        ldb-tools smbclient dnsutils acl attr \
        chrony avahi-daemon libnss-mdns avahi-utils \
        zram-tools smartmontools

    # Asegurar resolución mDNS (*.local) en /etc/nsswitch.conf y activar Avahi
    if [ -f /etc/nsswitch.conf ] && ! grep -qE '^hosts:.*mdns4?_minimal' /etc/nsswitch.conf; then
        sed -i -E 's/^hosts:[[:space:]]*files[[:space:]]+/hosts:          files mdns4_minimal [NOTFOUND=return] /' /etc/nsswitch.conf
    fi
    ui_run "Activando Avahi mDNS (${DC_HOSTNAME}.local y resolución de clientes *.local)" \
        systemctl enable --now avahi-daemon

    # Configurar ZRAM (ideal en servidores con 2-8 GB RAM y SSD económico)
    if [ -f /etc/default/zramswap ]; then
        ui_step "Configurando ZRAM (50% RAM con LZ4)"
        cat << 'EOF_ZRAM' > /etc/default/zramswap
ALGO=lz4
PERCENT=50
PRIORITY=100
EOF_ZRAM
        systemctl enable --now zramswap.service >> "$INSTALL_LOG" 2>&1 || true
        ui_ok "ZRAM configurado"
    fi

    # Hostname y /etc/hosts (limpiando 127.0.1.1 que suele romper el registro DNS de Samba en Debian)
    ui_step "Configurando hostname (${DC_HOSTNAME}.${DOMAIN}) y /etc/hosts"
    hostnamectl set-hostname "${DC_HOSTNAME}.${DOMAIN}"
    systemctl restart avahi-daemon >> "$INSTALL_LOG" 2>&1 || true
    sed -i "/^127\.0\.1\.1[[:space:]]/d" /etc/hosts
    sed -i "/[[:space:]]${DC_HOSTNAME}\.${DOMAIN}/d" /etc/hosts
    echo "${DC_IP} ${DC_HOSTNAME}.${DOMAIN} ${DC_HOSTNAME}" >> /etc/hosts
    ui_ok "/etc/hosts actualizado (${DC_IP} -> ${DC_HOSTNAME}.${DOMAIN})"

    # Liberar puerto 53 (desactivar systemd-resolved si está activo)
    if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
        ui_run "Desactivando systemd-resolved para liberar el puerto DNS 53" systemctl disable --now systemd-resolved
        rm -f /etc/resolv.conf
    fi

    # Detener servicios Samba clásicos antes de activar AD DC
    systemctl stop smbd nmbd winbind >> "$INSTALL_LOG" 2>&1 || true
    systemctl disable smbd nmbd winbind >> "$INSTALL_LOG" 2>&1 || true
    systemctl unmask samba-ad-dc >> "$INSTALL_LOG" 2>&1 || true

    # Provisionar dominio SOLO si aún no existe sam.ldb
    if [ ! -f /var/lib/samba/private/sam.ldb ]; then
        rm -f /etc/samba/smb.conf
        ui_run "Provisionando dominio Active Directory (${REALM} / ${WORKGROUP})" \
            samba-tool domain provision \
                --server-role=dc \
                --use-rfc2307 \
                --dns-backend=SAMBA_INTERNAL \
                --realm="${REALM}" \
                --domain="${WORKGROUP}" \
                --adminpass="${AD_ADMIN_PASS}" \
                --option="dns forwarder = ${DNS_FORWARDER}"
    else
        ui_info "Dominio Samba AD ya existente (/var/lib/samba/private/sam.ldb); se conserva intacto."
    fi

    # Kerberos
    cp -f /var/lib/samba/private/krb5.conf /etc/krb5.conf
    ui_ok "Kerberos configurado en /etc/krb5.conf"

    # Crear directorios de recursos compartidos
    ui_step "Creando estructura de carpetas compartidas (/srv/samba/*)"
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
    ui_ok "Carpetas de recursos creadas"

    # Escribir /etc/samba/smb.conf
    ui_step "Escribiendo configuración de Samba AD (/etc/samba/smb.conf)"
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
    comment = Fondos de pantalla del dominio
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
    comment = Repositorio de software para el dominio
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
    ui_ok "/etc/samba/smb.conf generado"

    # Evitar que clientes DHCP de la interfaz WAN (dhcpcd/dhclient/NetworkManager) sobrescriban /etc/resolv.conf
    if [ -f /etc/dhcpcd.conf ]; then
        # Debe ir al INICIO del archivo (antes de cualquier bloque interface/profile en Debian 13)
        if ! head -n 20 /etc/dhcpcd.conf | grep -qE '^[[:space:]]*nohook[[:space:]]+resolv\.conf'; then
            TMP_DHCPCD=$(mktemp)
            {
                echo "# Aula Libre: mantener /etc/resolv.conf apuntando al DNS interno de Samba AD"
                echo "nohook resolv.conf"
                grep -vE '^[[:space:]]*nohook[[:space:]]+resolv\.conf' /etc/dhcpcd.conf
            } > "$TMP_DHCPCD"
            install -m 0644 -o root -g root "$TMP_DHCPCD" /etc/dhcpcd.conf
            rm -f "$TMP_DHCPCD"
        fi
    fi
    if [ -d /etc/NetworkManager/conf.d ]; then
        printf '[main]\ndns=none\n' > /etc/NetworkManager/conf.d/99-aula-samba-dns.conf
    fi

    # Configurar /etc/resolv.conf apuntando a la IP LAN del DC (recomendación oficial Samba Wiki; fallback 127.0.0.1 si aún no tiene DC_IP)
    local resolv_ns="127.0.0.1"
    if ip -o -4 addr show 2>/dev/null | grep -qw "${DC_IP}"; then
        resolv_ns="${DC_IP}"
    fi
    rm -f /etc/resolv.conf
    cat << EOF_RESOLV > /etc/resolv.conf
search ${DOMAIN}
nameserver ${resolv_ns}
EOF_RESOLV
    chmod 0644 /etc/resolv.conf

    ui_run "Activando e iniciando servicio samba-ad-dc" systemctl enable --now samba-ad-dc
    sleep 3

    # Aplicar política de contraseñas del dominio (Escolar vs Estricta)
    if [ "${AD_PWD_PROFILE:-school}" = "strict" ]; then
        ui_run "Aplicando política de contraseñas Estricta (8+, compleja, 90d, bloqueo 5)" \
            samba-tool domain passwordsettings set \
            --complexity=on \
            --min-pwd-length=8 \
            --min-pwd-age=1 \
            --max-pwd-age=90 \
            --history-length=12 \
            --account-lockout-threshold=5
    else
        ui_run "Aplicando política de contraseñas Escolar (4+, sin complejidad, no vencen, sin bloqueo)" \
            samba-tool domain passwordsettings set \
            --complexity=off \
            --min-pwd-length=4 \
            --min-pwd-age=0 \
            --max-pwd-age=0 \
            --history-length=0 \
            --account-lockout-threshold=0
    fi

    # Configurar servidor NTP local (Chrony) para Kerberos/AD y clientes DHCP (option ntp-servers)
    ui_step "Configurando servidor NTP Chrony para ${SUBNET_ADDR}/${NET_PREFIX} (y firma MS-SNTP de Samba AD)"
    mkdir -p /etc/chrony/conf.d
    {
        echo "# Generado por Aula Libre Server Installer"
        echo "allow ${SUBNET_ADDR}/${NET_PREFIX}"
        echo "local stratum 10"
        if [ -d /var/lib/samba/ntp_signd ]; then
            echo "ntpsigndsocket /var/lib/samba/ntp_signd"
        fi
    } > /etc/chrony/conf.d/aula-ntp.conf
    if [ -d /var/lib/samba/ntp_signd ] && getent group _chrony >/dev/null 2>&1; then
        chgrp _chrony /var/lib/samba/ntp_signd 2>/dev/null || true
        chmod 0750 /var/lib/samba/ntp_signd 2>/dev/null || true
    fi
    ui_run "Activando e iniciando servidor NTP (chrony)" bash -c "systemctl enable chrony && systemctl restart chrony"

    # Crear estructura inicial de OUs y grupo de docentes en AD (idempotente)
    ui_step "Creando Unidades Organizativas base y grupo '${EXEMPT_GROUP}' en Active Directory"
    local ou_name
    for ou_name in Computadores_laboratorio Grupos Docentes PoliticasLinux; do
        samba-tool ou create "OU=${ou_name}" >> "$INSTALL_LOG" 2>&1 || true
    done
    samba-tool group add "${EXEMPT_GROUP}" --groupou="OU=Docentes" >> "$INSTALL_LOG" 2>&1 \
        || samba-tool group add "${EXEMPT_GROUP}" >> "$INSTALL_LOG" 2>&1 || true
    ui_ok "OUs base (Computadores_laboratorio, Grupos, Docentes, PoliticasLinux) y grupo '${EXEMPT_GROUP}' listos"

    # Crear zona DNS inversa automáticamente si tenemos la clave de Administrator
    if [ -n "${AD_ADMIN_PASS:-}" ] && [ -n "${REV_ZONE:-}" ]; then
        if ! samba-tool dns zonelist 127.0.0.1 -U "Administrator%${AD_ADMIN_PASS}" 2>/dev/null | grep -q "${REV_ZONE}"; then
            if samba-tool dns zonecreate 127.0.0.1 "${REV_ZONE}" -U "Administrator%${AD_ADMIN_PASS}" >> "$INSTALL_LOG" 2>&1; then
                ui_ok "Zona DNS inversa creada automáticamente (${REV_ZONE})"
            else
                ui_warn "No se pudo crear la zona inversa ${REV_ZONE}; puedes crearla luego con samba-tool dns zonecreate."
            fi
        else
            ui_ok "Zona DNS inversa ya existente (${REV_ZONE})"
        fi
    fi

    ui_ok "Módulo 1 completado: Samba AD DC activo en ${DC_IP} (${REALM})"
}
