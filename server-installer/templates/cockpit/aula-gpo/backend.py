#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import base64, configparser, json, os, re, socket, subprocess, sys, time, unicodedata

AULA_CONF = "/opt/aula-libre/aula.conf"


def _load_aula_conf():
    cfg = {}
    if os.path.isfile(AULA_CONF):
        try:
            with open(AULA_CONF, "r", encoding="utf-8") as fh:
                for line in fh:
                    line = line.strip()
                    if line and not line.startswith("#") and "=" in line:
                        k, v = line.split("=", 1)
                        cfg[k.strip()] = v.strip().strip('"').strip("'")
        except Exception:
            pass
    return cfg


_CFG = _load_aula_conf()
_FQDN = socket.getfqdn()
_DEFAULT_DOMAIN = _FQDN.split(".", 1)[1].lower() if "." in _FQDN else "ad.colegio.lan"
DOMAIN = (_CFG.get("DOMAIN") or _DEFAULT_DOMAIN).strip().lower()
DC_HOSTNAME = (_CFG.get("DC_HOSTNAME") or socket.gethostname().split(".")[0]).strip().lower()
DC_FQDN = f"{DC_HOSTNAME}.{DOMAIN}"

SAM_LDB = "/var/lib/samba/private/sam.ldb"
BASE_DIR = f"/var/lib/samba/sysvol/{DOMAIN}/linux-policies"
POLICIES_DIR = f"{BASE_DIR}/policies"
LINKS_FILE = f"{BASE_DIR}/links.json"
INVENTORY_DIR = "/var/lib/aula-libre/inventory"
SMB_CONF = "/etc/samba/smb.conf"
NFS_EXPORTS = "/etc/exports"
NFS_EXPORTS_DIR = "/etc/exports.d"
WALLPAPER_DIR = "/srv/samba/wallpaper"

SKIP_SMB_SHARES = {
    "global", "netlogon", "sysvol", "profiles",
    "printers", "print$", "ipc$", "aula-inventory", "wallpaper"
}
WALLPAPER_EXTS = {".jpg", ".jpeg", ".png", ".webp"}

SYS_USERS = {"administrator", "guest", "krbtgt"}
SYS_GROUPS = {
    "domain users", "domain admins", "domain guests", "domain computers",
    "domain controllers", "enterprise admins", "schema admins",
    "group policy creator owners", "cert publishers", "ras and ias servers",
    "denied rodc password replication group", "allowed rodc password replication group",
    "enterprise read-only domain controllers", "read-only domain controllers",
    "dnsadmins", "dnsupdateproxy", "protected users"
}

def slugify(text):
    s = re.sub(r"[^a-zA-Z0-9_-]+", "-", text.strip().lower()).strip("-")
    return s or f"gpo-{int(time.time())}"

def sysvol_reset():
    subprocess.run(["samba-tool", "ntacl", "sysvolreset"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def ldb_query(ldap_filter, attrs):
    res = subprocess.run(["ldbsearch", "-H", SAM_LDB, ldap_filter] + attrs, capture_output=True, text=True)
    records, cur = [], {}
    for line in res.stdout.splitlines():
        if line.startswith("#") or line.startswith("ref:"):
            continue
        if not line.strip():
            if cur:
                records.append(cur)
                cur = {}
            continue
        if ":" in line and not line.startswith(" "):
            k, v = line.split(":", 1)
            cur.setdefault(k.strip(), []).append(v.strip())
    if cur:
        records.append(cur)
    return records

def read_links():
    if os.path.exists(LINKS_FILE):
        try:
            with open(LINKS_FILE) as f:
                return json.load(f)
        except Exception:
            pass
    return []

def write_json_atomic(path, payload):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp_path = f"{path}.{os.getpid()}.tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2, ensure_ascii=False)
    os.replace(tmp_path, path)

def write_links(links):
    write_json_atomic(LINKS_FILE, links)

def list_gpos():
    gpos = []
    os.makedirs(POLICIES_DIR, exist_ok=True)
    for fname in sorted(os.listdir(POLICIES_DIR)):
        if fname.endswith(".json"):
            try:
                with open(os.path.join(POLICIES_DIR, fname)) as f:
                    d = json.load(f)
                gpos.append({
                    "id": fname[:-5],
                    "name": d.get("name", fname[:-5]),
                    "scope": d.get("scope", "user"),
                    "rules": d.get("rules", {})
                })
            except Exception:
                pass
    return gpos

def discover_wallpapers():
    imgs = []
    if os.path.isdir(WALLPAPER_DIR):
        for fn in sorted(os.listdir(WALLPAPER_DIR)):
            full = os.path.join(WALLPAPER_DIR, fn)
            if os.path.isfile(full) and os.path.splitext(fn)[1].lower() in WALLPAPER_EXTS:
                imgs.append(fn)
    return imgs


MAX_WALLPAPER_BYTES = 12 * 1024 * 1024


def _sanitize_wallpaper_name(raw_name):
    base = os.path.basename(str(raw_name or "").strip())
    stem, ext = os.path.splitext(base)
    ext = ext.lower()
    if ext not in WALLPAPER_EXTS:
        return ""
    norm = unicodedata.normalize("NFKD", stem)
    ascii_stem = "".join(ch for ch in norm if not unicodedata.combining(ch))
    clean_stem = re.sub(r"[^A-Za-z0-9._-]+", "-", ascii_stem).strip(".-_")
    if not clean_stem:
        clean_stem = f"fondo-{int(time.time())}"
    return f"{clean_stem[:64]}{ext}"


def _valid_image_magic(blob, ext):
    if not blob or len(blob) < 12:
        return False
    if ext in (".jpg", ".jpeg"):
        return blob.startswith(b"\xff\xd8\xff")
    if ext == ".png":
        return blob.startswith(b"\x89PNG\r\n\x1a\n")
    if ext == ".webp":
        return blob[:4] == b"RIFF" and blob[8:12] == b"WEBP"
    return False


def upload_wallpaper():
    try:
        raw_in = sys.stdin.read()
        data = json.loads(raw_in or "{}")
        filename = _sanitize_wallpaper_name(data.get("filename"))
        if not filename:
            print(json.dumps({"ok": False, "error": "Formato no admitido. Usa imágenes .jpg, .jpeg, .png o .webp."}), flush=True)
            return
        b64 = str(data.get("data_b64") or "").strip()
        if not b64:
            print(json.dumps({"ok": False, "error": "No se recibieron datos de la imagen."}), flush=True)
            return
        blob = base64.b64decode(b64, validate=True)
        if len(blob) > MAX_WALLPAPER_BYTES:
            print(json.dumps({"ok": False, "error": "La imagen supera el límite de 12 MB."}), flush=True)
            return
        ext = os.path.splitext(filename)[1].lower()
        if not _valid_image_magic(blob, ext):
            print(json.dumps({"ok": False, "error": "El archivo no es una imagen JPG, PNG o WebP válida."}), flush=True)
            return
        os.makedirs(WALLPAPER_DIR, mode=0o755, exist_ok=True)
        dest = os.path.join(WALLPAPER_DIR, filename)
        tmp = os.path.join(WALLPAPER_DIR, f".{filename}.{os.getpid()}.tmp")
        with open(tmp, "wb") as fh:
            fh.write(blob)
        os.chmod(tmp, 0o644)
        os.replace(tmp, dest)
        print(json.dumps({
            "ok": True,
            "filename": filename,
            "size": len(blob),
            "wallpapers": discover_wallpapers(),
        }, ensure_ascii=False), flush=True)
    except Exception as exc:
        print(json.dumps({"ok": False, "error": f"Error subiendo imagen: {exc}"}, ensure_ascii=False), flush=True)


def _parse_bool(val, default=False):
    if val is None:
        return default
    v = str(val).strip().lower()
    if v in ("yes", "true", "1", "on"):
        return True
    if v in ("no", "false", "0", "off"):
        return False
    return default


def discover_smb_shares():
    shares = []
    if not os.path.isfile(SMB_CONF):
        return shares
    cp = configparser.RawConfigParser(interpolation=None, strict=False)
    try:
        with open(SMB_CONF, "r", encoding="utf-8", errors="replace") as fh:
            cp.read_file(fh)
    except Exception:
        return shares

    for sec in cp.sections():
        if sec.strip().lower() in SKIP_SMB_SHARES:
            continue
        sec_path = cp.get(sec, "path", fallback="").strip()
        if not sec_path:
            continue
        read_only = None
        if cp.has_option(sec, "read only"):
            read_only = _parse_bool(cp.get(sec, "read only"), True)
        elif cp.has_option(sec, "writable"):
            read_only = not _parse_bool(cp.get(sec, "writable"), False)
        elif cp.has_option(sec, "writeable"):
            read_only = not _parse_bool(cp.get(sec, "writeable"), False)
        else:
            read_only = True

        shares.append({
            "protocol": "smb",
            "name": sec.strip(),
            "source": f"//{DC_FQDN}/{sec.strip()}",
            "path": sec_path,
            "server_mode": "ro" if read_only else "rw",
            "comment": cp.get(sec, "comment", fallback="").strip(),
            "valid_users": cp.get(sec, "valid users", fallback="").strip(),
        })
    return shares


def _parse_nfs_file(fpath):
    found = []
    try:
        with open(fpath, "r", encoding="utf-8", errors="replace") as fh:
            lines = fh.readlines()
    except Exception:
        return found

    for raw_line in lines:
        line = raw_line.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split()
        if not parts:
            continue
        exp_path = parts[0].strip('"')
        if not exp_path.startswith("/"):
            continue
        opts_blob = " ".join(parts[1:])
        mode = "rw" if re.search(r"\b(rw)\b", opts_blob) else "ro"
        name = os.path.basename(exp_path.rstrip("/")) or "nfs-share"
        found.append({
            "protocol": "nfs",
            "name": name,
            "source": f"{DC_FQDN}:{exp_path}",
            "path": exp_path,
            "server_mode": mode,
            "comment": "Recurso exportado por NFS",
            "valid_users": "",
        })
    return found


def discover_nfs_shares():
    shares = []
    if os.path.isfile(NFS_EXPORTS):
        shares.extend(_parse_nfs_file(NFS_EXPORTS))
    if os.path.isdir(NFS_EXPORTS_DIR):
        for fn in sorted(os.listdir(NFS_EXPORTS_DIR)):
            if fn.endswith(".exports"):
                shares.extend(_parse_nfs_file(os.path.join(NFS_EXPORTS_DIR, fn)))
    return shares


def discover_shares():
    return discover_smb_shares() + discover_nfs_shares()


def _sanitize_shared_resources(raw_list):
    if not isinstance(raw_list, list):
        return []
    cleaned = []
    seen = set()
    for item in raw_list:
        if not isinstance(item, dict):
            continue
        proto = str(item.get("protocol") or "smb").strip().lower()
        if proto not in ("smb", "nfs"):
            continue
        source = str(item.get("source") or "").strip()
        if not source or any(c in source for c in ("\n", "\r", "\x00", ";", "`", "$")):
            continue
        if proto == "smb" and not source.startswith("//"):
            continue
        if proto == "nfs" and ":" not in source:
            continue
        raw_name = str(item.get("name") or "").strip()
        if not raw_name:
            raw_name = source.rstrip("/").split("/")[-1]
        name = re.sub(r"[^A-Za-z0-9._ -]", "", raw_name).strip().lstrip(".")
        if not name:
            continue
        mode = str(item.get("mode") or "ro").strip().lower()
        if mode not in ("ro", "rw"):
            mode = "ro"
        key = (proto, source.lower())
        if key in seen:
            continue
        seen.add(key)
        cleaned.append({
            "protocol": proto,
            "name": name[:64],
            "source": source,
            "mode": mode,
            "enabled": bool(item.get("enabled", True)),
        })
    return cleaned


def read_inventory():
    items = []
    if not os.path.isdir(INVENTORY_DIR):
        return items
    for fname in sorted(os.listdir(INVENTORY_DIR)):
        if fname.endswith(".json"):
            fpath = os.path.join(INVENTORY_DIR, fname)
            try:
                with open(fpath, "r", encoding="utf-8") as fh:
                    data = json.load(fh)
                if isinstance(data, dict):
                    data.setdefault("host", fname[:-5])
                    items.append(data)
            except Exception:
                items.append({"host": fname[:-5], "ok": False, "error": "JSON inválido"})
    return items

DEFAULT_GPOS = {
    "01-optimizacion-hardware": {
        "name": "01 - Optimización y Energía del Aula (Máquinas)",
        "scope": "machine",
        "rules": {
            "disable_tty": True,
            "disable_baloo": True,
            "kwin_low_effects": True,
            "disable_faillock": True,
            "disable_sleep": True,
            "screen_off_minutes": 15,
            "sddm_login_wallpaper": True,
            "sddm_login_wallpaper_path": "sddm-login.jpg"
        }
    },
    "02-escritorio-seguro-estudiantes": {
        "name": "02 - Escritorio Seguro Estudiantes",
        "scope": "user",
        "rules": {
            "kiosk_unlocked_desktop": True,
            "kiosk_configure_locked": True,
            "kiosk_config_desktop": True,
            "kiosk_menuedit": True,
            "kiosk_movable_toolbars": True,
            "kiosk_editable_toolbars": True,
            "kiosk_config_toolbars": True,
            "kiosk_config_keybinding": True,
            "kiosk_show_menubar": True,
            "kiosk_lock_screen": True,
            "screen_lock_autolock": False,
            "kiosk_user_switching": True,
            "kiosk_start_new_session": True,
            "disable_chvt": True,
            "block_systemsettings": True,
            "kcm_networkmanagement": True,
            "kcm_kscreen": True,
            "kcm_powerdevil": True,
            "kcm_users": True,
            "kcm_autostart": True,
            "disable_discover": True,
            "block_incognito": True,
            "block_add_person": True,
            "safe_search": True,
            "disable_doh": True,
            "block_extensions": True
        }
    },
    "03-perfil-docentes": {
        "name": "03 - Perfil Docentes (Sin Restricciones)",
        "scope": "user",
        "rules": {
            "kiosk_unlocked_desktop": False,
            "kiosk_configure_locked": False,
            "kiosk_config_desktop": False,
            "kiosk_menuedit": False,
            "kiosk_movable_toolbars": False,
            "kiosk_editable_toolbars": False,
            "kiosk_config_toolbars": False,
            "kiosk_config_keybinding": False,
            "kiosk_show_menubar": False,
            "kiosk_run_command": False,
            "kiosk_shell_access": False,
            "block_terminal_apps": False,
            "kiosk_lock_screen": False,
            "kiosk_user_switching": False,
            "kiosk_start_new_session": False,
            "disable_chvt": False,
            "clean_downloads_on_login": False,
            "block_systemsettings": False,
            "kcm_networkmanagement": False,
            "kcm_kscreen": False,
            "kcm_powerdevil": False,
            "kcm_users": False,
            "kcm_keys": False,
            "kcm_autostart": False,
            "disable_discover": False,
            "block_incognito": False,
            "block_devtools": False,
            "block_add_person": False,
            "safe_search": False,
            "disable_doh": False,
            "block_extensions": False,
            "browser_url_blocklist": False
        }
    }
}

def seed_defaults(force=False):
    os.makedirs(POLICIES_DIR, exist_ok=True)
    existing = [f for f in os.listdir(POLICIES_DIR) if f.endswith(".json")]
    if existing and not force:
        return
    if force:
        for f in existing:
            os.remove(os.path.join(POLICIES_DIR, f))
    for gid, obj in DEFAULT_GPOS.items():
        with open(os.path.join(POLICIES_DIR, f"{gid}.json"), "w", encoding="utf-8") as fh:
            json.dump(obj, fh, indent=2)

    ous = {r.get("ou", [""])[0].lower(): r.get("ou", [""])[0]
           for r in ldb_query("(objectClass=organizationalUnit)", ["ou"]) if r.get("ou")}
    new_links = []
    ts = int(time.time() * 1000)

    for cand in ("computadores_laboratorio", "laboratorio"):
        if cand in ous:
            new_links.append({
                "id": f"lnk-{ts+1}", "target_type": "ou", "target_id": cand,
                "target_label": f"OU: {ous[cand]}", "gpo_id": "01-optimizacion-hardware", "enabled": True
            })
            break
    for idx, cand in enumerate(("grupos", "estudiantes"), start=2):
        if cand in ous:
            new_links.append({
                "id": f"lnk-{ts+idx}", "target_type": "ou", "target_id": cand,
                "target_label": f"OU: {ous[cand]}", "gpo_id": "02-escritorio-seguro-estudiantes", "enabled": True
            })
    if "docentes" in ous:
        new_links.append({
            "id": f"lnk-{ts+10}", "target_type": "ou", "target_id": "docentes",
            "target_label": f"OU: {ous['docentes']}", "gpo_id": "03-perfil-docentes", "enabled": True
        })

    write_links(new_links)
    sysvol_reset()

def get_state():
    seed_defaults(False)
    ous = []
    for r in ldb_query("(objectClass=organizationalUnit)", ["ou", "distinguishedName"]):
        name = r.get("ou", [""])[0]
        dn = r.get("distinguishedName", [""])[0]
        if name and name != "Domain Controllers":
            ous.append({"id": name.lower(), "label": f"OU: {name} ({dn.split(',DC=')[0]})"})

    groups = []
    for r in ldb_query("(objectClass=group)", ["cn", "distinguishedName"]):
        cn = r.get("cn", [""])[0]
        dn = r.get("distinguishedName", [""])[0]
        if cn and "CN=Builtin" not in dn and cn.lower() not in SYS_GROUPS:
            groups.append({"id": cn.lower(), "label": f"Grupo / Curso: {cn}"})

    users = []
    for r in ldb_query("(&(objectClass=user)(!(objectClass=computer)))", ["sAMAccountName"]):
        sam = r.get("sAMAccountName", [""])[0]
        if sam and not sam.endswith("$") and not sam.lower().startswith("dns-") and sam.lower() not in SYS_USERS:
            users.append({"id": sam.lower(), "label": f"Usuario: {sam}"})

    print(json.dumps({
        "ok": True,
        "domain": DOMAIN,
        "dc_fqdn": DC_FQDN,
        "gpos": list_gpos(),
        "links": read_links(),
        "inventory": read_inventory(),
        "shares": discover_shares(),
        "wallpapers": discover_wallpapers(),
        "tree": {
            "ou": sorted(ous, key=lambda x: x["label"]),
            "group": sorted(groups, key=lambda x: x["id"]),
            "user": sorted(users, key=lambda x: x["id"])
        }
    }))

def _sanitize_logon_scripts(raw_list):
    clean = []
    seen = set()
    if not isinstance(raw_list, list):
        return clean
    for item in raw_list[:20]:
        if not isinstance(item, dict):
            continue
        raw_name = str(item.get("name") or "").strip()
        name = re.sub(r"[^A-Za-z0-9._-]+", "_", raw_name).strip("._-")[:48]
        code = str(item.get("code") or "").replace("\r\n", "\n").replace("\r", "\n").rstrip()
        raw_state = str(item.get("state") or "").strip().lower()
        if raw_state in ("enabled", "disabled", "unset"):
            state = raw_state
        else:
            state = "enabled" if bool(item.get("enabled", True)) else "disabled"
        if not name:
            continue
        if state == "enabled" and not code:
            continue
        key = name.lower()
        if key in seen:
            continue
        seen.add(key)
        clean.append({
            "name": name,
            "code": code[:32768],
            "state": state,
            "enabled": state == "enabled",
        })
    return clean


def save_gpo(payload_str):
    data = json.loads(payload_str)
    gpo_id = slugify(data.get("id") or data["name"])
    clean_rules = {}
    for k, v in data.get("rules", {}).items():
        if v is None:
            continue
        if k == "shared_resources":
            sr = _sanitize_shared_resources(v)
            if sr:
                clean_rules[k] = sr
        elif k == "logon_scripts":
            ls = _sanitize_logon_scripts(v)
            if ls:
                clean_rules[k] = ls
        elif k == "faillock_deny":
            try:
                clean_rules[k] = max(1, min(50, int(v)))
            except (TypeError, ValueError):
                pass
        elif k == "faillock_unlock_time":
            try:
                clean_rules[k] = max(0, min(86400, int(v)))
            except (TypeError, ValueError):
                pass
        elif k == "screen_off_minutes":
            try:
                clean_rules[k] = max(0, min(480, int(v)))
            except (TypeError, ValueError):
                pass
        elif k == "screen_lock_timeout_minutes":
            try:
                clean_rules[k] = max(1, min(480, int(v)))
            except (TypeError, ValueError):
                pass
        elif k == "scheduled_shutdown_time":
            m = re.match(r"^([01]?\d|2[0-3]):([0-5]\d)$", str(v or "").strip())
            if m:
                clean_rules[k] = f"{int(m.group(1)):02d}:{m.group(2)}"
        elif k == "browser_homepage_url":
            u = str(v or "").strip()
            if u and not any(ch in u for ch in (" ", "\t", "\r", "\n")):
                if not u.startswith(("http://", "https://")) and "." in u:
                    u = f"https://{u}"
                clean_rules[k] = u
        elif isinstance(v, str):
            v_clean = v.strip()
            if v_clean:
                clean_rules[k] = v_clean
        else:
            clean_rules[k] = v
    obj = {
        "name": data["name"].strip(),
        "scope": data.get("scope", "user"),
        "rules": clean_rules
    }
    os.makedirs(POLICIES_DIR, exist_ok=True)
    write_json_atomic(os.path.join(POLICIES_DIR, f"{gpo_id}.json"), obj)
    # sysvol_reset omitido en save_gpo para evitar bloqueo
    print(json.dumps({"ok": True, "id": gpo_id}))

def delete_gpo(gpo_id):
    gpo_id = slugify(gpo_id)
    path = os.path.join(POLICIES_DIR, f"{gpo_id}.json")
    if os.path.exists(path):
        os.remove(path)
    links = [l for l in read_links() if l.get("gpo_id") != gpo_id]
    write_links(links)
    sysvol_reset()
    print(json.dumps({"ok": True}))

def add_link(payload_str):
    data = json.loads(payload_str)
    links = read_links()
    links.append({
        "id": f"lnk-{int(time.time()*1000)}",
        "target_type": data["target_type"],
        "target_id": data["target_id"],
        "target_label": data["target_label"],
        "gpo_id": data["gpo_id"],
        "enabled": True
    })
    write_links(links)
    sysvol_reset()
    print(json.dumps({"ok": True}))

def toggle_link(link_id):
    links = read_links()
    for l in links:
        if l["id"] == link_id:
            l["enabled"] = not l.get("enabled", True)
    write_links(links)
    sysvol_reset()
    print(json.dumps({"ok": True}))

def remove_link(link_id):
    links = [l for l in read_links() if l["id"] != link_id]
    write_links(links)
    sysvol_reset()
    print(json.dumps({"ok": True}))

if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "state"
    if cmd == "state":
        get_state()
    elif cmd == "save_gpo":
        save_gpo(sys.argv[2])
    elif cmd == "delete_gpo":
        delete_gpo(sys.argv[2])
    elif cmd == "add_link":
        add_link(sys.argv[2])
    elif cmd == "toggle_link":
        toggle_link(sys.argv[2])
    elif cmd == "remove_link":
        remove_link(sys.argv[2])
    elif cmd == "seed_defaults":
        seed_defaults(True)
        print(json.dumps({"ok": True}))
    elif cmd == "upload_wallpaper":
        upload_wallpaper()
