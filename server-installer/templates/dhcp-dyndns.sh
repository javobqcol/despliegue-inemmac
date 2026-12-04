#!/bin/bash
# /usr/local/bin/dhcp-dyndns.sh - Actualización dinámica DNS Samba AD para Debian 13
# Filtro de velocidad inteligente: detecta cuentas de máquina ($) en cualquier OU.

Add_macAddress='no'
keytab=/etc/dhcpduser.keytab
export PATH=/usr/bin:/usr/sbin:/bin:/sbin:/usr/local/bin

action="$1"
ip="$2"
DHCID="$3"
raw_name="${4%%.*}"
# Sanitizar hostname (evitar espacios o caracteres especiales de dispositivos externos)
name=$(printf '%s' "$raw_name" | tr -cd 'A-Za-z0-9-')

if [ "$action" = "add" ]; then
    if [ -z "$name" ]; then
        exit 0
    fi
    if ! wbinfo -n "${name}$" >/dev/null 2>&1; then
        logger "[dyndns] La máquina '$name' no es del AD (o no tiene cuenta $). Saltando."
        exit 0
    fi
    logger "[dyndns] Máquina '$name' reconocida en el AD. Actualizando DNS..."
fi

_KERBEROS() {
    klist -c "${KRB5CCNAME}" -s
    if [ $? -ne 0 ]; then
        logger "[dyndns] Obteniendo ticket Kerberos nuevo para dhcpduser"
        kinit -F -k -t "$keytab" "${SETPRINCIPAL}"
        if [ $? -ne 0 ]; then
            logger "[dyndns] Error crítico: kinit falló. Revisa el keytab ($keytab)."
            exit 1
        fi
    fi
}

rev_zone_info() {
    local RevZone="$1"
    local IP="$2"
    local rzoneip="${RevZone%.in-addr.arpa}"
    local rzonenum
    rzonenum=$(echo "$rzoneip" | tr '.' '\n')
    declare -a words
    for n in $rzonenum; do words+=("$n"); done
    local numwords="${#words[@]}"
    case "$numwords" in
        1) ZoneIP=$(echo "${IP}" | awk -F '.' '{print $1}'); RZIP="${rzoneip}"; IP2add=$(echo "${IP}" | awk -F '.' '{print $4"."$3"."$2}');;
        2) ZoneIP=$(echo "${IP}" | awk -F '.' '{print $1"."$2}'); RZIP=$(echo "${rzoneip}" | awk -F '.' '{print $2"."$1}'); IP2add=$(echo "${IP}" | awk -F '.' '{print $4"."$3}');;
        3) ZoneIP=$(echo "${IP}" | awk -F '.' '{print $1"."$2"."$3}'); RZIP=$(echo "${rzoneip}" | awk -F '.' '{print $3"."$2"."$1}'); IP2add=$(echo "${IP}" | awk -F '.' '{print $4}');;
        *) exit 1;;
    esac
}

SAMBATOOL=$(command -v samba-tool)
[[ -z $SAMBATOOL ]] && exit 1

MINVER=$($SAMBATOOL -V | grep -o '[0-9]*' | tr '\n' ' ' | awk '{print $2}')
[ "$MINVER" -gt '14' ] && KTYPE="--use-kerberos=required" || KTYPE="-k yes"

Server=$(hostname -s 2>/dev/null || uname -n | cut -d. -f1)
domain=$(hostname -d 2>/dev/null || true)
if [ -z "${domain}" ] && [ -r /opt/aula-libre/aula.conf ]; then
    domain=$(awk -F= '/^DOMAIN=/{gsub(/["'\''[:space:]]/,"",$2); print tolower($2); exit}' /opt/aula-libre/aula.conf)
fi
if [ -z "${domain}" ] && [ -r /etc/samba/smb.conf ]; then
    domain=$(awk -F= '/^[[:space:]]*realm[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print tolower($2); exit}' /etc/samba/smb.conf)
fi
if [ -z "${domain}" ]; then
    logger "[dyndns] Error crítico: no se pudo determinar el dominio DNS."
    exit 1
fi
REALM="${domain^^}"
export KRB5CCNAME="/tmp/dhcp-dyndns-$(id -u).cc"
SETPRINCIPAL="dhcpduser@${REALM}"

[[ -z "${ip}" ]] && exit 1
if [[ -z "${name}" && "${action}" != "delete" ]]; then exit 1; fi

case "${action}" in
    add)
        _KERBEROS
        mapfile -t A_REC < <($SAMBATOOL dns query "${Server}" "${domain}" "${name}" A "$KTYPE" 2>/dev/null | grep 'A:' | awk '{print $2}')
        if [ "${#A_REC[@]}" -eq 0 ]; then
            $SAMBATOOL dns add "${Server}" "${domain}" "${name}" A "${ip}" "$KTYPE"
        else
            # Limpiar registros A desactualizados o duplicados y dejar solo la IP actual
            HAS_CUR=0
            for old_ip in "${A_REC[@]}"; do
                if [ "$old_ip" = "${ip}" ]; then
                    HAS_CUR=1
                else
                    $SAMBATOOL dns delete "${Server}" "${domain}" "${name}" A "${old_ip}" "$KTYPE" 2>/dev/null || true
                fi
            done
            if [ "$HAS_CUR" -eq 0 ]; then
                $SAMBATOOL dns add "${Server}" "${domain}" "${name}" A "${ip}" "$KTYPE"
            fi
        fi

        ReverseZones=$($SAMBATOOL dns zonelist "${Server}" "$KTYPE" --reverse | grep 'pszZoneName' | awk '{print $NF}')
        for revzone in $ReverseZones; do
            rev_zone_info "$revzone" "${ip}"
            if [[ ${ip} = $ZoneIP* ]] && [ "$ZoneIP" = "$RZIP" ]; then
                PTR_REC=$($SAMBATOOL dns query "${Server}" "${revzone}" "${IP2add}" PTR "$KTYPE" 2>/dev/null | grep 'PTR:' | awk '{print $2}' | awk -F '.' '{print $1}')
                if [[ -z $PTR_REC ]]; then
                    $SAMBATOOL dns add "${Server}" "${revzone}" "${IP2add}" PTR "${name}"."${domain}" "$KTYPE"
                elif [ "$PTR_REC" != "${name}" ]; then
                    $SAMBATOOL dns delete "${Server}" "${revzone}" "${IP2add}" PTR "${PTR_REC}"."${domain}" "$KTYPE"
                    $SAMBATOOL dns add "${Server}" "${revzone}" "${IP2add}" PTR "${name}"."${domain}" "$KTYPE"
                fi
                break
            fi
        done
        ;;
    delete)
        _KERBEROS
        [ -n "${name}" ] && $SAMBATOOL dns delete "${Server}" "${domain}" "${name}" A "${ip}" "$KTYPE" 2>/dev/null || true
        ;;
esac

exit 0
