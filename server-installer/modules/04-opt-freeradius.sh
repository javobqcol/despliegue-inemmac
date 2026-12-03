#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 04 (OPCIONAL): FreeRADIUS 3.0 (EAP + MSCHAP + ntlm_auth contra Samba AD)

run_mod_04_freeradius() {
    echo ""
    echo "============================================================"
    echo "  [4/5 - OPCIONAL] FREERADIUS CONTRA SAMBA AD (Wi-Fi 802.1X)"
    echo "============================================================"

    export DEBIAN_FRONTEND=noninteractive
    apt-get install -y freeradius freeradius-utils

    # Permitir a freerad comunicarse con winbindd_privileged de Samba
    if getent group winbindd_priv >/dev/null 2>&1; then
        usermod -aG winbindd_priv freerad
    fi
    if [ -d /var/lib/samba/winbindd_privileged ]; then
        chgrp winbindd_priv /var/lib/samba/winbindd_privileged 2>/dev/null || true
        chmod 0750 /var/lib/samba/winbindd_privileged
    fi

    # Configurar módulo ntlm_auth
    cat << 'EOF_NTLM' > /etc/freeradius/3.0/mods-available/ntlm_auth
exec ntlm_auth {
    wait = yes
    program = "/usr/bin/ntlm_auth --request-nt-key --domain=%{%{mschap:NT-Domain}:-__WORKGROUP__} --username=%{%{Stripped-User-Name}:-%{User-Name:-None}} --password=%{User-Password}"
}
EOF_NTLM
    sed -i "s|:-__WORKGROUP__|:-${WORKGROUP}|g" /etc/freeradius/3.0/mods-available/ntlm_auth

    # Configurar módulo mschap con ntlm_auth contra Samba AD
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

    # Registrar red de Access Points en clients.conf (pidiendo el secreto de forma segura)
    local ap_net ap_secret
    ap_net="${SUBNET_ADDR}/${NET_PREFIX}"
    echo ""
    read -r -p "Subred o IP de los Access Points RADIUS [${ap_net}]: " inp_ap
    ap_net="${inp_ap:-$ap_net}"
    read -r -s -p "Secreto compartido RADIUS para los APs (deja vacío para configurar luego): " ap_secret
    echo ""
    if [ -n "$ap_secret" ]; then
        if ! grep -q "client aula-ap-net" /etc/freeradius/3.0/clients.conf; then
            cat << EOF_CLIENT >> /etc/freeradius/3.0/clients.conf

client aula-ap-net {
    ipaddr = ${ap_net}
    secret = ${ap_secret}
    shortname = aula-wifi-aps
}
EOF_CLIENT
        fi
    fi
    unset ap_secret

    chown -R freerad:freerad /etc/freeradius/3.0
    if freeradius -CX >/dev/null 2>&1; then
        systemctl enable --now freeradius
        systemctl restart freeradius
        echo "✔ Módulo 04 completado: FreeRADIUS validado y activo contra Samba AD."
    else
        echo "AVISO: freeradius -CX reportó advertencias; revisa con 'sudo freeradius -CX'." >&2
    fi
}
