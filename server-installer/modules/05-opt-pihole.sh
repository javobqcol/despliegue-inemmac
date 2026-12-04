#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 05 (OPCIONAL): Pi-hole como forwarder DNS en puerto :5300 (sin choque con Samba AD :53)

run_mod_05_pihole() {
    ui_section "Módulo 5/5 (OPCIONAL)" "Pi-hole (Filtro DNS en puerto :5300)" \
        "Bloquea publicidad y sitios no deseados a nivel DNS sin entrar en conflicto con el DNS de Samba (:53)."

    if ! command -v pihole >/dev/null 2>&1; then
        ui_info "Se lanzará el instalador oficial de Pi-hole (elige interfaz ${NET_IFACE} y DNS upstream)."
        curl -sSL https://install.pi-hole.net | bash
    else
        ui_ok "Pi-hole ya está instalado"
    fi

    ui_step "Moviendo Pi-hole FTL al puerto 5300 para no chocar con Samba AD (:53)"
    if command -v pihole-FTL >/dev/null 2>&1 && [ -f /etc/pihole/pihole.toml ]; then
        pihole-FTL --config dns.port 5300 >> "$INSTALL_LOG" 2>&1 || true
    else
        mkdir -p /etc/dnsmasq.d
        echo "port=5300" > /etc/dnsmasq.d/99-aula-port5300.conf
    fi
    systemctl restart pihole-FTL >> "$INSTALL_LOG" 2>&1 || true
    ui_ok "Pi-hole configurado en puerto 5300"

    if [ -f /etc/samba/smb.conf ]; then
        ui_step "Apuntando 'dns forwarder' de Samba AD hacia ${DC_IP}:5300"
        if grep -qE "^[[:space:]]*dns forwarder" /etc/samba/smb.conf; then
            sed -i -E "s|^[[:space:]]*dns forwarder.*|    dns forwarder = ${DC_IP}:5300|" /etc/samba/smb.conf
        else
            sed -i "/^\[global\]/a \    dns forwarder = ${DC_IP}:5300" /etc/samba/smb.conf
        fi
        systemctl restart samba-ad-dc >> "$INSTALL_LOG" 2>&1 || true
        ui_ok "Samba AD reenviando consultas externas a Pi-hole (${DC_IP}:5300)"
    fi

    ui_ok "Módulo 5 completado: Pi-hole activo en ${DC_IP}:5300"
}
