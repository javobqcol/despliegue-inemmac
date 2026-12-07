#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import hmac
import json
import os
import re
import socket
import subprocess
import threading
import time
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

BASE_DIR = "/opt/aula-libre"
CONF_FILE = f"{BASE_DIR}/aula.conf"
PROFILES_FILE = f"{BASE_DIR}/policies/profiles.json"
STATE_FILE = f"{BASE_DIR}/data/state.json"
MACS_FILE = f"{BASE_DIR}/data/macs.json"
SCREENS_DIR = f"{BASE_DIR}/data/screens"
TOKEN_FILE = "/etc/aula-vigia/token"
DHCP_LEASES_FILE = "/var/lib/dhcp/dhcpd.leases"
MAC_RE = re.compile(r"^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$")

INVENTORY_DIR = "/var/lib/aula-libre/inventory"
WALLPAPER_DIR = "/srv/samba/wallpaper"
BACKUP_DIR = os.environ.get("AULA_BACKUP_DIR", "/srv/samba/backups")
WALLPAPER_MIME = {
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".png": "image/png",
    ".webp": "image/webp",
}
MAX_UPLOAD_BYTES = 5 * 1024 * 1024
MAX_BACKUP_BYTES = 100 * 1024 * 1024

STATE_LOCK = threading.RLock()
BACKUP_LOCK = threading.Lock()
_GROUPS_CACHE: dict[str, tuple[float, set[str]]] = {}
_GROUPS_CACHE_TTL = 60.0


def _gpo_base_dir(cfg: dict) -> str:
    domain = (cfg.get("DOMAIN") or "").strip().lower()
    if not domain:
        fqdn = socket.getfqdn()
        domain = fqdn.split(".", 1)[1].lower() if "." in fqdn else "ad.colegio.lan"
    return f"/var/lib/samba/sysvol/{domain}/linux-policies"


def _write_json_atomic(path: str, data, mode: int = 0o644) -> None:
    parent = os.path.dirname(path) or "."
    os.makedirs(parent, exist_ok=True)
    tmp_path = os.path.join(parent, f".{os.path.basename(path)}.{threading.get_ident()}.tmp")
    with open(tmp_path, "w", encoding="utf-8") as fh:
        json.dump(data, fh, indent=2, ensure_ascii=False)
    os.chmod(tmp_path, mode)
    os.replace(tmp_path, path)


def _write_bytes_atomic(path: str, raw: bytes, mode: int = 0o644) -> None:
    parent = os.path.dirname(path) or "."
    os.makedirs(parent, exist_ok=True)
    tmp_path = os.path.join(parent, f".{os.path.basename(path)}.{threading.get_ident()}.tmp")
    with open(tmp_path, "wb") as fh:
        fh.write(raw)
    os.chmod(tmp_path, mode)
    os.replace(tmp_path, path)


def _load_server_token() -> str:
    if os.path.isfile(TOKEN_FILE):
        try:
            with open(TOKEN_FILE, "r", encoding="utf-8") as fh:
                return fh.read().strip()
        except Exception:
            return ""
    return ""


def _sanitize_host(raw_host: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9._-]", "", str(raw_host or "").strip()).lstrip(".")
    return (cleaned.upper()[:64] or "UNKNOWN")


def _normalize_mac(raw_mac: str) -> str:
    val = str(raw_mac or "").strip().replace("-", ":").upper()
    if MAC_RE.match(val) and val != "00:00:00:00:00:00":
        return val
    return ""


def _arp_mac_for_ip(ip_addr: str) -> str:
    ip_clean = str(ip_addr or "").replace("::ffff:", "").strip()
    if not ip_clean or ip_clean in ("127.0.0.1", "::1"):
        return ""
    try:
        with open("/proc/net/arp", "r", encoding="utf-8") as fh:
            next(fh, None)
            for line in fh:
                parts = line.split()
                if len(parts) >= 4 and parts[0] == ip_clean:
                    mac = _normalize_mac(parts[3])
                    if mac:
                        return mac
    except Exception:
        pass
    return ""


def load_macs() -> dict[str, str]:
    macs: dict[str, str] = {}
    with STATE_LOCK:
        if os.path.isfile(MACS_FILE):
            try:
                with open(MACS_FILE, "r", encoding="utf-8") as fh:
                    raw = json.load(fh)
                if isinstance(raw, dict):
                    for k, v in raw.items():
                        m = _normalize_mac(v)
                        if m:
                            macs[_sanitize_host(k)] = m
            except Exception:
                pass
    # Complementar con dhcpd.leases (si existe) sin sobreescribir MACs ya registradas
    if os.path.isfile(DHCP_LEASES_FILE):
        try:
            cur_mac = ""
            cur_host = ""
            with open(DHCP_LEASES_FILE, "r", encoding="utf-8", errors="ignore") as fh:
                for line in fh:
                    s = line.strip()
                    if s.startswith("lease "):
                        cur_mac = ""
                        cur_host = ""
                    elif s.startswith("hardware ethernet "):
                        cur_mac = _normalize_mac(s.split()[2].rstrip(";"))
                    elif s.startswith("client-hostname "):
                        cur_host = _sanitize_host(s.split(" ", 1)[1].strip().strip('";'))
                    elif s == "}":
                        if cur_host and cur_mac and cur_host not in macs:
                            macs[cur_host] = cur_mac
                        cur_mac = ""
                        cur_host = ""
        except Exception:
            pass
    return macs


def record_host_mac(host: str, raw_mac: str) -> str:
    h = _sanitize_host(host)
    mac = _normalize_mac(raw_mac)
    if h == "UNKNOWN" or not mac:
        return ""
    with STATE_LOCK:
        cur: dict[str, str] = {}
        if os.path.isfile(MACS_FILE):
            try:
                with open(MACS_FILE, "r", encoding="utf-8") as fh:
                    loaded = json.load(fh)
                if isinstance(loaded, dict):
                    cur = loaded
            except Exception:
                cur = {}
        if cur.get(h) != mac:
            cur[h] = mac
            _write_json_atomic(MACS_FILE, cur, mode=0o644)
    return mac


def send_wol_packet(mac_str: str, server_ip: str = "") -> bool:
    mac = _normalize_mac(mac_str)
    if not mac:
        return False
    payload = b"\xff" * 6 + bytes.fromhex(mac.replace(":", "")) * 16
    targets = ["255.255.255.255"]
    if server_ip and server_ip.count(".") == 3:
        parts = server_ip.split(".")
        bcast = f"{parts[0]}.{parts[1]}.{parts[2]}.255"
        if bcast not in targets:
            targets.append(bcast)
    sent_any = False
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        for dst in targets:
            for port in (9, 7):
                try:
                    sock.sendto(payload, (dst, port))
                    sent_any = True
                except OSError:
                    pass
    return sent_any


def _load_gpo_rules_for(host: str, user: str, cfg: dict | None = None) -> dict:
    cfg = cfg or {}
    gpo_base = _gpo_base_dir(cfg)
    pol_dir = os.path.join(gpo_base, "policies")
    links_path = os.path.join(gpo_base, "links.json")
    policies = {}
    if os.path.isdir(pol_dir):
        for fn in sorted(os.listdir(pol_dir)):
            if fn.endswith(".json"):
                try:
                    with open(os.path.join(pol_dir, fn), encoding="utf-8") as f:
                        d = json.load(f)
                    policies[fn[:-5]] = d
                except Exception:
                    pass
    links = []
    if os.path.isfile(links_path):
        try:
            with open(links_path, encoding="utf-8") as f:
                links = json.load(f)
        except Exception:
            links = []

    user_clean = (user or "").split("\\")[-1].split("@")[0].lower()
    host_clean = (host or "").split(".")[0].lower()
    domain_cfg = (cfg.get("DOMAIN") or "").strip().lower()
    default_wg = domain_cfg.split(".")[0].upper() if domain_cfg else "AULA"
    workgroup = (cfg.get("WORKGROUP") or default_wg).strip().upper()
    host_prefix = (cfg.get("HOST_PREFIX") or "LAB-").strip().lower()
    exempt_norm = (cfg.get("EXEMPT_GROUP") or "Docentes").strip().lower()
    admin_user = (cfg.get("ADMIN_USER") or "").strip().lower()

    user_groups = _lookup_user_groups(user_clean, workgroup)

    is_teacher = (exempt_norm in user_groups) or ("docentes" in user_groups) or (bool(admin_user) and user_clean == admin_user)

    # Precedencia estricta: Equipo (machine) -> Usuario (user); dentro de cada ámbito: OU -> grupo -> usuario
    prio_map = {"ou": 1, "group": 2, "user": 3}
    ordered_links = sorted(
        links,
        key=lambda l: (
            0 if (policies.get(l.get("gpo_id"), {}).get("scope") or "user").lower() == "machine" else 1,
            prio_map.get((l.get("target_type") or "").lower(), 9),
        ),
    )

    merged_rules = {}
    merged_shares = {}
    merged_scripts = {}
    applied = []
    for lnk in ordered_links:
        if not lnk.get("enabled", True):
            continue
        ttype = (lnk.get("target_type") or "").lower()
        tid = (lnk.get("target_id") or "").lower()
        gid = lnk.get("gpo_id")
        if gid not in policies:
            continue
        matched = False
        if ttype == "ou":
            if tid in ("computadores_laboratorio", "laboratorio", "equipos") and (not host_prefix or host_clean.startswith(host_prefix)):
                matched = True
            elif tid in ("grupos", "estudiantes") and user_clean not in ("", "root", "estudiante", "unknown", "sin_sesion") and not is_teacher:
                matched = True
            elif tid == "docentes" and is_teacher:
                matched = True
        elif ttype == "group":
            if tid and tid in user_groups:
                matched = True
        elif ttype == "user":
            if user_clean and tid == user_clean:
                matched = True
        if matched:
            pol_rules = policies[gid].get("rules") or {}
            for rk, rv in pol_rules.items():
                if rk == "desktop_wallpaper_path" and not pol_rules.get("desktop_wallpaper"):
                    continue
                if rk == "sddm_login_wallpaper_path" and not pol_rules.get("sddm_login_wallpaper"):
                    continue
                if rk == "lockscreen_wallpaper_path" and not pol_rules.get("lockscreen_wallpaper"):
                    continue
                if rk in ("browser_url_blocklist_list", "browser_url_allowlist_list") and not pol_rules.get("browser_url_blocklist"):
                    continue
                if rk in ("browser_homepage_url", "browser_bookmarks_list") and not pol_rules.get("browser_homepage"):
                    continue
                if rk == "scheduled_shutdown_time" and not pol_rules.get("scheduled_shutdown"):
                    continue
                if rk == "screen_lock_timeout_minutes" and not pol_rules.get("screen_lock_autolock"):
                    continue
                if rk == "shared_resources" and isinstance(rv, list):
                    for sr in rv:
                        if not isinstance(sr, dict):
                            continue
                        proto = str(sr.get("protocol") or "smb").lower()
                        src = str(sr.get("source") or "").strip()
                        if proto in ("smb", "nfs") and src:
                            key = (proto, src.lower())
                            if not sr.get("enabled", True):
                                merged_shares.pop(key, None)
                                continue
                            merged_shares[key] = {
                                "protocol": proto,
                                "name": str(sr.get("name") or src.rstrip("/").split("/")[-1]),
                                "source": src,
                                "mode": "rw" if str(sr.get("mode") or "ro").lower() == "rw" else "ro",
                            }
                elif rk == "logon_scripts" and isinstance(rv, list):
                    for sc in rv:
                        if not isinstance(sc, dict):
                            continue
                        raw_sn = str(sc.get("name") or "").strip()
                        sname = re.sub(r"[^A-Za-z0-9._-]+", "-", raw_sn).strip(".-_")[:48]
                        scode = str(sc.get("code") or "").replace("\r\n", "\n").strip()
                        if not sname:
                            continue
                        skey = sname.lower()
                        if not sc.get("enabled", True):
                            merged_scripts.pop(skey, None)
                            continue
                        if scode:
                            merged_scripts[skey] = {
                                "name": sname,
                                "code": scode[:32768],
                            }
                else:
                    merged_rules[rk] = rv
            applied.append(policies[gid].get("name") or gid)

    if merged_shares:
        merged_rules["shared_resources"] = list(merged_shares.values())
    if merged_scripts:
        merged_rules["logon_scripts"] = list(merged_scripts.values())

    return {
        "ok": True,
        "host": host,
        "user": user,
        "policies": applied,
        "policy": ", ".join(applied) if applied else "Sin GPO",
        "rules": merged_rules,
    }


def _classify_backup_relpath(user_clean: str, user_groups: set[str], exempt_norm: str) -> str:
    # 1. Patrón escolar <grado><grupo>-<puesto> (ej. 601-01 -> Grado_06/601/601-01, 1104-02 -> Grado_11/1104/1104-02)
    m = re.match(r"^(\d{1,2})(\d{2})-[A-Za-z0-9_]+$", user_clean)
    if m:
        grade_num = int(m.group(1))
        course_code = f"{m.group(1)}{m.group(2)}"
        if 1 <= grade_num <= 13:
            return os.path.join(f"Grado_{grade_num:02d}", course_code, user_clean)
    # 2. Grupo exento / Docentes
    if (exempt_norm and exempt_norm in user_groups) or ("docentes" in user_groups):
        return os.path.join("Docentes", user_clean)
    # 3. Grupo AD numérico de curso (ej. 601, 705, 1104)
    for grp in sorted(user_groups):
        mg = re.match(r"^(\d{1,2})(\d{2})$", grp)
        if mg:
            grade_num = int(mg.group(1))
            if 1 <= grade_num <= 13:
                return os.path.join(f"Grado_{grade_num:02d}", grp, user_clean)
    return os.path.join("General", user_clean)


def _lookup_user_groups(user_clean: str, workgroup: str = "") -> set[str]:
    if not user_clean or user_clean in ("root", "unknown", "sin_sesion", "estudiante"):
        return set()
    now_ts = time.time()
    cached = _GROUPS_CACHE.get(user_clean)
    if cached and (now_ts - cached[0]) < _GROUPS_CACHE_TTL:
        return set(cached[1])
    groups = set()
    cands = [user_clean]
    if workgroup:
        cands.append(f"{workgroup}\\{user_clean}")
    for cand in cands:
        try:
            out = subprocess.check_output(
                ["wbinfo", "--user-groups", cand],
                text=True,
                stderr=subprocess.DEVNULL,
                timeout=3,
            )
            for line in out.splitlines():
                gid = line.strip()
                if gid:
                    groups.add(gid.lower())
                    try:
                        gname = (
                            subprocess.check_output(
                                ["wbinfo", "--gid-info", gid],
                                text=True,
                                stderr=subprocess.DEVNULL,
                                timeout=2,
                            )
                            .split(":")[0]
                            .strip()
                            .lower()
                        )
                        if gname:
                            groups.add(gname.split("\\")[-1])
                    except Exception:
                        pass
            if groups:
                break
        except Exception:
            pass
    if not groups:
        try:
            out = subprocess.check_output(["id", "-Gn", user_clean], text=True, stderr=subprocess.DEVNULL, timeout=2)
            for tok in out.split():
                t = tok.strip().lower().split("\\")[-1]
                if t:
                    groups.add(t)
        except Exception:
            pass
    _GROUPS_CACHE[user_clean] = (now_ts, set(groups))
    return groups


def load_conf():
    cfg = {}
    with open(CONF_FILE, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                cfg[k.strip()] = v.strip().strip('"').strip("'")
    return cfg


def get_state():
    with STATE_LOCK:
        os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
        if not os.path.exists(STATE_FILE):
            st = {
                "mode": "normal",
                "overrides": {},
                "mute_speakers": False,
                "speaker_overrides": {},
                "updated_at": time.time(),
            }
            _write_json_atomic(STATE_FILE, st)
            return st
        with open(STATE_FILE, encoding="utf-8") as f:
            st = json.load(f)
        st.setdefault("mode", "normal")
        st.setdefault("overrides", {})
        st.setdefault("mute_speakers", False)
        st.setdefault("speaker_overrides", {})
        st.setdefault("poweroff_requests", {})
        return st


def save_state(st):
    with STATE_LOCK:
        st["updated_at"] = time.time()
        _write_json_atomic(STATE_FILE, st)


POWEROFF_TTL_SEC = 90


def _prune_poweroff_requests(st: dict, now: float) -> bool:
    reqs = st.setdefault("poweroff_requests", {})
    expired = [k for k, v in reqs.items() if not isinstance(v, dict) or float(v.get("expires_at", 0)) <= now]
    for k in expired:
        reqs.pop(k, None)
    return bool(expired)


def queue_poweroff(host: str | None = None, all_hosts: bool = False) -> dict:
    with STATE_LOCK:
        st = get_state()
        now = time.time()
        _prune_poweroff_requests(st, now)
        cmd_id = f"po-{int(now * 1000)}"
        expires_at = now + POWEROFF_TTL_SEC
        reqs = st.setdefault("poweroff_requests", {})
        if all_hosts:
            reqs["ALL"] = {"id": cmd_id, "expires_at": expires_at, "acked": []}
            target = "ALL"
        else:
            h = _sanitize_host(host or "")
            reqs[h] = {"id": cmd_id, "expires_at": expires_at}
            target = h
        save_state(st)
        return {"id": cmd_id, "target": target, "expires_in": POWEROFF_TTL_SEC}


def consume_poweroff(host: str) -> str:
    if not host:
        return ""
    h = _sanitize_host(host)
    with STATE_LOCK:
        st = get_state()
        now = time.time()
        dirty = _prune_poweroff_requests(st, now)
        reqs = st.setdefault("poweroff_requests", {})
        cmd_id = ""
        if h in reqs:
            cmd_id = str(reqs[h].get("id") or "")
            reqs.pop(h, None)
            dirty = True
        elif "ALL" in reqs:
            acked = reqs["ALL"].setdefault("acked", [])
            if h not in acked:
                cmd_id = str(reqs["ALL"].get("id") or "")
                acked.append(h)
                dirty = True
        if dirty:
            save_state(st)
        return cmd_id


def effective_mode(state, host):
    return state.get("overrides", {}).get(host.upper(), state["mode"])


def effective_mute(state, host):
    h = host.upper()
    if h in state.get("speaker_overrides", {}):
        return bool(state["speaker_overrides"][h])
    return bool(state.get("mute_speakers", False))


def set_mode(mode):
    with STATE_LOCK:
        with open(PROFILES_FILE, encoding="utf-8") as f:
            profiles = json.load(f)
        if mode not in profiles:
            return False
        st = get_state()
        st["mode"] = mode
        st["overrides"] = {}
        save_state(st)
        return True


def set_host_mode(host, mode):
    with STATE_LOCK:
        with open(PROFILES_FILE, encoding="utf-8") as f:
            profiles = json.load(f)
        if mode not in profiles:
            return False
        st = get_state()
        host = host.upper()
        if mode == st["mode"]:
            st["overrides"].pop(host, None)
        else:
            st["overrides"][host] = mode
        save_state(st)
        return True


def set_global_speakers(muted):
    with STATE_LOCK:
        st = get_state()
        st["mute_speakers"] = bool(muted)
        st["speaker_overrides"] = {}
        save_state(st)
        return True


def set_host_speakers(host, muted):
    with STATE_LOCK:
        st = get_state()
        host = host.upper()
        muted = bool(muted)
        if muted == bool(st.get("mute_speakers", False)):
            st["speaker_overrides"].pop(host, None)
        else:
            st["speaker_overrides"][host] = muted
        save_state(st)
        return True


class VigiaHandler(BaseHTTPRequestHandler):
    def _is_loopback(self) -> bool:
        ip = self.client_address[0] if self.client_address else ""
        return ip in ("127.0.0.1", "::1", "::ffff:127.0.0.1")

    def _has_valid_token(self) -> bool:
        expected = _load_server_token()
        if not expected:
            return False
        provided = (self.headers.get("X-Aula-Token") or "").strip()
        return bool(provided) and hmac.compare_digest(provided, expected)

    def _require_admin(self) -> bool:
        # Cockpit corre en localhost del servidor; desde la red solo se acepta con X-Aula-Token válido.
        if self._is_loopback() or self._has_valid_token():
            return True
        self._send_json({"ok": False, "error": "forbidden"}, 403)
        return False

    def _require_client_auth(self) -> bool:
        # Si existe /etc/aula-vigia/token en el servidor, se exige a los clientes; si no, mantiene compatibilidad.
        if self._is_loopback():
            return True
        if not _load_server_token():
            return True
        if self._has_valid_token():
            return True
        self._send_json({"ok": False, "error": "unauthorized"}, 401)
        return False

    def _send_json(self, data, code=200):
        body = json.dumps(data).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_json_body(self, raw: bytes):
        try:
            parsed = json.loads(raw.decode("utf-8"))
        except Exception:
            self._send_json({"ok": False, "error": "invalid_json"}, 400)
            return None
        if not isinstance(parsed, dict):
            self._send_json({"ok": False, "error": "invalid_json"}, 400)
            return None
        return parsed

    def do_OPTIONS(self):
        self.send_response(204)
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type, X-Aula-Token")
        self.end_headers()

    def do_GET(self):
        parsed = urlparse(self.path)
        qs = parse_qs(parsed.query)
        cfg = load_conf()
        state = get_state()

        if parsed.path == "/api/allowlist":
            if not self._require_admin():
                return
            with STATE_LOCK:
                with open(PROFILES_FILE, "r", encoding="utf-8") as f:
                    profiles = json.load(f)
            default_ip = cfg.get("SERVER_IP", "127.0.0.1")
            urls = profiles.get("exam", {}).get("allowed_urls", [default_ip])
            self._send_json({"ok": True, "urls": urls})
        elif parsed.path == "/api/config":
            if not self._require_admin():
                return
            self._send_json({
                "school": cfg.get("SCHOOL_NAME", "Aula Libre"),
                "server_ip": cfg.get("SERVER_IP", ""),
                "prefix": cfg.get("HOST_PREFIX", "LAB-"),
                "total": int(cfg.get("TOTAL_PCS", 25)),
                "exempt_group": cfg.get("EXEMPT_GROUP", "Docentes"),
                "mode": state["mode"],
                "mute_speakers": bool(state.get("mute_speakers", False)),
            })
        elif parsed.path == "/api/policy":
            if not self._require_client_auth():
                return
            with STATE_LOCK:
                with open(PROFILES_FILE, encoding="utf-8") as f:
                    profiles = json.load(f)
            host = qs.get("host", [""])[0]
            if host:
                arp_mac = _arp_mac_for_ip(self.client_address[0] if self.client_address else "")
                if arp_mac:
                    record_host_mac(host, arp_mac)
            mode = effective_mode(state, host) if host else state["mode"]
            muted = effective_mute(state, host) if host else bool(state.get("mute_speakers", False))
            poweroff_id = consume_poweroff(host) if host else ""
            resp = {
                "mode": mode,
                "mute_speakers": muted,
                "exempt_group": cfg.get("EXEMPT_GROUP", "Docentes"),
                "policy": profiles.get(mode, profiles["normal"]),
            }
            if poweroff_id:
                resp["poweroff_id"] = poweroff_id
            self._send_json(resp)
        elif parsed.path == "/api/heartbeat":
            if not self._require_client_auth():
                return
            host = _sanitize_host(qs.get("host", ["UNKNOWN"])[0])
            hb_state = re.sub(r"[^a-z0-9_-]", "", str(qs.get("state", ["sddm"])[0]).strip().lower())[:24] or "sddm"
            if host == "UNKNOWN":
                self._send_json({"ok": False, "error": "invalid_host"}, 400)
                return
            arp_mac = _arp_mac_for_ip(self.client_address[0] if self.client_address else "")
            if arp_mac:
                record_host_mac(host, arp_mac)
            os.makedirs(SCREENS_DIR, exist_ok=True)
            meta_path = f"{SCREENS_DIR}/{host}.json"
            meta_obj = {}
            if os.path.isfile(meta_path):
                try:
                    with open(meta_path, encoding="utf-8") as mf:
                        loaded = json.load(mf)
                    if isinstance(loaded, dict):
                        meta_obj = loaded
                except Exception:
                    meta_obj = {}
            now_ts = time.time()
            meta_obj["heartbeat_ts"] = now_ts
            meta_obj["state"] = hb_state
            if hb_state == "sddm":
                meta_obj["user"] = ""
            _write_json_atomic(meta_path, meta_obj, mode=0o644)
            poweroff_id = consume_poweroff(host)
            resp = {"ok": True, "host": host, "state": hb_state}
            if poweroff_id:
                resp["poweroff_id"] = poweroff_id
            self._send_json(resp)
        elif parsed.path == "/api/gpo":
            if not self._require_client_auth():
                return
            host = qs.get("host", [""])[0]
            user = qs.get("user", [""])[0]
            self._send_json(_load_gpo_rules_for(host, user, cfg))
        elif parsed.path == "/api/wallpaper":
            if not self._require_client_auth():
                return
            raw_file = qs.get("file", [""])[0]
            fname = os.path.basename(raw_file.strip())
            ext = os.path.splitext(fname)[1].lower()
            if not fname or fname != raw_file.strip() or ext not in WALLPAPER_MIME or not re.match(r"^[A-Za-z0-9._ -]+$", fname):
                self.send_error(404)
                return
            fpath = os.path.join(WALLPAPER_DIR, fname)
            if not os.path.isfile(fpath):
                self.send_error(404)
                return
            want_thumb = qs.get("thumb", ["0"])[0] in ("1", "true", "yes")
            ctype = WALLPAPER_MIME[ext]
            blob = None
            if want_thumb:
                try:
                    st = os.stat(fpath)
                    thumb_dir = "/tmp/aula-wp-thumbs"
                    os.makedirs(thumb_dir, exist_ok=True)
                    safe_key = re.sub(r"[^A-Za-z0-9._-]", "_", fname)
                    tpath = os.path.join(thumb_dir, f"{safe_key}_{int(st.st_mtime)}_{st.st_size}.jpg")
                    if not os.path.isfile(tpath):
                        made = False
                        try:
                            from PIL import Image
                            with Image.open(fpath) as im:
                                im = im.convert("RGB")
                                im.thumbnail((360, 220))
                                tmp_t = f"{tpath}.{threading.get_ident()}.tmp"
                                im.save(tmp_t, format="JPEG", quality=78)
                                os.replace(tmp_t, tpath)
                                made = True
                        except Exception:
                            pass
                        if not made:
                            for tool in ("magick", "convert"):
                                tmp_t = f"{tpath}.{threading.get_ident()}.tmp.jpg"
                                r = subprocess.run(
                                    [tool, fpath, "-resize", "360x220>", "-quality", "78", tmp_t],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=5, check=False,
                                )
                                if r.returncode == 0 and os.path.isfile(tmp_t):
                                    os.replace(tmp_t, tpath)
                                    made = True
                                    break
                                if os.path.exists(tmp_t):
                                    os.remove(tmp_t)
                    if os.path.isfile(tpath):
                        with open(tpath, "rb") as tf:
                            blob = tf.read()
                        ctype = "image/jpeg"
                except Exception:
                    blob = None
            if blob is None:
                with open(fpath, "rb") as fh:
                    blob = fh.read()
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(blob)))
            self.end_headers()
            self.wfile.write(blob)
        elif parsed.path == "/api/grid":
            if not self._require_admin():
                return
            prefix = cfg.get("HOST_PREFIX", "LAB-")
            total = int(cfg.get("TOTAL_PCS", 25))
            macs = load_macs()
            now = time.time()
            hosts = []
            for i in range(1, total + 1):
                name = f"{prefix}{i:02d}"
                img = f"{SCREENS_DIR}/{name}.jpg"
                meta = f"{SCREENS_DIR}/{name}.json"
                has_screen = False
                has_hb = False
                hb_state = ""
                user = ""
                ts = 0
                if os.path.exists(img):
                    ts = os.path.getmtime(img)
                    has_screen = (now - ts) < 60
                if os.path.exists(meta):
                    try:
                        with open(meta, encoding="utf-8") as mf:
                            mobj = json.load(mf)
                        user = mobj.get("user", "")
                        hb_ts = float(mobj.get("heartbeat_ts") or 0)
                        hb_state = str(mobj.get("state") or "")
                        has_hb = (now - hb_ts) < 45
                    except Exception:
                        pass
                # Si el heartbeat de SDDM es más reciente que la última captura, el alumno cerró sesión
                if has_hb and hb_state == "sddm" and hb_ts >= ts:
                    has_screen = False
                    user = ""
                online = has_screen or has_hb
                pc_state = "session" if has_screen else (hb_state if has_hb else "offline")
                hosts.append({
                    "host": name,
                    "online": online,
                    "screen_ready": has_screen,
                    "state": pc_state,
                    "user": user,
                    "ts": ts,
                    "mac": macs.get(name.upper(), ""),
                    "mode": effective_mode(state, name),
                    "mute_speakers": effective_mute(state, name),
                })
            self._send_json({
                "mode": state["mode"],
                "mute_speakers": bool(state.get("mute_speakers", False)),
                "hosts": hosts,
            })
        elif parsed.path.startswith("/screens/"):
            if not self._require_admin():
                return
            fname = os.path.basename(parsed.path)
            if not re.match(r"^[A-Za-z0-9._-]+\.jpg$", fname):
                self.send_error(404)
                return
            fpath = os.path.join(SCREENS_DIR, fname)
            if os.path.isfile(fpath):
                with open(fpath, "rb") as f:
                    data = f.read()
                self.send_response(200)
                self.send_header("Content-Type", "image/jpeg")
                self.send_header("Cache-Control", "no-cache")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            else:
                self.send_error(404)
        else:
            self.send_error(404)

    def do_POST(self):
        parsed = urlparse(self.path)
        try:
            length = int(self.headers.get("Content-Length", 0))
        except ValueError:
            self._send_json({"ok": False, "error": "invalid_content_length"}, 400)
            return

        if parsed.path == "/api/backup":
            if not self._require_client_auth():
                return
            if length <= 0 or length > MAX_BACKUP_BYTES:
                self._send_json({"ok": False, "error": "backup_size_invalid", "max_bytes": MAX_BACKUP_BYTES}, 413 if length > MAX_BACKUP_BYTES else 400)
                return
            qs = parse_qs(parsed.query)
            host = _sanitize_host(qs.get("host", ["UNKNOWN"])[0])
            raw_user = str(qs.get("user", [""])[0]).strip().lower()
            if not raw_user or not re.match(r"^[a-z0-9._-]{1,64}$", raw_user) or raw_user in ("root", "unknown", "sin_sesion", ".", ".."):
                self._send_json({"ok": False, "error": "invalid_user"}, 400)
                return
            cfg = load_conf()
            domain_cfg = (cfg.get("DOMAIN") or "").strip().lower()
            default_wg = domain_cfg.split(".")[0].upper() if domain_cfg else "AULA"
            workgroup = (cfg.get("WORKGROUP") or default_wg).strip().upper()
            exempt_norm = (cfg.get("EXEMPT_GROUP") or "Docentes").strip().lower()
            u_groups = _lookup_user_groups(raw_user, workgroup)
            rel_dir = _classify_backup_relpath(raw_user, u_groups, exempt_norm)
            dest_dir = os.path.join(BACKUP_DIR, rel_dir)
            os.makedirs(BACKUP_DIR, mode=0o750, exist_ok=True)
            try:
                os.chmod(BACKUP_DIR, 0o750)
            except OSError:
                pass
            os.makedirs(dest_dir, mode=0o750, exist_ok=True)
            tmp_path = os.path.join(dest_dir, f".upload.{threading.get_ident()}.tmp")
            remaining = length
            written = 0
            first_bytes = b""
            try:
                with open(tmp_path, "wb") as out_fh:
                    while remaining > 0:
                        chunk = self.rfile.read(min(65536, remaining))
                        if not chunk:
                            break
                        if len(first_bytes) < 2:
                            first_bytes += chunk[: 2 - len(first_bytes)]
                        out_fh.write(chunk)
                        written += len(chunk)
                        remaining -= len(chunk)
                if written != length or first_bytes != b"\x1f\x8b":
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass
                    self._send_json({"ok": False, "error": "invalid_gzip_archive"}, 400)
                    return
                os.chmod(tmp_path, 0o640)
                actual_path = os.path.join(dest_dir, "actual.tar.gz")
                prev_path = os.path.join(dest_dir, "anterior.tar.gz")
                meta_path = os.path.join(dest_dir, "meta.json")
                with BACKUP_LOCK:
                    if os.path.isfile(actual_path):
                        os.replace(actual_path, prev_path)
                    os.replace(tmp_path, actual_path)
                _write_json_atomic(
                    meta_path,
                    {
                        "user": raw_user,
                        "host": host,
                        "rel_dir": rel_dir,
                        "size_bytes": written,
                        "updated_at": time.strftime("%Y-%m-%d %H:%M:%S"),
                    },
                    mode=0o640,
                )
                self._send_json({"ok": True, "path": rel_dir, "size_bytes": written})
            except Exception as exc:
                try:
                    if os.path.exists(tmp_path):
                        os.unlink(tmp_path)
                except OSError:
                    pass
                self._send_json({"ok": False, "error": str(exc)}, 500)
            return

        if length < 0 or length > MAX_UPLOAD_BYTES:
            self._send_json({"ok": False, "error": "payload_too_large"}, 413)
            return
        raw = self.rfile.read(length) if length else b""

        if parsed.path == "/api/allowlist":
            if not self._require_admin():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            urls = [u.strip() for u in data.get("urls", []) if isinstance(u, str) and u.strip()]
            with STATE_LOCK:
                with open(PROFILES_FILE, "r", encoding="utf-8") as f:
                    profiles = json.load(f)
                profiles.setdefault("exam", {})["allowed_urls"] = urls
                _write_json_atomic(PROFILES_FILE, profiles)
            self._send_json({"ok": True, "urls": urls})
        elif parsed.path == "/api/mode":
            if not self._require_admin():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            if set_mode(data.get("mode", "")):
                self._send_json({"ok": True, "mode": data["mode"]})
            else:
                self._send_json({"ok": False}, 400)
        elif parsed.path == "/api/host-mode":
            if not self._require_admin():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            host = _sanitize_host(data.get("host", ""))
            mode = data.get("mode", "")
            if host != "UNKNOWN" and set_host_mode(host, mode):
                self._send_json({"ok": True, "host": host, "mode": mode})
            else:
                self._send_json({"ok": False}, 400)
        elif parsed.path == "/api/speakers":
            if not self._require_admin():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            muted = bool(data.get("mute", False))
            set_global_speakers(muted)
            self._send_json({"ok": True, "mute_speakers": muted})
        elif parsed.path == "/api/host-speakers":
            if not self._require_admin():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            host = _sanitize_host(data.get("host", ""))
            if host == "UNKNOWN":
                self._send_json({"ok": False}, 400)
                return
            muted = bool(data.get("mute", False))
            set_host_speakers(host, muted)
            self._send_json({"ok": True, "host": host, "mute_speakers": muted})
        elif parsed.path == "/api/poweroff":
            if not self._require_admin():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            all_hosts = bool(data.get("all", False)) or str(data.get("host", "")).strip().upper() == "ALL"
            if all_hosts:
                info = queue_poweroff(all_hosts=True)
                self._send_json({"ok": True, **info})
            else:
                host = _sanitize_host(data.get("host", ""))
                if host == "UNKNOWN":
                    self._send_json({"ok": False, "error": "invalid_host"}, 400)
                    return
                info = queue_poweroff(host=host, all_hosts=False)
                self._send_json({"ok": True, **info})
        elif parsed.path == "/api/wol":
            if not self._require_admin():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            cfg = load_conf()
            srv_ip = cfg.get("SERVER_IP", "")
            macs = load_macs()
            all_hosts = bool(data.get("all", False)) or str(data.get("host", "")).strip().upper() == "ALL"
            sent, missing = [], []
            if all_hosts:
                prefix = cfg.get("HOST_PREFIX", "LAB-")
                total = int(cfg.get("TOTAL_PCS", 25))
                targets = [f"{prefix}{i:02d}".upper() for i in range(1, total + 1)]
                for h in targets:
                    m = macs.get(h, "")
                    if m and send_wol_packet(m, srv_ip):
                        sent.append(h)
                    else:
                        missing.append(h)
            else:
                h = _sanitize_host(data.get("host", ""))
                m = _normalize_mac(data.get("mac", "")) or macs.get(h, "")
                if h == "UNKNOWN":
                    self._send_json({"ok": False, "error": "invalid_host"}, 400)
                    return
                if not m:
                    self._send_json({"ok": False, "error": "mac_not_found", "host": h}, 404)
                    return
                if send_wol_packet(m, srv_ip):
                    sent.append(h)
            self._send_json({"ok": True, "sent": sent, "missing": missing})
        elif parsed.path in ("/api/inventory", "/api/gpo-status"):
            if not self._require_client_auth():
                return
            data = self._read_json_body(raw)
            if data is None:
                return
            os.makedirs(INVENTORY_DIR, exist_ok=True)
            hname = _sanitize_host(data.get("host"))
            data["host"] = hname
            data.setdefault("timestamp", time.strftime("%Y-%m-%d %H:%M:%S"))
            rep_mac = _normalize_mac(data.get("mac", "")) or _arp_mac_for_ip(self.client_address[0] if self.client_address else "")
            if rep_mac:
                data["mac"] = rep_mac
                record_host_mac(hname, rep_mac)
            final_path = os.path.join(INVENTORY_DIR, f"{hname}.json")
            _write_json_atomic(final_path, data, mode=0o644)
            self._send_json({"ok": True, "host": hname})
        elif parsed.path == "/api/upload":
            if not self._require_client_auth():
                return
            qs = parse_qs(parsed.query)
            host = _sanitize_host(qs.get("host", ["UNKNOWN"])[0])
            user = qs.get("user", [""])[0]
            arp_mac = _arp_mac_for_ip(self.client_address[0] if self.client_address else "")
            if arp_mac:
                record_host_mac(host, arp_mac)
            os.makedirs(SCREENS_DIR, exist_ok=True)
            _write_bytes_atomic(f"{SCREENS_DIR}/{host}.jpg", raw, mode=0o644)
            _write_json_atomic(f"{SCREENS_DIR}/{host}.json", {"user": user, "ts": time.time(), "state": "session"}, mode=0o644)
            state = get_state()
            self._send_json({
                "ok": True,
                "mode": effective_mode(state, host),
                "mute_speakers": effective_mute(state, host),
            })
        else:
            self.send_error(404)

    def log_message(self, fmt, *args):
        pass


if __name__ == "__main__":
    cfg = load_conf()
    port = int(cfg.get("API_PORT", 8765))
    ThreadingHTTPServer(("0.0.0.0", port), VigiaHandler).serve_forever()
