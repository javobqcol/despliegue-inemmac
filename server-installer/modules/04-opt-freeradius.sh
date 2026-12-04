#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 04 (OPCIONAL): FreeRADIUS 3.0 (EAP + MSCHAP + ntlm_auth contra Samba AD)

run_mod_04_freeradius() {
    ui_section "Módulo 4/5 (OPCIONAL)" "FreeRADIUS 3.0 contra Samba AD (Wi-Fi 802.1X)" \
        "Permite autenticar equipos y celulares en la red Wi-Fi del colegio usando las cuentas del dominio."

    export DEBIAN_FRONTEND=noninteractive
    ui_run "Instalando FreeRADIUS 3.0 y utilidades" apt-get install -y freeradius freeradius-utils

    ui_step "Configurando permisos de 'freerad' sobre winbindd_privileged"
    if getent group winbindd_priv >/dev/null 2>&1; then
        usermod -aG winbindd_priv freerad
    fi
    if [ -d /var/lib/samba/winbindd_privileged ]; then
        chgrp winbindd_priv /var/lib/samba/winbindd_privileged 2>/dev/null || true
        chmod 0750 /var/lib/samba/winbindd_privileged
    fi
    ui_ok "Permisos de winbind configurados"

    ui_step "Configurando módulos ntlm_auth, mschap y eap"
    cat << 'EOF_NTLM' > /etc/freeradius/3.0/mods-available/ntlm_auth
exec ntlm_auth {
    wait = yes
    program = "/usr/bin/ntlm_auth --request-nt-key --domain=%{%{mschap:NT-Domain}:-__WORKGROUP__} --username=%{%{Stripped-User-Name}:-%{User-Name:-None}} --password=%{User-Password}"
}
EOF_NTLM
    sed -i "s|:-__WORKGROUP__|:-${WORKGROUP}|g" /etc/freeradius/3.0/mods-available/ntlm_auth

    if [ -f /etc/freeradius/3.0/mods-available/mschap ]; then
        cp -f /etc/freeradius/3.0/mods-available/mschap "/etc/freeradius/3.0/mods-available/mschap.pre-installer.$(date +%s)"
    fi
    cat << EOF_MSCHAP > /etc/freeradius/3.0/mods-available/mschap
mschap {
    use_mppe = yes
    require_encryption = yes
    require_strong = yes
    with_ntdomain_hack = yes
    ntlm_auth = "/usr/bin/ntlm_auth --allow-mschapv2 --request-nt-key --username=%{%{Stripped-User-Name}:-%{%{User-Name}:-None}} --challenge=%{%{mschap:Challenge}:-00} --nt-response=%{%{mschap:NT-Response}:-00}"
    pool {
        start = \${thread[pool].start_servers}
        min = \${thread[pool].min_spare_servers}
        max = \${thread[pool].max_servers}
        spare = \${thread[pool].max_spare_servers}
        uses = 0
        retry_delay = 30
        lifetime = 86400
        cleanup_interval = 300
        idle_timeout = 600
    }
    passchange {
    }
}
EOF_MSCHAP

    ln -sf ../mods-available/ntlm_auth /etc/freeradius/3.0/mods-enabled/ntlm_auth
    ln -sf ../mods-available/mschap /etc/freeradius/3.0/mods-enabled/mschap
    ln -sf ../mods-available/eap /etc/freeradius/3.0/mods-enabled/eap
    ui_ok "Módulos ntlm_auth, mschap y eap habilitados"

    local ap_net="${SUBNET_ADDR}/${NET_PREFIX}" ap_secret=""
    echo ""
    ui_ask ap_net "Subred o IP de los Access Points Wi-Fi autorizados" "$ap_net" \
        "IP del router/AP o subred donde viven los puntos de acceso."
    printf '  %s?%s Secreto compartido RADIUS para los APs (Enter para omitir y configurar luego): ' "${C_MAGENTA}" "${C_RESET}"
    IFS= read -rs ap_secret; echo ""
    if [ -n "$ap_secret" ]; then
        if ! grep -q "client aula-ap-net" /etc/freeradius/3.0/clients.conf; then
            cat << EOF_CLIENT >> /etc/freeradius/3.0/clients.conf

client aula-ap-net {
    ipaddr = ${ap_net}
    secret = ${ap_secret}
    shortname = aula-wifi-aps
}
EOF_CLIENT
            ui_ok "Cliente RADIUS 'aula-ap-net' (${ap_net}) agregado en clients.conf"
        fi
    else
        ui_info "Secreto RADIUS omitido; puedes agregarlo luego en /etc/freeradius/3.0/clients.conf"
    fi
    unset ap_secret

    chown -R freerad:freerad /etc/freeradius/3.0

    # Instalar plugin Cockpit opcional "Wi-Fi 802.1X (Certificados EAP-TLS)" si existe Cockpit
    if [ -d "${TEMPLATES_DIR}/cockpit/aula-wifi-tls" ]; then
        ui_step "Instalando panel Cockpit opcional 'Wi-Fi 802.1X (Certificados EAP-TLS)'"
        mkdir -p /usr/share/cockpit/aula-wifi-tls
        local wf
        for wf in index.html style.css app.js manifest.json; do
            install -m 0644 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-wifi-tls/${wf}" "/usr/share/cockpit/aula-wifi-tls/${wf}"
        done
        install -m 0755 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-wifi-tls/backend.py" /usr/share/cockpit/aula-wifi-tls/backend.py
        ui_ok "Panel Cockpit 'Wi-Fi 802.1X (Certificados)' instalado"
    fi

    if ui_run "Validando configuración de FreeRADIUS (freeradius -CX)" freeradius -CX; then
        ui_run "Activando y reiniciando freeradius" bash -c "systemctl enable freeradius && systemctl restart freeradius"
        ui_ok "Módulo 4 completado: FreeRADIUS activo contra Samba AD"
    else
        ui_warn "FreeRADIUS reportó advertencias; revisa el log o ejecuta: sudo freeradius -CX"
    fi
}
