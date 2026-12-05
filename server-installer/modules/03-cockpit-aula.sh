#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 03 (Núcleo): Cockpit + Aula Vigía v2 (con tmpfs 32M para cuidar SSD) + Políticas AD (GPO)

run_mod_03_cockpit_aula() {
    ui_section "Módulo 3/5" "Cockpit Web + Aula Vigía v2 + Políticas AD (GPO)" \
        "Instalando panel web de administración, servidor REST y protección de SSD con tmpfs."

    export DEBIAN_FRONTEND=noninteractive
    ui_run "Instalando Cockpit y Pillow (para miniaturas rápidas de wallpapers)" \
        apt-get install -y cockpit python3 python3-pil

    mkdir -p \
        /opt/aula-libre/server \
        /opt/aula-libre/policies \
        /opt/aula-libre/data/screens \
        /etc/aula-vigia \
        /var/lib/aula-libre/inventory \
        /usr/share/cockpit/aula-vigia \
        /usr/share/cockpit/aula-gpo \
        /usr/share/cockpit/aula-ad
    chmod 0750 /etc/aula-vigia

    # Generar token API compartido si el usuario optó por activar autenticación estricta (o conservar existente)
    if [ "${ENABLE_API_TOKEN:-0}" = "1" ] && [ ! -f /etc/aula-vigia/token ]; then
        ui_step "Generando token de seguridad API (/etc/aula-vigia/token)"
        python3 -c 'import secrets; print(secrets.token_hex(24))' > /etc/aula-vigia/token
        chown root:root /etc/aula-vigia/token
        chmod 0600 /etc/aula-vigia/token
        ui_ok "Token API creado en /etc/aula-vigia/token (0600 root:root)"
    elif [ -f /etc/aula-vigia/token ]; then
        chown root:root /etc/aula-vigia/token
        chmod 0600 /etc/aula-vigia/token
        ui_ok "Token API existente conservado (/etc/aula-vigia/token)"
    fi

    ui_step "Generando /opt/aula-libre/aula.conf"
    cat << EOF_CONF > /opt/aula-libre/aula.conf
# Configuración general de Aula Libre v2.0
SCHOOL_NAME="${SCHOOL_NAME}"
DC_HOSTNAME="${DC_HOSTNAME}"
SERVER_IP="${DC_IP}"
API_PORT="${API_PORT}"
DOMAIN="${DOMAIN}"
WORKGROUP="${WORKGROUP}"
HOST_PREFIX="${HOST_PREFIX}"
TOTAL_PCS=${TOTAL_PCS}
EXEMPT_GROUP="${EXEMPT_GROUP}"
ADMIN_USER="${ADMIN_USER}"
REFRESH_SECONDS=5
EOF_CONF
    chmod 0644 /opt/aula-libre/aula.conf
    ui_ok "/opt/aula-libre/aula.conf creado"

    ui_step "Instalando servidor REST Aula Vigía y servicio systemd"
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/vigia-server.py" /opt/aula-libre/server/vigia-server.py
    if [ ! -f /opt/aula-libre/policies/profiles.json ]; then
        install -m 0644 -o root -g root "${TEMPLATES_DIR}/profiles.json" /opt/aula-libre/policies/profiles.json
        sed -i "s|__SERVER_IP__|${DC_IP}|g" /opt/aula-libre/policies/profiles.json
    fi
    install -m 0644 -o root -g root "${TEMPLATES_DIR}/aula-vigia.service" /etc/systemd/system/aula-vigia.service
    ui_ok "vigia-server.py y aula-vigia.service instalados"

    ui_step "Configurando tmpfs (32 MB en RAM) para /opt/aula-libre/data/screens (protección SSD)"
    if ! grep -q "/opt/aula-libre/data/screens" /etc/fstab; then
        echo "tmpfs /opt/aula-libre/data/screens tmpfs defaults,noatime,nosuid,nodev,size=32M,mode=0755 0 0" >> /etc/fstab
    fi
    systemctl daemon-reload
    mountpoint -q /opt/aula-libre/data/screens || mount /opt/aula-libre/data/screens
    ui_ok "Capturas en vivo montadas en RAM (tmpfs 32M)"

    ui_step "Instalando plugins de Cockpit (Aula Vigía v2 + Directorio AD + Políticas AD GPO)"
    rm -rf /usr/local/share/cockpit/aula-vigia /usr/local/share/cockpit/aula-gpo /usr/local/share/cockpit/aula-ad

    local f
    for f in index.html style.css app.js manifest.json; do
        install -m 0644 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-vigia/${f}" "/usr/share/cockpit/aula-vigia/${f}"
        install -m 0644 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-gpo/${f}" "/usr/share/cockpit/aula-gpo/${f}"
        install -m 0644 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-ad/${f}" "/usr/share/cockpit/aula-ad/${f}"
    done
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-vigia/poweroff-auth.py" /usr/share/cockpit/aula-vigia/poweroff-auth.py
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-gpo/backend.py" /usr/share/cockpit/aula-gpo/backend.py
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/cockpit/aula-ad/backend.py" /usr/share/cockpit/aula-ad/backend.py
    ui_ok "Plugins de Cockpit instalados en /usr/share/cockpit/"

    ui_run "Activando cockpit.socket y aula-vigia.service" \
        bash -c "systemctl enable --now cockpit.socket && systemctl enable --now aula-vigia.service && systemctl restart aula-vigia.service"
    systemctl try-restart cockpit.service >> "$INSTALL_LOG" 2>&1 || true

    ui_ok "Módulo 3 completado: Cockpit en https://${DC_IP}:9090 y Aula Vigía en puerto ${API_PORT}"
}
