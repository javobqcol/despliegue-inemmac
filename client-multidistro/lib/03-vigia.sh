#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 03: payload_vigia (política obtenida por el helper root, USB polkit, bloqueo tablero, timer 5s con backoff)

payload_vigia() {
cat << 'EOF_VIGIA'
set -e
EQUIPO=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
SERVER_IP="${SERVER_IP:-192.168.10.10}"
SERVER_URL="${SERVER_URL:-http://${SERVER_IP}:8765}"
echo "[$EQUIPO] Instalando monitor y políticas en tiempo real (aula-vigia, ${AULA_PKG_MGR})..."
aula_pkg_install spectacle imagemagick curl tk

mkdir -p /etc/xdg /etc/polkit-1/rules.d /etc/opt/chrome/policies/managed /etc/aula-vigia
find /etc/opt/chrome -type d -exec chmod 755 {} +
chmod 0755 /etc/aula-vigia
if [ -f /tmp/aula.token ]; then
    install -m 0600 -o root -g root /tmp/aula.token /etc/aula-vigia/token
fi
[ -f /etc/aula-vigia/token ] && chown root:root /etc/aula-vigia/token && chmod 0600 /etc/aula-vigia/token

cat << EOF_VIGIA_CONF > /etc/aula-vigia/vigia.conf
VIGIA_URL="${SERVER_URL}"
VIGIA_SERVER_IP="${SERVER_IP}"
# Opcional: si configuras TLS en el servidor, cambia VIGIA_URL a https://<tu-servidor>:8765
# y coloca el certificado raíz en /etc/aula-vigia/ca.pem
VIGIA_CA="/etc/aula-vigia/ca.pem"
VIGIA_TOKEN_FILE="/etc/aula-vigia/token"
POLL_INTERVAL=5
SCREEN_INTERVAL=12
BACKOFF_SEC=30
EOF_VIGIA_CONF
chmod 0644 /etc/aula-vigia/vigia.conf

cat << 'EOF_TMPFILES' > /etc/tmpfiles.d/aula-vigia.conf
d /run/aula-vigia 0755 root root -
EOF_TMPFILES
systemd-tmpfiles --create /etc/tmpfiles.d/aula-vigia.conf 2>/dev/null || mkdir -p /run/aula-vigia

cat << 'EOF_KWIN' > /etc/xdg/kwinrulesrc
[General]
count=1
rules=aula-vigia-lock

[aula-vigia-lock]
Description=Bloqueo Aula Vigia
title=Atención al Tablero
titlematch=1
fullscreen=true
fullscreenrule=2
above=true
aboverule=2
noborder=true
noborderrule=2
skiptaskbar=true
skiptaskbarrule=2
skipswitcher=true
skipswitcherrule=2
blockglobalshortcuts=true
blockglobalshortcutsrule=2
EOF_KWIN

cat << 'EOF_SUDO_VIGIA' > /etc/sudoers.d/aula-vigia
Defaults!/usr/local/bin/aula-vigia-sync.py !syslog, !pam_session
ALL ALL=(root) NOPASSWD: /usr/local/bin/aula-vigia-sync.py, /usr/local/bin/aula-check-usb.sh
EOF_SUDO_VIGIA
chmod 0440 /etc/sudoers.d/aula-vigia
rm -f /etc/sudoers.d/aula-chrome-policy /usr/local/bin/aula-chrome-policy.py \
    /etc/opt/chrome/policies/managed/aula-policy.json \
    /etc/chromium/policies/managed/aula-policy.json

cat << 'EOF_VIGIA_SYNC' > /usr/local/bin/aula-vigia-sync.py
#!/usr/bin/env python3
"""
Helper privilegiado (invocado vía sudo -n desde aula-vigia.sh):
1. Consulta directamente al servidor Vigía la política del host (evitando
   confiar en JSON enviado por stdin desde un usuario sin privilegios).
2. Verifica si el usuario pertenece al grupo exento (ej. Docentes).
3. Guarda /run/aula-vigia/policy_<uid>.json con permisos 0640 (root:<gid_usuario>)
   para que el wrapper de konsole pueda leerlo sin exponerlo a otros usuarios.
4. Actualiza /etc/opt/chrome/policies/managed/20-aula-vigia.json de forma atómica
   (separado de 10-aula-gpo.json para no pisar las políticas GPO AD).
5. Imprime la política JSON en stdout para que aula-vigia.sh aplique acciones de sesión.
"""
import json
import os
import pwd
import re
import shlex
import socket
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import Request, urlopen
import ssl

RUN_DIR = Path("/run/aula-vigia")
CHROME_POLICY = Path("/etc/opt/chrome/policies/managed/20-aula-vigia.json")
CHROMIUM_POLICY = Path("/etc/chromium/policies/managed/20-aula-vigia.json")
CONF_FILE = Path("/etc/aula-vigia/vigia.conf")


def is_user_exempt(user: str, exempt_group: str) -> bool:
    target = (exempt_group or "").strip().lower()
    if not target or not user or user == "desconocido":
        return False
    try:
        out = subprocess.check_output(["id", "-Gn", user], text=True, stderr=subprocess.DEVNULL, timeout=3)
    except Exception:
        return False
    for raw_grp in out.split():
        norm = raw_grp.strip().lower().split("\\")[-1]
        if norm == target:
            return True
    return False


def write_json_atomic(path: Path, payload: dict, gid: int = 0, mode: int = 0o644) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.parent / f".{path.name}.tmp"
    tmp_path.write_text(json.dumps(payload, indent=2), encoding="utf-8")
    os.chown(tmp_path, 0, gid)
    os.chmod(tmp_path, mode)
    os.replace(tmp_path, path)


def load_vigia_config() -> dict:
    cfg = {
        "VIGIA_URL": "http://127.0.0.1:8765",
        "VIGIA_SERVER_IP": "",
        "VIGIA_CA": "/etc/aula-vigia/ca.pem",
        "VIGIA_TOKEN_FILE": "/etc/aula-vigia/token",
    }
    if CONF_FILE.is_file():
        for line in CONF_FILE.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            k = k.strip()
            v = v.strip().strip('"').strip("'")
            if k == "VIGIA_URL" and v.startswith("${SERVER_URL:-") and v.endswith("}"):
                v = v[len("${SERVER_URL:-"):-1].strip('"').strip("'")
            if k in cfg and v:
                cfg[k] = v
    return cfg


def fetch_policy_from_server(cfg: dict, host: str, user: str) -> dict:
    # Intento rápido con curl para respetar exactamente el entorno de red del host
    qs = urlencode({"host": host, "user": user})
    url = f"{cfg['VIGIA_URL'].rstrip('/')}/api/policy?{qs}"
    cmd = ["curl", "-fsS", "--max-time", "3"]
    ca_path = cfg["VIGIA_CA"]
    if ca_path and Path(ca_path).is_file():
        cmd.extend(["--cacert", ca_path])
    tok_file = cfg["VIGIA_TOKEN_FILE"]
    if tok_file and Path(tok_file).is_file():
        token = Path(tok_file).read_text(encoding="utf-8").strip()
        if token:
            cmd.extend(["-H", f"X-Aula-Token: {token}"])
    cmd.append(url)

    res = subprocess.run(cmd, capture_output=True, text=True, timeout=5, check=False)
    if res.returncode == 0 and res.stdout.strip():
        parsed = json.loads(res.stdout)
        if isinstance(parsed, dict):
            return parsed

    # Respaldo con urllib si curl no devolvió datos
    ctx = None
    if url.startswith("https://"):
        if ca_path and Path(ca_path).is_file():
            ctx = ssl.create_default_context(cafile=ca_path)
        else:
            ctx = ssl._create_unverified_context()
    headers = {}
    if tok_file and Path(tok_file).is_file():
        token = Path(tok_file).read_text(encoding="utf-8").strip()
        if token:
            headers["X-Aula-Token"] = token
    req = Request(url, headers=headers)
    with urlopen(req, timeout=3, context=ctx) as resp:
        parsed = json.loads(resp.read().decode("utf-8"))
        if not isinstance(parsed, dict):
            raise ValueError("Respuesta JSON no es un objeto")
        return parsed


def format_shell_output(data: dict) -> str:
    p = data.get("policy") or {}
    k = p.get("kiosk_restrictions") or {}
    urls = p.get("allowed_urls") or []
    lines = [
        f"MODE_VAL={shlex.quote(str(data.get('mode', 'normal')))}",
        f"EXEMPT_VAL={'1' if data.get('exempt') else '0'}",
        f"MUTE_SPK={'1' if data.get('mute_speakers') else '0'}",
        f"BMODE={shlex.quote(str(p.get('browser_mode', 'open')))}",
        f"URLS_SIG={shlex.quote(','.join(str(u) for u in urls))}",
        f"SHELL_OK={'true' if k.get('action/shell_access', True) else 'false'}",
        f"RUN_OK={'true' if k.get('run_command', True) else 'false'}",
        f"LOCK_OK={'true' if k.get('action/lock_screen', False) else 'false'}",
        f"SWITCH_OK={'true' if k.get('action/switch_user', False) else 'false'}",
        f"WATCH_OK={'1' if data.get('screen_watch', True) else '0'}",
    ]
    return "\n".join(lines) + "\n"


def upload_screenshot_as_root(uid: int, raw_user: str, img_path: str) -> int:
    if uid < 10000:
        return 1
    user = raw_user if re.match(r"^[A-Za-z0-9_.-]+$", raw_user) else "desconocido"
    expected_path = f"/tmp/vigia_{user}_{uid}.jpg"
    p = Path(img_path)
    if str(p) != expected_path or p.is_symlink() or not p.is_file():
        return 1
    st = p.stat()
    if st.st_uid != uid or st.st_size <= 0 or st.st_size > 5 * 1024 * 1024:
        return 1

    cfg = load_vigia_config()
    host = socket.gethostname().split(".")[0].upper()
    url = f"{cfg['VIGIA_URL'].rstrip('/')}/api/upload?{urlencode({'host': host, 'user': user})}"
    cmd = ["curl", "-fsS", "--max-time", "4", "-X", "POST", "--data-binary", f"@{p}", "-H", "Content-Type: image/jpeg"]
    ca_path = cfg["VIGIA_CA"]
    if ca_path and Path(ca_path).is_file():
        cmd.extend(["--cacert", ca_path])
    tok_file = cfg["VIGIA_TOKEN_FILE"]
    if tok_file and Path(tok_file).is_file():
        token = Path(tok_file).read_text(encoding="utf-8").strip()
        if token:
            cmd.extend(["-H", f"X-Aula-Token: {token}"])
    cmd.append(url)
    res = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=6, check=False)
    return 0 if res.returncode == 0 else 1


def upload_backup_as_root(uid: int, raw_user: str, tgz_path: str) -> int:
    if uid < 1000:
        return 1
    sudo_uid = os.environ.get("SUDO_UID")
    if sudo_uid is not None:
        try:
            if int(sudo_uid) != uid:
                return 1
        except ValueError:
            return 1
    user = raw_user.strip()
    if not re.match(r"^[A-Za-z0-9_.-]{1,64}$", user):
        return 1
    try:
        pw_name = pwd.getpwuid(uid).pw_name
    except KeyError:
        return 1
    if pw_name.lower() != user.lower():
        return 1

    expected_path = f"/tmp/aula_backup_{user}_{uid}.tar.gz"
    p = Path(tgz_path)
    if str(p) != expected_path or p.is_symlink() or not p.is_file():
        return 1
    st = p.stat()
    if st.st_uid != uid or st.st_size <= 0 or st.st_size > 100 * 1024 * 1024:
        return 1
    try:
        with open(p, "rb") as fh:
            if fh.read(2) != b"\x1f\x8b":
                return 1
    except OSError:
        return 1

    cfg = load_vigia_config()
    host = socket.gethostname().split(".")[0].upper()
    url = f"{cfg['VIGIA_URL'].rstrip('/')}/api/backup?{urlencode({'host': host, 'user': user})}"
    cmd = ["curl", "-fsS", "--max-time", "60", "-X", "POST", "--data-binary", f"@{p}", "-H", "Content-Type: application/gzip"]
    ca_path = cfg["VIGIA_CA"]
    if ca_path and Path(ca_path).is_file():
        cmd.extend(["--cacert", ca_path])
    tok_file = cfg["VIGIA_TOKEN_FILE"]
    if tok_file and Path(tok_file).is_file():
        token = Path(tok_file).read_text(encoding="utf-8").strip()
        if token:
            cmd.extend(["-H", f"X-Aula-Token: {token}"])
    cmd.append(url)
    res = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=70, check=False)
    return 0 if res.returncode == 0 else 1


def run_sddm_heartbeat() -> int:
    if os.geteuid() != 0:
        return 1
    # Si ya hay un usuario de dominio (UID >= 10000) con sesión activa, salir al instante
    run_user = Path("/run/user")
    if run_user.is_dir():
        for entry in run_user.iterdir():
            if entry.name.isdigit() and int(entry.name) >= 10000 and (entry / "bus").exists():
                return 0

    cfg = load_vigia_config()
    host = socket.gethostname().split(".")[0].upper()
    url = f"{cfg['VIGIA_URL'].rstrip('/')}/api/heartbeat?{urlencode({'host': host, 'state': 'sddm'})}"
    cmd = ["curl", "-fsS", "--max-time", "3"]
    ca_path = cfg["VIGIA_CA"]
    if ca_path and Path(ca_path).is_file():
        cmd.extend(["--cacert", ca_path])
    tok_file = cfg["VIGIA_TOKEN_FILE"]
    if tok_file and Path(tok_file).is_file():
        token = Path(tok_file).read_text(encoding="utf-8").strip()
        if token:
            cmd.extend(["-H", f"X-Aula-Token: {token}"])
    cmd.append(url)
    res = subprocess.run(cmd, capture_output=True, text=True, timeout=5, check=False)
    if res.returncode != 0 or not res.stdout.strip():
        return 0
    try:
        data = json.loads(res.stdout)
    except Exception:
        return 0
    poweroff_id = str(data.get("poweroff_id") or "").strip()
    if poweroff_id:
        RUN_DIR.mkdir(parents=True, exist_ok=True, mode=0o755)
        last_po_file = RUN_DIR / "last_poweroff_id"
        last_po = last_po_file.read_text(encoding="utf-8").strip() if last_po_file.is_file() else ""
        if poweroff_id != last_po:
            last_po_file.write_text(poweroff_id, encoding="utf-8")
            os.chmod(last_po_file, 0o600)
            subprocess.Popen(
                ["systemctl", "poweroff", "--no-block"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
    return 0


def main() -> int:
    args = sys.argv[1:]
    if args and args[0] == "--heartbeat":
        return run_sddm_heartbeat()
    if args and args[0] == "--upload":
        if len(args) != 4:
            return 2
        try:
            uid = int(args[1])
        except ValueError:
            return 2
        return upload_screenshot_as_root(uid, args[2], args[3])
    if args and args[0] == "--backup":
        if len(args) != 4:
            return 2
        try:
            uid = int(args[1])
        except ValueError:
            return 2
        return upload_backup_as_root(uid, args[2], args[3])

    shell_mode = False
    if args and args[0] == "--shell":
        shell_mode = True
        args = args[1:]
    if len(args) not in (1, 2):
        return 2
    try:
        uid = int(args[0])
    except ValueError:
        return 2
    if uid < 10000:
        return 0

    raw_user = args[1] if len(args) == 2 else "desconocido"
    user = raw_user if re.match(r"^[A-Za-z0-9_.-]+$", raw_user) else "desconocido"
    host = socket.gethostname().split(".")[0].upper()

    cfg = load_vigia_config()
    try:
        data = fetch_policy_from_server(cfg, host, user)
    except Exception as exc:
        print(f"ERROR aula-vigia-sync: {exc}", file=sys.stderr)
        return 1

    RUN_DIR.mkdir(parents=True, exist_ok=True, mode=0o755)
    os.chown(RUN_DIR, 0, 0)

    poweroff_id = str(data.get("poweroff_id") or "").strip()
    if poweroff_id:
        last_po_file = RUN_DIR / "last_poweroff_id"
        last_po = last_po_file.read_text(encoding="utf-8").strip() if last_po_file.is_file() else ""
        if poweroff_id != last_po:
            last_po_file.write_text(poweroff_id, encoding="utf-8")
            os.chmod(last_po_file, 0o600)
            subprocess.Popen(
                ["systemctl", "poweroff", "--no-block"],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            sys.stdout.write(format_shell_output(data) if shell_mode else json.dumps(data))
            return 0

    if is_user_exempt(user, str(data.get("exempt_group") or "")):
        data["exempt"] = True
        data["mode"] = "normal"
        data["mute_speakers"] = False
        data["screen_watch"] = False
        data["policy"] = {
            "usb_mount": True,
            "browser_mode": "open",
            "attention_lock": False,
            "kiosk_restrictions": {
                "action/shell_access": True,
                "run_command": True,
                "action/lock_screen": True,
                "action/switch_user": True,
            },
        }
    else:
        data["exempt"] = False

    try:
        user_gid = pwd.getpwuid(uid).pw_gid
        pol_mode = 0o640
    except KeyError:
        user_gid = 0
        pol_mode = 0o644

    target_pol = RUN_DIR / f"policy_{uid}.json"
    write_json_atomic(target_pol, data, gid=user_gid, mode=pol_mode)

    pol = data.get("policy") or {}
    bmode = pol.get("browser_mode", "open")
    default_allow = [cfg["VIGIA_SERVER_IP"]] if cfg.get("VIGIA_SERVER_IP") else []
    allowed = pol.get("allowed_urls") or default_allow

    if bmode == "restricted":
        chrome_cfg = {
            "URLBlocklist": ["*"],
            "URLAllowlist": allowed,
            "IncognitoModeAvailability": 1,
            "BrowserGuestModeEnabled": False,
        }
    elif bmode == "blocked":
        chrome_cfg = {
            "URLBlocklist": ["*"],
            "URLAllowlist": [],
            "IncognitoModeAvailability": 1,
            "BrowserGuestModeEnabled": False,
        }
    else:
        chrome_cfg = {}

    write_json_atomic(CHROME_POLICY, chrome_cfg, gid=0, mode=0o644)
    if Path("/etc/chromium").exists():
        write_json_atomic(CHROMIUM_POLICY, chrome_cfg, gid=0, mode=0o644)

    sys.stdout.write(format_shell_output(data) if shell_mode else json.dumps(data))
    return 0


if __name__ == "__main__":
    sys.exit(main())
EOF_VIGIA_SYNC
chmod 0755 /usr/local/bin/aula-vigia-sync.py

cat << 'EOF_KONSOLE' > /usr/local/bin/konsole
#!/usr/bin/env bash
CUR_UID=$(id -u)
if [ "$CUR_UID" -ge 10000 ]; then
    POLICY_FILE="/run/aula-vigia/policy_${CUR_UID}.json"
    if [ -r "$POLICY_FILE" ]; then
        ALLOW_SHELL=$(python3 -c 'import sys,json; d=json.load(open(sys.argv[1])); print((d.get("policy") or {}).get("kiosk_restrictions",{}).get("action/shell_access", True))' "$POLICY_FILE" 2>/dev/null || echo "True")
        if [ "$ALLOW_SHELL" = "False" ]; then
            command -v kdialog >/dev/null 2>&1 && kdialog --sorry "La terminal está deshabilitada en Modo Evaluación." >/dev/null 2>&1 &
            exit 1
        fi
    fi
fi
exec /usr/bin/konsole "$@"
EOF_KONSOLE
chmod 0755 /usr/local/bin/konsole

cat << 'EOF_USB_CHK' > /usr/local/bin/aula-check-usb.sh
#!/usr/bin/env bash
TARGET_USER="$1"
U_ID=$(id -u "$TARGET_USER" 2>/dev/null || echo 0)
[ "$U_ID" -lt 10000 ] && exit 0
POLICY_FILE="/run/aula-vigia/policy_${U_ID}.json"
[ -r "$POLICY_FILE" ] || exit 0
ALLOW_USB=$(python3 -c 'import sys,json; d=json.load(open(sys.argv[1])); print((d.get("policy") or {}).get("usb_mount", True))' "$POLICY_FILE" 2>/dev/null || echo "True")
[ "$ALLOW_USB" = "False" ] && exit 1
exit 0
EOF_USB_CHK
chmod 0755 /usr/local/bin/aula-check-usb.sh

cat << 'EOF_POLKIT' > /etc/polkit-1/rules.d/10-aula-usb.rules
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.udisks2.filesystem-mount") === 0) {
        try {
            polkit.spawn(["/usr/local/bin/aula-check-usb.sh", subject.user]);
            // Permitido por Aula Vigía: delegar a la política estándar de Polkit
            // (permite USB extraíbles en sesión activa, protege particiones del sistema).
            return;
        } catch (e) {
            return polkit.Result.NO;
        }
    }
});
EOF_POLKIT

cat << 'SCRIPT' > /usr/local/bin/aula-vigia.sh
#!/usr/bin/env bash
CUR_UID=$(id -u)
CUR_USER=$(id -un 2>/dev/null || echo "${USER:-unknown}")
[ "$CUR_UID" -lt 10000 ] && exit 0

VIGIA_URL="${SERVER_URL:-http://127.0.0.1:8765}"
VIGIA_CA="/etc/aula-vigia/ca.pem"
VIGIA_TOKEN_FILE="/etc/aula-vigia/token"
SCREEN_INTERVAL=12
BACKOFF_SEC=30
[ -r /etc/aula-vigia/vigia.conf ] && source /etc/aula-vigia/vigia.conf

NOW=$(date +%s)
BACKOFF_UNTIL_FILE="/tmp/vigia_backoff_${CUR_UID}.ts"
BACKOFF_UNTIL=$(cat "$BACKOFF_UNTIL_FILE" 2>/dev/null || echo 0)
if [ "$NOW" -lt "$BACKOFF_UNTIL" ]; then
    exit 0
fi

export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$CUR_UID}"
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"

load_gui_env() {
    [ "${GUI_ENV_LOADED:-0}" = "1" ] && return 0
    GUI_ENV_LOADED=1
    for p in $(pgrep -u "$CUR_UID" -f "plasmashell|kwin_wayland|Xwayland" 2>/dev/null); do
        if [ -r "/proc/$p/environ" ]; then
            while IFS= read -r -d '' kv; do
                case "$kv" in
                    DBUS_SESSION_BUS_ADDRESS=*|WAYLAND_DISPLAY=*|DISPLAY=*|XAUTHORITY=*|XDG_SESSION_TYPE=*)
                        export "$kv"
                        ;;
                esac
            done < "/proc/$p/environ"
        fi
    done

    XW_ARGS=$(ps -u "$CUR_UID" -o args= 2>/dev/null | grep -m1 '[X]wayland' || true)
    if [ -z "${DISPLAY:-}" ] && [ -n "$XW_ARGS" ]; then
        XW_DISP=$(printf '%s\n' "$XW_ARGS" | grep -oE ':[0-9]+' | head -n1 || true)
        [ -n "$XW_DISP" ] && export DISPLAY="$XW_DISP"
    fi
    if [ -z "${XAUTHORITY:-}" ] && [ -n "$XW_ARGS" ]; then
        XW_AUTH=$(printf '%s\n' "$XW_ARGS" | sed -n 's/.*-auth \([^ ]*\).*/\1/p' | head -n1 || true)
        [ -n "$XW_AUTH" ] && export XAUTHORITY="$XW_AUTH"
    fi
    [ -z "${XAUTHORITY:-}" ] && {
        XAUTH_DETECT=$(find "$XDG_RUNTIME_DIR" -maxdepth 1 -name "xauth_*" 2>/dev/null | head -n1 || true)
        [ -n "$XAUTH_DETECT" ] && export XAUTHORITY="$XAUTH_DETECT"
    }
    [ -z "${DISPLAY:-}" ] && export DISPLAY=":1"
}

# Una sola llamada a python3 cada 5s (en vez de 4) — gran ahorro de CPU en Celeron
RESP_ENV=$(sudo -n /usr/local/bin/aula-vigia-sync.py --shell "$CUR_UID" "$CUR_USER" 2>/dev/null || true)

if [ -z "$RESP_ENV" ]; then
    printf '%s' "$((NOW + BACKOFF_SEC))" > "$BACKOFF_UNTIL_FILE"
    exit 0
fi
rm -f "$BACKOFF_UNTIL_FILE"

MODE_VAL="normal"; EXEMPT_VAL="0"; MUTE_SPK="0"; BMODE="open"; URLS_SIG=""
SHELL_OK="true"; RUN_OK="true"; LOCK_OK="false"; SWITCH_OK="false"; WATCH_OK="1"
eval "$RESP_ENV"

if [ "$EXEMPT_VAL" = "1" ]; then
    OVL_PID_FILE="/tmp/vigia_attention_${CUR_UID}.pid"
    if [ -f "$OVL_PID_FILE" ]; then
        PID_OLD=$(cat "$OVL_PID_FILE" 2>/dev/null || true)
        [ -n "$PID_OLD" ] && kill -TERM "$PID_OLD" 2>/dev/null || true
        rm -f "$OVL_PID_FILE"
    fi
    exit 0
fi
ATTN_LOCK="0"
[ "$MODE_VAL" = "attention" ] && ATTN_LOCK="1"

STATE_SIG="${SHELL_OK}_${RUN_OK}_${LOCK_OK}_${SWITCH_OK}_${MUTE_SPK}_${BMODE}_${URLS_SIG}"
SIG_FILE="/tmp/aula_sig_${CUR_UID}"
if [ "$(cat "$SIG_FILE" 2>/dev/null)" != "$STATE_SIG" ]; then
    printf '%s' "$STATE_SIG" > "$SIG_FILE"
    mkdir -p "$HOME/.config"
    python3 - "$HOME/.config/kdeglobals" "$SHELL_OK" "$RUN_OK" "$LOCK_OK" "$SWITCH_OK" << 'PYCFG'
import sys, configparser
path, sh_ok, run_ok, lk_ok, sw_ok = sys.argv[1:6]
cfg = configparser.RawConfigParser()
cfg.optionxform = str
cfg.read(path)
sec = "KDE Action Restrictions"
if not cfg.has_section(sec):
    cfg.add_section(sec)
cfg.set(sec, "action/shell_access", sh_ok)
cfg.set(sec, "shell_access", sh_ok)
cfg.set(sec, "run_command", run_ok)
cfg.set(sec, "action/lock_screen", lk_ok)
cfg.set(sec, "action/switch_user", sw_ok)
with open(path, "w") as f:
    cfg.write(f, space_around_delimiters=False)
PYCFG
    if command -v wpctl >/dev/null 2>&1; then
        wpctl set-mute @DEFAULT_AUDIO_SINK@ "$MUTE_SPK" >/dev/null 2>&1 || true
    fi
fi

if [ "$SHELL_OK" = "false" ] && pgrep -u "$CUR_UID" -x konsole >/dev/null 2>&1; then
    pkill -u "$CUR_UID" -x konsole >/dev/null 2>&1 || true
fi

OVL_PID_FILE="/tmp/vigia_attention_${CUR_UID}.pid"
if [ "$ATTN_LOCK" = "1" ]; then
    if ! { [ -f "$OVL_PID_FILE" ] && kill -0 "$(cat "$OVL_PID_FILE" 2>/dev/null)" 2>/dev/null; }; then
        load_gui_env
        cp -f /etc/xdg/kwinrulesrc "$HOME/.config/kwinrulesrc" 2>/dev/null || true
        busctl --user call org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || qdbus6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
        PY_CODE='
import tkinter as tk
root = tk.Tk()
root.title("Atención al Tablero")
root.configure(bg="#0d1117")
root.attributes("-fullscreen", True)
root.attributes("-topmost", True)
root.protocol("WM_DELETE_WINDOW", lambda: None)
root.bind("<Alt-F4>", lambda e: "break")
root.bind("<Escape>", lambda e: "break")
frame = tk.Frame(root, bg="#0d1117")
frame.place(relx=0.5, rely=0.5, anchor="center")
tk.Label(frame, text="ATENCIÓN AL TABLERO", fg="#f85149", bg="#0d1117", font=("Sans", 48, "bold")).pack(pady=10)
tk.Label(frame, text="Equipo bloqueado temporalmente por el docente", fg="#8b949e", bg="#0d1117", font=("Sans", 20)).pack()
def keep_top():
    root.lift()
    root.attributes("-topmost", True)
    root.focus_force()
    root.after(400, keep_top)
root.after(100, keep_top)
root.mainloop()
'
        nohup python3 -c "$PY_CODE" >/tmp/vigia_overlay.log 2>&1 </dev/null &
        echo $! > "$OVL_PID_FILE"
    fi
else
    if [ -f "$OVL_PID_FILE" ]; then
        PID_OLD=$(cat "$OVL_PID_FILE" 2>/dev/null || true)
        [ -n "$PID_OLD" ] && kill -TERM "$PID_OLD" 2>/dev/null || true
        rm -f "$OVL_PID_FILE"
    fi
fi

[ "$WATCH_OK" = "0" ] && exit 0

STAMP_FILE="/tmp/vigia_shot_${CUR_UID}.ts"
LAST=$(cat "$STAMP_FILE" 2>/dev/null || echo 0)
if [ $((NOW - LAST)) -lt "$SCREEN_INTERVAL" ]; then
    exit 0
fi
printf '%s' "$NOW" > "$STAMP_FILE"
load_gui_env

TMP="/tmp/vigia_${CUR_USER}_${CUR_UID}.jpg"
rm -f "$TMP"

if command -v spectacle >/dev/null 2>&1; then
    spectacle -b -n -f -o "$TMP" >/dev/null 2>&1 || true
fi

if [ ! -s "$TMP" ] && [ -n "${DISPLAY:-}" ] && command -v import >/dev/null 2>&1; then
    import -window root -resize 800x -quality 70 "$TMP" >/dev/null 2>&1 || true
fi

[ -s "$TMP" ] || { rm -f "$TMP"; exit 0; }
if command -v magick >/dev/null 2>&1; then
    magick "$TMP" -resize 800x -quality 70 "$TMP" >/dev/null 2>&1 || { rm -f "$TMP"; exit 0; }
elif command -v convert >/dev/null 2>&1; then
    convert "$TMP" -resize 800x -quality 70 "$TMP" >/dev/null 2>&1 || { rm -f "$TMP"; exit 0; }
fi

# Subir captura mediante el helper privilegiado para usar /etc/aula-vigia/token (0600 root) sin exponerlo al alumno
sudo -n /usr/local/bin/aula-vigia-sync.py --upload "$CUR_UID" "$CUR_USER" "$TMP" >/dev/null 2>&1 || true

rm -f "$TMP"
SCRIPT
chmod 0755 /usr/local/bin/aula-vigia.sh

mkdir -p /etc/systemd/user
cat << 'UNIT' > /etc/systemd/user/aula-vigia.service
[Unit]
Description=Monitor y bloqueo de aula
# Sin PartOf=graphical-session.target: plasma-shutdown detiene graphical-session.target
# en modo "fail"; si este oneshot tiene un job "start" cada 5s, PartOf provoca
# TransactionIsDestructive y bloquea el cierre de sesión en Plasma 6.
# El timer sí mantiene PartOf=graphical-session.target para detenerse al cerrar sesión.

[Service]
Type=oneshot
KillMode=process
TimeoutStartSec=10s
ExecStart=/usr/local/bin/aula-vigia.sh
UNIT

cat << 'TIMER' > /etc/systemd/user/aula-vigia.timer
[Unit]
Description=Temporizador de Aula Vigía (cada 5s con backoff)
PartOf=graphical-session.target
After=graphical-session.target

[Timer]
OnStartupSec=5s
OnUnitActiveSec=5s
AccuracySec=500ms

[Install]
WantedBy=graphical-session.target
TIMER

systemctl --global daemon-reload 2>/dev/null || true
systemctl --global enable aula-vigia.timer >/dev/null 2>&1 || true

# Latido de sistema desde SDDM (reporta "En login (SDDM)" y recibe apagado remoto aunque no haya alumno logueado)
cat << 'HB_UNIT' > /etc/systemd/system/aula-vigia-heartbeat.service
[Unit]
Description=Latido Aula Vigía desde SDDM (estado en línea y apagado remoto sin sesión)
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/aula-vigia-sync.py --heartbeat
HB_UNIT

cat << 'HB_TIMER' > /etc/systemd/system/aula-vigia-heartbeat.timer
[Unit]
Description=Temporizador de latido Aula Vigía en SDDM (cada 15s cuando no hay alumno logueado)

[Timer]
OnBootSec=15s
OnUnitActiveSec=15s
AccuracySec=3s

[Install]
WantedBy=timers.target
HB_TIMER

systemctl daemon-reload 2>/dev/null || true
systemctl enable --now aula-vigia-heartbeat.timer 2>/dev/null || true

for u_dir in /run/user/*; do
    [ -d "$u_dir" ] || continue
    uid=$(basename "$u_dir")
    if [[ "$uid" =~ ^[0-9]+$ ]] && [ "$uid" -ge 10000 ]; then
        gid=$(id -g "$uid" 2>/dev/null || echo "$uid")
        uname_u=$(id -nu "$uid" 2>/dev/null || echo "$uid")
        rm -f "/tmp/vigia_attention_${uid}.pid" "/tmp/aula_sig_${uid}" "/tmp/vigia_backoff_${uid}.ts"
        setpriv --reuid="$uid" --regid="$gid" --clear-groups env \
            USER="$uname_u" LOGNAME="$uname_u" HOME="/home/$uname_u" XDG_RUNTIME_DIR="$u_dir" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=$u_dir/bus" \
            systemctl --user daemon-reload >/dev/null 2>&1 || true
        setpriv --reuid="$uid" --regid="$gid" --clear-groups env \
            USER="$uname_u" LOGNAME="$uname_u" HOME="/home/$uname_u" XDG_RUNTIME_DIR="$u_dir" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=$u_dir/bus" \
            systemctl --user restart aula-vigia.timer >/dev/null 2>&1 || true
    fi
done

aula_selinux_relabel /usr/local/bin/aula-vigia-sync.py /usr/local/bin/aula-vigia.sh /usr/local/bin/aula-check-usb.sh /usr/local/bin/konsole /etc/polkit-1/rules.d/10-aula-usb.rules /etc/systemd/user/aula-vigia.service /etc/systemd/user/aula-vigia.timer
echo "[$EQUIPO] ✔ Monitor y políticas de aula instalados (${AULA_DISTRO_ID})."
EOF_VIGIA
}
