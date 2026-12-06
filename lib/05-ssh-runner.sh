#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 05: ejecución remota por SSH/SCP (soporte clave ed25519 + errores visibles + sudo -S)

SSH_KEY_FILE="${SSH_KEY_FILE:-$HOME/.ssh/aula_libre_ed25519}"

_aula_ssh_base_opts() {
    SSH_BASE_OPTS=(-o ConnectTimeout=6 -o StrictHostKeyChecking=accept-new)
    if [ -r "$SSH_KEY_FILE" ]; then
        SSH_BASE_OPTS+=(-i "$SSH_KEY_FILE" -o PreferredAuthentications=publickey,password)
    fi
}

_aula_run_auth_cmd() {
    local pass="$1"
    shift
    if [ -n "$pass" ] && command -v sshpass >/dev/null 2>&1; then
        SSHPASS="$pass" sshpass -e "$@"
        return $?
    fi
    "$@"
}

ensure_local_ssh_key() {
    if [ ! -f "$SSH_KEY_FILE" ]; then
        mkdir -p "$(dirname "$SSH_KEY_FILE")"
        chmod 0700 "$(dirname "$SSH_KEY_FILE")"
        echo "▶ Generando par de claves SSH ed25519 en ${SSH_KEY_FILE}..."
        ssh-keygen -t ed25519 -N "" -C "aula-libre-admin@$(hostname -s 2>/dev/null || echo admin)" -f "$SSH_KEY_FILE" >/dev/null
        chmod 0600 "$SSH_KEY_FILE"
        chmod 0644 "${SSH_KEY_FILE}.pub"
    fi
}

install_ssh_key_on_host() {
    local host="$1"
    local sudo_pass="$2"
    ensure_local_ssh_key
    local pubkey
    pubkey=$(cat "${SSH_KEY_FILE}.pub")
    _aula_ssh_base_opts
    echo "▶ [$host] Instalando clave SSH pública (ed25519) para ${SSH_USER}..."
    if printf '%s\n' "$pubkey" | _aula_run_auth_cmd "$sudo_pass" \
        ssh -T "${SSH_BASE_OPTS[@]}" "${SSH_USER}@${host}" \
        'mkdir -p ~/.ssh && chmod 0700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 0600 ~/.ssh/authorized_keys && IFS= read -r k && (grep -qxF "$k" ~/.ssh/authorized_keys || printf "%s\n" "$k" >> ~/.ssh/authorized_keys)'; then
        echo "✔ [$host] Clave SSH ed25519 instalada correctamente."
        return 0
    fi
    echo "✘ [$host] No se pudo instalar la clave SSH." >&2
    return 1
}

run_on_host() {
    local host="$1"
    local tarea_script="$2"
    local sudo_pass="$3"
    local acciones="$4"
    local files_dir="${5:-${SCRIPT_DIR:-.}/files}"

    _aula_ssh_base_opts

    local -a archivos_scp=()
    if grep -q "^1\." <<< "$acciones" && [ -f "${files_dir}/sddm-login.jpg" ]; then
        archivos_scp+=("${files_dir}/sddm-login.jpg")
    fi
    if grep -q "^2\." <<< "$acciones" && [ -f "${files_dir}/kde-gpo-sync.py" ]; then
        archivos_scp+=("${files_dir}/kde-gpo-sync.py")
    fi
    local local_token="${SCRIPT_DIR:-.}/aula.token"
    if grep -qE "^(3|4|6)\." <<< "$acciones" && [ -r "$local_token" ]; then
        archivos_scp+=("$local_token")
    fi

    echo "▶ [$host] Copiando tarea a $host..."
    if [ ${#archivos_scp[@]} -gt 0 ]; then
        if ! _aula_run_auth_cmd "$sudo_pass" \
            scp "${SSH_BASE_OPTS[@]}" \
            "${archivos_scp[@]}" "${SSH_USER}@${host}:/tmp/"; then
            echo "✘ [$host] Falló copia de archivos complementarios por SCP." >&2
            return 1
        fi
    fi

    local remote_script="/tmp/aula_tarea_$(date +%s)_$$.sh"
    if ! _aula_run_auth_cmd "$sudo_pass" \
        scp "${SSH_BASE_OPTS[@]}" \
        "$tarea_script" "${SSH_USER}@${host}:${remote_script}"; then
        echo "✘ [$host] Falló copia de script de tarea por SCP." >&2
        return 1
    fi

    echo "▶ [$host] Ejecutando en $host (salida en vivo)..."
    local tmp_out
    tmp_out=$(mktemp /dev/shm/aula_out_XXXXXX)
    : > "$tmp_out"

    local remote_adp="/dev/shm/.aula_adp_$$.tmp"
    local target_eq_label="${6:-$host}"
    local remote_cmd
    remote_cmd="set -e; IFS= read -r _P; IFS= read -r _ADP || true; if ! _SERR=\$(printf '%s\n' \"\$_P\" | sudo -S -p '' -v 2>&1); then unset _P _ADP; echo '[$host] ✘ Falló validación sudo:' \"\$_SERR\" >&2; exit 1; fi; unset _P; if [ -n \"\$_ADP\" ]; then printf '%s' \"\$_ADP\" | sudo -n bash -c 'umask 077; cat > ${remote_adp}'; unset _ADP; fi; chmod 0700 '$remote_script'; echo '[$host] Privilegios sudo activos, iniciando tareas...'; (while true; do sleep 45; sudo -n -v >/dev/null 2>&1 || exit 0; done) 2>/dev/null & _KP=\$!; trap 'kill \$_KP 2>/dev/null || true; sudo -n rm -f ${remote_adp} 2>/dev/null || true; rm -f '$remote_script' /tmp/sddm-login.jpg /tmp/kde-gpo-sync.py /tmp/aula.token 2>/dev/null || true' EXIT; sudo -n env AD_PASS_FILE='${remote_adp}' TARGET_EQ_NAME='${target_eq_label}' SERVER_URL='${SERVER_URL}' AGENTE_VER='${AGENTE_VER}' stdbuf -oL -eL bash '$remote_script'"

    printf '%s\n%s\n' "$sudo_pass" "${AD_JOIN_PASS:-}" | _aula_run_auth_cmd "$sudo_pass" \
        ssh -T "${SSH_BASE_OPTS[@]}" \
        "${SSH_USER}@${host}" "$remote_cmd" 2>&1 | stdbuf -oL -eL tee -a "$tmp_out"
    local ssh_rc=${PIPESTATUS[1]}

    local output
    output=$(cat "$tmp_out")
    rm -f "$tmp_out"

    # Cuando la tarea reinicia o apaga el equipo, SSH corta la conexión devolviendo RC=255
    if [ "$ssh_rc" -eq 0 ] || { [ "$ssh_rc" -eq 255 ] && grep -qE "Reiniciando equipo|Apagando equipo" <<< "$output"; }; then
        return 0
    fi
    return "$ssh_rc"
}
