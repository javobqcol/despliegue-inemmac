#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# ==============================================================================
# EJEMPLO OPCIONAL — Respaldo silencioso de ~/Documentos usando la GPO
# "Scripts de inicio de sesión" + buzón privado Samba AD (%U) con Kerberos.
#
# Este script NO forma parte del instalador base de Aula Libre; es un ejemplo
# autónomo que puedes adaptar a la nomenclatura de tu institución.
#
# Qué hace en el servidor (vía SSH, leyendo aula.conf):
#   1. Crea /srv/samba/backups/buzon (0751) y /srv/samba/backups/archivo (0750).
#   2. Instala /usr/local/sbin/prep-backup-buzon.sh (crea subcarpeta 0700 por
#      usuario usando su UID/GID real de Samba al conectarse).
#   3. Añade el recurso oculto [Backups] (path = .../buzon/%U) a smb.conf
#      con respaldo previo y recarga Samba SIN tumbar sesiones (smbcontrol).
#   4. Instala /usr/local/sbin/ordenar-backups.sh + cron cada 5 min para validar
#      gzip, limitar a 100 MB, clasificar y rotar actual.tar.gz / anterior.tar.gz.
#   5. (Opcional) Inyecta el script cliente "backup_documentos" directamente en
#      la GPO de estudiantes para que quede listo y editable en Cockpit GPO.
# ==============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"
[ -r "${ROOT_DIR}/aula.conf" ] && source "${ROOT_DIR}/aula.conf"

SERVER_HOST="${DC01_HOST:-${SERVER_IP:-192.168.10.10}}"
SERVER_USER="${DC01_USER:-${DC_SSH_USER:-admin}}"
TARGET_GPO_ID="${1:-02-escritorio-seguro-estudiantes}"

echo "============================================================"
echo "  INSTALADOR DE BUZÓN DE BACKUPS (${SERVER_USER}@${SERVER_HOST})"
echo "============================================================"
echo "Configurará en el servidor:"
echo "  • Buzón privado por usuario: /srv/samba/backups/buzon/%U"
echo "  • Bóveda clasificada:        /srv/samba/backups/archivo/"
echo "  • Recurso oculto [Backups]   (recarga en vivo con smbcontrol)"
echo "  • Cron clasificador (5 min)  (máx. 100 MB, 2 copias rotativas)"
echo ""
read -r -p "¿Continuar en ${SERVER_USER}@${SERVER_HOST}? [s/N]: " RESP
case "$RESP" in
    s|S|si|SI|sí|SÍ|y|Y) ;;
    *) echo "Operación cancelada."; exit 0 ;;
esac

INJECT_GPO="no"
read -r -p "¿Inyectar también el script 'backup_documentos' en la GPO '${TARGET_GPO_ID}'? [S/n]: " RESP_GPO
case "${RESP_GPO:-S}" in
    n|N|no|NO) INJECT_GPO="no" ;;
    *) INJECT_GPO="yes" ;;
esac

REMOTE_SCRIPT=$(mktemp /tmp/aula_setup_bkp.XXXXXX.sh)
trap 'rm -f "$REMOTE_SCRIPT"' EXIT

cat << 'EOF_REMOTE' > "$REMOTE_SCRIPT"
#!/usr/bin/env bash
set -euo pipefail

INJECT_GPO="${1:-no}"
TARGET_GPO_ID="${2:-02-escritorio-seguro-estudiantes}"

# Leer DOMAIN y DC_FQDN desde /opt/aula-libre/aula.conf o hostname
DOMAIN=""
DC_HOSTNAME=""
if [ -r /opt/aula-libre/aula.conf ]; then
    DOMAIN=$(awk -F= '/^[[:space:]]*DOMAIN=/{gsub(/["'\''[:space:]]/,"",$2); print tolower($2); exit}' /opt/aula-libre/aula.conf || true)
    DC_HOSTNAME=$(awk -F= '/^[[:space:]]*DC_HOSTNAME=/{gsub(/["'\''[:space:]]/,"",$2); print tolower($2); exit}' /opt/aula-libre/aula.conf || true)
fi
[ -z "$DC_HOSTNAME" ] && DC_HOSTNAME=$(hostname -s | tr '[:upper:]' '[:lower:]')
if [ -z "$DOMAIN" ]; then
    FQDN_CUR=$(hostname -f 2>/dev/null || echo "")
    DOMAIN=$(printf '%s' "$FQDN_CUR" | cut -d. -f2- | tr '[:upper:]' '[:lower:]')
fi
[ -z "$DOMAIN" ] && DOMAIN="ad.colegio.lan"
DC_FQDN="${DC_HOSTNAME}.${DOMAIN}"

echo "[DC] 1/5 Creando directorios en /srv/samba/backups..."
mkdir -p /srv/samba/backups/buzon /srv/samba/backups/archivo
chown root:root /srv/samba/backups /srv/samba/backups/buzon /srv/samba/backups/archivo
chmod 0751 /srv/samba/backups
chmod 0751 /srv/samba/backups/buzon
chmod 0750 /srv/samba/backups/archivo

echo "[DC] 2/5 Instalando preparador por usuario (/usr/local/sbin/prep-backup-buzon.sh)..."
cat << 'EOF_PREP' > /usr/local/sbin/prep-backup-buzon.sh
#!/usr/bin/env bash
set -euo pipefail
U=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | sed 's/.*\\//; s/@.*//')
[[ "$U" =~ ^[a-z0-9._-]{1,64}$ ]] || exit 1
[ "$U" = "root" ] || [ "$U" = "." ] || [ "$U" = ".." ] && exit 1

DIR="/srv/samba/backups/buzon/$U"
mkdir -p "$DIR"
INFO=$(wbinfo -i "$U" 2>/dev/null || true)
if [ -n "$INFO" ]; then
    UID_N=$(printf '%s' "$INFO" | cut -d: -f3)
    GID_N=$(printf '%s' "$INFO" | cut -d: -f4)
    if [[ "$UID_N" =~ ^[0-9]+$ ]] && [[ "$GID_N" =~ ^[0-9]+$ ]]; then
        chown "$UID_N:$GID_N" "$DIR"
        chmod 0700 "$DIR"
        exit 0
    fi
fi
chmod 0770 "$DIR"
EOF_PREP
chown root:root /usr/local/sbin/prep-backup-buzon.sh
chmod 0755 /usr/local/sbin/prep-backup-buzon.sh

echo "[DC] 3/5 Configurando recurso oculto [Backups] en /etc/samba/smb.conf..."
if ! grep -qiE '^[[:space:]]*\[Backups\][[:space:]]*$' /etc/samba/smb.conf; then
    TS=$(date '+%Y%m%d_%H%M%S')
    cp -a /etc/samba/smb.conf "/etc/samba/smb.conf.bak.${TS}"
    cat << 'EOF_SMB_SHARE' >> /etc/samba/smb.conf

[Backups]
    comment = Buzon privado de respaldos por usuario
    path = /srv/samba/backups/buzon/%U
    browseable = no
    read only = no
    guest ok = no
    valid users = @"Domain Users"
    vfs objects =
    create mask = 0600
    directory mask = 0700
    root preexec = /usr/local/sbin/prep-backup-buzon.sh "%U"
EOF_SMB_SHARE
    if testparm -s >/dev/null 2>&1; then
        smbcontrol all reload-config
        echo "[DC]     Recurso [Backups] agregado y recargado en caliente (sin cortar sesiones)."
    else
        cp -a "/etc/samba/smb.conf.bak.${TS}" /etc/samba/smb.conf
        echo "[DC] ERROR: testparm falló; smb.conf restaurado desde respaldo." >&2
        exit 1
    fi
else
    smbcontrol all reload-config >/dev/null 2>&1 || true
    echo "[DC]     Recurso [Backups] ya existía en smb.conf (recargado en caliente)."
fi

echo "[DC] 4/5 Instalando clasificador y rotación (/usr/local/sbin/ordenar-backups.sh + cron 5 min)..."
cat << 'EOF_SORT' > /usr/local/sbin/ordenar-backups.sh
#!/usr/bin/env bash
set -euo pipefail
BUZON="/srv/samba/backups/buzon"
ARCHIVO="/srv/samba/backups/archivo"
MAX_BYTES=104857600
shopt -s nullglob

for udir in "$BUZON"/*/; do
    [ -d "$udir" ] || continue
    u=$(basename "$udir")
    [[ "$u" =~ ^[a-z0-9._-]{1,64}$ ]] || continue
    f="${udir}${u}.tar.gz"
    [ -f "$f" ] || continue
    [ -L "$f" ] && { rm -f "$f"; continue; }

    sz=$(stat -c '%s' "$f" 2>/dev/null || echo 0)
    magic=$(head -c 2 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n')
    if [ "$sz" -le 0 ] || [ "$sz" -gt "$MAX_BYTES" ] || [ "$magic" != "1f8b" ]; then
        rm -f "$f"
        continue
    fi

    # --------------------------------------------------------------------------
    # Regla de clasificación (edita estas líneas según la nomenclatura de tu colegio):
    # Ejemplo incluido: 705-01 -> Grado_07/705/705-01 | 1104-03 -> Grado_11/1104/1104-03
    # --------------------------------------------------------------------------
    if [[ "$u" =~ ^([0-9]{1,2})([0-9]{2})- ]]; then
        grado_num=$((10#${BASH_REMATCH[1]}))
        if [ "$grado_num" -ge 1 ] && [ "$grado_num" -le 13 ]; then
            printf -v grado "Grado_%02d" "$grado_num"
            curso="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
            dest="$ARCHIVO/$grado/$curso/$u"
        else
            dest="$ARCHIVO/Otros/$u"
        fi
    else
        dest="$ARCHIVO/Otros/$u"
    fi

    mkdir -p "$dest"
    [ -f "$dest/actual.tar.gz" ] && mv -f "$dest/actual.tar.gz" "$dest/anterior.tar.gz"
    mv -f "$f" "$dest/actual.tar.gz"
    chown root:root "$dest/actual.tar.gz"
    chmod 0640 "$dest/actual.tar.gz"
    printf 'user=%s\nsize_bytes=%s\nupdated_at=%s\n' "$u" "$sz" "$(date '+%Y-%m-%d %H:%M:%S')" > "$dest/meta.txt"
    chown root:root "$dest/meta.txt"
    chmod 0640 "$dest/meta.txt"
done
EOF_SORT
chown root:root /usr/local/sbin/ordenar-backups.sh
chmod 0755 /usr/local/sbin/ordenar-backups.sh

cat << 'EOF_CRON' > /etc/cron.d/aula-ordenar-backups
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
*/5 * * * * root /usr/local/sbin/ordenar-backups.sh >/dev/null 2>&1
EOF_CRON
chmod 0644 /etc/cron.d/aula-ordenar-backups

if [ "$INJECT_GPO" = "yes" ]; then
    echo "[DC] 5/5 Inyectando script 'backup_documentos' en la GPO '${TARGET_GPO_ID}'..."
    POL_FILE="/var/lib/samba/sysvol/${DOMAIN}/linux-policies/policies/${TARGET_GPO_ID}.json"
    if [ ! -f "$POL_FILE" ]; then
        echo "[DC] AVISO: No existe ${POL_FILE}. GPOs disponibles:"
        ls -1 "/var/lib/samba/sysvol/${DOMAIN}/linux-policies/policies/" 2>/dev/null || true
    else
        cp -a "$POL_FILE" "${POL_FILE}.bak.$(date '+%Y%m%d_%H%M%S')"
        DC_FQDN="$DC_FQDN" POL_FILE="$POL_FILE" python3 - << 'PYINJ'
import json, os

dc_fqdn = os.environ["DC_FQDN"]
pol_file = os.environ["POL_FILE"]

script_code = f'''#!/usr/bin/env bash
set -u

DC_FQDN="{dc_fqdn}"
UID_VAL=$(id -u)
[ "$UID_VAL" -ge 1000 ] || exit 0
USER_VAL="${{USER:-$(id -un)}}"
USER_LOW=$(printf '%s' "$USER_VAL" | tr '[:upper:]' '[:lower:]')

# Una sola instancia por usuario en la sesión
LOCK_FILE="/tmp/aula_bkp_${{UID_VAL}}.lock"
exec 9>"$LOCK_FILE" || exit 0
flock -n 9 || exit 0

TMP_TGZ="/tmp/aula_bkp_${{UID_VAL}}.tar.gz"
SIG_FILE="$HOME/.cache/aula_doc_backup.sig"
trap 'rm -f "$TMP_TGZ" "$LOCK_FILE"' EXIT INT TERM

# Jitter inicial (45-164 s) para evitar picos de Wi-Fi al iniciar clase
sleep $((45 + RANDOM % 120))

# Detectar bandera Kerberos compatible con la versión de smbclient instalada
SMB_KRB="--use-kerberos=required"
smbclient --help 2>&1 | grep -q -- '--use-kerberos' || SMB_KRB="-k"

while true; do
    DOC_DIR=""
    [ -d "$HOME/Documentos" ] && DOC_DIR="$HOME/Documentos"
    [ -z "$DOC_DIR" ] && [ -d "$HOME/Documents" ] && DOC_DIR="$HOME/Documents"

    if [ -n "$DOC_DIR" ] && command -v smbclient >/dev/null 2>&1; then
        # Asegurar ticket Kerberos de SSSD si el entorno no lo exportó
        if [ -z "${{KRB5CCNAME:-}}" ]; then
            CC_CAND=$(ls -t /tmp/krb5cc_"${{UID_VAL}}"* 2>/dev/null | head -n1 || true)
            [ -n "$CC_CAND" ] && export KRB5CCNAME="FILE:$CC_CAND"
        fi

        CUR_SIG=$(
            find "$DOC_DIR" -maxdepth 6 -type f -size -25M \\
                ! -iname '*.mp4' ! -iname '*.mkv' ! -iname '*.avi' ! -iname '*.mov' \\
                ! -iname '*.iso' ! -iname '*.img' ! -iname '*.appimage' ! -iname '*.deb' \\
                -printf '%P|%s|%T@\\n' 2>/dev/null \\
            | LC_ALL=C sort | sha256sum | awk '{{print $1}}'
        )
        EMPTY_SIG="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        OLD_SIG=$(cat "$SIG_FILE" 2>/dev/null || true)

        if [ -n "$CUR_SIG" ] && [ "$CUR_SIG" != "$EMPTY_SIG" ] && [ "$CUR_SIG" != "$OLD_SIG" ]; then
            rm -f "$TMP_TGZ"
            if find "$DOC_DIR" -maxdepth 6 -type f -size -25M \\
                ! -iname '*.mp4' ! -iname '*.mkv' ! -iname '*.avi' ! -iname '*.mov' \\
                ! -iname '*.iso' ! -iname '*.img' ! -iname '*.appimage' ! -iname '*.deb' \\
                -printf '%P\\0' 2>/dev/null \\
                | tar -czf "$TMP_TGZ" -C "$DOC_DIR" --null -T - 2>/dev/null; then

                SZ=$(stat -c%s "$TMP_TGZ" 2>/dev/null || echo 0)
                if [ "$SZ" -gt 0 ] && [ "$SZ" -le 104857600 ]; then
                    # Subida atómica (.part -> .tar.gz) al buzón privado del usuario
                    if smbclient "$SMB_KRB" "//${{DC_FQDN}}/Backups" \\
                        -c "put \\"$TMP_TGZ\\" \\"${{USER_LOW}}.part\\"; rename \\"${{USER_LOW}}.part\\" \\"${{USER_LOW}}.tar.gz\\"" \\
                        >/dev/null 2>&1; then
                        mkdir -p "$HOME/.cache" 2>/dev/null || true
                        printf '%s\\n' "$CUR_SIG" > "$SIG_FILE" 2>/dev/null || true
                    fi
                fi
            fi
            rm -f "$TMP_TGZ"
        fi
    fi

    sleep 1200
done
'''

with open(pol_file, "r", encoding="utf-8") as fh:
    pol = json.load(fh)
rules = pol.setdefault("rules", {})
scripts = rules.get("logon_scripts")
if not isinstance(scripts, list):
    scripts = []

updated = False
for s in scripts:
    if isinstance(s, dict) and str(s.get("name") or "").lower() == "backup_documentos":
        s["name"] = "backup_documentos"
        s["enabled"] = True
        s["code"] = script_code
        updated = True
        break
if not updated:
    scripts.append({
        "name": "backup_documentos",
        "enabled": True,
        "code": script_code,
    })
rules["logon_scripts_enabled"] = True
rules["logon_scripts"] = scripts

tmp_p = pol_file + ".tmp"
with open(tmp_p, "w", encoding="utf-8") as fh:
    json.dump(pol, fh, indent=2, ensure_ascii=False)
os.chmod(tmp_p, 0o644)
os.replace(tmp_p, pol_file)
print(f"[DC]     Script 'backup_documentos' guardado en {pol_file} (DC_FQDN={dc_fqdn}).")
PYINJ
    fi
else
    echo "[DC] 5/5 Inyección en GPO omitida (puedes pegarlo luego en Cockpit GPO)."
fi

echo ""
echo "[DC] ✔ Buzón de backups instalado y activo en ${DC_FQDN}."
EOF_REMOTE

echo ""
echo "Copiando y ejecutando instalador en ${SERVER_USER}@${SERVER_HOST}..."
scp -q "$REMOTE_SCRIPT" "${SERVER_USER}@${SERVER_HOST}:/tmp/aula_setup_bkp.sh"
ssh -t "${SERVER_USER}@${SERVER_HOST}" \
    "sudo bash /tmp/aula_setup_bkp.sh '${INJECT_GPO}' '${TARGET_GPO_ID}'; rc=\$?; rm -f /tmp/aula_setup_bkp.sh; exit \$rc"

echo ""
echo "============================================================"
echo "  LISTO"
echo "============================================================"
echo "  • Revisa/edita/pausa el script cuando quieras desde Cockpit:"
echo "    Políticas GPO -> ${TARGET_GPO_ID} -> Scripts de inicio de sesión"
echo "  • En el servidor verás los respaldos ordenados en:"
echo "    /srv/samba/backups/archivo/"
echo "  • Para adaptar la clasificación de carpetas, edita en el DC:"
echo "    /usr/local/sbin/ordenar-backups.sh"
