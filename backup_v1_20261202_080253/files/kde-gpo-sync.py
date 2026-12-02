#!/usr/bin/env python3
import datetime
import json
import os
import pwd
import shutil
import socket
import ssl
import subprocess
import sys
from pathlib import Path
from ldap3 import Server, Connection, Tls, SASL, GSSAPI, SUBTREE

LDAP_SERVER = "dc01.samdom.inemmac.edu"
BASE_DN = "DC=samdom,DC=inemmac,DC=edu"
POLICY_OU = f"OU=PoliticasLinux,{BASE_DN}"
RUN_BASE = Path("/run/kde-gpo")
CACHE_BASE = Path("/var/cache/kde-gpo")
SSH_KEY = "/etc/kde-gpo/report_ed25519"
CCACHE_FILE = "/run/kde-gpo/krb5cc_machine"


def parse_meta(desc: str) -> dict:
    meta = {"target": "", "group": "", "priority": 10, "version": 1}
    for part in (desc or "").split(";"):
        if "=" in part:
            k, v = part.split("=", 1)
            k = k.strip()
            meta[k] = int(v) if k in ("priority", "version") else v.strip()
    if not meta["target"] and meta["group"]:
        meta["target"] = meta["group"]
    return meta


def fetch_ldap_policies(username: str) -> list[dict]:
    host_short = socket.gethostname().split(".")[0].upper()
    principal = f"{host_short}$@SAMDOM.INEMMAC.EDU"

    os.environ["KRB5CCNAME"] = f"FILE:{CCACHE_FILE}"
    subprocess.run(
        ["kinit", "-k", principal],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )

    user_groups = {
        g.lower()
        for g in subprocess.check_output(["id", "-Gn", username], text=True).split()
    }

    tls_cfg = Tls(validate=ssl.CERT_NONE)
    server = Server(LDAP_SERVER, port=636, use_ssl=True, tls=tls_cfg)
    conn = Connection(server, authentication=SASL, sasl_mechanism=GSSAPI, auto_bind=True)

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
                    rules.append(json.loads(str(raw)))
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
        for rule in pol["rules"]:
            fname = Path(rule["file"]).name
            sec_key = (rule["section"], bool(rule.get("immutable", False)))
            sec_dict = tree.setdefault(fname, {}).setdefault(sec_key, {})
            sec_dict.update(rule.get("keys", {}))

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
        subprocess.run(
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
        )
    except Exception:
        pass


def main() -> int:
    username = os.environ.get("PAM_USER")
    if not username:
        return 0

    try:
        pw = pwd.getpwnam(username)
    except KeyError:
        return 0

    if pw.pw_uid < 10000:
        return 0

    RUN_BASE.mkdir(parents=True, exist_ok=True, mode=0o755)
    CACHE_BASE.mkdir(parents=True, exist_ok=True, mode=0o700)
    cache_file = CACHE_BASE / f"{username}.json"
    user_run_dir = RUN_BASE / username
    source = "ldap"

    try:
        policies = fetch_ldap_policies(username)
        cache_file.write_text(json.dumps(policies), encoding="utf-8")
    except Exception as exc:
        print(f"ERROR kde-gpo-sync: {exc}", file=sys.stderr)
        if cache_file.exists():
            policies = json.loads(cache_file.read_text(encoding="utf-8"))
            source = "cache"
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


if __name__ == "__main__":
    sys.exit(main())
