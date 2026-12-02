#!/usr/bin/env bash
# Módulo 05: Construcción de SCRIPT_FINAL, envío SCP, ejecución SSH y resumen final

FILES_DIR="${SCRIPT_DIR}/files"

while IFS= read -r linea; do
    case "$linea" in
        1.*) payload_base >> "$SCRIPT_FINAL" ;;
        2.*) payload_gpo >> "$SCRIPT_FINAL" ;;
        3.*) payload_vigia >> "$SCRIPT_FINAL" ;;
        7.*) payload_gpo_ad >> "$SCRIPT_FINAL" ;;
        4.*) echo 'echo "Actualizando sistema..."; pacman -Sy --noconfirm --needed archlinux-keyring && pacman -Su --noconfirm' >> "$SCRIPT_FINAL" ;;
        5.*) echo 'echo "Reiniciando equipo..."; nohup reboot >/dev/null 2>&1 &' >> "$SCRIPT_FINAL" ;;
        6.*) echo 'echo "Apagando equipo..."; nohup poweroff >/dev/null 2>&1 &' >> "$SCRIPT_FINAL" ;;
    esac
done <<< "$ACCIONES"

EXITOSOS=()
FALLIDOS=()

for EQ in "${OBJETIVOS[@]}"; do
    if getent hosts "$EQ" >/dev/null 2>&1; then
        HOST="$EQ"
    else
        HOST="$(echo "$EQ" | tr '[:upper:]' '[:lower:]').local"
    fi

    echo ""
    gum style --foreground 39 --bold "▶ [$EQ] Copiando tarea a $HOST..."

    ARCHIVOS_SCP=("$SCRIPT_FINAL")
    if grep -q "^1\." <<< "$ACCIONES" && [ -f "${FILES_DIR}/sddm-login.jpg" ]; then
        ARCHIVOS_SCP+=("${FILES_DIR}/sddm-login.jpg")
    fi

    if ! env SSH_ASKPASS="$ASKPASS_BIN" SSH_ASKPASS_REQUIRE=force \
        scp -q -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o PubkeyAuthentication=no \
        "${ARCHIVOS_SCP[@]}" "$USUARIO@$HOST:/tmp/" </dev/null; then
        gum style --foreground 196 "✘ [$EQ] Falló copia por SCP (sin SSH/red o clave)."
        FALLIDOS+=("${EQ} (SCP)")
        continue
    fi

    SCRIPT_REMOTO="/tmp/$(basename "$SCRIPT_FINAL")"

    gum style --foreground 39 --bold "▶ [$EQ] Ejecutando en $HOST..."
    OUT_LOG=$(mktemp)
    set +e
    { printf '%s\n' "$CLAVE_COMUN"; } | \
        env SSH_ASKPASS="$ASKPASS_BIN" SSH_ASKPASS_REQUIRE=force \
        ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o PubkeyAuthentication=no \
        "$USUARIO@$HOST" \
        "sudo -S -p '' bash -c 'bash \"$SCRIPT_REMOTO\"; rc=\$?; echo \"[DEBUG_RC=\$rc]\"; rm -f \"$SCRIPT_REMOTO\" /tmp/sddm-login.jpg; exit \$rc'" | tee "$OUT_LOG"
    SSH_RC=${PIPESTATUS[1]}
    set -e
    if [ "$SSH_RC" -eq 0 ] || { [ "$SSH_RC" -eq 255 ] && grep -q "Reiniciando equipo" "$OUT_LOG"; }; then
        EXITOSOS+=("$EQ")
    else
        gum style --foreground 196 "✘ [$EQ] Falló ejecución remota (RC=$SSH_RC)."
        FALLIDOS+=("${EQ} (RC=$SSH_RC)")
    fi
    rm -f "$OUT_LOG"
done

gum style --border rounded --padding "1 3" --border-foreground 46 \
    "RESUMEN DE EJECUCIÓN" \
    "✔ Completados (${#EXITOSOS[@]}/${#OBJETIVOS[@]}): ${EXITOSOS[*]:-Ninguno}" \
    "✘ Fallidos (${#FALLIDOS[@]}/${#OBJETIVOS[@]}): ${FALLIDOS[*]:-Ninguno}"
