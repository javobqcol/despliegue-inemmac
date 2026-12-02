#!/usr/bin/env bash
# Módulo 04: payload_gpo_ad (consulta /api/gpo, reglas AD y reporte /api/inventory)

payload_gpo_ad() {
cat << 'GPOADSCRIPT'
set -e
EQ_NAME=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1 | tr '[:lower:]' '[:upper:]')
SERVER_URL="http://192.168.0.10:8765"
AGENTE_VER="2.4-gpo"
echo "[$EQ_NAME] Consultando GPO AD y reportando inventario..."

CUR_USER=""
CUR_UID=""
FALLBACK_USER=""
FALLBACK_UID=""

for sid in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}' | grep -E '^[0-9]+$' || true); do
    u=$(loginctl show-session "$sid" -p Name --value 2>/dev/null || true)
    uid=$(loginctl show-session "$sid" -p User --value 2>/dev/null || true)
    active=$(loginctl show-session "$sid" -p Active --value 2>/dev/null || echo "no")
    [ -z "$u" ] || [ "$u" = "sddm" ] && continue
    [ -z "$uid" ] || [ "$uid" -lt 1000 ] 2>/dev/null && continue

    if [ -z "$FALLBACK_USER" ]; then
        FALLBACK_USER="$u"
        FALLBACK_UID="$uid"
    fi
    if [ "$active" = "yes" ] && [ "$uid" -ge 10000 ] 2>/dev/null; then
        CUR_USER="$u"
        CUR_UID="$uid"
        break
    fi
    if [ -z "$CUR_USER" ] && [ "$active" = "yes" ]; then
        CUR_USER="$u"
        CUR_UID="$uid"
    fi
done

if [ -z "$CUR_USER" ] && [ -n "$FALLBACK_USER" ]; then
    CUR_USER="$FALLBACK_USER"
    CUR_UID="$FALLBACK_UID"
fi
[ -z "$CUR_USER" ] && { CUR_USER="sin_sesion"; CUR_UID="0"; }

GPO_JSON=$(curl -fsS --max-time 4 "${SERVER_URL}/api/gpo?host=${EQ_NAME}&user=${CUR_USER}" 2>/dev/null || true)
POL_NAME="sin_conexion"
OK_FLAG="false"
ERR_MSG=""

if [ -n "$GPO_JSON" ]; then
    OK_FLAG="true"

    GPO_JSON="$GPO_JSON" python3 - "$CUR_USER" "$CUR_UID" << 'PYGPO'
import json
import os
import subprocess
import sys

cur_user = sys.argv[1]
cur_uid = int(sys.argv[2] or "0")
raw = os.environ.get("GPO_JSON", "")
data = json.loads(raw) if raw.strip() else {}
rules = data.get("rules") or {}

def flag(key):
    return bool(rules.get(key))

chrome_pol = {}
if flag("block_incognito"):
    chrome_pol["IncognitoModeAvailability"] = 1
if flag("block_add_person"):
    chrome_pol["BrowserAddPersonEnabled"] = False
if flag("safe_search"):
    chrome_pol["ForceGoogleSafeSearch"] = True
    chrome_pol["ForceYouTubeRestrict"] = 2

for pol_dir in ("/etc/opt/chrome/policies/managed", "/etc/chromium/policies/managed"):
    os.makedirs(pol_dir, exist_ok=True)
    with open(os.path.join(pol_dir, "aula-policy.json"), "w", encoding="utf-8") as f:
        json.dump(chrome_pol, f, indent=2)

action_map = {
    "kiosk_unlocked_desktop": "action/unlockedDesktop",
    "kiosk_configure_locked": "action/configure",
    "kiosk_config_desktop": "action/config_desktop",
    "kiosk_edit_mode": "action/edit_mode",
    "kiosk_add_widgets": "action/plasma-desktop/add_widgets",
    "kiosk_desktop_kcm_kscreen": "action/kcm_kscreen",
    "kiosk_menuedit": "action/menuedit",
    "kiosk_movable_toolbars": "action/movable_toolbars",
    "kiosk_editable_toolbars": "action/editable_toolbars",
    "kiosk_config_toolbars": "action/config_toolbars",
    "kiosk_config_keybinding": "action/config_keybinding",
    "kiosk_show_menubar": "action/show_menubar",
    "kiosk_lock_screen": "action/lock_screen",
    "kiosk_user_switching": "action/switch_user",
    "kiosk_start_new_session": "action/start_new_session",
}
kcm_map = {
    "kcm_networkmanagement": "kcm_networkmanagement",
    "kcm_kscreen": "kcm_kscreen",
    "kcm_powerdevil": "kcm_powerdevil",
    "kcm_users": "kcm_users",
    "kcm_autostart": "kcm_autostart",
}

for stale in ("/etc/xdg/kdeglobals", "/etc/xdg/plasmashellrc"):
    if os.path.exists(stale):
        os.remove(stale)

if flag("disable_faillock"):
    os.makedirs("/etc/security", exist_ok=True)
    with open("/etc/security/faillock.conf", "w", encoding="utf-8") as f:
        f.write("deny = 0\nfail_interval = 900\nunlock_time = 0\n")
    subprocess.run(["faillock", "--reset"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

if flag("disable_tty") or flag("disable_chvt"):
    os.makedirs("/etc/systemd/logind.conf.d", exist_ok=True)
    with open("/etc/systemd/logind.conf.d/99-aula-gpo.conf", "w", encoding="utf-8") as f:
        f.write("[Login]\nNAutoVTs=0\n")

if flag("disable_discover"):
    for p in ("/etc/xdg/autostart/org.kde.discover.notifier.desktop", "/usr/share/applications/org.kde.discover.desktop"):
        if os.path.exists(p):
            os.remove(p)

if flag("kwin_low_effects"):
    os.makedirs("/etc/xdg", exist_ok=True)
    with open("/etc/xdg/kwinrc", "w", encoding="utf-8") as f:
        f.write(
            "[Compositing]\n"
            "GLCore=true\n"
            "WindowsBlockCompositing=false\n\n"
            "[Plugins]\n"
            "blurEnabled=false\n"
            "kwin4_effect_translucencyEnabled=false\n"
            "slidingpopupsEnabled=false\n"
        )

if cur_uid >= 1000 and cur_user and cur_user != "sin_sesion":
    uhome = subprocess.getoutput(f"getent passwd '{cur_user}' | cut -d: -f6").strip() or f"/home/{cur_user}"
    print(f"[GPO-AD] Usuario detectado: {cur_user} (UID={cur_uid}) -> home={uhome} (existe={os.path.isdir(uhome)})")
    if os.path.isdir(uhome) and flag("disable_baloo"):
        cfg_dir = os.path.join(uhome, ".config")
        os.makedirs(cfg_dir, exist_ok=True)
        baloo_path = os.path.join(cfg_dir, "baloofilerc")
        with open(baloo_path, "w", encoding="utf-8") as f:
            f.write("[Basic Settings]\nIndexing-Enabled=false\n")
        subprocess.run(["chown", "-R", f"{cur_user}", cfg_dir], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
else:
    print(f"[GPO-AD] Sin sesión de usuario >= 1000 activa (user={cur_user}, uid={cur_uid})")

print(f"[GPO-AD] Chrome rules aplicadas: {list(chrome_pol.keys())}")
PYGPO

    POL_NAME=$(printf '%s' "$GPO_JSON" | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("policy") or "Sin GPO")' 2>/dev/null || echo "Sin GPO")
else
    ERR_MSG="Sin respuesta de /api/gpo"
fi

NOW_TS=$(date '+%Y-%m-%d %H:%M:%S')
PAYLOAD=$(python3 -c '
import json,sys
host,user,pol,ver,ts,ok,err = sys.argv[1:9]
print(json.dumps({
    "host": host,
    "user": user,
    "policy": pol,
    "version": ver,
    "source": "ad-gpo",
    "timestamp": ts,
    "ok": (ok == "true"),
    "error": err
}))
' "$EQ_NAME" "$CUR_USER" "$POL_NAME" "$AGENTE_VER" "$NOW_TS" "$OK_FLAG" "$ERR_MSG")

curl -fsS --max-time 3 -X POST \
    -H "Content-Type: application/json" \
    -d "$PAYLOAD" \
    "${SERVER_URL}/api/inventory" >/dev/null 2>&1 || true

echo "[$EQ_NAME] ✔ GPO AD ($POL_NAME) e inventario reportado."
GPOADSCRIPT
}
