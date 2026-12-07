#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 04: payload_gpo_ad (consulta /api/gpo, reglas AD, wallpaper Plasma, recursos SMB/NFS, timer 20s e inventario)

payload_gpo_ad() {
cat << 'GPOADSCRIPT'
set -e
EQ_NAME=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1 | tr '[:lower:]' '[:upper:]')
DOMAIN="${DOMAIN:-ad.colegio.lan}"
REALM="${REALM:-${DOMAIN^^}}"
SERVER_IP="${SERVER_IP:-192.168.10.10}"
SERVER_URL="${SERVER_URL:-http://${SERVER_IP}:8765}"
AGENTE_VER="${AGENTE_VER:-2.5-gpo}"
echo "[$EQ_NAME] Instalando sincronizador GPO AD (wallpaper, recursos SMB/NFS e inventario)..."

aula_pkg_install shares curl >/dev/null 2>&1 || true
mkdir -p /etc/aula-gpo-ad /etc/aula-vigia /usr/local/share/backgrounds /run/aula-gpo-ad /run/aula-shares
chmod 0755 /etc/aula-vigia
if [ -f /tmp/aula.token ]; then
    install -m 0600 -o root -g root /tmp/aula.token /etc/aula-vigia/token
fi

cat << EOF_GPO_CONF > /etc/aula-gpo-ad/gpo.conf
SERVER_URL="${SERVER_URL}"
AGENTE_VER="${AGENTE_VER}"
REALM="${REALM}"
EOF_GPO_CONF
chmod 0644 /etc/aula-gpo-ad/gpo.conf

cat << 'EOF_GPO_SYNC' > /usr/local/bin/aula-gpo-ad-sync.sh
#!/usr/bin/env bash
set -euo pipefail

EQ_NAME=$(cat /etc/hostname 2>/dev/null || uname -n | cut -d. -f1 | tr '[:lower:]' '[:upper:]')
SERVER_URL="${SERVER_URL:-http://127.0.0.1:8765}"
AGENTE_VER="${AGENTE_VER:-2.5-gpo}"
REALM="${REALM:-AD.COLEGIO.LAN}"

[ -r /etc/aula-vigia/vigia.conf ] && source /etc/aula-vigia/vigia.conf 2>/dev/null || true
[ -n "${VIGIA_URL:-}" ] && SERVER_URL="$VIGIA_URL"
[ -r /etc/aula-gpo-ad/gpo.conf ] && source /etc/aula-gpo-ad/gpo.conf 2>/dev/null || true

# Modo PAM rápido (invocado desde /etc/pam.d/sddm al abrir sesión, ANTES de iniciar Plasma)
if [ "${1:-}" = "--pam" ]; then
    [ "${PAM_TYPE:-open_session}" = "open_session" ] || exit 0
    PAM_U="${PAM_USER:-}"
    [ -z "$PAM_U" ] || [ "$PAM_U" = "root" ] || [ "$PAM_U" = "sddm" ] && exit 0
    PAM_UID=$(id -u "$PAM_U" 2>/dev/null || echo 0)
    [ "$PAM_UID" -ge 1000 ] 2>/dev/null || exit 0
    PAM_GID=$(id -g "$PAM_U" 2>/dev/null || echo "$PAM_UID")

    PAM_CURL=(-fsS --max-time 2)
    [ -r /etc/aula-vigia/ca.pem ] && PAM_CURL+=(--cacert /etc/aula-vigia/ca.pem)
    if [ -r /etc/aula-vigia/token ]; then
        TOKEN_VAL=$(tr -d '[:space:]' < /etc/aula-vigia/token 2>/dev/null || true)
        [ -n "$TOKEN_VAL" ] && PAM_CURL+=(-H "X-Aula-Token: $TOKEN_VAL")
    fi
    PAM_JSON=$(curl "${PAM_CURL[@]}" "${SERVER_URL}/api/gpo?host=${EQ_NAME}&user=${PAM_U}" 2>/dev/null || true)
    if [ -n "$PAM_JSON" ]; then
        PAM_JSON="$PAM_JSON" python3 - "$PAM_U" "$PAM_GID" << 'PYPAMKIOSK' 2>/dev/null || true
import json, os, pwd, re, shutil, sys
from pathlib import Path
user, gid = sys.argv[1], int(sys.argv[2])
rules = (json.loads(os.environ.get("PAM_JSON") or "{}") or {}).get("rules") or {}
action_map = {
    "kiosk_unlocked_desktop": ["plasma/plasmashell/unlockedDesktop[$i]=false"],
    "kiosk_configure_locked": ["plasma/allow_configure_when_locked[$i]=false"],
    "kiosk_config_desktop": ["action/configdesktop[$i]=false", "action/options_configure[$i]=false"],
    "kiosk_menuedit": ["action/menuedit[$i]=false"],
    "kiosk_movable_toolbars": ["movable_toolbars[$i]=false"],
    "kiosk_editable_toolbars": ["editable_toolbars[$i]=false"],
    "kiosk_config_toolbars": ["action/options_configure_toolbars[$i]=false"],
    "kiosk_config_keybinding": ["action/options_configure_keybinding[$i]=false"],
    "kiosk_show_menubar": ["action/options_show_menubar[$i]=false"],
    "kiosk_run_command": ["action/run_command[$i]=false", "run_command[$i]=false"],
    "kiosk_shell_access": ["action/shell_access[$i]=false", "shell_access[$i]=false"],
    "block_terminal_apps": ["action/shell_access[$i]=false", "shell_access[$i]=false"],
    "kiosk_lock_screen": ["action/lock_screen[$i]=false", "lock_screen[$i]=false"],
    "kiosk_user_switching": ["action/switch_user[$i]=false", "switch_user[$i]=false", "user_switching[$i]=false"],
    "kiosk_start_new_session": ["action/start_new_session[$i]=false", "start_new_session[$i]=false"],
}
kcm_map = {
    "kcm_networkmanagement": ["kcm_networkmanagement[$i]=false", "kcm_networkmanagement.desktop[$i]=false"],
    "kcm_kscreen": ["kcm_kscreen[$i]=false", "kcm_kscreen.desktop[$i]=false"],
    "kcm_powerdevil": ["kcm_powerdevilprofilesconfig[$i]=false", "kcm_powerdevilprofilesconfig.desktop[$i]=false"],
    "kcm_users": ["kcm_users[$i]=false", "kcm_users.desktop[$i]=false"],
    "kcm_keys": ["kcm_keys[$i]=false", "kcm_keys.desktop[$i]=false"],
    "kcm_autostart": ["kcm_autostart[$i]=false", "kcm_autostart.desktop[$i]=false"],
}
TERMINAL_DESKTOPS = (
    "org.kde.konsole.desktop", "konsole.desktop", "xterm.desktop", "uxterm.desktop",
    "kitty.desktop", "alacritty.desktop", "org.gnome.Terminal.desktop", "org.gnome.Ptyxis.desktop",
)
base = Path("/run/aula-gpo-ad/xdg")
base.mkdir(parents=True, exist_ok=True)
os.chmod(base, 0o755)
udir = base / user
udir.mkdir(parents=True, exist_ok=True)
os.chown(udir, 0, gid)
os.chmod(udir, 0o750)
actions = list(dict.fromkeys(item for k, items in action_map.items() if rules.get(k) is True for item in items))
kcms = [item for k, items in kcm_map.items() if rules.get(k) is True for item in items]
target = udir / "kdeglobals"
if actions or kcms:
    lines = []
    if actions:
        # Inmutabilidad por clave ([$i] en cada clave) para no bloquear capas superiores como /run/kde-gpo/$USER
        lines.append("[KDE Action Restrictions]")
        lines.extend(actions)
        lines.append("")
    if kcms:
        lines.append("[KDE Control Module Restrictions]")
        lines.extend(kcms)
        lines.append("")
    target.write_text("\n".join(lines), encoding="utf-8")
    os.chown(target, 0, gid)
    os.chmod(target, 0o640)
elif target.exists():
    target.unlink()

lock_rc = udir / "kscreenlockerrc"
auto_lock_cfg = rules.get("screen_lock_autolock")
want_lock = None
if auto_lock_cfg is True:
    try:
        l_min = max(1, min(480, int(rules.get("screen_lock_timeout_minutes") or 10)))
    except (TypeError, ValueError):
        l_min = 10
    want_lock = f"[Daemon]\nAutolock[$i]=true\nTimeout[$i]={l_min}\nLockOnResume[$i]=true\n"
elif auto_lock_cfg is False or rules.get("kiosk_lock_screen") is True:
    want_lock = "[Daemon]\nAutolock[$i]=false\nLockOnResume[$i]=false\n"
if want_lock is not None:
    lock_rc.write_text(want_lock, encoding="utf-8")
    os.chown(lock_rc, 0, gid)
    os.chmod(lock_rc, 0o640)
elif lock_rc.exists():
    lock_rc.unlink()

apps_dir = udir / "share" / "applications"
if rules.get("block_terminal_apps") is True:
    (udir / "share").mkdir(parents=True, exist_ok=True)
    os.chown(udir / "share", 0, gid)
    os.chmod(udir / "share", 0o750)
    apps_dir.mkdir(parents=True, exist_ok=True)
    os.chown(apps_dir, 0, gid)
    os.chmod(apps_dir, 0o750)
    hide_txt = "[Desktop Entry]\nType=Application\nName=Terminal\nExec=/bin/false\nTryExec=/nonexistent\nHidden=true\nNoDisplay=true\n"
    for df in TERMINAL_DESKTOPS:
        dp = apps_dir / df
        dp.write_text(hide_txt, encoding="utf-8")
        os.chown(dp, 0, gid)
        os.chmod(dp, 0o640)
elif apps_dir.is_dir():
    for df in TERMINAL_DESKTOPS:
        (apps_dir / df).unlink(missing_ok=True)

DISCOVER_APPS = (
    "org.kde.discover.desktop",
    "org.kde.discover.urlhandler.desktop",
    "org.kde.discover.flatpak.desktop",
    "org.kde.discover.snap.desktop",
    "org.kde.discover.appstreampreview.desktop",
    "org.kde.discover.notifier.desktop",
    "org.kde.discover.apt.urlhandler.desktop",
    "org.kde.discover.flatpak.urlhandler.desktop",
    "org.kde.discover.snap.urlhandler.desktop",
)
DISCOVER_AUTOSTART = (
    "org.kde.discover.notifier.desktop",
    "org.kde.kdeconnect.daemon.desktop",
)
autostart_dir = udir / "autostart"
if rules.get("disable_discover") is True:
    (udir / "share").mkdir(parents=True, exist_ok=True)
    os.chown(udir / "share", 0, gid)
    os.chmod(udir / "share", 0o750)
    apps_dir.mkdir(parents=True, exist_ok=True)
    os.chown(apps_dir, 0, gid)
    os.chmod(apps_dir, 0o750)
    autostart_dir.mkdir(parents=True, exist_ok=True)
    os.chown(autostart_dir, 0, gid)
    os.chmod(autostart_dir, 0o750)
    hide_disc = "[Desktop Entry]\nType=Application\nName=Discover\nExec=/bin/false\nTryExec=/nonexistent\nHidden=true\nNoDisplay=true\n"
    for df in DISCOVER_APPS:
        dp = apps_dir / df
        dp.write_text(hide_disc, encoding="utf-8")
        os.chown(dp, 0, gid)
        os.chmod(dp, 0o640)
    for df in DISCOVER_AUTOSTART:
        dp = autostart_dir / df
        dp.write_text(hide_disc, encoding="utf-8")
        os.chown(dp, 0, gid)
        os.chmod(dp, 0o640)
else:
    if apps_dir.is_dir():
        for df in DISCOVER_APPS:
            (apps_dir / df).unlink(missing_ok=True)
    if autostart_dir.is_dir():
        for df in DISCOVER_AUTOSTART:
            (autostart_dir / df).unlink(missing_ok=True)

SYSSETTINGS_APPS = ("systemsettings.desktop", "kdesystemsettings.desktop")
if rules.get("block_systemsettings") is True:
    (udir / "share").mkdir(parents=True, exist_ok=True)
    os.chown(udir / "share", 0, gid)
    os.chmod(udir / "share", 0o750)
    apps_dir.mkdir(parents=True, exist_ok=True)
    os.chown(apps_dir, 0, gid)
    os.chmod(apps_dir, 0o750)
    hide_ss = "[Desktop Entry]\nType=Application\nName=System Settings\nExec=/bin/false\nTryExec=/nonexistent\nHidden=true\nNoDisplay=true\n"
    for df in SYSSETTINGS_APPS:
        dp = apps_dir / df
        dp.write_text(hide_ss, encoding="utf-8")
        os.chown(dp, 0, gid)
        os.chmod(dp, 0o640)
elif apps_dir.is_dir():
    for df in SYSSETTINGS_APPS:
        (apps_dir / df).unlink(missing_ok=True)

# Materializar scripts de inicio de sesión (Autostart / Usuario) en /run/aula-gpo-ad/xdg/$USER/logon-scripts/
scripts_dir = udir / "logon-scripts"
logon_raw = rules.get("logon_scripts") if isinstance(rules.get("logon_scripts"), list) else []
active_scripts = {}
for item in logon_raw:
    if not isinstance(item, dict) or item.get("enabled", True) is False:
        continue
    sname = re.sub(r"[^A-Za-z0-9._-]+", "_", str(item.get("name") or "").strip()).strip("._-")[:48]
    scode = str(item.get("code") or "").replace("\r\n", "\n").replace("\r", "\n")
    if not sname or not scode.strip():
        continue
    if not scode.lstrip().startswith("#!"):
        scode = "#!/usr/bin/env bash\n" + scode
    if not scode.endswith("\n"):
        scode += "\n"
    active_scripts[f"{sname}.sh"] = scode
if active_scripts:
    scripts_dir.mkdir(parents=True, exist_ok=True)
    os.chown(scripts_dir, 0, gid)
    os.chmod(scripts_dir, 0o750)
    for fname, scode in active_scripts.items():
        sp = scripts_dir / fname
        sp.write_text(scode, encoding="utf-8")
        os.chown(sp, 0, gid)
        os.chmod(sp, 0o750)
    for existing_s in list(scripts_dir.glob("*.sh")):
        if existing_s.name not in active_scripts:
            existing_s.unlink(missing_ok=True)
elif scripts_dir.is_dir():
    for existing_s in list(scripts_dir.glob("*.sh")):
        existing_s.unlink(missing_ok=True)

# Limpiar caché ksycoca6 del usuario al abrir sesión para que Kickoff y la barra respeten los overlays XDG desde el primer segundo
try:
    _pw_c = pwd.getpwnam(user)
    _cdir = Path(_pw_c.pw_dir) / ".cache"
    if _pw_c.pw_uid >= 1000 and _cdir.is_dir():
        for _cf in _cdir.glob("ksycoca6*"):
            try:
                _cf.unlink()
            except OSError:
                pass
except Exception:
    pass

# Limpieza de Descargas y Papelera SOLO al iniciar sesión (nunca durante la clase)
if rules.get("clean_downloads_on_login") is True:
    try:
        pw = pwd.getpwnam(user)
        uhome = Path(pw.pw_dir)
        if pw.pw_uid >= 1000 and uhome.is_dir() and str(uhome).startswith("/home/"):
            for rel in ("Descargas", "Downloads", ".local/share/Trash/files", ".local/share/Trash/info"):
                d = uhome / rel
                if d.is_dir() and not d.is_symlink():
                    for child in list(d.iterdir()):
                        try:
                            if child.is_symlink() or child.is_file():
                                child.unlink()
                            elif child.is_dir():
                                shutil.rmtree(child, ignore_errors=True)
                        except OSError:
                            pass
    except Exception:
        pass
PYPAMKIOSK
    fi
    # Disparar sincronización completa en segundo plano (sin bloquear el inicio de sesión)
    systemctl start --no-block aula-gpo-ad.service >/dev/null 2>&1 || true
    exit 0
fi

# Evitar carreras si coinciden el timer y una ejecución manual o tras PAM
mkdir -p /run/aula-gpo-ad
exec 9>/run/aula-gpo-ad/sync.lock
flock -w 25 9 || exit 0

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

CURL_OPTS=(-fsS --max-time 4)
[ -r /etc/aula-vigia/ca.pem ] && CURL_OPTS+=(--cacert /etc/aula-vigia/ca.pem)
if [ -r /etc/aula-vigia/token ]; then
    TOKEN_VAL=$(tr -d '[:space:]' < /etc/aula-vigia/token 2>/dev/null || true)
    [ -n "$TOKEN_VAL" ] && CURL_OPTS+=(-H "X-Aula-Token: $TOKEN_VAL")
fi

GPO_JSON=$(curl "${CURL_OPTS[@]}" "${SERVER_URL}/api/gpo?host=${EQ_NAME}&user=${CUR_USER}" 2>/dev/null || true)
POL_NAME="sin_conexion"
OK_FLAG="false"
ERR_MSG=""

if [ -n "$GPO_JSON" ]; then
    OK_FLAG="true"

    GPO_JSON="$GPO_JSON" SERVER_URL="$SERVER_URL" REALM="$REALM" EQ_NAME="$EQ_NAME" \
    python3 - "$CUR_USER" "$CUR_UID" << 'PYGPO'
import hashlib
import json
import os
import pwd
import re
import ssl
import subprocess
import sys
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import Request, urlopen

cur_user = sys.argv[1]
cur_uid = int(sys.argv[2] or "0")
server_url = os.environ.get("SERVER_URL", "http://127.0.0.1:8765").rstrip("/")
realm = os.environ.get("REALM", "AD.COLEGIO.LAN")
eq_name = os.environ.get("EQ_NAME", "").split(".")[0].upper()

raw = os.environ.get("GPO_JSON", "")
data = json.loads(raw) if raw.strip() else {}
rules = data.get("rules") or {}

def flag(key):
    return bool(rules.get(key))

# --- 1. Políticas de Navegadores Web (Google Chrome, Chromium y Mozilla Firefox) ---
def _parse_url_list(raw_val) -> list[str]:
    if not raw_val:
        return []
    out = []
    for tok in re.split(r"[\r\n,;]+", str(raw_val)):
        t = tok.strip()
        if t and t not in out:
            out.append(t)
    return out


def _to_firefox_pattern(entry: str) -> str:
    t = entry.strip()
    if t == "*":
        return "<all_urls>"
    if "://" in t:
        if t.count("/") < 3:
            return t.rstrip("/") + "/*"
        return t
    dom = t.lstrip("*.").strip("/")
    return f"*://*.{dom}/*"


def _normalize_http_url(raw_url: str) -> str:
    u = str(raw_url or "").strip()
    if not u:
        return ""
    if u.startswith(("http://", "https://")):
        return u
    if "." in u and " " not in u and not u.startswith(("javascript:", "file:", "data:", "chrome:")):
        return f"https://{u}"
    return ""


def _parse_bookmarks(raw_val) -> list[tuple[str, str]]:
    if not raw_val:
        return []
    out = []
    for raw_line in str(raw_val).splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        if "|" in line:
            name, url_raw = [p.strip() for p in line.split("|", 1)]
            url = _normalize_http_url(url_raw)
        else:
            url = _normalize_http_url(line)
            name = re.sub(r"^https?://", "", url).split("/")[0] if url else ""
        if url and name:
            out.append((name[:64], url))
    return out


chrome_pol = {}
ff_pol = {}
if flag("block_incognito"):
    chrome_pol["IncognitoModeAvailability"] = 1
    ff_pol["DisablePrivateBrowsing"] = True
if flag("block_devtools"):
    chrome_pol["DeveloperToolsAvailability"] = 2
    ff_pol["DisableDeveloperTools"] = True
if flag("block_add_person"):
    chrome_pol["BrowserAddPersonEnabled"] = False
    ff_pol["DisableProfileImport"] = True
if flag("safe_search"):
    chrome_pol["ForceGoogleSafeSearch"] = True
    chrome_pol["ForceYouTubeRestrict"] = 2
if flag("disable_doh"):
    chrome_pol["DnsOverHttpsMode"] = "off"
    ff_pol["DNSOverHTTPS"] = {"Enabled": False, "Locked": True}
if flag("block_extensions"):
    chrome_pol["ExtensionInstallBlocklist"] = ["*"]
    ff_pol["BlockAboutAddons"] = True
    ff_pol["ExtensionSettings"] = {"*": {"installation_mode": "blocked"}}

if flag("browser_url_blocklist"):
    blocked_urls = _parse_url_list(rules.get("browser_url_blocklist_list"))
    allowed_urls = _parse_url_list(rules.get("browser_url_allowlist_list"))
    if blocked_urls:
        chrome_pol["URLBlocklist"] = blocked_urls
        wf = {"Block": [_to_firefox_pattern(u) for u in blocked_urls]}
        if allowed_urls:
            chrome_pol["URLAllowlist"] = allowed_urls
            wf["Exceptions"] = [_to_firefox_pattern(u) for u in allowed_urls]
        ff_pol["WebsiteFilter"] = wf
    elif allowed_urls:
        chrome_pol["URLAllowlist"] = allowed_urls

if flag("browser_homepage"):
    hp_url = _normalize_http_url(rules.get("browser_homepage_url") or "")
    if hp_url:
        chrome_pol["HomepageLocation"] = hp_url
        chrome_pol["HomepageIsNewTabPage"] = False
        chrome_pol["ShowHomeButton"] = True
        chrome_pol["NewTabPageLocation"] = hp_url
        chrome_pol["RestoreOnStartup"] = 4
        chrome_pol["RestoreOnStartupURLs"] = [hp_url]
        ff_pol["Homepage"] = {"URL": hp_url, "Locked": True, "StartPage": "homepage"}
    bms = _parse_bookmarks(rules.get("browser_bookmarks_list"))
    if bms:
        managed_bms = [{"toplevel_name": "Enlaces"}, *[{"name": n, "url": u} for n, u in bms]]
        chrome_pol["BookmarkBarEnabled"] = True
        chrome_pol["ManagedBookmarks"] = managed_bms
        ff_pol["DisplayBookmarksToolbar"] = "always"
        ff_pol["ManagedBookmarks"] = managed_bms

for pol_dir in ("/etc/opt/chrome/policies/managed", "/etc/chromium/policies/managed"):
    os.makedirs(pol_dir, exist_ok=True)
    legacy = os.path.join(pol_dir, "aula-policy.json")
    if os.path.exists(legacy):
        os.remove(legacy)
    tmp_path = os.path.join(pol_dir, f".10-aula-gpo.json.{os.getpid()}.tmp")
    final_path = os.path.join(pol_dir, "10-aula-gpo.json")
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(chrome_pol, f, indent=2, ensure_ascii=False)
    os.chmod(tmp_path, 0o644)
    os.replace(tmp_path, final_path)

ff_dirs = ["/etc/firefox/policies"]
if os.path.isdir("/etc/firefox-esr") or os.path.isdir("/usr/lib/firefox-esr"):
    ff_dirs.append("/etc/firefox-esr/policies")
for ff_dir in ff_dirs:
    os.makedirs(ff_dir, exist_ok=True)
    tmp_ff = os.path.join(ff_dir, f".policies.json.{os.getpid()}.tmp")
    final_ff = os.path.join(ff_dir, "policies.json")
    with open(tmp_ff, "w", encoding="utf-8") as f:
        json.dump({"policies": ff_pol}, f, indent=2, ensure_ascii=False)
    os.chmod(tmp_ff, 0o644)
    os.replace(tmp_ff, final_ff)

for stale in ("/etc/xdg/kdeglobals", "/etc/xdg/plasmashellrc"):
    if os.path.exists(stale):
        os.remove(stale)

# --- 2. Reglas de sistema ---
if "disable_faillock" in rules and rules.get("disable_faillock") is not None:
    os.makedirs("/etc/security", exist_ok=True)
    if bool(rules.get("disable_faillock")):
        with open("/etc/security/faillock.conf", "w", encoding="utf-8") as f:
            f.write("deny = 0\nfail_interval = 900\nunlock_time = 0\n")
        subprocess.run(["faillock", "--reset"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        print("[GPO-AD] faillock desactivado (deny=0, sin bloqueo)")
    else:
        try:
            deny_n = max(1, min(50, int(rules.get("faillock_deny") or 3)))
        except (TypeError, ValueError):
            deny_n = 3
        try:
            unlock_s = max(0, min(86400, int(rules.get("faillock_unlock_time") if rules.get("faillock_unlock_time") is not None else 60)))
        except (TypeError, ValueError):
            unlock_s = 60
        with open("/etc/security/faillock.conf", "w", encoding="utf-8") as f:
            f.write(f"deny = {deny_n}\nfail_interval = 900\nunlock_time = {unlock_s}\n")
        print(f"[GPO-AD] faillock configurado (deny={deny_n}, unlock_time={unlock_s}s)")

# --- 2b. Política de energía (evitar suspensión/hibernación para mantener red y dominio) ---
sleep_targets = ["sleep.target", "suspend.target", "hibernate.target", "hybrid-sleep.target"]
powerdevil_content = None
if "disable_sleep" in rules and rules.get("disable_sleep") is not None:
    if bool(rules.get("disable_sleep")):
        try:
            screen_min = max(0, min(480, int(rules.get("screen_off_minutes") if rules.get("screen_off_minutes") is not None else 15)))
        except (TypeError, ValueError):
            screen_min = 15

        os.makedirs("/etc/systemd/sleep.conf.d", exist_ok=True)
        with open("/etc/systemd/sleep.conf.d/99-aula-no-sleep.conf", "w", encoding="utf-8") as f:
            f.write(
                "[Sleep]\n"
                "AllowSuspend=no\n"
                "AllowHibernation=no\n"
                "AllowHybridSleep=no\n"
                "AllowSuspendThenHibernate=no\n"
            )
        os.makedirs("/etc/systemd/logind.conf.d", exist_ok=True)
        with open("/etc/systemd/logind.conf.d/98-aula-power.conf", "w", encoding="utf-8") as f:
            f.write(
                "[Login]\n"
                "IdleAction=ignore\n"
                "HandleSuspendKey=ignore\n"
                "HandleHibernateKey=ignore\n"
            )
        subprocess.run(["systemctl", "mask", *sleep_targets], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

        if screen_min == 0:
            disp_block = "TurnOffDisplayWhenIdle=false\nDimDisplayWhenIdle=false\n"
        else:
            disp_sec = screen_min * 60
            disp_block = f"TurnOffDisplayWhenIdle=true\nTurnOffDisplayIdleTimeoutSec={disp_sec}\nDimDisplayWhenIdle=false\n"

        powerdevil_content = (
            "[AC][SuspendAndShutdown]\nAutoSuspendAction=0\n\n"
            "[Battery][SuspendAndShutdown]\nAutoSuspendAction=0\n\n"
            "[LowBattery][SuspendAndShutdown]\nAutoSuspendAction=0\n\n"
            f"[AC][Display]\n{disp_block}\n"
            f"[Battery][Display]\n{disp_block}\n"
            f"[LowBattery][Display]\n{disp_block}"
        )
        os.makedirs("/etc/xdg", exist_ok=True)
        with open("/etc/xdg/powerdevilrc", "w", encoding="utf-8") as f:
            f.write(powerdevil_content)
        print(f"[GPO-AD] Suspensión desactivada (pantalla: {'nunca' if screen_min == 0 else f'{screen_min} min'})")
    else:
        for p in (
            "/etc/systemd/sleep.conf.d/99-aula-no-sleep.conf",
            "/etc/systemd/logind.conf.d/98-aula-power.conf",
            "/etc/xdg/powerdevilrc",
        ):
            if os.path.exists(p):
                os.remove(p)
        subprocess.run(["systemctl", "unmask", *sleep_targets], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        print("[GPO-AD] Suspensión restaurada a comportamiento normal")

if flag("disable_tty") or flag("disable_chvt"):
    os.makedirs("/etc/systemd/logind.conf.d", exist_ok=True)
    with open("/etc/systemd/logind.conf.d/99-aula-gpo.conf", "w", encoding="utf-8") as f:
        f.write("[Login]\nNAutoVTs=0\n")

# --- 2c. Bloqueo de memorias USB (Polkit udisks2), Bluetooth y Apagado Programado ---
usb_rule_path = Path("/etc/polkit-1/rules.d/49-aula-block-usb.rules")
if "block_usb_storage" in rules and rules.get("block_usb_storage") is not None:
    if bool(rules.get("block_usb_storage")):
        usb_rule_txt = (
            "// Generado por Aula Libre GPO AD — bloquea montaje de almacenamiento USB a estudiantes\n"
            "polkit.addRule(function(action, subject) {\n"
            "    if (action.id === \"org.freedesktop.udisks2.filesystem-mount\" ||\n"
            "        action.id === \"org.freedesktop.udisks2.filesystem-mount-system\" ||\n"
            "        action.id === \"org.freedesktop.udisks2.filesystem-mount-other-seat\" ||\n"
            "        action.id === \"org.freedesktop.udisks2.encrypted-unlock\" ||\n"
            "        action.id === \"org.freedesktop.udisks2.encrypted-unlock-system\") {\n"
            "        if (subject.user === \"root\" || subject.isInGroup(\"wheel\") || subject.isInGroup(\"sudo\") ||\n"
            "            subject.isInGroup(\"docentes\") || subject.isInGroup(\"Docentes\")) {\n"
            "            return polkit.Result.YES;\n"
            "        }\n"
            "        return polkit.Result.NO;\n"
            "    }\n"
            "});\n"
        )
        usb_rule_path.parent.mkdir(parents=True, exist_ok=True)
        if not usb_rule_path.is_file() or usb_rule_path.read_text(encoding="utf-8", errors="ignore") != usb_rule_txt:
            usb_rule_path.write_text(usb_rule_txt, encoding="utf-8")
            os.chmod(usb_rule_path, 0o644)
            print("[GPO-AD] Bloqueo de memorias USB activado (Polkit udisks2)")
    elif usb_rule_path.exists():
        usb_rule_path.unlink()
        print("[GPO-AD] Bloqueo de memorias USB desactivado")

if "disable_bluetooth" in rules and rules.get("disable_bluetooth") is not None:
    if bool(rules.get("disable_bluetooth")):
        subprocess.run(["rfkill", "block", "bluetooth"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        bt_state = subprocess.run(["systemctl", "is-enabled", "bluetooth.service"], capture_output=True, text=True, check=False).stdout.strip()
        if bt_state != "masked":
            subprocess.run(["systemctl", "mask", "--now", "bluetooth.service"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            print("[GPO-AD] Bluetooth desactivado (radio bloqueada y servicio enmascarado)")
    else:
        bt_state = subprocess.run(["systemctl", "is-enabled", "bluetooth.service"], capture_output=True, text=True, check=False).stdout.strip()
        if bt_state == "masked":
            subprocess.run(["systemctl", "unmask", "bluetooth.service"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            subprocess.run(["rfkill", "unblock", "bluetooth"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            subprocess.run(["systemctl", "enable", "--now", "bluetooth.service"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            print("[GPO-AD] Bluetooth restaurado")

sd_svc = Path("/etc/systemd/system/aula-scheduled-poweroff.service")
sd_tmr = Path("/etc/systemd/system/aula-scheduled-poweroff.timer")
if "scheduled_shutdown" in rules and rules.get("scheduled_shutdown") is not None:
    if bool(rules.get("scheduled_shutdown")):
        raw_t = str(rules.get("scheduled_shutdown_time") or "18:30").strip()
        m_t = re.match(r"^([01]?\d|2[0-3]):([0-5]\d)$", raw_t)
        hhmm = f"{int(m_t.group(1)):02d}:{m_t.group(2)}" if m_t else "18:30"
        svc_txt = (
            "[Unit]\n"
            "Description=Apagado automático programado del laboratorio (GPO AD)\n\n"
            "[Service]\n"
            "Type=oneshot\n"
            "ExecStart=/usr/bin/systemctl poweroff\n"
        )
        tmr_txt = (
            "[Unit]\n"
            f"Description=Temporizador de apagado diario a las {hhmm} (GPO AD)\n\n"
            "[Timer]\n"
            f"OnCalendar=*-*-* {hhmm}:00\n"
            "Persistent=false\n"
            "AccuracySec=30s\n\n"
            "[Install]\n"
            "WantedBy=timers.target\n"
        )
        changed = False
        if not sd_svc.is_file() or sd_svc.read_text(encoding="utf-8", errors="ignore") != svc_txt:
            sd_svc.write_text(svc_txt, encoding="utf-8")
            os.chmod(sd_svc, 0o644)
            changed = True
        if not sd_tmr.is_file() or sd_tmr.read_text(encoding="utf-8", errors="ignore") != tmr_txt:
            sd_tmr.write_text(tmr_txt, encoding="utf-8")
            os.chmod(sd_tmr, 0o644)
            changed = True
        if changed:
            subprocess.run(["systemctl", "daemon-reload"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            subprocess.run(["systemctl", "enable", "--now", "aula-scheduled-poweroff.timer"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            print(f"[GPO-AD] Apagado automático programado a las {hhmm}")
    else:
        if sd_tmr.exists() or sd_svc.exists():
            subprocess.run(["systemctl", "disable", "--now", "aula-scheduled-poweroff.timer"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            sd_tmr.unlink(missing_ok=True)
            sd_svc.unlink(missing_ok=True)
            subprocess.run(["systemctl", "daemon-reload"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            print("[GPO-AD] Apagado automático programado desactivado")

if flag("disable_baloo"):
    os.makedirs("/etc/xdg", exist_ok=True)
    with open("/etc/xdg/baloofilerc", "w", encoding="utf-8") as f:
        f.write("[Basic Settings]\nIndexing-Enabled=false\n")

# disable_discover se aplica de forma no destructiva y reversible por usuario en sync_kde_kiosk_rules() y --pam
# (nunca se borra /usr/share/applications/org.kde.discover.desktop para respetar perfiles exentos como Docentes).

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

# --- 3. Fondo de escritorio y pantalla de bloqueo (KDE Plasma 6) ---
def download_wallpaper(rel_name: str, file_prefix: str = "aula-desktop") -> tuple[str, str]:
    fname = os.path.basename(str(rel_name or "").strip())
    ext = os.path.splitext(fname)[1].lower()
    if not fname or ext not in (".jpg", ".jpeg", ".png", ".webp"):
        return "", ""
    url = f"{server_url}/api/wallpaper?{urlencode({'file': fname})}"
    headers = {}
    tok_path = Path("/etc/aula-vigia/token")
    if tok_path.is_file():
        tok = tok_path.read_text(encoding="utf-8").strip()
        if tok:
            headers["X-Aula-Token"] = tok
    ctx = None
    if url.startswith("https://"):
        ca_path = Path("/etc/aula-vigia/ca.pem")
        ctx = ssl.create_default_context(cafile=str(ca_path)) if ca_path.is_file() else ssl._create_unverified_context()
    try:
        req = Request(url, headers=headers)
        with urlopen(req, timeout=6, context=ctx) as resp:
            blob = resp.read()
        if not blob:
            return "", ""
        digest = hashlib.sha256(blob).hexdigest()
        short_hash = digest[:12]
        bg_dir = Path("/usr/local/share/backgrounds")
        bg_dir.mkdir(parents=True, exist_ok=True)
        dest = bg_dir / f"{file_prefix}-{short_hash}{ext}"
        if not dest.is_file():
            tmp_wp = bg_dir / f".{dest.name}.{os.getpid()}.tmp"
            tmp_wp.write_bytes(blob)
            os.chmod(tmp_wp, 0o644)
            os.replace(tmp_wp, dest)
        for old_wp in bg_dir.glob(f"{file_prefix}-*"):
            if old_wp != dest and old_wp.is_file():
                try:
                    old_wp.unlink()
                except OSError:
                    pass
        return str(dest), digest
    except Exception as exc:
        print(f"[GPO-AD] AVISO: no se pudo descargar wallpaper '{fname}': {exc}")
        return "", ""


def apply_lockscreen_wallpaper(rc_path: Path, wp_path: str, uid: int = 0, gid: int = 0) -> None:
    import configparser
    wp_uri = f"file://{wp_path}"
    rc_path.parent.mkdir(parents=True, exist_ok=True)
    cfg = configparser.RawConfigParser()
    cfg.optionxform = str
    if rc_path.is_file():
        try:
            cfg.read(rc_path, encoding="utf-8")
        except Exception:
            pass
    sec_g = "Greeter"
    sec_w = "Greeter][Wallpaper][org.kde.image][General"
    if not cfg.has_section(sec_g):
        cfg.add_section(sec_g)
    if not cfg.has_section(sec_w):
        cfg.add_section(sec_w)
    if cfg.get(sec_g, "WallpaperPlugin", fallback="") == "org.kde.image" and cfg.get(sec_w, "Image", fallback="") == wp_uri:
        return
    cfg.set(sec_g, "WallpaperPlugin", "org.kde.image")
    cfg.set(sec_w, "Image", wp_uri)
    tmp = rc_path.parent / f".{rc_path.name}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        cfg.write(fh, space_around_delimiters=False)
    os.chown(tmp, uid, gid)
    os.chmod(tmp, 0o644 if uid == 0 else 0o600)
    os.replace(tmp, rc_path)


def _detect_user_gui_env(uid: int) -> dict:
    extra = {}
    try:
        pids = subprocess.check_output(
            ["pgrep", "-u", str(uid), "-f", "plasmashell|kwin_wayland"],
            text=True, stderr=subprocess.DEVNULL, timeout=3
        ).split()
    except Exception:
        pids = []
    for pid in pids:
        env_path = f"/proc/{pid}/environ"
        if not os.path.isfile(env_path):
            continue
        try:
            raw_env = Path(env_path).read_bytes().split(b"\x00")
            for item in raw_env:
                if b"=" in item:
                    k, v = item.decode("utf-8", errors="ignore").split("=", 1)
                    if k in ("DBUS_SESSION_BUS_ADDRESS", "WAYLAND_DISPLAY", "DISPLAY", "XAUTHORITY", "XDG_SESSION_TYPE"):
                        extra[k] = v
        except Exception:
            pass
    return extra


def _update_appletsrc_wallpaper(appletsrc_path: str, wp_uri: str, uid: int, gid: int) -> bool:
    p = Path(appletsrc_path)
    if not p.is_file():
        return False
    lines = p.read_text(encoding="utf-8", errors="replace").splitlines()

    # Detectar IDs de containments de escritorio (no paneles)
    desktop_ids = []
    cur_sec = ""
    for line in lines:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            cur_sec = s
            continue
        m = re.match(r"^\[Containments\]\[(\d+)\]$", cur_sec)
        if m and s.startswith("plugin="):
            plug = s.split("=", 1)[1].strip()
            if plug in ("org.kde.plasma.folder", "org.kde.desktopcontainment"):
                cid = m.group(1)
                if cid not in desktop_ids:
                    desktop_ids.append(cid)

    if not desktop_ids:
        return False

    # Reescribir líneas preservando intactas todas las demás secciones
    wp_sec_map = {f"[Containments][{cid}][Wallpaper][org.kde.image][General]": cid for cid in desktop_ids}
    cont_sec_map = {f"[Containments][{cid}]": cid for cid in desktop_ids}
    seen_wp_sec = set()
    seen_wp_img = set()
    seen_cont_plug = set()

    out = []
    cur_sec = ""
    for line in lines:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            # Antes de cerrar la sección anterior, insertar clave faltante si corresponde
            if cur_sec in wp_sec_map and cur_sec not in seen_wp_img:
                out.append(f"Image={wp_uri}")
                seen_wp_img.add(cur_sec)
            if cur_sec in cont_sec_map and cur_sec not in seen_cont_plug:
                out.append("wallpaperPlugin=org.kde.image")
                seen_cont_plug.add(cur_sec)
            cur_sec = s
            if cur_sec in wp_sec_map:
                seen_wp_sec.add(cur_sec)
            out.append(line)
            continue

        if cur_sec in wp_sec_map and s.startswith("Image="):
            out.append(f"Image={wp_uri}")
            seen_wp_img.add(cur_sec)
            continue
        if cur_sec in cont_sec_map and s.startswith("wallpaperPlugin="):
            out.append("wallpaperPlugin=org.kde.image")
            seen_cont_plug.add(cur_sec)
            continue
        out.append(line)

    if cur_sec in wp_sec_map and cur_sec not in seen_wp_img:
        out.append(f"Image={wp_uri}")
        seen_wp_img.add(cur_sec)
    if cur_sec in cont_sec_map and cur_sec not in seen_cont_plug:
        out.append("wallpaperPlugin=org.kde.image")
        seen_cont_plug.add(cur_sec)

    # Añadir secciones Wallpaper que aún no existían para esos containments
    for sec_hdr in wp_sec_map:
        if sec_hdr not in seen_wp_sec:
            out.append("")
            out.append(sec_hdr)
            out.append(f"Image={wp_uri}")

    tmp = p.parent / f".{p.name}.aula.tmp"
    tmp.write_text("\n".join(out) + "\n", encoding="utf-8")
    os.chown(tmp, uid, gid)
    os.chmod(tmp, 0o600)
    os.replace(tmp, p)
    return True


def apply_plasma_wallpaper(uid: int, gid: int, username: str, uhome: str, wp_path: str, wp_hash: str) -> None:
    run_state = Path("/run/aula-gpo-ad")
    run_state.mkdir(parents=True, exist_ok=True)
    sig_file = run_state / f"wp_applied_{uid}"
    cur_sig = f"{wp_path}:{wp_hash}"
    if sig_file.is_file() and sig_file.read_text(encoding="utf-8").strip() == cur_sig:
        print(f"[GPO-AD] Wallpaper ya vigente para {username}: {wp_path}")
        return
    runtime_dir = f"/run/user/{uid}"
    bus_path = f"{runtime_dir}/bus"
    if not os.path.exists(bus_path):
        print(f"[GPO-AD] Sin bus D-Bus gráfico para {username} ({bus_path})")
        return

    gui_env = _detect_user_gui_env(uid)
    env_args = [
        f"USER={username}",
        f"LOGNAME={username}",
        f"HOME={uhome}",
        f"XDG_RUNTIME_DIR={runtime_dir}",
        f"DBUS_SESSION_BUS_ADDRESS={gui_env.get('DBUS_SESSION_BUS_ADDRESS', f'unix:path={bus_path}')}",
    ]
    if gui_env.get("WAYLAND_DISPLAY"):
        env_args.append(f"WAYLAND_DISPLAY={gui_env['WAYLAND_DISPLAY']}")
    if gui_env.get("DISPLAY"):
        env_args.append(f"DISPLAY={gui_env['DISPLAY']}")
    if gui_env.get("XAUTHORITY"):
        env_args.append(f"XAUTHORITY={gui_env['XAUTHORITY']}")
    if not gui_env.get("WAYLAND_DISPLAY") and not gui_env.get("DISPLAY"):
        env_args.append("QT_QPA_PLATFORM=offscreen")

    base_cmd = ["setpriv", f"--reuid={uid}", f"--regid={gid}", "--clear-groups", "env", *env_args]

    # Intento 1: plasma-apply-wallpaperimage (rápido si widgets no están bloqueados)
    res = subprocess.run(
        [*base_cmd, "plasma-apply-wallpaperimage", wp_path],
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=10, check=False,
    )
    if res.returncode == 0:
        sig_file.write_text(cur_sig, encoding="utf-8")
        print(f"[GPO-AD] Wallpaper aplicado a {username}: {wp_path}")
        return

    # Intento 2: D-Bus directo a PlasmaShell
    wp_uri = f"file://{wp_path}"
    js_script = (
        'var ds = desktops();'
        'for (var i = 0; i < ds.length; i++) {'
        '  var d = ds[i];'
        '  d.wallpaperPlugin = "org.kde.image";'
        '  d.currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];'
        f'  d.writeConfig("Image", "{wp_uri}");'
        '}'
    )
    res2 = subprocess.run(
        [*base_cmd, "busctl", "--user", "call", "org.kde.plasmashell", "/PlasmaShell",
         "org.kde.PlasmaShell", "evaluateScript", "s", js_script],
        stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=10, check=False,
    )
    if res2.returncode == 0:
        sig_file.write_text(cur_sig, encoding="utf-8")
        print(f"[GPO-AD] Wallpaper aplicado vía D-Bus a {username}: {wp_path}")
        return

    # Intento 3 (Kiosk / Widgets are locked): actualizar plasma-org.kde.plasma.desktop-appletsrc
    # deteniendo brevemente plasma-plasmashell.service para que no sobrescriba al cerrar.
    appletsrc = os.path.join(uhome, ".config", "plasma-org.kde.plasma.desktop-appletsrc")
    if os.path.isfile(appletsrc):
        subprocess.run(
            [*base_cmd, "systemctl", "--user", "stop", "plasma-plasmashell.service"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False,
        )
        updated = _update_appletsrc_wallpaper(appletsrc, wp_uri, uid, gid)
        subprocess.run(
            [*base_cmd, "systemctl", "--user", "start", "plasma-plasmashell.service"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10, check=False,
        )
        if updated:
            sig_file.write_text(cur_sig, encoding="utf-8")
            print(f"[GPO-AD] Wallpaper aplicado en modo Kiosk a {username}: {wp_path}")
            return

    print(f"[GPO-AD] AVISO aplicando wallpaper a {username}: {res.stderr.strip()} | dbus: {res2.stderr.strip()}")


# --- 4. Montaje de recursos compartidos (Samba / NFS) ---
def read_proc_mounts() -> dict[str, dict]:
    mounts = {}
    try:
        with open("/proc/mounts", encoding="utf-8") as fh:
            for line in fh:
                parts = line.split()
                if len(parts) >= 4:
                    src = parts[0].replace("\\040", " ")
                    target = parts[1].replace("\\040", " ")
                    fstype = parts[2]
                    opts = set(parts[3].split(","))
                    mounts[target] = {"source": src, "fstype": fstype, "opts": opts}
    except Exception:
        pass
    return mounts


def sync_shared_resources(uid: int, gid: int, username: str, uhome: str, shared_list: list) -> None:
    user_mnt_base = Path("/run/aula-shares") / username
    user_mnt_base.mkdir(parents=True, exist_ok=True, mode=0o755)
    link_dir = Path(uhome) / "Compartidos"

    desired = {}
    for item in (shared_list or []):
        if not isinstance(item, dict):
            continue
        proto = str(item.get("protocol") or "smb").strip().lower()
        source = str(item.get("source") or "").strip()
        mode = "rw" if str(item.get("mode") or "ro").strip().lower() == "rw" else "ro"
        raw_name = str(item.get("name") or "").strip() or source.rstrip("/").split("/")[-1]
        name = re.sub(r"[^A-Za-z0-9._ -]", "", raw_name).strip().lstrip(".")
        if proto not in ("smb", "nfs") or not source or not name:
            continue
        desired[name] = {"protocol": proto, "source": source, "mode": mode}

    current_mounts = read_proc_mounts()

    # Desmontar recursos ya no incluidos en la política del usuario
    for existing in list(user_mnt_base.iterdir()):
        if existing.name not in desired:
            mnt_str = str(existing)
            if mnt_str in current_mounts:
                subprocess.run(["umount", "-l", mnt_str], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
            try:
                existing.rmdir()
            except OSError:
                pass

    # Limpiar enlaces simbólicos obsoletos en ~/Compartidos (sin tocar archivos reales)
    if link_dir.is_dir():
        for entry in list(link_dir.iterdir()):
            if entry.is_symlink():
                try:
                    target_link = os.readlink(entry)
                except OSError:
                    continue
                if target_link.startswith("/run/aula-shares/") and entry.name not in desired:
                    entry.unlink(missing_ok=True)

    if not desired:
        return

    link_dir.mkdir(parents=True, exist_ok=True)
    os.chown(link_dir, uid, gid)

    machine_krb_ready = False
    for name, cfg in desired.items():
        mnt_path = user_mnt_base / name
        mnt_path.mkdir(parents=True, exist_ok=True)
        mnt_str = str(mnt_path)
        proto = cfg["protocol"]
        source = cfg["source"]
        mode = cfg["mode"]

        existing_m = current_mounts.get(mnt_str)
        needs_mount = True
        if existing_m:
            cur_mode = "rw" if "rw" in existing_m["opts"] else "ro"
            same_src = existing_m["source"].rstrip("/").lower() == source.rstrip("/").lower()
            if same_src and cur_mode == mode:
                needs_mount = False
            else:
                subprocess.run(["umount", "-l", mnt_str], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

        mounted_ok = not needs_mount
        if needs_mount:
            if proto == "smb":
                # SSSD/PAM crea tickets como /tmp/krb5cc_<uid>_XXXXXX; cifs.upcall busca /tmp/krb5cc_<uid>
                cc_std = Path(f"/tmp/krb5cc_{uid}")
                cc_cands = sorted(Path("/tmp").glob(f"krb5cc_{uid}_*"), key=lambda x: x.stat().st_mtime, reverse=True)
                if cc_cands:
                    newest_cc = cc_cands[0]
                    if (not cc_std.is_file()) or (newest_cc.stat().st_mtime > cc_std.stat().st_mtime):
                        tmp_cc = Path(f"/tmp/.krb5cc_{uid}.tmp")
                        tmp_cc.write_bytes(newest_cc.read_bytes())
                        os.chown(tmp_cc, uid, gid)
                        os.chmod(tmp_cc, 0o600)
                        os.replace(tmp_cc, cc_std)

                opts_user = f"username={username},sec=krb5,cruid={uid},uid={uid},gid={gid},vers=3.0,{mode},file_mode=0664,dir_mode=0775,soft"
                res = subprocess.run(
                    ["mount", "-t", "cifs", source, mnt_str, "-o", opts_user],
                    stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=12, check=False,
                )
                if res.returncode == 0:
                    mounted_ok = True
                else:
                    # Respaldo con ticket de máquina (útil para recursos con Domain Computers, ej. Instaladores)
                    if not machine_krb_ready and eq_name:
                        env_m = dict(os.environ, KRB5CCNAME="/tmp/krb5cc_0")
                        subprocess.run(
                            ["kinit", "-k", f"{eq_name}$@{realm}"],
                            env=env_m, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8, check=False,
                        )
                        machine_krb_ready = True
                    opts_mach = f"sec=krb5,uid={uid},gid={gid},vers=3.0,{mode},file_mode=0664,dir_mode=0775,soft"
                    env_m = dict(os.environ, KRB5CCNAME="/tmp/krb5cc_0")
                    res2 = subprocess.run(
                        ["mount", "-t", "cifs", source, mnt_str, "-o", opts_mach],
                        env=env_m, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=12, check=False,
                    )
                    if res2.returncode == 0:
                        mounted_ok = True
                    else:
                        print(f"[GPO-AD] AVISO montando SMB '{name}' ({source}): {res.stderr.strip() or res2.stderr.strip()}")
            else:
                opts_nfs = f"{mode},soft,timeo=50,retrans=2"
                res = subprocess.run(
                    ["mount", "-t", "nfs", source, mnt_str, "-o", opts_nfs],
                    stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True, timeout=12, check=False,
                )
                if res.returncode == 0:
                    mounted_ok = True
                else:
                    print(f"[GPO-AD] AVISO montando NFS '{name}' ({source}): {res.stderr.strip()}")

        if mounted_ok:
            link_path = link_dir / name
            if link_path.is_symlink():
                if os.readlink(link_path) != mnt_str:
                    link_path.unlink()
                    os.symlink(mnt_str, link_path)
            elif not link_path.exists():
                os.symlink(mnt_str, link_path)
            if link_path.is_symlink():
                os.lchown(link_path, uid, gid)
            print(f"[GPO-AD] Recurso activo: {name} ({proto.upper()}, {mode}) -> {link_path}")


# --- 4b. Reglas KDE Plasma 6 Kiosk y KCM (desde Cockpit GPO) ---
def sync_kde_kiosk_rules(uid: int, gid: int, username: str, rules_dict: dict) -> None:
    action_map = {
        "kiosk_unlocked_desktop": ["plasma/plasmashell/unlockedDesktop[$i]=false"],
        "kiosk_configure_locked": ["plasma/allow_configure_when_locked[$i]=false"],
        "kiosk_config_desktop": ["action/configdesktop[$i]=false", "action/options_configure[$i]=false"],
        "kiosk_menuedit": ["action/menuedit[$i]=false"],
        "kiosk_movable_toolbars": ["movable_toolbars[$i]=false"],
        "kiosk_editable_toolbars": ["editable_toolbars[$i]=false"],
        "kiosk_config_toolbars": ["action/options_configure_toolbars[$i]=false"],
        "kiosk_config_keybinding": ["action/options_configure_keybinding[$i]=false"],
        "kiosk_show_menubar": ["action/options_show_menubar[$i]=false"],
        "kiosk_run_command": ["action/run_command[$i]=false", "run_command[$i]=false"],
        "kiosk_shell_access": ["action/shell_access[$i]=false", "shell_access[$i]=false"],
        "block_terminal_apps": ["action/shell_access[$i]=false", "shell_access[$i]=false"],
        "kiosk_lock_screen": ["action/lock_screen[$i]=false", "lock_screen[$i]=false"],
        "kiosk_user_switching": ["action/switch_user[$i]=false", "switch_user[$i]=false", "user_switching[$i]=false"],
        "kiosk_start_new_session": ["action/start_new_session[$i]=false", "start_new_session[$i]=false"],
    }
    kcm_map = {
        "kcm_networkmanagement": ["kcm_networkmanagement[$i]=false", "kcm_networkmanagement.desktop[$i]=false"],
        "kcm_kscreen": ["kcm_kscreen[$i]=false", "kcm_kscreen.desktop[$i]=false"],
        "kcm_powerdevil": ["kcm_powerdevilprofilesconfig[$i]=false", "kcm_powerdevilprofilesconfig.desktop[$i]=false"],
        "kcm_users": ["kcm_users[$i]=false", "kcm_users.desktop[$i]=false"],
        "kcm_keys": ["kcm_keys[$i]=false", "kcm_keys.desktop[$i]=false"],
        "kcm_autostart": ["kcm_autostart[$i]=false", "kcm_autostart.desktop[$i]=false"],
    }
    base = Path("/run/aula-gpo-ad/xdg")
    base.mkdir(parents=True, exist_ok=True)
    os.chmod(base, 0o755)
    udir = base / username
    udir.mkdir(parents=True, exist_ok=True)
    os.chown(udir, 0, gid)
    os.chmod(udir, 0o750)
    actions = list(dict.fromkeys(item for k, items in action_map.items() if rules_dict.get(k) is True for item in items))
    kcms = [item for k, items in kcm_map.items() if rules_dict.get(k) is True for item in items]
    target = udir / "kdeglobals"
    if actions or kcms:
        lines = []
        if actions:
            # Inmutabilidad por clave ([$i] por clave) para coexistir con /run/kde-gpo/$USER sin bloquearlo
            lines.append("[KDE Action Restrictions]")
            lines.extend(actions)
            lines.append("")
        if kcms:
            lines.append("[KDE Control Module Restrictions]")
            lines.extend(kcms)
            lines.append("")
        new_txt = "\n".join(lines)
        old_txt = target.read_text(encoding="utf-8", errors="ignore") if target.is_file() else ""
        if old_txt != new_txt:
            target.write_text(new_txt, encoding="utf-8")
            os.chown(target, 0, gid)
            os.chmod(target, 0o640)
            print(f"[GPO-AD] Reglas KDE Kiosk aplicadas a {username}: {len(actions)} acciones, {len(kcms)} KCMs")
    else:
        if target.exists():
            target.unlink()
            print(f"[GPO-AD] Reglas KDE Kiosk limpiadas para {username} (perfil sin restricciones)")

    lock_rc = udir / "kscreenlockerrc"
    lock_changed = False
    auto_lock_cfg = rules_dict.get("screen_lock_autolock")
    want_lock = None
    lock_log = ""
    if auto_lock_cfg is True:
        try:
            l_min = max(1, min(480, int(rules_dict.get("screen_lock_timeout_minutes") or 10)))
        except (TypeError, ValueError):
            l_min = 10
        want_lock = f"[Daemon]\nAutolock[$i]=true\nTimeout[$i]={l_min}\nLockOnResume[$i]=true\n"
        lock_log = f"Bloqueo automático de pantalla fijado en {l_min} min (kscreenlockerrc) para {username}"
    elif auto_lock_cfg is False or rules_dict.get("kiosk_lock_screen") is True:
        want_lock = "[Daemon]\nAutolock[$i]=false\nLockOnResume[$i]=false\n"
        lock_log = f"Bloqueo automático de pantalla desactivado (kscreenlockerrc) para {username}"
    if want_lock is not None:
        old_lock = lock_rc.read_text(encoding="utf-8", errors="ignore") if lock_rc.is_file() else ""
        if old_lock != want_lock:
            lock_rc.write_text(want_lock, encoding="utf-8")
            os.chown(lock_rc, 0, gid)
            os.chmod(lock_rc, 0o640)
            lock_changed = True
            print(f"[GPO-AD] {lock_log}")
    elif lock_rc.exists():
        lock_rc.unlink()
        lock_changed = True
        print(f"[GPO-AD] Bloqueo automático de pantalla restaurado para {username}")

    if lock_changed and uid >= 1000:
        runtime_dir = f"/run/user/{uid}"
        bus_path = f"{runtime_dir}/bus"
        if os.path.exists(bus_path):
            for obj_path in ("/org/freedesktop/ScreenSaver", "/ScreenSaver"):
                subprocess.run(
                    [
                        "setpriv", f"--reuid={uid}", f"--regid={gid}", "--clear-groups",
                        "env", f"USER={username}", f"XDG_RUNTIME_DIR={runtime_dir}",
                        f"DBUS_SESSION_BUS_ADDRESS=unix:path={bus_path}",
                        "busctl", "--user", "call", "org.freedesktop.ScreenSaver",
                        obj_path, "org.kde.screensaver", "configure",
                    ],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False,
                )

    terminal_desktops = (
        "org.kde.konsole.desktop", "konsole.desktop", "xterm.desktop", "uxterm.desktop",
        "kitty.desktop", "alacritty.desktop", "org.gnome.Terminal.desktop", "org.gnome.Ptyxis.desktop",
    )
    apps_dir = udir / "share" / "applications"
    if rules_dict.get("block_terminal_apps") is True:
        (udir / "share").mkdir(parents=True, exist_ok=True)
        os.chown(udir / "share", 0, gid)
        os.chmod(udir / "share", 0o750)
        apps_dir.mkdir(parents=True, exist_ok=True)
        os.chown(apps_dir, 0, gid)
        os.chmod(apps_dir, 0o750)
        hide_txt = "[Desktop Entry]\nType=Application\nName=Terminal\nExec=/bin/false\nTryExec=/nonexistent\nHidden=true\nNoDisplay=true\n"
        for df in terminal_desktops:
            dp = apps_dir / df
            if not dp.is_file() or dp.read_text(encoding="utf-8", errors="ignore") != hide_txt:
                dp.write_text(hide_txt, encoding="utf-8")
                os.chown(dp, 0, gid)
                os.chmod(dp, 0o640)
    elif apps_dir.is_dir():
        for df in terminal_desktops:
            (apps_dir / df).unlink(missing_ok=True)

    discover_apps = (
        "org.kde.discover.desktop",
        "org.kde.discover.urlhandler.desktop",
        "org.kde.discover.flatpak.desktop",
        "org.kde.discover.snap.desktop",
        "org.kde.discover.appstreampreview.desktop",
        "org.kde.discover.notifier.desktop",
        "org.kde.discover.apt.urlhandler.desktop",
        "org.kde.discover.flatpak.urlhandler.desktop",
        "org.kde.discover.snap.urlhandler.desktop",
    )
    discover_autostart = (
        "org.kde.discover.notifier.desktop",
        "org.kde.kdeconnect.daemon.desktop",
    )
    autostart_dir = udir / "autostart"
    if rules_dict.get("disable_discover") is True:
        (udir / "share").mkdir(parents=True, exist_ok=True)
        os.chown(udir / "share", 0, gid)
        os.chmod(udir / "share", 0o750)
        apps_dir.mkdir(parents=True, exist_ok=True)
        os.chown(apps_dir, 0, gid)
        os.chmod(apps_dir, 0o750)
        autostart_dir.mkdir(parents=True, exist_ok=True)
        os.chown(autostart_dir, 0, gid)
        os.chmod(autostart_dir, 0o750)
        hide_disc = "[Desktop Entry]\nType=Application\nName=Discover\nExec=/bin/false\nTryExec=/nonexistent\nHidden=true\nNoDisplay=true\n"
        for df in discover_apps:
            dp = apps_dir / df
            if not dp.is_file() or dp.read_text(encoding="utf-8", errors="ignore") != hide_disc:
                dp.write_text(hide_disc, encoding="utf-8")
                os.chown(dp, 0, gid)
                os.chmod(dp, 0o640)
        for df in discover_autostart:
            dp = autostart_dir / df
            if not dp.is_file() or dp.read_text(encoding="utf-8", errors="ignore") != hide_disc:
                dp.write_text(hide_disc, encoding="utf-8")
                os.chown(dp, 0, gid)
                os.chmod(dp, 0o640)
    else:
        if apps_dir.is_dir():
            for df in discover_apps:
                (apps_dir / df).unlink(missing_ok=True)
        if autostart_dir.is_dir():
            for df in discover_autostart:
                (autostart_dir / df).unlink(missing_ok=True)

    syssettings_apps = ("systemsettings.desktop", "kdesystemsettings.desktop")
    if rules_dict.get("block_systemsettings") is True:
        (udir / "share").mkdir(parents=True, exist_ok=True)
        os.chown(udir / "share", 0, gid)
        os.chmod(udir / "share", 0o750)
        apps_dir.mkdir(parents=True, exist_ok=True)
        os.chown(apps_dir, 0, gid)
        os.chmod(apps_dir, 0o750)
        hide_ss = "[Desktop Entry]\nType=Application\nName=System Settings\nExec=/bin/false\nTryExec=/nonexistent\nHidden=true\nNoDisplay=true\n"
        for df in syssettings_apps:
            dp = apps_dir / df
            if not dp.is_file() or dp.read_text(encoding="utf-8", errors="ignore") != hide_ss:
                dp.write_text(hide_ss, encoding="utf-8")
                os.chown(dp, 0, gid)
                os.chmod(dp, 0o640)
    elif apps_dir.is_dir():
        for df in syssettings_apps:
            (apps_dir / df).unlink(missing_ok=True)

    # Materializar scripts de inicio de sesión (Autostart / Usuario)
    scripts_dir = udir / "logon-scripts"
    logon_raw = rules_dict.get("logon_scripts") if isinstance(rules_dict.get("logon_scripts"), list) else []
    active_scripts = {}
    for item in logon_raw:
        if not isinstance(item, dict) or item.get("enabled", True) is False:
            continue
        sname = re.sub(r"[^A-Za-z0-9._-]+", "_", str(item.get("name") or "").strip()).strip("._-")[:48]
        scode = str(item.get("code") or "").replace("\r\n", "\n").replace("\r", "\n")
        if not sname or not scode.strip():
            continue
        if not scode.lstrip().startswith("#!"):
            scode = "#!/usr/bin/env bash\n" + scode
        if not scode.endswith("\n"):
            scode += "\n"
        active_scripts[f"{sname}.sh"] = scode
    if active_scripts:
        scripts_dir.mkdir(parents=True, exist_ok=True)
        os.chown(scripts_dir, 0, gid)
        os.chmod(scripts_dir, 0o750)
        for fname, scode in active_scripts.items():
            sp = scripts_dir / fname
            if not sp.is_file() or sp.read_text(encoding="utf-8", errors="ignore") != scode:
                sp.write_text(scode, encoding="utf-8")
                os.chown(sp, 0, gid)
                os.chmod(sp, 0o750)
        for existing_s in list(scripts_dir.glob("*.sh")):
            if existing_s.name not in active_scripts:
                existing_s.unlink(missing_ok=True)
    elif scripts_dir.is_dir():
        for existing_s in list(scripts_dir.glob("*.sh")):
            existing_s.unlink(missing_ok=True)

    # Reconstruir índice ksycoca6 si cambiaron overlays de aplicaciones
    if uid >= 1000 and os.path.exists(f"/run/user/{uid}/bus"):
        try:
            _pw_u = pwd.getpwnam(username)
            _uh = _pw_u.pw_dir
            _sig_apps = sorted(p.name + ":" + p.read_text(encoding="utf-8", errors="ignore") for p in apps_dir.glob("*.desktop")) if apps_dir.is_dir() else []
            _apps_sig_file = udir / ".apps_overlay_sig"
            _new_asig = hashlib.sha256("\n".join(_sig_apps).encode("utf-8")).hexdigest()
            _old_asig = _apps_sig_file.read_text(encoding="utf-8", errors="ignore").strip() if _apps_sig_file.is_file() else ""
            if _new_asig != _old_asig:
                _apps_sig_file.write_text(_new_asig, encoding="utf-8")
                os.chown(_apps_sig_file, 0, gid)
                os.chmod(_apps_sig_file, 0o640)
                subprocess.run(
                    [
                        "setpriv", f"--reuid={uid}", f"--regid={gid}", "--clear-groups",
                        "env", f"HOME={_uh}", f"USER={username}", "LANG=C.UTF-8",
                        f"XDG_RUNTIME_DIR=/run/user/{uid}",
                        f"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{uid}/bus",
                        f"XDG_DATA_DIRS=/run/aula-gpo-ad/xdg/{username}/share:/usr/local/share:/usr/share",
                        f"XDG_CONFIG_DIRS=/run/aula-gpo-ad/xdg/{username}:/etc/xdg",
                        "kbuildsycoca6", "--noincremental",
                    ],
                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8, check=False,
                )
        except Exception:
            pass


# Aplicar fondo de inicio de sesión SDDM (/usr/local/share/backgrounds/sddm-login.jpg) vía API HTTP/HTTPS
sddm_dest = Path("/usr/local/share/backgrounds/sddm-login.jpg")
sddm_default = Path("/usr/local/share/backgrounds/.sddm-login-default.jpg")
if "sddm_login_wallpaper" in rules and rules.get("sddm_login_wallpaper") is not None:
    if bool(rules.get("sddm_login_wallpaper")) and rules.get("sddm_login_wallpaper_path"):
        sddm_wp_local, sddm_hash = download_wallpaper(rules.get("sddm_login_wallpaper_path"), file_prefix="aula-sddm")
        if sddm_wp_local and Path(sddm_wp_local).is_file():
            cur_hash = hashlib.sha256(sddm_dest.read_bytes()).hexdigest() if sddm_dest.is_file() else ""
            if cur_hash != sddm_hash:
                sddm_dest.parent.mkdir(parents=True, exist_ok=True)
                tmp_sd = sddm_dest.parent / f".sddm-login.{os.getpid()}.tmp"
                tmp_sd.write_bytes(Path(sddm_wp_local).read_bytes())
                os.chmod(tmp_sd, 0o644)
                os.replace(tmp_sd, sddm_dest)
                print(f"[GPO-AD] Fondo SDDM actualizado: {rules.get('sddm_login_wallpaper_path')}")
                if cur_uid < 10000:
                    subprocess.run(["systemctl", "restart", "sddm.service"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    elif not bool(rules.get("sddm_login_wallpaper")) and sddm_default.is_file():
        def_bytes = sddm_default.read_bytes()
        if (not sddm_dest.is_file()) or (sddm_dest.read_bytes() != def_bytes):
            tmp_sd = sddm_dest.parent / f".sddm-login.{os.getpid()}.tmp"
            tmp_sd.write_bytes(def_bytes)
            os.chmod(tmp_sd, 0o644)
            os.replace(tmp_sd, sddm_dest)
            print("[GPO-AD] Fondo SDDM restaurado al predeterminado")
            if cur_uid < 10000:
                subprocess.run(["systemctl", "restart", "sddm.service"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

# Aplicar fondo de pantalla de bloqueo global (/etc/xdg/kscreenlockerrc) si está configurado
lock_wp_local = ""
if flag("lockscreen_wallpaper") and rules.get("lockscreen_wallpaper_path"):
    req_lock_wp = rules.get("lockscreen_wallpaper_path")
    lock_wp_local, _ = download_wallpaper(req_lock_wp, file_prefix="aula-lockscreen")
    if lock_wp_local:
        apply_lockscreen_wallpaper(Path("/etc/xdg/kscreenlockerrc"), lock_wp_local, 0, 0)
        print(f"[GPO-AD] Fondo de bloqueo (kscreenlockerrc) aplicado: {lock_wp_local}")

# --- 5. Aplicación por usuario activo ---
if cur_uid >= 1000 and cur_user and cur_user != "sin_sesion":
    try:
        pw = pwd.getpwnam(cur_user)
        uhome = pw.pw_dir or f"/home/{cur_user}"
        ugid = pw.pw_gid
    except KeyError:
        uhome = f"/home/{cur_user}"
        ugid = cur_uid

    print(f"[GPO-AD] Usuario detectado: {cur_user} (UID={cur_uid}) -> home={uhome} (existe={os.path.isdir(uhome)})")
    sync_kde_kiosk_rules(cur_uid, ugid, cur_user, rules)
    if os.path.isdir(uhome):
        if flag("disable_baloo"):
            cfg_dir = os.path.join(uhome, ".config")
            os.makedirs(cfg_dir, exist_ok=True)
            baloo_path = Path(cfg_dir) / "baloofilerc"
            want_baloo = "[Basic Settings]\nIndexing-Enabled=false\n"
            if not baloo_path.is_file() or baloo_path.read_text(encoding="utf-8", errors="ignore") != want_baloo:
                baloo_path.write_text(want_baloo, encoding="utf-8")
                os.chown(baloo_path, cur_uid, ugid)
            subprocess.run(["pkill", "-u", str(cur_uid), "-x", "baloo_file"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)

        if powerdevil_content is not None:
            cfg_dir = os.path.join(uhome, ".config")
            os.makedirs(cfg_dir, exist_ok=True)
            pd_path = Path(cfg_dir) / "powerdevilrc"
            old_pd = pd_path.read_text(encoding="utf-8", errors="ignore") if pd_path.is_file() else ""
            if old_pd != powerdevil_content:
                pd_path.write_text(powerdevil_content, encoding="utf-8")
                os.chown(pd_path, cur_uid, ugid)
                runtime_dir = f"/run/user/{cur_uid}"
                bus_path = f"{runtime_dir}/bus"
                if os.path.exists(bus_path):
                    subprocess.run(
                        [
                            "setpriv", f"--reuid={cur_uid}", f"--regid={ugid}", "--clear-groups",
                            "env", f"USER={cur_user}", f"HOME={uhome}",
                            f"XDG_RUNTIME_DIR={runtime_dir}",
                            f"DBUS_SESSION_BUS_ADDRESS=unix:path={bus_path}",
                            "systemctl", "--user", "try-restart", "plasma-powerdevil.service",
                        ],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=8, check=False,
                    )

        if flag("desktop_wallpaper") and rules.get("desktop_wallpaper_path"):
            req_wp = rules.get("desktop_wallpaper_path")
            print(f"[GPO-AD] Wallpaper solicitado por GPO: {req_wp}")
            wp_local, wp_hash = download_wallpaper(req_wp)
            if wp_local:
                apply_plasma_wallpaper(cur_uid, ugid, cur_user, uhome, wp_local, wp_hash)

        if lock_wp_local:
            apply_lockscreen_wallpaper(Path(uhome) / ".config" / "kscreenlockerrc", lock_wp_local, cur_uid, ugid)

        sr_list = rules.get("shared_resources") or []
        print(f"[GPO-AD] Recursos compartidos recibidos del servidor: {len(sr_list)}")
        sync_shared_resources(cur_uid, ugid, cur_user, uhome, sr_list)
else:
    print(f"[GPO-AD] Sin sesión de usuario >= 1000 activa (user={cur_user}, uid={cur_uid})")

print(f"[GPO-AD] Reglas de navegador aplicadas — Chrome/Chromium: {list(chrome_pol.keys())} | Firefox: {list(ff_pol.keys())}")
PYGPO

    POL_NAME=$(printf '%s' "$GPO_JSON" | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
    print(d.get("policy") or "Sin GPO")
except Exception:
    print("Sin GPO")
' 2>/dev/null || echo "Sin GPO")
else
    ERR_MSG="Sin respuesta de /api/gpo"
fi

NOW_TS=$(date '+%Y-%m-%d %H:%M:%S')
HOST_MAC=""
for dev in /sys/class/net/*; do
    iface=$(basename "$dev")
    [ "$iface" = "lo" ] && continue
    [ -d "$dev/wireless" ] && continue
    [ -e "$dev/device" ] || continue
    if [ -r "$dev/address" ]; then
        cand=$(tr '[:lower:]' '[:upper:]' < "$dev/address" 2>/dev/null || true)
        if [[ "$cand" =~ ^([0-9A-F]{2}:){5}[0-9A-F]{2}$ ]] && [ "$cand" != "00:00:00:00:00:00" ]; then
            HOST_MAC="$cand"
            break
        fi
    fi
done

PAYLOAD=$(python3 -c '
import json, sys
host, user, pol, ver, ts, ok, err, mac = sys.argv[1:9]
print(json.dumps({
    "host": host,
    "user": user,
    "policy": pol,
    "last_user": user,
    "last_mode": pol,
    "version": ver,
    "source": "ad-gpo",
    "timestamp": ts,
    "ok": (ok == "true"),
    "error": err,
    "mac": mac
}))
' "$EQ_NAME" "$CUR_USER" "$POL_NAME" "$AGENTE_VER" "$NOW_TS" "$OK_FLAG" "$ERR_MSG" "$HOST_MAC")

curl "${CURL_OPTS[@]}" -X POST \
    -H "Content-Type: application/json" \
    -d "$PAYLOAD" \
    "${SERVER_URL}/api/inventory" >/dev/null 2>&1 || true

echo "[$EQ_NAME] ✔ GPO AD ($POL_NAME) sincronizada e inventario reportado."
EOF_GPO_SYNC
chmod 0755 /usr/local/bin/aula-gpo-ad-sync.sh

# Asegurar que Plasma y el shell lean /run/aula-gpo-ad/xdg/$USER en XDG_CONFIG_DIRS
install -dm755 /etc/profile.d /etc/xdg/plasma-workspace/env /run/aula-gpo-ad/xdg
cat << 'EOF_AULA_XDG' > /etc/profile.d/aula-gpo-xdg.sh
case ":${XDG_CONFIG_DIRS:-/etc/xdg}:" in
    *":/run/aula-gpo-ad/xdg/$USER:"*) ;;
    *) export XDG_CONFIG_DIRS="/run/aula-gpo-ad/xdg/$USER:${XDG_CONFIG_DIRS:-/etc/xdg}" ;;
esac
case ":${XDG_DATA_DIRS:-/usr/local/share:/usr/share}:" in
    *":/run/aula-gpo-ad/xdg/$USER/share:"*) ;;
    *) export XDG_DATA_DIRS="/run/aula-gpo-ad/xdg/$USER/share:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}" ;;
esac
EOF_AULA_XDG
chmod 0644 /etc/profile.d/aula-gpo-xdg.sh
cp -f /etc/profile.d/aula-gpo-xdg.sh /etc/xdg/plasma-workspace/env/aula-gpo-xdg.sh
chmod 0644 /etc/xdg/plasma-workspace/env/aula-gpo-xdg.sh

# Lanzador genérico de scripts de inicio de sesión GPO (prioridad mínima CPU/disco, muere al cerrar sesión)
install -dm755 /etc/xdg/autostart
cat << 'EOF_LOGON_RUNNER' > /usr/local/bin/aula-gpo-logon-runner.sh
#!/usr/bin/env bash
[ "$(id -u)" -ge 1000 ] || exit 0
DIR="/run/aula-gpo-ad/xdg/${USER}/logon-scripts"
[ -d "$DIR" ] || exit 0
shopt -s nullglob
SCRIPTS=("$DIR"/*.sh)
[ "${#SCRIPTS[@]}" -gt 0 ] || exit 0
PRE=()
command -v nice >/dev/null 2>&1 && PRE+=(nice -n 19)
command -v ionice >/dev/null 2>&1 && PRE+=(ionice -c 3)
for s in "${SCRIPTS[@]}"; do
    [ -f "$s" ] && [ -r "$s" ] || continue
    "${PRE[@]}" /bin/bash "$s" >/dev/null 2>&1 &
done
wait
EOF_LOGON_RUNNER
chmod 0755 /usr/local/bin/aula-gpo-logon-runner.sh

cat << 'EOF_LOGON_DESKTOP' > /etc/xdg/autostart/aula-gpo-logon.desktop
[Desktop Entry]
Type=Application
Name=Aula GPO Logon Scripts
Exec=/usr/local/bin/aula-gpo-logon-runner.sh
NoDisplay=true
X-KDE-autostart-phase=2
EOF_LOGON_DESKTOP
chmod 0644 /etc/xdg/autostart/aula-gpo-logon.desktop

# Wrappers no destructivos y reversibles por perfil para Discover y Preferencias del Sistema
# (bloquean ejecución real incluso desde Favoritos cacheados sin afectar a Docentes ni borrar paquetes)
cat << 'EOF_WRAP_DISC' > /usr/local/bin/plasma-discover
#!/usr/bin/env bash
if [ "$(id -u)" -ge 1000 ] && [ -f "/run/aula-gpo-ad/xdg/${USER}/share/applications/org.kde.discover.desktop" ]; then
    exit 0
fi
exec /usr/bin/plasma-discover "$@"
EOF_WRAP_DISC
chmod 0755 /usr/local/bin/plasma-discover

cat << 'EOF_WRAP_SS' > /usr/local/bin/systemsettings
#!/usr/bin/env bash
if [ "$(id -u)" -ge 1000 ] && [ -f "/run/aula-gpo-ad/xdg/${USER}/share/applications/systemsettings.desktop" ]; then
    exit 0
fi
exec /usr/bin/systemsettings "$@"
EOF_WRAP_SS
chmod 0755 /usr/local/bin/systemsettings

# Gancho PAM rápido en SDDM para aplicar Kiosk antes de arrancar Plasma
cat << 'EOF_PAM_AD' > /etc/pam.d/aula-gpo-ad
session    optional   pam_exec.so seteuid /usr/local/bin/aula-gpo-ad-sync.sh --pam
EOF_PAM_AD
chmod 0644 /etc/pam.d/aula-gpo-ad
if [ ! -f /etc/pam.d/sddm ] && [ -f /usr/lib/pam.d/sddm ]; then
    install -m 0644 -o root -g root /usr/lib/pam.d/sddm /etc/pam.d/sddm
fi
if [ -f /etc/pam.d/sddm ] && ! grep -qE '^[[:space:]]*session[[:space:]]+include[[:space:]]+aula-gpo-ad' /etc/pam.d/sddm; then
    echo "session include aula-gpo-ad" >> /etc/pam.d/sddm
fi

cat << 'EOF_GPO_SVC' > /etc/systemd/system/aula-gpo-ad.service
[Unit]
Description=Sincronización periódica de políticas GPO AD (wallpaper, recursos SMB/NFS e inventario)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/aula-gpo-ad-sync.sh
EOF_GPO_SVC

cat << 'EOF_GPO_TMR' > /etc/systemd/system/aula-gpo-ad.timer
[Unit]
Description=Temporizador de sincronización GPO AD (arranque, login vía PAM y refresco cada 3 min)

[Timer]
OnBootSec=10s
OnUnitActiveSec=3min
AccuracySec=15s
RandomizedDelaySec=20s

[Install]
WantedBy=timers.target
EOF_GPO_TMR

# Asegurar filtro SSSD de estación permitida (userWorkstations) en equipos ya unidos al dominio
if [ -f /etc/sssd/sssd.conf ] && grep -qE '^[[:space:]]*access_provider[[:space:]]*=[[:space:]]*ad' /etc/sssd/sssd.conf && ! grep -qE '^[[:space:]]*ad_access_filter[[:space:]]*=' /etc/sssd/sssd.conf; then
    EQ_NETBIOS=$(printf '%s' "$EQ_NAME" | cut -d. -f1 | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9_-')
    if [ -n "$EQ_NETBIOS" ]; then
        cp -n /etc/sssd/sssd.conf /etc/sssd/sssd.conf.pre-workstation-filter 2>/dev/null || true
        sed -i -E "/^[[:space:]]*access_provider[[:space:]]*=[[:space:]]*ad/a ad_access_filter = (|(!(userWorkstations=*))(userWorkstations=${EQ_NETBIOS})(userWorkstations=*,${EQ_NETBIOS})(userWorkstations=${EQ_NETBIOS},*)(userWorkstations=*,${EQ_NETBIOS},*))" /etc/sssd/sssd.conf
        chmod 0600 /etc/sssd/sssd.conf
        aula_selinux_relabel /etc/sssd/sssd.conf
        systemctl restart sssd >/dev/null 2>&1 || true
        echo "[$EQ_NAME] Filtro SSSD userWorkstations activado para ${EQ_NETBIOS}."
    fi
fi

aula_selinux_relabel /usr/local/bin/aula-gpo-ad-sync.sh /usr/local/bin/plasma-discover /usr/local/bin/systemsettings /etc/pam.d/aula-gpo-ad /etc/pam.d/sddm /etc/systemd/system/aula-gpo-ad.service /etc/systemd/system/aula-gpo-ad.timer /etc/xdg/plasma-workspace/env/aula-gpo-xdg.sh
systemctl daemon-reload
systemctl enable --now aula-gpo-ad.timer
/usr/local/bin/aula-gpo-ad-sync.sh
GPOADSCRIPT
}
