#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 05 (OPCIONAL): Pi-hole como forwarder DNS en puerto :5300 (sin choque con Samba AD :53)

run_mod_05_pihole() {
    echo ""
    echo "============================================================"
    echo "  [5/5 - OPCIONAL] PI-HOLE (FILTRO DNS EN PUERTO :5300)"
    echo "============================================================"

    if ! command -v pihole >/dev/null 2>&1; then
        echo "▶ Ejecutando instalador oficial de Pi-hole (elige interfaz ${NET_IFACE} y DNS upstream)..."
        curl -sSL https://install.pi-hole.net | bash
    else
        echo "▶ Pi-hole ya está instalado."
    fi

    echo "▶ Moviendo Pi-hole FTL al puerto 5300 para evitar conflicto con Samba AD (:53)..."
    if command -v pihole-FTL >/dev/null 2>&1 && [ -f /etc/pihole/pihole.toml ]; then
        # Pi-hole v6
        pihole-FTL --config dns.port 5300 || true
    else
        # Pi-hole v5 (dnsmasq.d)
        mkdir -p /etc/dnsmasq.d
        echo "port=5300" > /etc/dnsmasq.d/99-aula-port5300.conf
    fi

    systemctl restart pihole-FTL 2>/dev/null || true

    # Apuntar dns forwarder de Samba AD hacia Pi-hole (:5300)
    if [ -f /etc/samba/smb.conf ]; then
        if grep -qE "^[[:space:]]*dns forwarder" /etc/samba/smb.conf; then
            sed -i -E "s|^[[:space:]]*dns forwarder.*|    dns forwarder = ${DC_IP}:5300|" /etc/samba/smb.conf
        else
            sed -i "/^\[global\]/a \    dns forwarder = ${DC_IP}:5300" /etc/samba/smb.conf
        fi
        systemctl restart samba-ad-dc 2>/dev/null || true
    fi

    echo "✔ Módulo 05 completado: Pi-hole escuchando en ${DC_IP}:5300 y Samba AD reenviando hacia él."
}
