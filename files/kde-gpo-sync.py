#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
import datetime
import fcntl
import json
import os
import pwd
import re
import shutil
import socket
import ssl
import subprocess
import sys
import syslog
from pathlib import Path
from ldap3 import Server, Connection, Tls, SASL, GSSAPI, SUBTREE

CONF_FILE = Path("/etc/kde-gpo/gpo.conf")


def _load_conf() -> dict[str, str]:
    cfg: dict[str, str] = {}
    if CONF_FILE.is_file():
        for line in CONF_FILE.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                cfg[k.strip()] = v.strip().strip('"').strip("'")
    return cfg


_CFG = _load_conf()
_FQDN = socket.getfqdn()
_AUTO_DOMAIN = _FQDN.split(".", 1)[1].lower() if "." in _FQDN else "ad.colegio.lan"
DOMAIN = (_CFG.get("DOMAIN") or _AUTO_DOMAIN).strip().lower()
REALM = (_CFG.get("REALM") or DOMAIN.upper()).strip().upper()
LDAP_SERVER = (_CFG.get("LDAP_SERVER") or f"dc01.{DOMAIN}").strip()
BASE_DN = ",".join(f"DC={part}" for part in DOMAIN.split(".") if part)
POLICY_OU = f"OU=PoliticasLinux,{BASE_DN}"
RUN_BASE = Path("/run/kde-gpo")
CACHE_BASE = Path("/var/cache/kde-gpo")
LOCK_FILE = RUN_BASE / ".lock"
SSH_KEY = "/etc/kde-gpo/report_ed25519"
CCACHE_FILE = "/run/kde-gpo/krb5cc_machine"

# Ruta opcional al certificado raíz del dominio para validación TLS estricta.
# Si no existe, se recurre a ssl.CERT_NONE en red interna del laboratorio.
DOMAIN_CA_PATHS = (
    "/etc/kde-gpo/domain-ca.pem",
    "/etc/ssl/certs/domain-ca.pem",
)
VALID_INI_NAME = re.compile(r"^[A-Za-z0-9_.-]+$")


def log_warn(msg: str) -> None:
    print(f"AVISO kde-gpo-sync: {msg}", file=sys.stderr)
    syslog.syslog(syslog.LOG_WARNING, f"kde-gpo-sync: {msg}")


def log_err(msg: str) -> None:
    print(f"ERROR kde-gpo-sync: {msg}", file=sys.stderr)
    syslog.syslog(syslog.LOG_ERR, f"kde-gpo-sync: {msg}")


def build_tls_config() -> Tls:
    for ca_path in DOMAIN_CA_PATHS:
        if Path(ca_path).is_file():
            return Tls(validate=ssl.CERT_REQUIRED, ca_certs_file=ca_path)
    return Tls(validate=ssl.CERT_NONE)


def parse_meta(desc: str) -> dict:
    meta = {"target": "", "group": "", "priority": 10, "version": 1}
    for part in (desc or "").split(";"):
        if "=" in part:
            k, v = part.split("=", 1)
            k = k.strip()
            v = v.strip()
            if k in ("priority", "version"):
                try:
                    meta[k] = int(v)
                except ValueError:
                    log_warn(f"valor inválido para {k}={v!r}, usando valor por defecto")
            elif k in ("target", "group"):
                meta[k] = v
    if not meta["target"] and meta["group"]:
        meta["target"] = meta["group"]
    return meta


def sanitize_ini_filename(raw_file: str) -> str | None:
    if not isinstance(raw_file, str):
        return None
    raw = raw_file.strip()
    if not raw or ".." in raw or "/" in raw or "\\" in raw:
        return None
    name = os.path.basename(raw)
    if not name or name.startswith("."):
        return None
    if not VALID_INI_NAME.match(name):
        return None
    return name


def fetch_ldap_policies(username: str) -> list[dict]:
    if not re.match(r"^[A-Za-z0-9_.-]+$", username):
        return []

    host_short = socket.gethostname().split(".")[0].upper()
    principal = f"{host_short}$@{REALM}"

    os.environ["KRB5CCNAME"] = f"FILE:{CCACHE_FILE}"
    try:
        subprocess.run(
            ["kinit", "-k", principal],
            check=True,
            timeout=5,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
        )
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError("Tiempo de espera agotado (5s) al autenticar Kerberos (kinit)") from exc

    user_groups = {
        g.lower()
        for g in subprocess.check_output(["id", "-Gn", username], text=True, timeout=5).split()
    }

    tls_cfg = build_tls_config()
    server = Server(LDAP_SERVER, port=636, use_ssl=True, tls=tls_cfg, connect_timeout=5)
    conn = Connection(server, authentication=SASL, sasl_mechanism=GSSAPI, auto_bind=True, receive_timeout=5)

    conn.search(
        search_base=BASE_DN,
        search_filter=f"(sAMAccountName={username})",
        search_scope=SUBTREE,
        attributes=["distinguishedName"],
    )
    user_dn = str(conn.entries[0].entry_dn).lower() if conn.entries else ""

    conn.search(
        search_base=POLICY_OU,
        search_filter="(objectClass=msDS-App-Configuration)",
        search_scope=SUBTREE,
        attributes=["cn", "description", "msDS-Settings"],
    )

    matched = []
    for entry in conn.entries:
        desc = str(entry.description) if "description" in entry else ""
        meta = parse_meta(desc)
        target = meta["target"].lower()
        if not target:
            continue

        is_ou_match = target.startswith(("ou=", "cn=")) and user_dn.endswith(target)
        is_group_match = target in user_groups

        if is_ou_match or is_group_match:
            rules = []
            if "msDS-Settings" in entry:
                for raw in entry["msDS-Settings"]:
                    try:
                        parsed_rule = json.loads(str(raw))
                        if isinstance(parsed_rule, dict):
                            rules.append(parsed_rule)
                    except (json.JSONDecodeError, TypeError) as jexc:
                        log_warn(f"regla JSON inválida en {entry.cn}: {jexc}")
            matched.append({
                "cn": str(entry.cn),
                "priority": meta["priority"],
                "version": meta["version"],
                "rules": rules,
            })
    conn.unbind()
    matched.sort(key=lambda p: p["priority"])
    return matched


def render_ini_files(policies: list[dict]) -> dict[str, str]:
    tree: dict[str, dict[tuple[str, bool], dict[str, str]]] = {}
    for pol in policies:
        for rule in pol.get("rules", []):
            fname = sanitize_ini_filename(rule.get("file", ""))
            section = rule.get("section")
            keys = rule.get("keys")
            if not fname or not isinstance(section, str) or not section.strip() or not isinstance(keys, dict):
                continue
            clean_section = section.replace("\n", "").replace("\r", "").strip()
            sec_key = (clean_section, bool(rule.get("immutable", False)))
            sec_dict = tree.setdefault(fname, {}).setdefault(sec_key, {})
            for k, v in keys.items():
                clean_k = str(k).replace("\n", "").replace("\r", "").strip()
                clean_v = str(v).replace("\n", "").replace("\r", "")
                if clean_k:
                    sec_dict[clean_k] = clean_v

    rendered: dict[str, str] = {}
    for fname, sections in tree.items():
        lines = []
        for (sec_name, is_imm), keys in sections.items():
            header = f"[{sec_name}][$i]" if is_imm else f"[{sec_name}]"
            lines.append(header)
            for k, v in keys.items():
                lines.append(f"{k}={v}")
            lines.append("")
        rendered[fname] = "\n".join(lines).strip() + "\n"
    return rendered


def report_status(report: dict) -> None:
    if not Path(SSH_KEY).exists():
        return
    try:
        res = subprocess.run(
            [
                "ssh", "-i", SSH_KEY,
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=3",
                "-o", "StrictHostKeyChecking=accept-new",
                f"kdegpo@{LDAP_SERVER}",
            ],
            input=json.dumps(report),
            text=True,
            timeout=5,
            check=False,
            capture_output=True,
        )
        if res.returncode != 0:
            log_warn(f"falló reporte SSH a {LDAP_SERVER} (RC={res.returncode}): {res.stderr.strip()}")
    except Exception as exc:
        log_warn(f"excepción enviando reporte SSH a {LDAP_SERVER}: {exc}")


def main() -> int:
    if os.environ.get("PAM_TYPE", "open_session") != "open_session":
        return 0

    username = os.environ.get("PAM_USER")
    if not username:
        return 0

    try:
        pw = pwd.getpwnam(username)
    except KeyError:
        return 0

    if pw.pw_uid < 10000:
        return 0

    syslog.openlog("kde-gpo-sync", syslog.LOG_PID, syslog.LOG_AUTHPRIV)
    RUN_BASE.mkdir(parents=True, exist_ok=True, mode=0o755)
    CACHE_BASE.mkdir(parents=True, exist_ok=True, mode=0o700)

    with open(LOCK_FILE, "w", encoding="utf-8") as lock_fp:
        fcntl.flock(lock_fp, fcntl.LOCK_EX)
        try:
            cache_file = CACHE_BASE / f"{username}.json"
            user_run_dir = RUN_BASE / username
            source = "ldap"

            try:
                policies = fetch_ldap_policies(username)
                cache_file.write_text(json.dumps(policies), encoding="utf-8")
                os.chmod(cache_file, 0o600)
            except Exception as exc:
                log_err(f"fallo obteniendo políticas LDAP para {username}: {exc}")
                if cache_file.exists():
                    try:
                        policies = json.loads(cache_file.read_text(encoding="utf-8"))
                        source = "cache"
                    except Exception as cexc:
                        log_err(f"caché corrupta para {username}: {cexc}")
                        policies = []
                        source = "error"
                else:
                    report_status({
                        "host": socket.gethostname(),
                        "user": username,
                        "policy": "Ninguna",
                        "version": 0,
                        "source": "error",
                        "timestamp": datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                        "ok": False,
                        "error": str(exc),
                    })
                    return 0

            if user_run_dir.exists():
                shutil.rmtree(user_run_dir)
            user_run_dir.mkdir(parents=True, mode=0o750)
            os.chown(user_run_dir, 0, pw.pw_gid)

            ini_files = render_ini_files(policies)
            for fname, content in ini_files.items():
                target = user_run_dir / fname
                target.write_text(content, encoding="utf-8")
                os.chown(target, 0, pw.pw_gid)
                target.chmod(0o640)

            applied_names = ", ".join(p["cn"] for p in policies) or "Sin políticas"
            max_ver = max((p["version"] for p in policies), default=0)

            report_status({
                "host": socket.gethostname(),
                "user": username,
                "policy": applied_names,
                "version": max_ver,
                "source": source,
                "timestamp": datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
                "ok": True,
                "error": "",
            })
            return 0
        finally:
            fcntl.flock(lock_fp, fcntl.LOCK_UN)


if __name__ == "__main__":
    sys.exit(main())
