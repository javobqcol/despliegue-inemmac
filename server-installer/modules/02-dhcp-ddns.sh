#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 02 (Núcleo): ISC DHCP Server + actualización dinámica DNS en Samba AD (dhcp-dyndns.sh)

run_mod_02_dhcp_ddns() {
    ui_section "Módulo 2/5" "Servidor DHCP + DDNS Automático a Samba AD" \
        "Configurando asignación de IPs (${DHCP_START} - ${DHCP_END}) y registro automático en DNS."

    export DEBIAN_FRONTEND=noninteractive
    ui_run "Instalando paquete isc-dhcp-server" apt-get install -y isc-dhcp-server

    if ! systemctl is-active --quiet samba-ad-dc 2>/dev/null; then
        ui_warn "samba-ad-dc no está activo; omitiendo creación de dhcpduser en AD por ahora."
    else
        if ! samba-tool user show dhcpduser >/dev/null 2>&1; then
            ui_step "Creando cuenta de servicio 'dhcpduser' en Samba AD (grupo DnsAdmins)"
            local rand_pass
            rand_pass="$(ui_gen_password 22)"
            samba-tool user create dhcpduser "$rand_pass" --description="Cuenta de servicio para actualizaciones DHCP DDNS" >> "$INSTALL_LOG" 2>&1
            samba-tool user setexpiry dhcpduser --noexpiry >> "$INSTALL_LOG" 2>&1
            samba-tool group addmembers DnsAdmins dhcpduser >> "$INSTALL_LOG" 2>&1
            unset rand_pass
            ui_ok "Cuenta 'dhcpduser' creada y agregada a DnsAdmins"
        else
            ui_ok "Cuenta 'dhcpduser' ya existe en Samba AD"
        fi

        if [ ! -f /etc/dhcpduser.keytab ]; then
            ui_run "Exportando keytab Kerberos /etc/dhcpduser.keytab" \
                samba-tool domain exportkeytab --principal="dhcpduser@${REALM}" /etc/dhcpduser.keytab
        fi

        local dhcp_grp="root"
        if getent group dhcpd >/dev/null 2>&1; then
            dhcp_grp="dhcpd"
        elif getent group _dhcp >/dev/null 2>&1; then
            dhcp_grp="_dhcp"
        fi
        chown "root:${dhcp_grp}" /etc/dhcpduser.keytab
        chmod 0640 /etc/dhcpduser.keytab
        ui_ok "Permisos seguros aplicados a /etc/dhcpduser.keytab (root:${dhcp_grp} 0640)"
    fi

    ui_step "Instalando script /usr/local/bin/dhcp-dyndns.sh"
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/dhcp-dyndns.sh" /usr/local/bin/dhcp-dyndns.sh
    ui_ok "Script DDNS instalado"

    ui_step "Generando /etc/dhcp/dhcpd.conf para segmento ${SUBNET_ADDR}/${NET_PREFIX}"
    [ -f /etc/dhcp/dhcpd.conf ] && cp -f /etc/dhcp/dhcpd.conf "/etc/dhcp/dhcpd.conf.pre-installer.$(date +%s)"
    cat << EOF_DHCPD > /etc/dhcp/dhcpd.conf
authoritative;
ddns-update-style none;

subnet ${SUBNET_ADDR} netmask ${NETMASK} {
  option subnet-mask ${NETMASK};
  option broadcast-address ${BROADCAST_ADDR};
  option time-offset 0;
  option routers ${GATEWAY};
  option domain-name "${DOMAIN}";
  option domain-name-servers ${DC_IP};
  option ntp-servers ${DC_IP};
  pool {
    max-lease-time 1800;
    range ${DHCP_START} ${DHCP_END};
  }
}

on commit {
  set noname = concat("dhcp-", binary-to-ascii(10, 8, "-", leased-address));
  set ClientIP = binary-to-ascii(10, 8, ".", leased-address);
  set ClientDHCID = concat(
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,1,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,2,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,3,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,4,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,5,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,6,1))),2)
  );
  set ClientName = pick-first-value(option host-name, config-option host-name, client-name, noname);
  log(concat("Commit: IP: ", ClientIP, " DHCID: ", ClientDHCID, " Name: ", ClientName));
  execute("/usr/local/bin/dhcp-dyndns.sh", "add", ClientIP, ClientDHCID, ClientName);
}

on release {
  set ClientIP = binary-to-ascii(10, 8, ".", leased-address);
  set ClientDHCID = concat(
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,1,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,2,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,3,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,4,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,5,1))),2), ":",
    suffix(concat("0", binary-to-ascii(16, 8, "", substring(hardware,6,1))),2)
  );
  log(concat("Release: IP: ", ClientIP));
  execute("/usr/local/bin/dhcp-dyndns.sh", "delete", ClientIP, ClientDHCID);
}

on expiry {
  set ClientIP = binary-to-ascii(10, 8, ".", leased-address);
  log(concat("Expired: IP: ", ClientIP));
  execute("/usr/local/bin/dhcp-dyndns.sh", "delete", ClientIP, "", "");
}
EOF_DHCPD

    cat << EOF_DEF_DHCP > /etc/default/isc-dhcp-server
INTERFACESv4="${NET_IFACE}"
INTERFACESv6=""
EOF_DEF_DHCP

    if [ -d /etc/apparmor.d/local ]; then
        ui_step "Configurando excepción AppArmor para dhcp-dyndns.sh"
        cat << 'EOF_AA' > /etc/apparmor.d/local/usr.sbin.dhcpd
/usr/local/bin/dhcp-dyndns.sh rix,
/etc/dhcpduser.keytab r,
/tmp/dhcp-dyndns*.cc rwk,
/usr/bin/samba-tool rix,
/usr/bin/wbinfo rix,
/usr/bin/kinit rix,
/usr/bin/klist rix,
EOF_AA
        systemctl reload apparmor >> "$INSTALL_LOG" 2>&1 || true
    fi

    ui_run "Validando sintaxis de /etc/dhcp/dhcpd.conf" dhcpd -t -cf /etc/dhcp/dhcpd.conf
    ui_run "Habilitando servicio isc-dhcp-server en el arranque" systemctl enable isc-dhcp-server

    local cur_ips=""
    cur_ips=$(ip -o -4 addr show dev "${NET_IFACE}" 2>/dev/null | awk '{print $4}' | tr '\n' ' ' | sed 's/ $//')
    local iface_matches_subnet="0"
    if [ -n "$cur_ips" ] && python3 - "${SUBNET_ADDR}/${NET_PREFIX}" $cur_ips <<'PYCHK' 2>/dev/null
import ipaddress, sys
net = ipaddress.ip_network(sys.argv[1], strict=False)
for cidr in sys.argv[2:]:
    if ipaddress.ip_interface(cidr).ip in net:
        sys.exit(0)
sys.exit(1)
PYCHK
    then
        iface_matches_subnet="1"
    fi

    if [ "$iface_matches_subnet" = "1" ]; then
        if ! ui_run "Reiniciando isc-dhcp-server" systemctl restart isc-dhcp-server; then
            ui_warn "Últimas líneas del log de isc-dhcp-server:"
            journalctl -u isc-dhcp-server -n 15 --no-pager 2>/dev/null | sed 's/^/      /' || true
            return 1
        fi
        ui_ok "Módulo 2 completado: DHCP activo en ${NET_IFACE} (${DHCP_START} - ${DHCP_END})"
    else
        ui_warn "La interfaz ${NET_IFACE} tiene actualmente [${cur_ips:-sin IPv4}], fuera del segmento ${SUBNET_ADDR}/${NET_PREFIX}."
        ui_warn "isc-dhcp-server NO puede arrancar hasta que ${NET_IFACE} tenga una IP en ${SUBNET_ADDR}/${NET_PREFIX} (ej. ${DC_IP}/${NET_PREFIX})."
        ui_info "Configuración validada y servicio habilitado: arrancará automáticamente cuando cambies la IP a ${DC_IP}/${NET_PREFIX} (continuando con el resto de módulos)."
    fi
}
