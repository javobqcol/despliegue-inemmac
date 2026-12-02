#!/usr/bin/env bash
# Módulo 03: payload_vigia (monitor /api/policy, USB polkit, bloqueo tablero, timer usuario)

payload_vigia() {
cat << 'EOF_VIGIA'
set -e
EQUIPO=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1)
echo "[$EQUIPO] Instalando monitor y políticas en tiempo real (aula-vigia)..."
pacman -Sy --noconfirm --needed spectacle imagemagick curl tk >/dev/null

mkdir -p /etc/xdg /etc/polkit-1/rules.d /etc/opt/chrome/policies/managed
chmod -R 755 /etc/opt/chrome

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

cat << 'EOF_SUDO_CHROME' > /etc/sudoers.d/aula-chrome-policy
ALL ALL=(root) NOPASSWD: /usr/local/bin/aula-chrome-policy.py
EOF_SUDO_CHROME
chmod 0440 /etc/sudoers.d/aula-chrome-policy

cat << 'EOF_CHROME_POL' > /usr/local/bin/aula-chrome-policy.py
#!/usr/bin/env python3
import json, os, sys

policy_path = sys.argv[1]
target_file = "/etc/opt/chrome/policies/managed/aula-policy.json"

with open(policy_path, "r", encoding="utf-8") as f:
    data = json.load(f)

pol = data.get("policy") or {}
bmode = pol.get("browser_mode", "open")
allowed = pol.get("allowed_urls") or ["192.168.0.10"]

if bmode == "restricted":
    chrome_cfg = {
        "URLBlocklist": ["*"],
        "URLAllowlist": allowed,
        "IncognitoModeAvailability": 1,
        "BrowserGuestModeEnabled": False
    }
elif bmode == "blocked":
    chrome_cfg = {
        "URLBlocklist": ["*"],
        "URLAllowlist": [],
        "IncognitoModeAvailability": 1,
        "BrowserGuestModeEnabled": False
    }
else:
    chrome_cfg = {}

tmp = target_file + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(chrome_cfg, f, indent=2)
os.chmod(tmp, 0o644)
os.replace(tmp, target_file)
EOF_CHROME_POL
chmod 755 /usr/local/bin/aula-chrome-policy.py

cat << 'EOF_KONSOLE' > /usr/local/bin/konsole
#!/usr/bin/env bash
CUR_UID=$(id -u)
POLICY_FILE="/tmp/aula_policy_${CUR_UID}.json"
if [ "$CUR_UID" -ge 10000 ] && [ -r "$POLICY_FILE" ]; then
    ALLOW_SHELL=$(python3 -c 'import sys,json; d=json.load(open(sys.argv[1])); print((d.get("policy") or {}).get("kiosk_restrictions",{}).get("action/shell_access", True))' "$POLICY_FILE" 2>/dev/null || echo "True")
    if [ "$ALLOW_SHELL" = "False" ]; then
        command -v kdialog >/dev/null 2>&1 && kdialog --sorry "La terminal está deshabilitada en Modo Evaluación." >/dev/null 2>&1 &
        exit 1
    fi
fi
exec /usr/bin/konsole "$@"
EOF_KONSOLE
chmod 755 /usr/local/bin/konsole

cat << 'EOF_USB_CHK' > /usr/local/bin/aula-check-usb.sh
#!/usr/bin/env bash
TARGET_USER="$1"
U_ID=$(id -u "$TARGET_USER" 2>/dev/null || echo 0)
[ "$U_ID" -lt 10000 ] && exit 0
POLICY_FILE="/tmp/aula_policy_${U_ID}.json"
[ -r "$POLICY_FILE" ] || exit 0
ALLOW_USB=$(python3 -c 'import sys,json; d=json.load(open(sys.argv[1])); print((d.get("policy") or {}).get("usb_mount", True))' "$POLICY_FILE" 2>/dev/null || echo "True")
[ "$ALLOW_USB" = "False" ] && exit 1
exit 0
EOF_USB_CHK
chmod 755 /usr/local/bin/aula-check-usb.sh

cat << 'EOF_POLKIT' > /etc/polkit-1/rules.d/10-aula-usb.rules
polkit.addRule(function(action, subject) {
    if (action.id.indexOf("org.freedesktop.udisks2.filesystem-mount") === 0) {
        try {
            polkit.spawn(["/usr/local/bin/aula-check-usb.sh", subject.user]);
            return polkit.Result.YES;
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
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$CUR_UID}"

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
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=$XDG_RUNTIME_DIR/bus}"

HOST=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1 | tr '[:lower:]' '[:upper:]')
POLICY_FILE="/tmp/aula_policy_${CUR_UID}.json"

RESP=$(curl -fsS --max-time 2 "http://192.168.0.10:8765/api/policy?host=${HOST}" 2>/dev/null || true)
if [ -n "$RESP" ]; then
    printf '%s' "$RESP" > "$POLICY_FILE"
    chmod 644 "$POLICY_FILE"

    MODE_VAL=$(printf '%s' "$RESP" | python3 -c 'import sys, json; print(json.load(sys.stdin).get("mode","normal"))' 2>/dev/null || echo "normal")
    ATTN_LOCK="0"
    [ "$MODE_VAL" = "attention" ] && ATTN_LOCK="1"

    eval "$(printf '%s' "$RESP" | python3 -c '
import sys, json, shlex
d = json.load(sys.stdin)
p = d.get("policy") or {}
k = p.get("kiosk_restrictions") or {}
urls = p.get("allowed_urls") or []
print("MUTE_SPK=" + ("1" if d.get("mute_speakers") else "0"))
print("BMODE=" + shlex.quote(str(p.get("browser_mode", "open"))))
print("URLS_SIG=" + shlex.quote(",".join(str(u) for u in urls)))
print("SHELL_OK=" + ("true" if k.get("action/shell_access", True) else "false"))
print("RUN_OK=" + ("true" if k.get("run_command", True) else "false"))
print("LOCK_OK=" + ("true" if k.get("action/lock_screen", False) else "false"))
print("SWITCH_OK=" + ("true" if k.get("action/switch_user", False) else "false"))
' 2>/dev/null || echo 'MUTE_SPK=0; BMODE=open; URLS_SIG=; SHELL_OK=true; RUN_OK=true; LOCK_OK=false; SWITCH_OK=false')"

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
        sudo -n /usr/local/bin/aula-chrome-policy.py "$POLICY_FILE" >/dev/null 2>&1 || true
    fi

    if [ "$SHELL_OK" = "false" ]; then
        pkill -u "$CUR_UID" -x konsole >/dev/null 2>&1 || true
    fi

    OVL_PID_FILE="/tmp/vigia_attention_${CUR_UID}.pid"
    if [ "$ATTN_LOCK" = "1" ]; then
        if ! { [ -f "$OVL_PID_FILE" ] && kill -0 "$(cat "$OVL_PID_FILE" 2>/dev/null)" 2>/dev/null; }; then
            cp -f /etc/xdg/kwinrulesrc "$HOME/.config/kwinrulesrc" 2>/dev/null || true
            busctl --user call org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || qdbus6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || qdbus org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
            PY_CODE='
import tkinter as tk
root = tk.Tk()
root.title("Atención al Tablero")
root.configure(bg="#0d1117")
root.attributes("-fullscreen", True)
root.attributes("-topmost", True)
root.protocol("WM_DELETE_WINDOW", lambda: None)
root.bind("<Alt-F4>", lambda e: "break")
frame = tk.Frame(root, bg="#0d1117")
frame.place(relx=0.5, rely=0.5, anchor="center")
tk.Label(frame, text="ATENCIÓN AL TABLERO", fg="#f85149", bg="#0d1117", font=("Sans", 48, "bold")).pack(pady=10)
tk.Label(frame, text="Equipo bloqueado temporalmente por el docente", fg="#8b949e", bg="#0d1117", font=("Sans", 20)).pack()
def keep_top():
    root.lift()
    root.attributes("-topmost", True)
    root.focus_force()
    root.after(500, keep_top)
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
fi

STAMP_FILE="/tmp/vigia_shot_${CUR_UID}.ts"
NOW=$(date +%s)
LAST=$(cat "$STAMP_FILE" 2>/dev/null || echo 0)
if [ $((NOW - LAST)) -lt 8 ]; then
    exit 0
fi
printf '%s' "$NOW" > "$STAMP_FILE"

TMP="/tmp/vigia_${CUR_USER}_${CUR_UID}.jpg"
rm -f "$TMP"

if command -v spectacle >/dev/null 2>&1; then
    spectacle -b -n -f -o "$TMP" >/dev/null 2>&1 || true
fi

if [ ! -s "$TMP" ] && [ -n "${DISPLAY:-}" ] && command -v import >/dev/null 2>&1; then
    import -window root -resize 800x -quality 70 "$TMP" >/dev/null 2>&1 || true
fi

[ -s "$TMP" ] || { rm -f "$TMP"; exit 0; }
magick "$TMP" -resize 800x -quality 70 "$TMP" >/dev/null 2>&1 || { rm -f "$TMP"; exit 0; }

curl -fsS --max-time 4 -X POST \
    --data-binary "@$TMP" \
    -H "Content-Type: image/jpeg" \
    "http://192.168.0.10:8765/api/upload?host=${HOST}&user=${CUR_USER}" >/dev/null 2>&1 || true

rm -f "$TMP"
SCRIPT
chmod 755 /usr/local/bin/aula-vigia.sh

mkdir -p /etc/systemd/user
cat << 'UNIT' > /etc/systemd/user/aula-vigia.service
[Unit]
Description=Monitor y bloqueo de aula
PartOf=graphical-session.target
After=graphical-session.target

[Service]
Type=oneshot
KillMode=process
ExecStart=/usr/local/bin/aula-vigia.sh
UNIT

cat << 'TIMER' > /etc/systemd/user/aula-vigia.timer
[Unit]
Description=Temporizador rápido de Aula Vigía
PartOf=graphical-session.target
After=graphical-session.target

[Timer]
OnStartupSec=3s
OnUnitActiveSec=1s
AccuracySec=100ms

[Install]
WantedBy=graphical-session.target
TIMER

systemctl --global daemon-reload 2>/dev/null || true
systemctl --global enable aula-vigia.timer >/dev/null 2>&1 || true

for u_dir in /run/user/*; do
    [ -d "$u_dir" ] || continue
    uid=$(basename "$u_dir")
    if [[ "$uid" =~ ^[0-9]+$ ]] && [ "$uid" -ge 10000 ]; then
        gid=$(id -g "$uid" 2>/dev/null || echo "$uid")
        uname_u=$(id -nu "$uid" 2>/dev/null || echo "$uid")
        pkill -u "$uid" -f "ATENCIÓN AL TABLERO" >/dev/null 2>&1 || true
        rm -f "/tmp/vigia_attention_${uid}.pid" "/tmp/aula_sig_${uid}"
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

echo "[$EQUIPO] ✔ Monitor y políticas de aula instalados."
EOF_VIGIA
}
printf "Contraseña de '%s' (una sola vez): " "$USUARIO"
IFS= read -rs CLAVE_COMUN
echo ""
[ -z "$CLAVE_COMUN" ] && echo "Contraseña vacía. Cancelado." && exit 1
export CLAVE_COMUN

SCRIPT_FINAL=$(mktemp)
ASKPASS_BIN=$(mktemp)
cat << 'EOF_ASK' > "$ASKPASS_BIN"
#!/usr/bin/env bash
printf '%s\n' "$CLAVE_COMUN"
EOF_ASK
chmod 700 "$ASKPASS_BIN"
trap 'rm -f "$SCRIPT_FINAL" "$ASKPASS_BIN"; unset CLAVE_COMUN' EXIT INT TERM

