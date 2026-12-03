#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 03 (Núcleo): Cockpit + Aula Vigía v2 (con tmpfs 32M para cuidar SSD) + Políticas AD (GPO)

run_mod_03_cockpit_aula() {
    echo ""
    echo "============================================================"
    echo "  [3/5] COCKPIT + AULA VIGÍA v2 + POLÍTICAS AD (GPO)"
    echo "============================================================"

    export DEBIAN_FRONTEND=noninteractive
    apt-get install -y cockpit python3 python3-pil

    mkdir -p \
        /opt/aula-libre/server \
        /opt/aula-libre/policies \
        /opt/aula-libre/data/screens \
        /var/lib/aula-libre/inventory \
        /usr/share/cockpit/aula-vigia \
        /usr/share/cockpit/aula-gpo

    # Configuración general de Aula Libre (leída dinámicamente por Vigía y Cockpit GPO)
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

    # Instalar servidor REST Vigía y perfiles
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/vigia-server.py" /opt/aula-libre/server/vigia-server.py
    if [ ! -f /opt/aula-libre/policies/profiles.json ]; then
        install -m 0644 -o root -g root "${TEMPLATES_DIR}/profiles.json" /opt/aula-libre/policies/profiles.json
        sed -i "s|__SERVER_IP__|${DC_IP}|g" /opt/aula-libre/policies/profiles.json
    fi
    install -m 0644 -o root -g root "${TEMPLATES_DIR}/aula-vigia.service" /etc/systemd/system/aula-vigia.service

    # Proteger el SSD: montar /opt/aula-libre/data/screens en RAM (tmpfs 32M)
    if ! grep -q "/opt/aula-libre/data/screens" /etc/fstab; then
        echo "tmpfs /opt/aula-libre/data/screens tmpfs defaults,noatime,nosuid,nodev,size=32M,mode=0755 0 0" >> /etc/fstab
    fi
    systemctl daemon-reload
    mountpoint -q /opt/aula-libre/data/screens || mount /opt/aula-libre/data/screens

    # Limpiar copias antiguas en /usr/local/share/cockpit si existieran
    rm -rf /usr/local/share/cockpit/aula-vigia /usr/local/share/cockpit/aula-gpo

    # Instalar plugins de Cockpit
    cp -f "${TEMPLATES_DIR}/cockpit/aula-vigia/"* /usr/share/cockpit/aula-vigia/
    cp -f "${TEMPLATES_DIR}/cockpit/aula-gpo/"* /usr/share/cockpit/aula-gpo/

    chown -R root:root /usr/share/cockpit/aula-vigia /usr/share/cockpit/aula-gpo
    chmod 0644 /usr/share/cockpit/aula-vigia/{index.html,style.css,app.js,manifest.json}
    chmod 0755 /usr/share/cockpit/aula-vigia/poweroff-auth.py
    chmod 0644 /usr/share/cockpit/aula-gpo/{index.html,style.css,app.js,manifest.json}
    chmod 0755 /usr/share/cockpit/aula-gpo/backend.py

    systemctl enable --now cockpit.socket
    systemctl enable --now aula-vigia.service
    systemctl restart aula-vigia.service
    systemctl try-restart cockpit.service 2>/dev/null || true

    echo "✔ Módulo 03 completado: Cockpit en https://${DC_IP}:9090 y Aula Vigía en puerto ${API_PORT}."
}
