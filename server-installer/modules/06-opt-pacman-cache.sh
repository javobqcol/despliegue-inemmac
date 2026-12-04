#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 06 (OPCIONAL): Caché local de paquetes Arch Linux (nginx reverse-proxy en puerto :8088)
# Descarga cada paquete .pkg.tar.zst una sola vez desde internet y lo sirve por LAN al resto del salón.

run_mod_06_pacman_cache() {
    ui_section "Módulo 6/6 (OPCIONAL)" "Caché Local de Paquetes Pacman (nginx :8088)" \
        "Acelera 'pacman -Syu' descargando cada paquete de Arch Linux una sola vez para los 25 equipos."

    export DEBIAN_FRONTEND=noninteractive
    local cache_port="${PACMAN_CACHE_PORT:-8088}"
    local cache_dir="/var/cache/aula-pacman-cache"

    ui_run "Instalando nginx para el proxy-caché de Pacman" apt-get install -y nginx-light

    ui_step "Preparando directorio de caché (${cache_dir}, tope 8 GB / 30 días)"
    mkdir -p "$cache_dir"
    chown -R www-data:www-data "$cache_dir"
    chmod 0750 "$cache_dir"

    # Evitar choque con puerto 80 (ej. Pi-hole) quitando el sitio default si existe
    rm -f /etc/nginx/sites-enabled/default

    ui_step "Generando configuración /etc/nginx/conf.d/aula-pacman-cache.conf (puerto :${cache_port})"
    cat << EOF_NGINX > /etc/nginx/conf.d/aula-pacman-cache.conf
proxy_cache_path ${cache_dir} levels=1:2 keys_zone=arch_pkgs:16m max_size=8g inactive=30d use_temp_path=off;

server {
    listen ${cache_port};
    server_name _;

    # Resolver DNS dinámico (usa Samba AD local o DNS externo)
    resolver 127.0.0.1 1.1.1.1 valid=300s ipv6=off;
    resolver_timeout 5s;

    # Paquetes inmutables: almacenar en caché local por 30 días
    location ~ \.(pkg\.tar\.(zst|xz|gz)(\.sig)?)$ {
        proxy_pass https://geo.mirror.pkgbuild.com\$request_uri;
        proxy_ssl_server_name on;
        proxy_set_header Host geo.mirror.pkgbuild.com;
        proxy_cache arch_pkgs;
        proxy_cache_valid 200 30d;
        proxy_cache_valid 404 1m;
        proxy_cache_lock on;
        proxy_cache_lock_timeout 30s;
        proxy_cache_use_stale error timeout updating http_500 http_502 http_503 http_504;
        add_header X-Aula-Cache \$upstream_cache_status;
    }

    # Bases de datos (.db / .files): siempre frescas para evitar firmas desactualizadas
    location / {
        proxy_pass https://geo.mirror.pkgbuild.com\$request_uri;
        proxy_ssl_server_name on;
        proxy_set_header Host geo.mirror.pkgbuild.com;
        proxy_buffering off;
    }
}
EOF_NGINX

    ui_run "Validando configuración de nginx (nginx -t)" nginx -t
    ui_run "Activando y reiniciando nginx" bash -c "systemctl enable nginx && systemctl restart nginx"
    ui_ok "Módulo 6 completado: caché Pacman activo en http://${DC_IP}:${cache_port}/\$repo/os/\$arch"
}
