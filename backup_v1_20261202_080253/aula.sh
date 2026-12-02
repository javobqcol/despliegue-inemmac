#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# ORQUESTADOR PRINCIPAL AULA INEMMAC - MAPA DE MÓDULOS Y GUÍA DE EDICIÓN
# ==============================================================================
# Si vas a modificar algún comportamiento, edita ÚNICAMENTE el archivo indicado:
#
#   • lib/00-config-ui.sh  -> USUARIO, lista de equipos, menús interactivos (gum)
#                             y captura de clave común / ASKPASS.
#   • lib/01-base-sddm.sh  -> payload_base(): teclado latam, SDDM Wayland, tema
#                             inemmac y sincronización de fondo (wallpaper).
#   • lib/02-gpo-kde.sh    -> payload_gpo(): restricciones KDE en /etc/xdg,
#                             desactivación de KWallet y flags/Flatpak de Chrome.
#   • lib/03-vigia.sh      -> payload_vigia(): monitor /api/policy, bloqueo de
#                             tablero, regla polkit USB y timer de usuario.
#   • lib/04-gpo-ad.sh     -> payload_gpo_ad(): consulta /api/gpo, reglas AD
#                             (tty, baloo, discover, kwin, usb, faillock) e inventario.
#   • lib/05-ssh-runner.sh -> Armado de SCRIPT_FINAL, envío por SCP, ejecución
#                             remota por SSH/sudo y reporte final EXITOSOS/FALLIDOS.
# ==============================================================================

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LIB_DIR="${SCRIPT_DIR}/lib"

for mod in \
    "00-config-ui.sh" \
    "01-base-sddm.sh" \
    "02-gpo-kde.sh" \
    "03-vigia.sh" \
    "04-gpo-ad.sh" \
    "05-ssh-runner.sh"
do
    # shellcheck source=/dev/null
    source "${LIB_DIR}/${mod}"
done
