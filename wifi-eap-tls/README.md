# Aula Libre — Wi-Fi 802.1X EAP-TLS (Certificados por Equipo)

Módulo opcional e independiente para reemplazar credenciales Wi-Fi compartidas (PEAP/MSCHAPv2) por **certificados X.509 individuales por máquina** gestionados desde Cockpit y FreeRADIUS 3.x.

## Flujo recomendado (migración sin cortes)
1. **En Cockpit (`https://<SERVIDOR>:9090` → `Wi-Fi 802.1X (Certificados)`):**
   - Activa **Acceso administrativo** y pulsa **Inicializar / Renovar PKI completa (CA + Servidor + CRL)** eligiendo vigencia de **10 años (3650 días)**.
   - Esto configura FreeRADIUS con **EAP-TLS y PEAP en paralelo** (los equipos que todavía usan usuario/contraseña siguen conectando sin cortes).
   - Pulsa **⚡ Generar lote completo** (o emite certificados individuales / `.p12` para docentes).
2. **Despliegue seguro a los portátiles Linux (Arch, Fedora KDE, Debian/Kubuntu):**
   ```bash
   ./wifi-eap-tls/deploy-wifi-tls.sh
   ```
   - Empieza por **1 equipo de prueba** (ej. `ARCH-19` o `arch-26`).
   - El script instala `ca.pem`, `<EQUIPO>.crt` y `<EQUIPO>.key` (`0600 root:root`) en `/etc/NetworkManager/certs/`, crea el perfil `<SSID>-TLS` disponible desde SDDM (sin `interface-name` fijo) y ejecuta un cambio seguro con **auto-rollback en 20 s** si el equipo no logra hacer `ping` al servidor.
3. **Revocación instantánea:** si un equipo se extravía, entra a Cockpit → **Wi-Fi 802.1X (Certificados)** → **🚫 Revocar** (actualiza la CRL y recarga FreeRADIUS al instante).
