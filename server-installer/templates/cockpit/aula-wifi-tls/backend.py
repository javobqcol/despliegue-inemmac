#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""
Backend PKI EAP-TLS para Cockpit (Wi-Fi 802.1X con certificados por equipo).
Gestiona una CA privada OpenSSL para FreeRADIUS 3.x:
  - Inicialización / renovación completa de CA + Server cert + CRL (hasta 10 años)
  - Emisión individual o en lote (HOST_PREFIX01..TOTAL_PCS)
  - Exportación .p12 opcional (para docentes / Windows / Android)
  - Revocación individual con actualización automática de CRL y recarga de FreeRADIUS
  - Coexistencia EAP-TLS + PEAP para migración sin cortes
"""
import base64
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

AULA_CONF = Path("/opt/aula-libre/aula.conf")
RADIUS_DIR = Path(os.environ.get("AULA_RADIUS_DIR", "/etc/freeradius/3.0"))
CERTS_DIR = RADIUS_DIR / "certs"
PKI_DIR = CERTS_DIR / "aula-pki"
MOD_EAP = RADIUS_DIR / "mods-available" / "eap"
MOD_EAP_ENABLED = RADIUS_DIR / "mods-enabled" / "eap"

VALID_CN = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$")


def load_aula_conf() -> dict[str, str]:
    cfg: dict[str, str] = {}
    if AULA_CONF.is_file():
        for line in AULA_CONF.read_text(encoding="utf-8", errors="ignore").splitlines():
            s = line.strip()
            if s and not s.startswith("#") and "=" in s:
                k, v = s.split("=", 1)
                cfg[k.strip()] = v.strip().strip('"').strip("'")
    return cfg


def _run(cmd: list[str], check: bool = True, env: dict | None = None) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, check=check, env=env)


def _chown_freerad(path: Path, mode: int | None = None) -> None:
    try:
        import grp, pwd
        uid = pwd.getpwnam("freerad").pw_uid
        gid = grp.getgrnam("freerad").gr_gid
        os.chown(path, uid, gid)
    except Exception:
        pass
    if mode is not None:
        try:
            os.chmod(path, mode)
        except OSError:
            pass


def _parse_x509_info(cert_path: Path) -> dict:
    if not cert_path.is_file():
        return {}
    res = _run(["openssl", "x509", "-in", str(cert_path), "-noout", "-subject", "-serial", "-dates", "-issuer"], check=False)
    if res.returncode != 0:
        return {}
    info = {}
    for line in res.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            info[k.strip().lower()] = v.strip()
    return info


def _openssl_cnf_content(pki_dir: Path, domain: str, school: str, days: int) -> str:
    return f"""[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = {pki_dir}
certs             = $dir/issued
crl_dir           = $dir/crl
new_certs_dir     = $dir/newcerts
database          = $dir/index.txt
serial            = $dir/serial
crlnumber         = $dir/crlnumber
private_key       = $dir/ca.key
certificate       = $dir/ca.pem
crl               = $dir/crl.pem
default_days      = {days}
default_crl_days  = 3650
default_md        = sha256
preserve          = no
policy            = policy_loose
unique_subject    = no

[ policy_loose ]
countryName             = optional
stateOrProvinceName     = optional
organizationName        = optional
organizationalUnitName  = optional
commonName              = supplied
emailAddress            = optional

[ req ]
default_bits        = 2048
distinguished_name  = req_dn
string_mask         = utf8only
default_md          = sha256

[ req_dn ]
commonName          = Common Name

[ v3_ca ]
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
basicConstraints = critical, CA:true
keyUsage = critical, digitalSignature, cRLSign, keyCertSign

[ v3_server ]
basicConstraints = CA:FALSE
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth

[ v3_client ]
basicConstraints = CA:FALSE
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
keyUsage = critical, digitalSignature
extendedKeyUsage = clientAuth
"""


def _write_eap_config(ca_pem: Path, server_pem: Path, server_key: Path, crl_pem: Path, crl_dir: Path) -> None:
    if MOD_EAP.is_file():
        bak = RADIUS_DIR / f"mods-available/eap.pre-aula-tls.{int(time.time())}"
        shutil.copy2(MOD_EAP, bak)

    content = f"""# Generado por Aula Libre — Wi-Fi 802.1X (EAP-TLS + PEAP en paralelo)
eap {{
    default_eap_type = tls
    timer_expire = 60
    ignore_unknown_eap_types = no
    cisco_accounting_username_bug = no
    max_sessions = ${{max_requests}}

    gtc {{
        auth_type = PAP
    }}

    tls-config tls-eaptls {{
        private_key_file = {server_key}
        certificate_file = {server_pem}
        ca_file = {ca_pem}
        ca_path = {crl_dir}
        crl_file = {crl_pem}
        check_crl = yes
        cipher_list = "DEFAULT"
        cipher_server_preference = no
        tls_min_version = "1.2"
        tls_max_version = "1.3"
        cache {{
            enable = no
        }}
        verify {{
            require_certificate = yes
        }}
        ocsp {{
            enable = no
        }}
    }}

    tls-config tls-peap {{
        private_key_file = {server_key}
        certificate_file = {server_pem}
        ca_file = {ca_pem}
        ca_path = {crl_dir}
        check_crl = no
        cipher_list = "DEFAULT"
        cipher_server_preference = no
        tls_min_version = "1.2"
        tls_max_version = "1.3"
        cache {{
            enable = no
        }}
        verify {{
            require_certificate = no
        }}
        ocsp {{
            enable = no
        }}
    }}

    tls {{
        tls = tls-eaptls
    }}

    ttls {{
        tls = tls-peap
        default_eap_type = mschapv2
        copy_request_to_tunnel = no
        use_tunneled_reply = no
        virtual_server = "inner-tunnel"
    }}

    peap {{
        tls = tls-peap
        default_eap_type = mschapv2
        copy_request_to_tunnel = no
        use_tunneled_reply = no
        virtual_server = "inner-tunnel"
    }}

    mschapv2 {{
    }}
}}
"""
    MOD_EAP.parent.mkdir(parents=True, exist_ok=True)
    MOD_EAP.write_text(content, encoding="utf-8")
    _chown_freerad(MOD_EAP, 0o640)
    MOD_EAP_ENABLED.parent.mkdir(parents=True, exist_ok=True)
    if not MOD_EAP_ENABLED.exists() and not MOD_EAP_ENABLED.is_symlink():
        MOD_EAP_ENABLED.symlink_to("../mods-available/eap")


def _refresh_crl_and_hashes() -> None:
    cnf = PKI_DIR / "openssl.cnf"
    crl_pem = PKI_DIR / "crl.pem"
    crl_dir = PKI_DIR / "crl"
    ca_pem = PKI_DIR / "ca.pem"
    crl_dir.mkdir(parents=True, exist_ok=True)
    _run(["openssl", "ca", "-config", str(cnf), "-gencrl", "-out", str(crl_pem)])
    _chown_freerad(crl_pem, 0o644)

    # Colocar ca.pem y crl.pem con symlinks de hash OpenSSL en crl_dir para check_crl=yes
    shutil.copy2(ca_pem, crl_dir / "ca.pem")
    shutil.copy2(crl_pem, crl_dir / "crl.pem")
    _chown_freerad(crl_dir / "ca.pem", 0o644)
    _chown_freerad(crl_dir / "crl.pem", 0o644)
    if shutil.which("c_rehash"):
        _run(["c_rehash", str(crl_dir)], check=False)
    else:
        _run(["openssl", "rehash", str(crl_dir)], check=False)


def _reload_freeradius() -> tuple[bool, str]:
    if not shutil.which("freeradius") or os.environ.get("AULA_SKIP_SYSTEMCTL") == "1":
        return True, "omitido"
    chk = _run(["freeradius", "-CX"], check=False)
    if chk.returncode != 0:
        return False, (chk.stderr or chk.stdout)[-600:]
    _run(["systemctl", "restart", "freeradius"], check=False)
    act = _run(["systemctl", "is-active", "freeradius"], check=False)
    return act.returncode == 0, act.stdout.strip()


def init_pki(payload: dict) -> dict:
    cfg = load_aula_conf()
    school = str(payload.get("org") or cfg.get("SCHOOL_NAME") or "Aula Libre").strip()[:60]
    domain = str(payload.get("domain") or cfg.get("DOMAIN") or "ad.colegio.lan").strip().lower()
    dc_host = str(cfg.get("DC_HOSTNAME") or socket.gethostname().split(".")[0]).strip().lower()
    server_cn = str(payload.get("server_cn") or f"{dc_host}.{domain}").strip()
    server_ip = str(cfg.get("SERVER_IP") or "").strip()
    ca_days = max(365, min(7300, int(payload.get("ca_days") or 3650)))
    srv_days = max(365, min(3650, int(payload.get("server_days") or 3650)))
    configure_eap = bool(payload.get("configure_eap", True))

    # Respaldo previo de seguridad si ya existía PKI
    backup_path = ""
    if PKI_DIR.exists() and any(PKI_DIR.iterdir()):
        ts = time.strftime("%Y%m%d-%H%M%S")
        backup_dir = CERTS_DIR / f"aula-pki.bak.{ts}"
        shutil.copytree(PKI_DIR, backup_dir)
        backup_path = str(backup_dir)
        shutil.rmtree(PKI_DIR)

    for sub in (PKI_DIR, PKI_DIR / "issued", PKI_DIR / "newcerts", PKI_DIR / "crl"):
        sub.mkdir(parents=True, exist_ok=True)
        _chown_freerad(sub, 0o750)

    (PKI_DIR / "index.txt").write_text("", encoding="utf-8")
    (PKI_DIR / "index.txt.attr").write_text("unique_subject = no\n", encoding="utf-8")
    (PKI_DIR / "serial").write_text("1000\n", encoding="utf-8")
    (PKI_DIR / "crlnumber").write_text("1000\n", encoding="utf-8")

    cnf = PKI_DIR / "openssl.cnf"
    cnf.write_text(_openssl_cnf_content(PKI_DIR, domain, school, srv_days), encoding="utf-8")

    ca_key = PKI_DIR / "ca.key"
    ca_pem = PKI_DIR / "ca.pem"
    srv_key = PKI_DIR / "server.key"
    srv_csr = PKI_DIR / "server.csr"
    srv_pem = PKI_DIR / "server.pem"
    srv_ext = PKI_DIR / "server_ext.cnf"

    safe_org = re.sub(r"[/\r\n]", " ", school)
    # 1. Generar CA raíz (4096 bits, 10 años por defecto)
    _run([
        "openssl", "req", "-x509", "-newkey", "rsa:4096", "-nodes", "-sha256",
        "-days", str(ca_days),
        "-keyout", str(ca_key),
        "-out", str(ca_pem),
        "-subj", f"/O={safe_org}/CN={safe_org} Wi-Fi CA",
        "-config", str(cnf),
        "-extensions", "v3_ca",
    ])
    _chown_freerad(ca_key, 0o600)
    _chown_freerad(ca_pem, 0o644)

    # 2. Generar certificado del servidor RADIUS con SAN (DNS + IP)
    san_items = [f"DNS:{server_cn}"]
    if server_ip and re.match(r"^\d+\.\d+\.\d+\.\d+$", server_ip):
        san_items.append(f"IP:{server_ip}")
    srv_ext.write_text(
        "basicConstraints = CA:FALSE\n"
        "subjectKeyIdentifier = hash\n"
        "authorityKeyIdentifier = keyid,issuer\n"
        "keyUsage = critical, digitalSignature, keyEncipherment\n"
        "extendedKeyUsage = serverAuth\n"
        f"subjectAltName = {','.join(san_items)}\n",
        encoding="utf-8",
    )
    _run([
        "openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256",
        "-keyout", str(srv_key),
        "-out", str(srv_csr),
        "-subj", f"/O={safe_org}/CN={server_cn}",
    ])
    _run([
        "openssl", "ca", "-batch", "-config", str(cnf),
        "-days", str(srv_days),
        "-extfile", str(srv_ext),
        "-in", str(srv_csr),
        "-out", str(srv_pem),
    ])
    srv_csr.unlink(missing_ok=True)
    _chown_freerad(srv_key, 0o640)
    _chown_freerad(srv_pem, 0o644)

    # 3. Generar CRL inicial y hashes
    _refresh_crl_and_hashes()

    # 4. Configurar FreeRADIUS mods-available/eap (EAP-TLS + PEAP coexistiendo)
    radius_ok, radius_msg = True, "sin cambios"
    if configure_eap:
        _write_eap_config(ca_pem, srv_pem, srv_key, PKI_DIR / "crl.pem", PKI_DIR / "crl")
        radius_ok, radius_msg = _reload_freeradius()

    return {
        "ok": True,
        "backup": backup_path,
        "ca_days": ca_days,
        "server_days": srv_days,
        "server_cn": server_cn,
        "radius_ok": radius_ok,
        "radius_msg": radius_msg,
    }


def issue_client(cn_raw: str, days: int = 3650, p12_pass: str = "") -> dict:
    cn = cn_raw.strip()
    if not VALID_CN.match(cn):
        return {"ok": False, "error": f"Nombre inválido: {cn!r} (usa letras, números, guion o punto)"}
    cnf = PKI_DIR / "openssl.cnf"
    ca_pem = PKI_DIR / "ca.pem"
    if not cnf.is_file() or not ca_pem.is_file():
        return {"ok": False, "error": "Primero debes inicializar la CA (PKI)"}

    days = max(30, min(3650, int(days or 3650)))
    issued_dir = PKI_DIR / "issued"
    issued_dir.mkdir(parents=True, exist_ok=True)
    key_path = issued_dir / f"{cn}.key"
    csr_path = issued_dir / f"{cn}.csr"
    crt_path = issued_dir / f"{cn}.crt"
    p12_path = issued_dir / f"{cn}.p12"

    # Si ya existía un certificado válido con ese mismo nombre, revocarlo antes de re-emitir
    if crt_path.is_file():
        _run(["openssl", "ca", "-batch", "-config", str(cnf), "-revoke", str(crt_path)], check=False)

    cfg = load_aula_conf()
    safe_org = re.sub(r"[/\r\n]", " ", cfg.get("SCHOOL_NAME") or "Aula Libre")

    _run([
        "openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-sha256",
        "-keyout", str(key_path),
        "-out", str(csr_path),
        "-subj", f"/O={safe_org}/CN={cn}",
    ])
    _run([
        "openssl", "ca", "-batch", "-config", str(cnf),
        "-extensions", "v3_client",
        "-days", str(days),
        "-in", str(csr_path),
        "-out", str(crt_path),
    ])
    csr_path.unlink(missing_ok=True)
    _chown_freerad(key_path, 0o600)
    _chown_freerad(crt_path, 0o644)

    # Exportar paquete PKCS#12 (.p12) para instalación rápida en Windows/Android/macOS
    _run([
        "openssl", "pkcs12", "-export",
        "-in", str(crt_path),
        "-inkey", str(key_path),
        "-certfile", str(ca_pem),
        "-out", str(p12_path),
        "-passout", f"pass:{p12_pass}",
    ])
    _chown_freerad(p12_path, 0o600)

    _refresh_crl_and_hashes()
    return {"ok": True, "cn": cn, "days": days, "crt": str(crt_path), "key": str(key_path), "p12": str(p12_path)}


def issue_batch(payload: dict) -> dict:
    cfg = load_aula_conf()
    prefix = str(payload.get("prefix") or cfg.get("HOST_PREFIX") or "LAB-").strip().upper()
    total = max(1, min(200, int(payload.get("total") or cfg.get("TOTAL_PCS") or 25)))
    days = max(30, min(3650, int(payload.get("days") or 3650)))
    overwrite = bool(payload.get("overwrite", False))
    created, skipped, errors = [], [], []
    issued_dir = PKI_DIR / "issued"
    for i in range(1, total + 1):
        cn = f"{prefix}{i:02d}"
        if not overwrite and (issued_dir / f"{cn}.crt").is_file():
            skipped.append(cn)
            continue
        res = issue_client(cn, days=days)
        if res.get("ok"):
            created.append(cn)
        else:
            errors.append({"cn": cn, "error": res.get("error", "")})
    if created:
        _reload_freeradius()
    return {"ok": len(errors) == 0, "created": created, "skipped": skipped, "errors": errors}


def revoke_client(cn_raw: str) -> dict:
    cn = cn_raw.strip()
    if not VALID_CN.match(cn):
        return {"ok": False, "error": "Nombre inválido"}
    cnf = PKI_DIR / "openssl.cnf"
    crt_path = PKI_DIR / "issued" / f"{cn}.crt"
    if not crt_path.is_file():
        return {"ok": False, "error": f"No existe certificado para {cn}"}
    res = _run(["openssl", "ca", "-batch", "-config", str(cnf), "-revoke", str(crt_path)], check=False)
    if res.returncode != 0 and "Already revoked" not in (res.stderr or ""):
        return {"ok": False, "error": (res.stderr or res.stdout)[-400:]}
    _refresh_crl_and_hashes()
    rad_ok, rad_msg = _reload_freeradius()
    return {"ok": True, "cn": cn, "radius_ok": rad_ok, "radius_msg": rad_msg}


def export_p12(cn_raw: str) -> dict:
    cn = cn_raw.strip()
    if not VALID_CN.match(cn):
        return {"ok": False, "error": "Nombre inválido"}
    p12_path = PKI_DIR / "issued" / f"{cn}.p12"
    if not p12_path.is_file():
        return {"ok": False, "error": "Archivo .p12 no encontrado"}
    b64 = base64.b64encode(p12_path.read_bytes()).decode("ascii")
    return {"ok": True, "filename": f"{cn}.p12", "b64": b64}


def list_certs_from_index() -> list[dict]:
    idx = PKI_DIR / "index.txt"
    if not idx.is_file():
        return []
    entries = []
    issued_dir = PKI_DIR / "issued"
    for line in idx.read_text(encoding="utf-8", errors="ignore").splitlines():
        parts = line.split("\t")
        if len(parts) < 6:
            continue
        status_code, exp_raw, rev_raw, serial, _, subj = parts[:6]
        m = re.search(r"/CN=([^/]+)", subj)
        cn = m.group(1).strip() if m else subj
        # Saltar el certificado del servidor en la tabla de clientes
        if not (issued_dir / f"{cn}.crt").is_file():
            continue
        status = {"V": "valid", "R": "revoked", "E": "expired"}.get(status_code, status_code)
        exp_fmt = f"20{exp_raw[0:2]}-{exp_raw[2:4]}-{exp_raw[4:6]}" if len(exp_raw) >= 6 else exp_raw
        entries.append({
            "cn": cn,
            "serial": serial,
            "status": status,
            "expires": exp_fmt,
            "revoked_at": f"20{rev_raw[0:2]}-{rev_raw[2:4]}-{rev_raw[4:6]}" if len(rev_raw) >= 6 else "",
            "has_p12": (issued_dir / f"{cn}.p12").is_file(),
        })
    # Si un CN se re-emitió, mostrar primero los vigentes y luego revocados
    entries.sort(key=lambda e: (0 if e["status"] == "valid" else 1, e["cn"], e["serial"]))
    return entries


def get_state() -> dict:
    cfg = load_aula_conf()
    rad_installed = bool(shutil.which("freeradius"))
    rad_active = False
    if rad_installed:
        rad_active = _run(["systemctl", "is-active", "freeradius"], check=False).returncode == 0

    ca_pem = PKI_DIR / "ca.pem"
    srv_pem = PKI_DIR / "server.pem"
    pki_ready = ca_pem.is_file() and srv_pem.is_file() and (PKI_DIR / "ca.key").is_file()
    certs = list_certs_from_index() if pki_ready else []

    return {
        "ok": True,
        "freeradius_installed": rad_installed,
        "freeradius_active": rad_active,
        "pki_ready": pki_ready,
        "pki_dir": str(PKI_DIR),
        "ca": _parse_x509_info(ca_pem) if pki_ready else {},
        "server": _parse_x509_info(srv_pem) if pki_ready else {},
        "school": cfg.get("SCHOOL_NAME", "Aula Libre"),
        "domain": cfg.get("DOMAIN", "ad.colegio.lan"),
        "dc_hostname": cfg.get("DC_HOSTNAME", socket.gethostname().split(".")[0]),
        "prefix": cfg.get("HOST_PREFIX", "LAB-"),
        "total_pcs": int(cfg.get("TOTAL_PCS", 25)),
        "certs": certs,
    }


def main() -> int:
    cmd = sys.argv[1] if len(sys.argv) > 1 else "state"
    if cmd == "state":
        print(json.dumps(get_state()))
    elif cmd == "init_pki":
        payload = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
        print(json.dumps(init_pki(payload)))
    elif cmd == "issue":
        payload = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
        res = issue_client(
            str(payload.get("cn", "")),
            days=int(payload.get("days") or 3650),
            p12_pass=str(payload.get("p12_pass") or ""),
        )
        print(json.dumps(res))
    elif cmd == "issue_batch":
        payload = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
        print(json.dumps(issue_batch(payload)))
    elif cmd == "revoke":
        cn = sys.argv[2] if len(sys.argv) > 2 else ""
        print(json.dumps(revoke_client(cn)))
    elif cmd == "export_p12":
        cn = sys.argv[2] if len(sys.argv) > 2 else ""
        print(json.dumps(export_p12(cn)))
    else:
        print(json.dumps({"ok": False, "error": f"Comando desconocido: {cmd}"}))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
