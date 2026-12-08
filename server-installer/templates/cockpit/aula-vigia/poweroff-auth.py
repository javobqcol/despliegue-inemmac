#!/usr/bin/env python3
"""
Helper privilegiado para Cockpit (Aula Vigía v2):
Exige re-autenticación PAM real con contraseña administrativa (incluso si Cockpit
ya tiene 'Acceso administrativo' activo o el usuario es root/NOPASSWD) antes de
enviar la orden de apagado a http://127.0.0.1:8765/api/poweroff.

Uso (invocado vía cockpit.spawn con superuser="require"):
    printf '%s\n' "$PASSWORD" | python3 poweroff-auth.py <HOST|ALL> <ADMIN_USER>
"""
import ctypes
import ctypes.util
import grp
import json
import os
import pwd
import re
import sys
from urllib.error import URLError, HTTPError
from urllib.request import Request, urlopen

CONF_FILE = "/opt/aula-libre/aula.conf"
TOKEN_FILE = "/etc/aula-vigia/token"
ADMIN_GROUPS = {"wheel", "sudo", "adm", "admin", "domain admins"}

PAM_PROMPT_ECHO_OFF = 1
PAM_PROMPT_ECHO_ON = 2
PAM_SUCCESS = 0
PAM_CONV_ERR = 19


class PamMessage(ctypes.Structure):
    _fields_ = [
        ("msg_style", ctypes.c_int),
        ("msg", ctypes.c_char_p),
    ]


class PamResponse(ctypes.Structure):
    _fields_ = [
        ("resp", ctypes.c_char_p),
        ("resp_retcode", ctypes.c_int),
    ]


CONV_FUNC = ctypes.CFUNCTYPE(
    ctypes.c_int,
    ctypes.c_int,
    ctypes.POINTER(ctypes.POINTER(PamMessage)),
    ctypes.POINTER(ctypes.POINTER(PamResponse)),
    ctypes.c_void_p,
)


class PamConv(ctypes.Structure):
    _fields_ = [
        ("conv", CONV_FUNC),
        ("appdata_ptr", ctypes.c_void_p),
    ]


def _load_api_port() -> int:
    if os.path.isfile(CONF_FILE):
        try:
            with open(CONF_FILE, encoding="utf-8") as fh:
                for line in fh:
                    line = line.strip()
                    if line.startswith("API_PORT="):
                        val = line.split("=", 1)[1].strip().strip('"').strip("'")
                        return int(val)
        except Exception:
            pass
    return 8765


def _load_token() -> str:
    if os.path.isfile(TOKEN_FILE):
        try:
            with open(TOKEN_FILE, encoding="utf-8") as fh:
                return fh.read().strip()
        except Exception:
            pass
    return ""


def _is_admin_user(username: str) -> bool:
    if username == "root":
        return True
    sudo_user = (os.environ.get("SUDO_USER") or "").strip()
    if sudo_user and sudo_user == username:
        return True
    try:
        pw = pwd.getpwnam(username)
    except KeyError:
        return False
    user_groups = set()
    try:
        user_groups.add(grp.getgrgid(pw.pw_gid).gr_name.lower().split("\\")[-1])
    except KeyError:
        pass
    for g in grp.getgrall():
        if username in g.gr_mem:
            user_groups.add(g.gr_name.lower().split("\\")[-1])
    return bool(user_groups & ADMIN_GROUPS)


def _pam_service() -> str:
    for svc in ("cockpit", "sudo", "login", "system-auth"):
        if os.path.isfile(f"/etc/pam.d/{svc}"):
            return svc
    return "login"


def verify_pam_password(username: str, password: str) -> bool:
    if not username or not password:
        return False

    libpam_path = ctypes.util.find_library("pam") or "libpam.so.0"
    libc_path = ctypes.util.find_library("c") or "libc.so.6"
    libpam = ctypes.CDLL(libpam_path)
    libc = ctypes.CDLL(libc_path)

    libc.calloc.restype = ctypes.c_void_p
    libc.calloc.argtypes = [ctypes.c_size_t, ctypes.c_size_t]
    libc.strdup.restype = ctypes.c_void_p
    libc.strdup.argtypes = [ctypes.c_char_p]

    libpam.pam_start.restype = ctypes.c_int
    libpam.pam_start.argtypes = [
        ctypes.c_char_p,
        ctypes.c_char_p,
        ctypes.POINTER(PamConv),
        ctypes.POINTER(ctypes.c_void_p),
    ]
    libpam.pam_authenticate.restype = ctypes.c_int
    libpam.pam_authenticate.argtypes = [ctypes.c_void_p, ctypes.c_int]
    libpam.pam_acct_mgmt.restype = ctypes.c_int
    libpam.pam_acct_mgmt.argtypes = [ctypes.c_void_p, ctypes.c_int]
    libpam.pam_end.restype = ctypes.c_int
    libpam.pam_end.argtypes = [ctypes.c_void_p, ctypes.c_int]

    pwd_bytes = password.encode("utf-8")

    @CONV_FUNC
    def _conv(n_messages, messages, p_response, _app_data):
        if n_messages <= 0:
            return PAM_CONV_ERR
        buf = libc.calloc(n_messages, ctypes.sizeof(PamResponse))
        if not buf:
            return PAM_CONV_ERR
        responses = ctypes.cast(buf, ctypes.POINTER(PamResponse))
        for i in range(n_messages):
            style = messages[i].contents.msg_style
            if style in (PAM_PROMPT_ECHO_OFF, PAM_PROMPT_ECHO_ON):
                dup = libc.strdup(pwd_bytes)
                if not dup:
                    return PAM_CONV_ERR
                responses[i].resp = ctypes.cast(dup, ctypes.c_char_p)
                responses[i].resp_retcode = 0
        p_response[0] = responses
        return PAM_SUCCESS

    conv = PamConv(_conv, None)
    handle = ctypes.c_void_p()
    service = _pam_service().encode("utf-8")
    user_bytes = username.encode("utf-8")

    rc = libpam.pam_start(service, user_bytes, ctypes.byref(conv), ctypes.byref(handle))
    if rc != PAM_SUCCESS:
        return False

    try:
        rc = libpam.pam_authenticate(handle, 0)
        if rc != PAM_SUCCESS:
            return False
        rc = libpam.pam_acct_mgmt(handle, 0)
        return rc == PAM_SUCCESS
    finally:
        libpam.pam_end(handle, rc)


def send_poweroff(target: str | list[str]) -> dict:
    port = _load_api_port()
    url = f"http://127.0.0.1:{port}/api/poweroff"
    if isinstance(target, list):
        payload = {"hosts": target}
    elif target == "ALL":
        payload = {"all": True}
    else:
        payload = {"host": target}
    headers = {"Content-Type": "application/json"}
    token = _load_token()
    if token:
        headers["X-Aula-Token"] = token
    req = Request(url, data=json.dumps(payload).encode("utf-8"), headers=headers, method="POST")
    with urlopen(req, timeout=5) as resp:
        return json.loads(resp.read().decode("utf-8"))


def _fail(msg: str, code: int = 1) -> int:
    print(json.dumps({"ok": False, "error": msg}, ensure_ascii=False), file=sys.stderr)
    return code


def main() -> int:
    if len(sys.argv) < 2:
        return _fail("Falta el destino de apagado", 2)

    raw_target = sys.argv[1].strip().upper()
    if raw_target == "ALL":
        target: str | list[str] = "ALL"
    elif "," in raw_target:
        targets = []
        for part in raw_target.split(","):
            clean = re.sub(r"[^A-Za-z0-9._-]", "", part.strip()).lstrip(".")
            if clean and clean not in targets:
                targets.append(clean)
        if not targets:
            return _fail("Lista de equipos inválida", 2)
        target = targets
    else:
        clean = re.sub(r"[^A-Za-z0-9._-]", "", raw_target).lstrip(".")
        if not clean:
            return _fail("Nombre de equipo inválido", 2)
        target = clean

    requested_user = sys.argv[2].strip() if len(sys.argv) >= 3 and sys.argv[2].strip() else ""
    username = requested_user or (os.environ.get("SUDO_USER") or "").strip() or "root"
    if not re.match(r"^[A-Za-z0-9_.\\@-]+$", username):
        return _fail("Usuario administrativo inválido", 2)

    password = sys.stdin.read().rstrip("\r\n")
    if not password:
        return _fail("Debes escribir la contraseña administrativa", 1)

    if not _is_admin_user(username):
        return _fail(f"El usuario '{username}' no tiene permisos administrativos", 1)

    if not verify_pam_password(username, password):
        return _fail("Contraseña administrativa incorrecta", 1)

    try:
        result = send_poweroff(target)
    except (URLError, HTTPError, Exception) as exc:
        return _fail(f"No se pudo contactar a aula-vigia: {exc}", 1)

    if not result.get("ok"):
        return _fail(str(result.get("error") or "Error procesando el apagado"), 1)

    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
