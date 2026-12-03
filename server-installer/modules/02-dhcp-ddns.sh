#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 02 (Núcleo): ISC DHCP Server + actualización dinámica DNS en Samba AD (dhcp-dyndns.sh)

run_mod_02_dhcp_ddns() {
    echo ""
    echo "============================================================"
    echo "  [2/5] SERVIDOR DHCP + DDNS AUTOMÁTICO A SAMBA AD"
    echo "============================================================"

    export DEBIAN_FRONTEND=noninteractive
    apt-get install -y isc-dhcp-server

    # Crear cuenta de servicio dhcpduser en Samba AD + keytab (solo si no existe)
    if ! samba-tool user show dhcpduser >/dev/null 2>&1; then
        echo "▶ Creando usuario de servicio 'dhcpduser' en Samba AD..."
        local rand_pass
        rand_pass="$(tr -dc 'A-Za-z0-9@#%_' </dev/urandom | head -c 20)Aa1!"
        samba-tool user create dhcpduser "$rand_pass" --description="Cuenta de servicio para actualizaciones DHCP DDNS"
        samba-tool user setexpiry dhcpduser --noexpiry
        samba-tool group addmembers DnsAdmins dhcpduser
        unset rand_pass
    else
        echo "▶ Usuario 'dhcpduser' ya existe en Samba AD."
    fi

    if [ ! -f /etc/dhcpduser.keytab ]; then
        echo "▶ Exportando keytab /etc/dhcpduser.keytab..."
        samba-tool domain exportkeytab --principal="dhcpduser@${REALM}" /etc/dhcpduser.keytab
    fi

    local dhcp_grp="root"
    getent group dhcpd >/dev/null 2>&1 && dhcp_grp="dhcpd"
    chown "root:${dhcp_grp}" /etc/dhcpduser.keytab
    chmod 0640 /etc/dhcpduser.keytab

    # Instalar script dhcp-dyndns.sh
    install -m 0755 -o root -g root "${TEMPLATES_DIR}/dhcp-dyndns.sh" /usr/local/bin/dhcp-dyndns.sh

    # Configurar /etc/dhcp/dhcpd.conf con el segmento y máscara seleccionados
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

    # Configurar interfaz de escucha DHCP
    cat << EOF_DEF_DHCP > /etc/default/isc-dhcp-server
INTERFACESv4="${NET_IFACE}"
INTERFACESv6=""
EOF_DEF_DHCP

    # Permitir ejecución de dhcp-dyndns.sh si AppArmor está activo
    if [ -d /etc/apparmor.d/local ]; then
        cat << 'EOF_AA' > /etc/apparmor.d/local/usr.sbin.dhcpd
/usr/local/bin/dhcp-dyndns.sh rix,
/etc/dhcpduser.keytab r,
/tmp/dhcp-dyndns.cc rwk,
/usr/bin/samba-tool rix,
/usr/bin/wbinfo rix,
/usr/bin/kinit rix,
/usr/bin/klist rix,
EOF_AA
        systemctl reload apparmor 2>/dev/null || true
    fi

    dhcpd -t -cf /etc/dhcp/dhcpd.conf
    systemctl enable --now isc-dhcp-server
    systemctl restart isc-dhcp-server
    echo "✔ Módulo 02 completado: ISC DHCP activo en ${NET_IFACE} (${DHCP_START} - ${DHCP_END}) con DDNS."
}
