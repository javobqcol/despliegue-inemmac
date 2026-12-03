#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 00: validación de dependencias en el equipo de control

check_deps() {
    local faltan=()
    for cmd in ssh scp; do
        command -v "$cmd" >/dev/null 2>&1 || faltan+=("$cmd")
    done
    if [ ${#faltan[@]} -gt 0 ]; then
        echo "ERROR: faltan comandos requeridos en el equipo de control: ${faltan[*]}" >&2
        return 1
    fi
}
