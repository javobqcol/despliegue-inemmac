#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Backend administrativo para el plugin Cockpit 'Directorio AD' de Aula Libre.

Gestiona usuarios, estaciones permitidas (userWorkstations), importación masiva
CSV/Excel, grupos, Unidades Organizativas (OUs), equipos y política de contraseñas
directamente sobre Samba AD DC (/var/lib/samba/private/sam.ldb + samba-tool).
"""

import base64
import csv
import io
import json
import os
import re
import secrets
import shutil
import string
import subprocess
import sys
import tempfile
import unicodedata

SAM_LDB = "/var/lib/samba/private/sam.ldb"

PROTECTED_USERS = {
    "administrator",
    "guest",
    "krbtgt",
    "dhcpduser",
}

PROTECTED_GROUPS = {
    "domain admins",
    "domain users",
    "domain computers",
    "domain controllers",
    "domain guests",
    "enterprise admins",
    "schema admins",
    "administrators",
    "users",
    "guests",
    "dnsadmins",
    "dnsupdateproxy",
    "group policy creator owners",
    "cert publishers",
    "ras and ias servers",
    "allowed rodc password replication group",
    "denied rodc password replication group",
    "read-only domain controllers",
    "enterprise read-only domain controllers",
    "cloneable domain controllers",
    "protected users",
    "key admins",
    "enterprise key admins",
    "account operators",
    "backup operators",
    "print operators",
    "server operators",
    "incoming forest trust builders",
    "performance log users",
    "performance monitor users",
    "pre-windows 2000 compatible access",
    "remote desktop users",
    "replicator",
    "terminal server license servers",
    "windows authorization access group",
    "iis_iusrs",
    "distributed com users",
    "cryptographic operators",
    "event log readers",
    "certificate service dcom access",
    "rds remote access servers",
    "rds endpoint servers",
    "rds management servers",
    "hyper-v administrators",
    "access control assistance operators",
    "remote management users",
    "storage replica administrators",
}

SYSTEM_GROUP_NAMES = PROTECTED_GROUPS - {"domain users", "domain admins"}

USERNAME_RE = re.compile(r"^[a-zA-Z0-9._-]{1,20}$")
GROUP_RE = re.compile(r"^[a-zA-Z0-9 ._-]{1,64}$")
OU_NAME_RE = re.compile(r"^[a-zA-Z0-9 áéíóúÁÉÍÓÚñÑ._-]{1,64}$")
WORKSTATION_RE = re.compile(r"^[a-zA-Z0-9_-]{1,15}$")


def ok(data=None):
    out = {"ok": True}
    if data:
        out.update(data)
    print(json.dumps(out, ensure_ascii=False), flush=True)
    sys.exit(0)


def fail(msg, details=None, code=0):
    out = {"ok": False, "error": str(msg)}
    if details:
        out["details"] = str(details)
    print(json.dumps(out, ensure_ascii=False), flush=True)
    sys.exit(code)


def run_cmd(cmd, input_text=None, check=False):
    proc = subprocess.run(
        cmd,
        input=input_text,
        text=True,
        capture_output=True,
        env={**os.environ, "LC_ALL": "C.UTF-8"},
    )
    if check and proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()
        raise RuntimeError(err or f"Comando falló ({proc.returncode}): {' '.join(cmd[:3])}")
    return proc


def read_payload():
    raw = sys.stdin.read().strip()
    if not raw:
        return {}
    try:
        return json.loads(raw)
    except Exception as exc:
        fail(f"JSON de entrada inválido: {exc}")


def is_protected_user(username):
    low = (username or "").strip().lower()
    return low in PROTECTED_USERS or low.startswith("dns-")


def is_protected_group(name):
    return (name or "").strip().lower() in PROTECTED_GROUPS


def strip_accents(text):
    norm = unicodedata.normalize("NFKD", str(text or ""))
    return "".join(ch for ch in norm if not unicodedata.combining(ch))


def slugify_token(text):
    clean = strip_accents(text).lower()
    clean = re.sub(r"[^a-z0-9]+", "", clean)
    return clean


SCHOOL_WORDS = [
    "mesa", "silla", "luna", "nube", "gato", "perro", "casa", "arbol", "libro",
    "lapiz", "agua", "flor", "tren", "rio", "sol", "mar", "oso", "pato", "pez",
    "lobo", "puma", "cielo", "fuego", "hoja", "mano", "copa", "vela", "barco",
    "carro", "reloj", "llave", "pera", "mango", "fresa", "limon", "coco", "miel",
    "verde", "azul", "rojo", "tigre", "zorro", "panda", "koala", "pluma", "nido",
]


def generate_ad_password(policy=None, length=12):
    """Genera clave acorde a la política AD: sencilla (palabra+dígitos) si complexity=off, o fuerte si complexity=on."""
    if isinstance(policy, int):
        length = policy
        policy = None

    pol = policy if isinstance(policy, dict) else {}
    min_len = max(4, int(pol.get("min_length", 7) or 7))

    if pol.get("complexity") == "off":
        word = secrets.choice(SCHOOL_WORDS)
        num = str(secrets.randbelow(90) + 10)  # 10..99
        pw = f"{word}{num}"
        while len(pw) < min_len:
            pw += str(secrets.randbelow(10))
        return pw

    target_len = max(12, min_len, int(length))
    target_len = min(target_len, 32)
    upper = "ABCDEFGHJKLMNPQRSTUVWXYZ"
    lower = "abcdefghijkmnopqrstuvwxyz"
    digits = "23456789"
    syms = "@#%*+-_="
    all_chars = upper + lower + digits + syms
    chars = [
        secrets.choice(upper),
        secrets.choice(lower),
        secrets.choice(digits),
        secrets.choice(syms),
    ] + [secrets.choice(all_chars) for _ in range(target_len - 4)]
    secrets.SystemRandom().shuffle(chars)
    return "".join(chars)


def parse_ldif(text):
    """Parsea salida LDIF de ldbsearch respetando plegado de líneas y atributos base64 (::)."""
    records = []
    cur = {}
    unfolded = []
    for raw_line in text.splitlines():
        if raw_line.startswith(" ") and unfolded:
            unfolded[-1] += raw_line[1:]
        else:
            unfolded.append(raw_line)

    for line in unfolded:
        if not line.strip():
            if cur:
                records.append(cur)
                cur = {}
            continue
        if line.startswith("#") or line.startswith("ref:"):
            continue
        if ":: " in line:
            key, b64 = line.split(":: ", 1)
            try:
                val = base64.b64decode(b64.strip()).decode("utf-8", errors="replace")
            except Exception:
                val = b64.strip()
        elif ": " in line:
            key, val = line.split(": ", 1)
        elif line.endswith(":"):
            key, val = line[:-1], ""
        else:
            continue
        k = key.strip().lower()
        cur.setdefault(k, []).append(val.strip())
    if cur:
        records.append(cur)
    return records


def ldb_search(ldap_filter, attrs, base_dn=None, scope=None):
    if not os.path.exists(SAM_LDB):
        return []
    cmd = ["ldbsearch", "-H", SAM_LDB]
    if base_dn:
        cmd += ["-b", base_dn]
    if scope:
        cmd += ["-s", scope]
    cmd.append(ldap_filter)
    cmd += list(attrs)
    proc = run_cmd(cmd)
    if proc.returncode != 0:
        return []
    return parse_ldif(proc.stdout)


def get_base_dn():
    if os.path.exists(SAM_LDB):
        recs = ldb_search("(objectClass=*)", ["defaultNamingContext"], base_dn="", scope="base")
        for r in recs:
            vals = r.get("defaultnamingcontext")
            if vals:
                return vals[0]
    # Fallback desde /etc/samba/smb.conf
    if os.path.exists("/etc/samba/smb.conf"):
        with open("/etc/samba/smb.conf", "r", encoding="utf-8", errors="replace") as f:
            for line in f:
                m = re.match(r"^\s*realm\s*=\s*(\S+)", line, re.IGNORECASE)
                if m:
                    parts = [f"DC={p}" for p in m.group(1).strip().lower().split(".") if p]
                    return ",".join(parts)
    return ""


def base_dn_to_domain(base_dn):
    parts = [p.split("=", 1)[1] for p in base_dn.split(",") if p.upper().startswith("DC=")]
    return ".".join(parts).lower()


def rel_dn(dn, base_dn):
    if not dn or not base_dn:
        return dn or ""
    suffix = "," + base_dn
    if dn.lower().endswith(suffix.lower()):
        return dn[: -len(suffix)]
    return dn


def parent_of_dn(dn):
    if not dn or "," not in dn:
        return ""
    return dn.split(",", 1)[1]


def extract_cn(dn):
    first = (dn or "").split(",", 1)[0]
    if "=" in first:
        return first.split("=", 1)[1]
    return first


def normalize_workstations(raw):
    """Acepta lista o cadena separada por coma/espacio/pipe y devuelve lista limpia en MAYÚSCULAS."""
    if raw is None:
        return []
    if isinstance(raw, list):
        tokens = []
        for item in raw:
            tokens.extend(re.split(r"[,;|\s]+", str(item or "")))
    else:
        tokens = re.split(r"[,;|\s]+", str(raw))
    seen = set()
    out = []
    for tok in tokens:
        t = tok.strip().rstrip("$").upper()
        if not t:
            continue
        if not WORKSTATION_RE.match(t):
            raise ValueError(f"Nombre de estación inválido: '{t}' (usa ej. LAB-05)")
        if t not in seen:
            seen.add(t)
            out.append(t)
    return out


def set_ldb_attr(dn, attr, value):
    """Modifica o elimina un atributo puntual en sam.ldb usando ldbmodify."""
    lines = [f"dn: {dn}", "changetype: modify"]
    if value is None or value == "":
        lines += [f"delete: {attr}"]
    else:
        b64 = base64.b64encode(str(value).encode("utf-8")).decode("ascii")
        lines += [f"replace: {attr}", f"{attr}:: {b64}"]
    ldif = "\n".join(lines) + "\n"
    proc = run_cmd(["ldbmodify", "-H", SAM_LDB], input_text=ldif)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()
        # Si intentamos borrar un atributo que ya no existía, no es error
        if value in (None, "") and ("No such attribute" in err or "ERR_NO_SUCH_ATTRIBUTE" in err):
            return
        raise RuntimeError(f"Error actualizando {attr} en {dn}: {err}")


def get_password_policy():
    policy = {
        "min_length": 7,
        "complexity": "on",
        "max_pwd_age": 42,
        "min_pwd_age": 1,
        "history_length": 24,
        "lockout_threshold": 0,
        "profile": "custom",
        "raw": "",
    }
    proc = run_cmd(["samba-tool", "domain", "passwordsettings", "show"])
    if proc.returncode != 0:
        return policy
    policy["raw"] = proc.stdout.strip()
    for line in proc.stdout.splitlines():
        low = line.lower()
        if "minimum password length:" in low:
            m = re.search(r"(\d+)", line)
            if m:
                policy["min_length"] = int(m.group(1))
        elif "password complexity:" in low:
            policy["complexity"] = "off" if "off" in low else "on"
        elif "maximum password age" in low:
            m = re.search(r"(\d+)", line)
            if m:
                policy["max_pwd_age"] = int(m.group(1))
        elif "minimum password age" in low:
            m = re.search(r"(\d+)", line)
            if m:
                policy["min_pwd_age"] = int(m.group(1))
        elif "password history length:" in low:
            m = re.search(r"(\d+)", line)
            if m:
                policy["history_length"] = int(m.group(1))
        elif "account lockout threshold" in low:
            m = re.search(r"(\d+)", line)
            if m:
                policy["lockout_threshold"] = int(m.group(1))

    if (
        policy["complexity"] == "off"
        and policy["min_length"] <= 6
        and policy["max_pwd_age"] == 0
        and policy["lockout_threshold"] == 0
    ):
        policy["profile"] = "school"
    elif policy["complexity"] == "on" and policy["min_length"] >= 8:
        policy["profile"] = "strict"
    else:
        policy["profile"] = "custom"
    return policy


def check_password_against_policy(pw, policy):
    min_len = max(1, int(policy.get("min_length", 7)))
    if len(pw) < min_len:
        return f"Contraseña muy corta (mínimo {min_len} caracteres según política AD)"
    if policy.get("complexity", "on") == "on":
        classes = sum([
            bool(re.search(r"[A-Z]", pw)),
            bool(re.search(r"[a-z]", pw)),
            bool(re.search(r"[0-9]", pw)),
            bool(re.search(r"[^A-Za-z0-9]", pw)),
        ])
        if classes < 3:
            return "No cumple complejidad AD (requiere al menos 3 de: mayúsculas, minúsculas, números, símbolos)"
    return None


def query_directory_state():
    base_dn = get_base_dn()
    domain = base_dn_to_domain(base_dn)
    samba_active = run_cmd(["systemctl", "is-active", "--quiet", "samba-ad-dc"]).returncode == 0
    if not base_dn or not os.path.exists(SAM_LDB):
        return {
            "samba_active": samba_active,
            "sam_ready": False,
            "domain": domain,
            "base_dn": base_dn,
            "password_policy": get_password_policy(),
            "ous": [],
            "users": [],
            "groups": [],
            "computers": [],
        }

    # 1. OUs
    ou_recs = ldb_search(
        "(objectClass=organizationalUnit)",
        ["dn", "ou", "description"],
        base_dn=base_dn,
    )
    ous = []
    ou_dn_set = set()
    for r in ou_recs:
        dn = (r.get("dn") or [""])[0]
        if not dn:
            continue
        ou_dn_set.add(dn.lower())
        rdn = rel_dn(dn, base_dn)
        parts = [p for p in rdn.split(",") if p]
        name = (r.get("ou") or [extract_cn(dn)])[0]
        ous.append({
            "dn": dn,
            "rel_dn": rdn,
            "parent_dn": parent_of_dn(dn),
            "name": name,
            "description": (r.get("description") or [""])[0],
            "depth": max(0, len(parts) - 1),
            "protected": name.lower() == "domain controllers",
            "object_count": 0,
        })
    ous.sort(key=lambda o: (list(reversed(o["rel_dn"].lower().split(","))), o["name"].lower()))

    # 2. Equipos (Computers)
    comp_recs = ldb_search(
        "(&(objectCategory=computer)(objectClass=computer))",
        ["dn", "cn", "sAMAccountName", "dNSHostName", "operatingSystem", "userAccountControl"],
        base_dn=base_dn,
    )
    computers = []
    for r in comp_recs:
        dn = (r.get("dn") or [""])[0]
        if not dn:
            continue
        sam = (r.get("samaccountname") or [""])[0]
        name = (r.get("cn") or [sam.rstrip("$")])[0]
        uac = int((r.get("useraccountcontrol") or ["0"])[0] or "0")
        enabled = not bool(uac & 2)
        p_dn = parent_of_dn(dn)
        computers.append({
            "dn": dn,
            "ou_dn": p_dn,
            "ou_rel": rel_dn(p_dn, base_dn),
            "name": name,
            "sam": sam,
            "dns_host": (r.get("dnshostname") or [""])[0],
            "os": (r.get("operatingsystem") or [""])[0],
            "enabled": enabled,
            "is_dc": "ou=domain controllers" in dn.lower(),
        })
    computers.sort(key=lambda c: c["name"].lower())

    # 3. Usuarios (excluyendo equipos)
    user_recs = ldb_search(
        "(&(objectCategory=person)(objectClass=user)(!(objectClass=computer)))",
        [
            "dn",
            "sAMAccountName",
            "givenName",
            "sn",
            "displayName",
            "cn",
            "mail",
            "description",
            "userAccountControl",
            "userWorkstations",
            "memberOf",
            "pwdLastSet",
        ],
        base_dn=base_dn,
    )
    dn_to_sam = {}
    users = []
    for r in user_recs:
        dn = (r.get("dn") or [""])[0]
        sam = (r.get("samaccountname") or [""])[0]
        if not dn or not sam:
            continue
        dn_to_sam[dn.lower()] = sam
        uac = int((r.get("useraccountcontrol") or ["0"])[0] or "0")
        enabled = not bool(uac & 2)
        no_expiry = bool(uac & 65536)
        ws_raw = (r.get("userworkstations") or [""])[0]
        try:
            workstations = normalize_workstations(ws_raw)
        except ValueError:
            workstations = [x.strip() for x in ws_raw.split(",") if x.strip()]
        member_of_cns = sorted({extract_cn(gdn) for gdn in r.get("memberof", [])})
        p_dn = parent_of_dn(dn)
        given = (r.get("givenname") or [""])[0]
        sn = (r.get("sn") or [""])[0]
        disp = (r.get("displayname") or r.get("cn") or [sam])[0]
        pwd_last_set = (r.get("pwdlastset") or [""])[0]
        users.append({
            "dn": dn,
            "ou_dn": p_dn,
            "ou_rel": rel_dn(p_dn, base_dn),
            "username": sam,
            "given_name": given,
            "surname": sn,
            "display_name": disp,
            "mail": (r.get("mail") or [""])[0],
            "description": (r.get("description") or [""])[0],
            "enabled": enabled,
            "no_expiry": no_expiry,
            "pwd_must_change": pwd_last_set == "0",
            "workstations": workstations,
            "groups": member_of_cns,
            "protected": is_protected_user(sam),
        })
    users.sort(key=lambda u: (u["protected"], u["username"].lower()))

    # 4. Grupos
    grp_recs = ldb_search(
        "(objectClass=group)",
        ["dn", "cn", "sAMAccountName", "description", "member"],
        base_dn=base_dn,
    )
    groups = []
    for r in grp_recs:
        dn = (r.get("dn") or [""])[0]
        name = (r.get("cn") or r.get("samaccountname") or [""])[0]
        if not dn or not name:
            continue
        p_dn = parent_of_dn(dn)
        members = []
        for mdn in r.get("member", []):
            members.append(dn_to_sam.get(mdn.lower(), extract_cn(mdn)))
        members.sort(key=str.lower)
        low = name.lower()
        groups.append({
            "dn": dn,
            "ou_dn": p_dn,
            "ou_rel": rel_dn(p_dn, base_dn),
            "name": name,
            "description": (r.get("description") or [""])[0],
            "members": members,
            "member_count": len(members),
            "is_system": low in SYSTEM_GROUP_NAMES or p_dn.lower().startswith("cn=builtin,"),
            "protected": is_protected_group(name),
        })
    groups.sort(key=lambda g: (g["is_system"], g["name"].lower()))

    # Contar objetos directos por OU
    ou_counts = {o["dn"].lower(): 0 for o in ous}
    for obj in users + groups + computers:
        p = obj["ou_dn"].lower()
        if p in ou_counts:
            ou_counts[p] += 1
    for o in ous:
        p = o["parent_dn"].lower()
        if p in ou_counts:
            ou_counts[p] += 1
    for o in ous:
        o["object_count"] = ou_counts.get(o["dn"].lower(), 0)

    return {
        "samba_active": samba_active,
        "sam_ready": True,
        "domain": domain,
        "base_dn": base_dn,
        "password_policy": get_password_policy(),
        "ous": ous,
        "users": users,
        "groups": groups,
        "computers": computers,
    }


def find_user_dn(username, base_dn):
    recs = ldb_search(
        f"(&(objectClass=user)(!(objectClass=computer))(sAMAccountName={username}))",
        ["dn", "memberOf"],
        base_dn=base_dn,
    )
    if not recs:
        return None, []
    return (recs[0].get("dn") or [None])[0], recs[0].get("memberof", [])


def resolve_ou_rel(ou_input, base_dn, existing_ous):
    """Convierte nombre corto ('Estudiantes'), rel_dn ('OU=Estudiantes') o DN completo a rel_dn."""
    raw = (ou_input or "").strip()
    if not raw or raw.upper() in ("CN=USERS", "USERS", "DEFAULT", ""):
        return ""
    if base_dn and raw.lower().endswith("," + base_dn.lower()):
        return rel_dn(raw, base_dn)
    if raw.upper().startswith("OU=") or raw.upper().startswith("CN="):
        return raw
    # Buscar por nombre de OU existente
    for o in existing_ous:
        if o["name"].lower() == raw.lower() or o["rel_dn"].lower() == raw.lower():
            return o["rel_dn"]
    # Si contiene '/' tipo 'Estudiantes/10A', convertir a 'OU=10A,OU=Estudiantes'
    if "/" in raw:
        parts = [p.strip() for p in raw.split("/") if p.strip()]
        return ",".join(f"OU={p}" for p in reversed(parts))
    return f"OU={raw}"


def ensure_ou_exists(ou_rel, base_dn):
    """Crea la OU (y sus OUs padre si es anidada) si aún no existe."""
    if not ou_rel or ou_rel.upper().startswith("CN="):
        return
    parts = [p.strip() for p in ou_rel.split(",") if p.strip()]
    # Crear desde la raíz hacia abajo
    acc = []
    for part in reversed(parts):
        acc.insert(0, part)
        cur_rel = ",".join(acc)
        full_dn = f"{cur_rel},{base_dn}"
        if not ldb_search("(objectClass=organizationalUnit)", ["dn"], base_dn=full_dn, scope="base"):
            run_cmd(["samba-tool", "ou", "create", cur_rel], check=True)


def ldap_escape(val):
    s = str(val or "")
    for ch, esc in (("\\", "\\5c"), ("*", "\\2a"), ("(", "\\28"), (")", "\\29"), ("\x00", "\\00")):
        s = s.replace(ch, esc)
    return s


def ensure_group_exists(group_name, base_dn, default_ou_rel="OU=Grupos"):
    if not GROUP_RE.match(group_name):
        raise ValueError(f"Nombre de grupo inválido: '{group_name}'")
    recs = ldb_search(f"(&(objectClass=group)(cn={ldap_escape(group_name)}))", ["dn"], base_dn=base_dn)
    if recs:
        return
    cmd = ["samba-tool", "group", "add", group_name]
    if default_ou_rel:
        ensure_ou_exists(default_ou_rel, base_dn)
        cmd.append(f"--groupou={default_ou_rel}")
    run_cmd(cmd, check=True)


def create_single_user(spec, base_dn, existing_ous, policy, auto_create_missing=False):
    username = (spec.get("username") or "").strip()
    if not USERNAME_RE.match(username):
        raise ValueError(f"Nombre de usuario inválido: '{username}' (usa letras, números, ., _ o -; máx. 20)")
    if is_protected_user(username):
        raise ValueError(f"'{username}' es un nombre reservado del sistema.")

    password = spec.get("password") or ""
    if spec.get("auto_password") or not password:
        password = generate_ad_password(policy)
    else:
        pw_err = check_password_against_policy(password, policy)
        if pw_err:
            raise ValueError(pw_err)

    given = (spec.get("given_name") or "").strip()
    surname = (spec.get("surname") or "").strip()
    mail = (spec.get("mail") or "").strip()
    description = (spec.get("description") or "").strip()
    ou_rel = resolve_ou_rel(spec.get("ou_dn") or spec.get("ou_rel") or spec.get("ou") or "", base_dn, existing_ous)
    groups = [g.strip() for g in (spec.get("groups") or []) if str(g).strip()]
    workstations = normalize_workstations(spec.get("workstations"))
    must_change = bool(spec.get("must_change", False))
    no_expiry = bool(spec.get("no_expiry", False))

    if ou_rel and auto_create_missing:
        ensure_ou_exists(ou_rel, base_dn)

    cmd = ["samba-tool", "user", "create", username, password]
    if ou_rel and ou_rel.upper().startswith("OU="):
        cmd.append(f"--userou={ou_rel}")
    if given:
        cmd.append(f"--given-name={given}")
    if surname:
        cmd.append(f"--surname={surname}")
    if mail:
        cmd.append(f"--mail-address={mail}")
    if description:
        cmd.append(f"--description={description}")
    if must_change:
        cmd.append("--must-change-at-next-login")

    proc = run_cmd(cmd)
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()
        # Evitar filtrar la contraseña si apareciera en stderr
        err = err.replace(password, "***")
        raise RuntimeError(err or f"No se pudo crear el usuario {username}")

    if no_expiry and not must_change:
        run_cmd(["samba-tool", "user", "setexpiry", username, "--noexpiry"])

    dn, _ = find_user_dn(username, base_dn)
    if dn:
        display_name = (spec.get("display_name") or f"{given} {surname}".strip() or username).strip()
        if display_name:
            set_ldb_attr(dn, "displayName", display_name)
        if workstations:
            set_ldb_attr(dn, "userWorkstations", ",".join(workstations))

    for g in groups:
        if g.lower() == "domain users":
            continue
        if auto_create_missing:
            ensure_group_exists(g, base_dn)
        run_cmd(["samba-tool", "group", "addmembers", g, username])

    return {
        "username": username,
        "password": password,
        "display_name": f"{given} {surname}".strip() or username,
        "ou_rel": ou_rel or "CN=Users",
        "groups": groups,
        "workstations": workstations,
    }


def update_single_user(spec, base_dn, existing_ous, auto_create_missing=False):
    username = (spec.get("username") or "").strip()
    if not username:
        raise ValueError("Falta username.")
    dn, current_group_dns = find_user_dn(username, base_dn)
    if not dn:
        raise ValueError(f"El usuario '{username}' no existe en AD.")

    if "given_name" in spec:
        set_ldb_attr(dn, "givenName", (spec.get("given_name") or "").strip())
    if "surname" in spec:
        set_ldb_attr(dn, "sn", (spec.get("surname") or "").strip())
    if "display_name" in spec:
        set_ldb_attr(dn, "displayName", (spec.get("display_name") or "").strip())
    elif "given_name" in spec or "surname" in spec:
        dn_disp = f"{(spec.get('given_name') or '').strip()} {(spec.get('surname') or '').strip()}".strip()
        if dn_disp:
            set_ldb_attr(dn, "displayName", dn_disp)
    if "mail" in spec:
        set_ldb_attr(dn, "mail", (spec.get("mail") or "").strip())
    if "description" in spec:
        set_ldb_attr(dn, "description", (spec.get("description") or "").strip())
    if "workstations" in spec:
        ws = normalize_workstations(spec.get("workstations"))
        set_ldb_attr(dn, "userWorkstations", ",".join(ws) if ws else None)

    if "ou_dn" in spec or "ou_rel" in spec or "ou" in spec:
        target_ou = resolve_ou_rel(spec.get("ou_dn") or spec.get("ou_rel") or spec.get("ou") or "", base_dn, existing_ous)
        cur_parent = rel_dn(parent_of_dn(dn), base_dn)
        target_rel = target_ou or "CN=Users"
        if target_rel.lower() != cur_parent.lower():
            if target_rel.upper().startswith("OU=") and auto_create_missing:
                ensure_ou_exists(target_rel, base_dn)
            run_cmd(["samba-tool", "user", "move", username, target_rel], check=True)

    if "groups" in spec and spec["groups"] is not None:
        desired = {g.strip() for g in spec["groups"] if str(g).strip() and str(g).strip().lower() != "domain users"}
        current = {extract_cn(gdn) for gdn in current_group_dns if extract_cn(gdn).lower() != "domain users"}
        desired_low = {g.lower(): g for g in desired}
        current_low = {g.lower(): g for g in current}
        for gl, gname in desired_low.items():
            if gl not in current_low:
                if auto_create_missing:
                    ensure_group_exists(gname, base_dn)
                run_cmd(["samba-tool", "group", "addmembers", gname, username])
        for gl, gname in current_low.items():
            if gl not in desired_low:
                run_cmd(["samba-tool", "group", "removemembers", gname, username])


# ==============================================================================
# IMPORTADOR EN LOTE (CSV / EXCEL ESPAÑOL / PEGAR TEXTO)
# ==============================================================================
HEADER_MAP = {
    "usuario": "username",
    "user": "username",
    "username": "username",
    "login": "username",
    "cuenta": "username",
    "nombre": "given_name",
    "nombres": "given_name",
    "given_name": "given_name",
    "first_name": "given_name",
    "apellido": "surname",
    "apellidos": "surname",
    "surname": "surname",
    "last_name": "surname",
    "nombre_completo": "full_name",
    "full_name": "full_name",
    "estudiante": "full_name",
    "clave": "password",
    "password": "password",
    "contrasena": "password",
    "ou": "ou",
    "unidad": "ou",
    "unidad_organizativa": "ou",
    "grupo": "groups",
    "grupos": "groups",
    "group": "groups",
    "groups": "groups",
    "curso": "groups",
    "grado": "groups",
    "estacion": "workstations",
    "estaciones": "workstations",
    "pc": "workstations",
    "equipo": "workstations",
    "workstation": "workstations",
    "workstations": "workstations",
    "puesto": "workstations",
    "correo": "mail",
    "email": "mail",
    "mail": "mail",
    "descripcion": "description",
    "description": "description",
}


def detect_delimiter(sample_lines):
    counts = {"\t": 0, ";": 0, ",": 0}
    for ln in sample_lines[:10]:
        for d in counts:
            counts[d] += ln.count(d)
    best = max(counts.items(), key=lambda kv: kv[1])
    return best[0] if best[1] > 0 else ","


def parse_bulk_rows(payload, state):
    raw_text = (payload.get("csv_text") or "").lstrip("\ufeff").strip()
    if not raw_text:
        return []
    lines = [ln for ln in raw_text.splitlines() if ln.strip()]
    if not lines:
        return []

    delim = detect_delimiter(lines)
    reader = csv.reader(io.StringIO("\n".join(lines)), delimiter=delim)
    raw_rows = [row for row in reader if any(c.strip() for c in row)]
    if not raw_rows:
        return []

    # Detectar si la primera fila es cabecera
    first_norm = [strip_accents(c).strip().lower().replace(" ", "_") for c in raw_rows[0]]
    mapped_header = [HEADER_MAP.get(c) for c in first_norm]
    if any(mapped_header):
        col_keys = mapped_header
        data_rows = raw_rows[1:]
    else:
        # Sin cabecera: asumir orden práctico según columnas
        # usuario, nombre, apellido, clave, grupo, estacion, ou
        col_keys = ["username", "given_name", "surname", "password", "groups", "workstations", "ou"]
        data_rows = raw_rows

    existing_users_map = {u["username"].lower(): u for u in state["users"]}
    existing_ous = state["ous"]
    policy = state["password_policy"]

    default_ou = (payload.get("default_ou") or "").strip()
    default_groups = [g.strip() for g in (payload.get("default_groups") or []) if str(g).strip()]
    password_mode = payload.get("password_mode") or "csv_or_common"
    common_password = payload.get("common_password") or ""
    existing_mode = payload.get("existing_mode") or "skip"

    planned_usernames = set(existing_users_map.keys())
    parsed = []

    for idx, row in enumerate(data_rows, start=1):
        rec = {}
        for col_i, key in enumerate(col_keys):
            if not key or col_i >= len(row):
                continue
            val = row[col_i].strip()
            if key == "groups":
                prev = rec.get("groups", [])
                if val:
                    prev.extend([g.strip() for g in re.split(r"[|,]+", val) if g.strip()])
                rec["groups"] = prev
            else:
                rec[key] = val

        # Si solo viene full_name, dividir en nombre + apellido
        if rec.get("full_name") and not rec.get("given_name"):
            parts = rec["full_name"].split()
            if len(parts) >= 2:
                rec["given_name"] = parts[0]
                rec["surname"] = " ".join(parts[1:])
            else:
                rec["given_name"] = rec["full_name"]

        given = rec.get("given_name", "").strip()
        surname = rec.get("surname", "").strip()
        username = rec.get("username", "").strip()

        # Autogenerar usuario limpio si vino vacío (ej. m.pena)
        auto_user = False
        if not username and (given or surname):
            auto_user = True
            g_tok = slugify_token(given.split()[0] if given else "")
            s_tok = slugify_token(surname.split()[0] if surname else "")
            base_u = f"{g_tok[:1]}.{s_tok}" if (g_tok and s_tok) else (g_tok or s_tok)
            base_u = base_u[:18] or f"user{idx}"
            cand = base_u
            n = 2
            while cand.lower() in planned_usernames:
                cand = f"{base_u[:17]}{n}"
                n += 1
            username = cand

        row_groups = list(default_groups)
        for g in rec.get("groups", []):
            if g and g.lower() not in {x.lower() for x in row_groups}:
                row_groups.append(g)

        ou_val = rec.get("ou") or default_ou
        ou_rel = resolve_ou_rel(ou_val, state["base_dn"], existing_ous) if ou_val else ""

        errors = []
        ws_list = []
        if rec.get("workstations"):
            try:
                ws_list = normalize_workstations(rec["workstations"])
            except ValueError as exc:
                errors.append(str(exc))

        if not username:
            errors.append("Falta nombre de usuario (ni nombre/apellido para generarlo)")
        elif not USERNAME_RE.match(username):
            errors.append(f"Usuario inválido: '{username}' (usa letras/números/._- máx 20)")
        elif is_protected_user(username):
            errors.append(f"'{username}' es cuenta reservada del sistema")

        # Contraseña
        row_pw = rec.get("password", "").strip()
        pw_source = "csv"
        if password_mode == "random":
            row_pw = ""
            pw_source = "auto"
        elif password_mode == "common":
            row_pw = common_password
            pw_source = "común"
        else:  # csv_or_common
            if not row_pw:
                if common_password:
                    row_pw = common_password
                    pw_source = "común"
                else:
                    pw_source = "auto"

        exists = username.lower() in existing_users_map
        if exists:
            action = "update" if existing_mode == "update" else "skip"
        else:
            action = "create"
            if row_pw:
                pw_err = check_password_against_policy(row_pw, policy)
                if pw_err:
                    errors.append(pw_err)
            if username:
                if username.lower() in planned_usernames and not auto_user:
                    errors.append(f"Usuario duplicado dentro del mismo lote: '{username}'")
                planned_usernames.add(username.lower())

        status = "error" if errors else action
        parsed.append({
            "row": idx,
            "status": status,
            "errors": errors,
            "username": username,
            "given_name": given,
            "surname": surname,
            "display_name": f"{given} {surname}".strip() or username,
            "password": row_pw,
            "pw_source": pw_source,
            "ou_rel": ou_rel or "CN=Users",
            "groups": row_groups,
            "workstations": ws_list,
            "mail": rec.get("mail", ""),
            "description": rec.get("description", ""),
        })

    return parsed


def main():
    if len(sys.argv) < 2:
        fail("Uso: backend.py <acción>")
    action = sys.argv[1].strip().lower()

    if action == "state":
        ok(query_directory_state())

    payload = read_payload()
    state = query_directory_state()
    if not state.get("sam_ready"):
        fail("Samba AD DC no está inicializado (/var/lib/samba/private/sam.ldb no encontrado).")
    base_dn = state["base_dn"]

    try:
        if action == "create-user":
            res = create_single_user(
                payload,
                base_dn,
                state["ous"],
                state["password_policy"],
                auto_create_missing=bool(payload.get("auto_create_missing", True)),
            )
            ok({"user": res, "message": f"Usuario '{res['username']}' creado correctamente."})

        elif action == "update-user":
            update_single_user(
                payload,
                base_dn,
                state["ous"],
                auto_create_missing=bool(payload.get("auto_create_missing", True)),
            )
            ok({"message": f"Usuario '{payload.get('username')}' actualizado."})

        elif action == "reset-password":
            username = (payload.get("username") or "").strip()
            if not username:
                fail("Falta el nombre de usuario.")
            pw = payload.get("password") or ""
            if payload.get("auto_password") or not pw:
                pw = generate_ad_password(state["password_policy"])
            else:
                pw_err = check_password_against_policy(pw, state["password_policy"])
                if pw_err:
                    fail(pw_err)
            cmd = ["samba-tool", "user", "setpassword", username, f"--newpassword={pw}"]
            if payload.get("must_change"):
                cmd.append("--must-change-at-next-login")
            proc = run_cmd(cmd)
            if proc.returncode != 0:
                err = (proc.stderr or proc.stdout or "").replace(pw, "***").strip()
                fail(f"No se pudo cambiar la contraseña: {err}")
            if payload.get("no_expiry") and not payload.get("must_change"):
                run_cmd(["samba-tool", "user", "setexpiry", username, "--noexpiry"])
            ok({"username": username, "password": pw, "message": f"Contraseña de '{username}' actualizada."})

        elif action == "set-enabled":
            username = (payload.get("username") or "").strip()
            enabled = bool(payload.get("enabled", True))
            if is_protected_user(username):
                fail(f"La cuenta protegida '{username}' no puede deshabilitarse desde la web.")
            sub = "enable" if enabled else "disable"
            run_cmd(["samba-tool", "user", sub, username], check=True)
            ok({"message": f"Usuario '{username}' {'habilitado' if enabled else 'deshabilitado'}."})

        elif action == "delete-user":
            username = (payload.get("username") or "").strip()
            if is_protected_user(username):
                fail(f"La cuenta protegida '{username}' no puede eliminarse.")
            run_cmd(["samba-tool", "user", "delete", username], check=True)
            ok({"message": f"Usuario '{username}' eliminado del dominio."})

        elif action == "preview-bulk":
            rows = parse_bulk_rows(payload, state)
            summary = {
                "total": len(rows),
                "create": sum(1 for r in rows if r["status"] == "create"),
                "update": sum(1 for r in rows if r["status"] == "update"),
                "skip": sum(1 for r in rows if r["status"] == "skip"),
                "error": sum(1 for r in rows if r["status"] == "error"),
            }
            # No exponer contraseñas en preview más que indicador
            preview_rows = [{k: v for k, v in r.items() if k != "password"} for r in rows]
            ok({"rows": preview_rows, "summary": summary})

        elif action == "bulk-users":
            rows = parse_bulk_rows(payload, state)
            auto_create_missing = bool(payload.get("auto_create_missing", True))
            no_expiry = bool(payload.get("no_expiry", True))
            must_change = bool(payload.get("must_change", False))

            created = []
            updated = []
            skipped = []
            failed = []

            for r in rows:
                if r["status"] == "error":
                    failed.append({"row": r["row"], "username": r["username"], "error": "; ".join(r["errors"])})
                    continue
                if r["status"] == "skip":
                    skipped.append({"row": r["row"], "username": r["username"]})
                    continue
                try:
                    if r["status"] == "create":
                        res = create_single_user(
                            {
                                "username": r["username"],
                                "password": r["password"],
                                "auto_password": not bool(r["password"]),
                                "given_name": r["given_name"],
                                "surname": r["surname"],
                                "display_name": r["display_name"],
                                "ou_rel": r["ou_rel"],
                                "groups": r["groups"],
                                "workstations": r["workstations"],
                                "mail": r["mail"],
                                "description": r["description"],
                                "no_expiry": no_expiry,
                                "must_change": must_change,
                            },
                            base_dn,
                            state["ous"],
                            state["password_policy"],
                            auto_create_missing=auto_create_missing,
                        )
                        created.append(res)
                    elif r["status"] == "update":
                        upd_spec = {"username": r["username"]}
                        if r["given_name"]:
                            upd_spec["given_name"] = r["given_name"]
                        if r["surname"]:
                            upd_spec["surname"] = r["surname"]
                        if r["ou_rel"] and r["ou_rel"] != "CN=Users":
                            upd_spec["ou_rel"] = r["ou_rel"]
                        if r["workstations"]:
                            upd_spec["workstations"] = r["workstations"]
                        update_single_user(upd_spec, base_dn, state["ous"], auto_create_missing=auto_create_missing)
                        # En modo update masivo, AGREGAR los grupos del CSV sin quitar los previos
                        for g in r["groups"]:
                            if g.lower() == "domain users":
                                continue
                            if auto_create_missing:
                                ensure_group_exists(g, base_dn)
                            run_cmd(["samba-tool", "group", "addmembers", g, r["username"]])
                        updated.append({"username": r["username"], "ou_rel": r["ou_rel"], "workstations": r["workstations"]})
                except Exception as exc:
                    failed.append({"row": r["row"], "username": r["username"], "error": str(exc)})

            ok({
                "created": created,
                "updated": updated,
                "skipped": skipped,
                "failed": failed,
                "message": f"Lote completado: {len(created)} creados, {len(updated)} actualizados, {len(skipped)} omitidos, {len(failed)} con error.",
            })

        elif action == "batch-action":
            op = (payload.get("op") or "").strip().lower()
            usernames = [str(u).strip() for u in (payload.get("usernames") or []) if str(u).strip()]
            if not usernames:
                fail("Selecciona al menos un usuario.")

            done_list = []
            err_list = []
            creds = []
            for uname in usernames:
                try:
                    if op in ("disable", "delete") and is_protected_user(uname):
                        raise ValueError("Cuenta protegida del sistema")
                    if op == "enable":
                        run_cmd(["samba-tool", "user", "enable", uname], check=True)
                    elif op == "disable":
                        run_cmd(["samba-tool", "user", "disable", uname], check=True)
                    elif op == "delete":
                        run_cmd(["samba-tool", "user", "delete", uname], check=True)
                    elif op == "move_ou":
                        target = resolve_ou_rel(payload.get("ou_rel") or "", base_dn, state["ous"]) or "CN=Users"
                        run_cmd(["samba-tool", "user", "move", uname, target], check=True)
                    elif op == "add_group":
                        grp = (payload.get("group") or "").strip()
                        if not grp:
                            raise ValueError("Falta nombre de grupo")
                        run_cmd(["samba-tool", "group", "addmembers", grp, uname], check=True)
                    elif op == "remove_group":
                        grp = (payload.get("group") or "").strip()
                        if not grp:
                            raise ValueError("Falta nombre de grupo")
                        run_cmd(["samba-tool", "group", "removemembers", grp, uname], check=True)
                    elif op == "set_workstations":
                        ws = normalize_workstations(payload.get("workstations"))
                        dn, _ = find_user_dn(uname, base_dn)
                        if not dn:
                            raise ValueError("Usuario no encontrado")
                        set_ldb_attr(dn, "userWorkstations", ",".join(ws) if ws else None)
                    elif op == "reset_password":
                        pw = payload.get("password") or ""
                        if payload.get("auto_password") or not pw:
                            pw = generate_ad_password(state["password_policy"])
                        else:
                            pw_err = check_password_against_policy(pw, state["password_policy"])
                            if pw_err:
                                raise ValueError(pw_err)
                        cmd = ["samba-tool", "user", "setpassword", uname, f"--newpassword={pw}"]
                        if payload.get("must_change"):
                            cmd.append("--must-change-at-next-login")
                        proc = run_cmd(cmd)
                        if proc.returncode != 0:
                            raise RuntimeError((proc.stderr or proc.stdout or "").replace(pw, "***").strip())
                        creds.append({"username": uname, "password": pw})
                    else:
                        raise ValueError(f"Operación en lote desconocida: {op}")
                    done_list.append(uname)
                except Exception as exc:
                    err_list.append({"username": uname, "error": str(exc)})

            ok({
                "done": done_list,
                "errors": err_list,
                "credentials": creds,
                "message": f"Acción '{op}': {len(done_list)} completados, {len(err_list)} con error.",
            })

        elif action == "create-group":
            name = (payload.get("name") or "").strip()
            if not GROUP_RE.match(name):
                fail("Nombre de grupo inválido (usa letras, números, espacios, guion o punto; máx. 64).")
            desc = (payload.get("description") or "").strip()
            ou_rel = resolve_ou_rel(payload.get("ou_rel") or "OU=Grupos", base_dn, state["ous"])
            cmd = ["samba-tool", "group", "add", name]
            if ou_rel and ou_rel.upper().startswith("OU="):
                ensure_ou_exists(ou_rel, base_dn)
                cmd.append(f"--groupou={ou_rel}")
            if desc:
                cmd.append(f"--description={desc}")
            run_cmd(cmd, check=True)
            ok({"message": f"Grupo '{name}' creado."})

        elif action == "delete-group":
            name = (payload.get("name") or "").strip()
            if is_protected_group(name):
                fail(f"El grupo protegido '{name}' no puede eliminarse.")
            run_cmd(["samba-tool", "group", "delete", name], check=True)
            ok({"message": f"Grupo '{name}' eliminado."})

        elif action == "group-members":
            name = (payload.get("name") or "").strip()
            op = (payload.get("op") or "add").strip().lower()
            members = [str(m).strip() for m in (payload.get("members") or []) if str(m).strip()]
            if not name or not members:
                fail("Indica grupo y al menos un usuario.")
            sub = "addmembers" if op == "add" else "removemembers"
            run_cmd(["samba-tool", "group", sub, name, ",".join(members)], check=True)
            ok({"message": f"Miembros actualizados en '{name}' ({len(members)})."})

        elif action == "create-ou":
            name = (payload.get("name") or "").strip()
            if not OU_NAME_RE.match(name):
                fail("Nombre de OU inválido (evita comas o caracteres especiales).")
            parent_rel = resolve_ou_rel(payload.get("parent_rel") or "", base_dn, state["ous"])
            desc = (payload.get("description") or "").strip()
            ou_rel = f"OU={name},{parent_rel}" if parent_rel else f"OU={name}"
            cmd = ["samba-tool", "ou", "create", ou_rel]
            if desc:
                cmd.append(f"--description={desc}")
            run_cmd(cmd, check=True)
            ok({"ou_rel": ou_rel, "message": f"Unidad Organizativa '{ou_rel}' creada."})

        elif action == "delete-ou":
            ou_rel = resolve_ou_rel(payload.get("ou_rel") or "", base_dn, state["ous"])
            if not ou_rel or ou_rel.lower() == "ou=domain controllers":
                fail("Esta Unidad Organizativa no puede eliminarse.")
            force = bool(payload.get("force", False))
            if force:
                full_ou = f"{ou_rel},{base_dn}".lower()
                for u in state["users"]:
                    if u["protected"] and u["dn"].lower().endswith(full_ou):
                        fail(f"No se puede forzar el borrado: la cuenta protegida '{u['username']}' está dentro de {ou_rel}.")
            cmd = ["samba-tool", "ou", "delete", ou_rel]
            if force:
                cmd.append("--force-subtree-delete")
            run_cmd(cmd, check=True)
            ok({"message": f"Unidad Organizativa '{ou_rel}' eliminada."})

        elif action == "move-computer":
            name = (payload.get("name") or "").strip().rstrip("$")
            target = resolve_ou_rel(payload.get("ou_rel") or "", base_dn, state["ous"]) or "CN=Computers"
            if not name:
                fail("Falta nombre del equipo.")
            run_cmd(["samba-tool", "computer", "move", name, target], check=True)
            ok({"message": f"Equipo '{name}' movido a {target}."})

        elif action == "delete-computer":
            name = (payload.get("name") or "").strip().rstrip("$")
            if not name:
                fail("Falta nombre del equipo.")
            run_cmd(["samba-tool", "computer", "delete", name], check=True)
            ok({"message": f"Equipo '{name}' eliminado del dominio."})

        elif action == "set-password-policy":
            cmd = ["samba-tool", "domain", "passwordsettings", "set"]
            preset = (payload.get("preset") or "").strip().lower()
            if preset == "school":
                cmd += [
                    "--complexity=off",
                    "--min-pwd-length=4",
                    "--min-pwd-age=0",
                    "--max-pwd-age=0",
                    "--history-length=0",
                    "--account-lockout-threshold=0",
                ]
            elif preset == "strict":
                cmd += [
                    "--complexity=on",
                    "--min-pwd-length=8",
                    "--min-pwd-age=1",
                    "--max-pwd-age=90",
                    "--history-length=12",
                    "--account-lockout-threshold=5",
                ]
            else:
                if "min_length" in payload:
                    ml = max(1, min(int(payload["min_length"]), 24))
                    cmd.append(f"--min-pwd-length={ml}")
                if "complexity" in payload:
                    cx = "on" if str(payload["complexity"]).lower() in ("on", "true", "1") else "off"
                    cmd.append(f"--complexity={cx}")
                if "max_pwd_age" in payload:
                    ma = max(0, min(int(payload["max_pwd_age"]), 999))
                    cmd.append(f"--max-pwd-age={ma}")
                if "min_pwd_age" in payload:
                    mi = max(0, min(int(payload["min_pwd_age"]), 99))
                    cmd.append(f"--min-pwd-age={mi}")
                if "history_length" in payload:
                    hl = max(0, min(int(payload["history_length"]), 24))
                    cmd.append(f"--history-length={hl}")
                if "lockout_threshold" in payload:
                    lt = max(0, min(int(payload["lockout_threshold"]), 999))
                    cmd.append(f"--account-lockout-threshold={lt}")
            if len(cmd) <= 4:
                fail("No se indicaron parámetros de política.")
            run_cmd(cmd, check=True)
            msg = (
                "Perfil Escolar aplicado (mín. 4, sin complejidad, no vencen, sin bloqueo)."
                if preset == "school"
                else "Perfil Estricto aplicado (mín. 8, complejidad activa, 90 días, bloqueo 5 intentos)."
                if preset == "strict"
                else "Política de contraseñas del dominio actualizada."
            )
            ok({"password_policy": get_password_policy(), "message": msg})

        else:
            fail(f"Acción no reconocida: {action}")

    except Exception as exc:
        fail(str(exc))


if __name__ == "__main__":
    main()
