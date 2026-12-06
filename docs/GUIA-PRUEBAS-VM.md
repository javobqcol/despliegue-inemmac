# Guía de pruebas en máquinas virtuales (Laboratorio aislado con 2 redes)

> **Objetivo:** levantar un mini-laboratorio completo de **Aula Libre** en tu propio PC (1 servidor `dc01` Debian 13 + 1 o 2 clientes KDE Plasma 6) **sin tocar la red de tu casa ni de tu institución**, para comprobar por ti mismo el dominio Active Directory, las restricciones por estación, las GPO en vivo y Aula Vigía antes de desplegar en equipos reales.

---

## 1. ¿Por qué necesitas DOS redes virtuales?

El error más común al probar Active Directory en máquinas virtuales es conectar todas las VMs a la red NAT/Puente normal de casa. Cuando haces eso, el router de tu casa (o el DHCP del hipervisor) compite con Samba AD, entrega su propio DNS y el dominio nunca resuelve bien.

La solución limpia es montar una topología de **dos redes virtuales**:

```text
                        [ Internet / Tu PC Anfitrión ]
                                      │
                    ┌─────────────────┴─────────────────┐
                    │   RED 1: Externa / NAT (DHCP)     │
                    │   ej. 192.168.122.0/24 (KVM)      │
                    │   o NAT / Adaptador Puente (VBox) │
                    └─────────────────┬─────────────────┘
                                      │ NIC 1 (WAN — salida a internet y acceso a Cockpit)
                          ┌───────────┴───────────┐
                          │   dc01 (Debian 13)    │
                          │  Samba AD + DNS +     │
                          │  DHCP + NAT + Cockpit │
                          └───────────┬───────────┘
                                      │ NIC 2 (LAN fija: 10.0.0.1/24)
                    ┌─────────────────┴─────────────────┐
                    │  RED 2: Interna aislada (SIN DHCP)│
                    │  Subred del laboratorio: 10.0.0.0/24
                    └───────┬───────────────────┬───────┘
                            │ 1 sola NIC        │ 1 sola NIC
                      ┌─────┴──────┐      ┌─────┴──────┐
                      │   LAB-01   │      │   LAB-02   │
                      │ Arch / KDE │      │ openSUSE / │
                      │ (10.0.0.x) │      │ Fedora /   │
                      └────────────┘      │ Debian KDE │
                                          └────────────┘
```

### Regla de oro de las tarjetas de red
- **`dc01` (Servidor):** lleva **2 tarjetas de red**:
  1. **NIC 1 (Externa / NAT):** le da salida a internet para descargar paquetes **y** te permite abrir Cockpit (`https://<IP-externa>:9090`) desde el navegador de tu PC anfitrión.
  2. **NIC 2 (Interna aislada, SIN DHCP del hipervisor):** es la red privada del laboratorio (`10.0.0.1/24`). Aquí `dc01` entrega IPs por DHCP, resuelve el DNS de Active Directory y comparte internet (NAT) hacia los clientes.
- **Clientes (`LAB-01`, `LAB-02`, ...):** llevan **1 sola tarjeta de red**, conectada **únicamente** a la **Red 2 (Interna aislada)**. Así reciben obligatoriamente IP, DNS (`10.0.0.1`) y salida a internet desde `dc01`, exactamente igual que en un laboratorio físico real.

---

## 2. Recursos mínimos recomendados

Con un equipo anfitrión de **8 a 16 GB de RAM** puedes probar todo con fluidez:

| Máquina virtual | Sistema Operativo | vCPU | RAM | Disco | Tarjetas de red |
| --- | --- | --- | --- | --- | --- |
| **`dc01`** | Debian 13 (Trixie) sin entorno gráfico | 2 | 2 GB | 25 GB | 2 (Externa NAT + Interna aislada) |
| **`LAB-01`** | Arch / Fedora / Debian / openSUSE con **KDE Plasma 6** | 2 | 2–4 GB | 25 GB | 1 (solo Interna aislada) |
| **`LAB-02`** *(opcional)* | Misma u otra distro KDE Plasma 6 | 2 | 2–4 GB | 25 GB | 1 (solo Interna aislada) |

> **Truco para ahorrar RAM:** no necesitas crear una tercera VM de administración. Puedes ejecutar `./aula.sh` o `./client-multidistro/aula-md.sh` **directamente desde `dc01`** por SSH, mientras manejas Cockpit en el navegador de tu PC anfitrión.

---

## 3. Crear la Red Interna aislada (SIN DHCP)

Elige tu hipervisor:

### Opción A: KVM / QEMU con `virt-manager` (recomendado en Linux)
1. Abre **Gestor de máquinas virtuales (`virt-manager`)** → menú **Editar → Detalles de la conexión → Redes virtuales**.
2. La red `default` (`192.168.122.0/24`, modo NAT) será tu **Red 1 (Externa)**. No la modifiques.
3. Haz clic en **`+` (Añadir red)** para crear la **Red 2 (Interna aislada)**:
   - **Nombre:** `lab-interna`
   - **Modo:** **Aislada** (*Isolated*)
   - **IPv4:** **DESMARCAR** *"Activar IPv4"* / **DESMARCAR** *"Activar DHCPv4"* (el hipervisor **no** debe entregar IPs ni DNS aquí; eso lo hará `dc01`).
   - **IPv6:** desmarcado.
   - Haz clic en **Finalizar** y verifica que quede en estado **Activa** y con **Autoarranque** marcado.

*(Equivalente rápido por terminal si prefieres `virsh`):*
```bash
cat << 'EOF' > /tmp/lab-interna.xml
<network>
  <name>lab-interna</name>
</network>
EOF
sudo virsh net-define /tmp/lab-interna.xml
sudo virsh net-autostart lab-interna
sudo virsh net-start lab-interna
```

### Opción B: VirtualBox (Linux / Windows)
VirtualBox no requiere crear previamente la red interna — basta escribir el mismo nombre en todas las VMs:
- En **`dc01`**:
  - **Adaptador 1:** conectado a **NAT** *(o Adaptador Puente si quieres acceder a Cockpit directo desde tu LAN; si usas NAT, configura reenvío de puertos `9090 -> 9090` y `2222 -> 22` en Avanzado → Reenvío de puertos)*.
  - **Adaptador 2:** habilitar y conectar a **Red interna**, nombre **`lab-interna`** (VirtualBox no tiene DHCP en *Red interna* por defecto).
- En **`LAB-01` / `LAB-02`**:
  - **Adaptador 1:** conectado únicamente a **Red interna**, nombre **`lab-interna`**.

---

## 4. Instalar y configurar el servidor `dc01` (Debian 13)

1. Instala **Debian 13 (Trixie)** limpio (solo utilidades estándar + **servidor SSH**, sin escritorio) en la VM `dc01` con las **2 tarjetas de red** conectadas.
2. Inicia sesión en `dc01` (o por SSH desde tu PC anfitrión) y revisa los nombres de tus dos interfaces:
   ```bash
   ip -br a
   ```
   Verás dos interfaces, por ejemplo:
   - `enp1s0` → con IP externa (ej. `192.168.122.40`) — esta es tu **WAN** (salida a internet y acceso a Cockpit).
   - `enp2s0` → sin IP (`DOWN` o sin dirección) — esta es tu **LAN interna** (`lab-interna`).
3. Asigna IP fija a la interfaz interna (`enp2s0`, sustituye si tu nombre cambia) antes de ejecutar el instalador:
   ```bash
   sudo ip addr add 10.0.0.1/24 dev enp2s0
   sudo ip link set enp2s0 up
   ```
   *(Nota: `install-server.sh` persistirá la configuración de red, NAT `nftables`, DHCP y DNS automáticamente).*
4. Clona el repositorio y lanza el instalador del servidor:
   ```bash
   sudo apt update && sudo apt install -y git
   git clone <URL-DEL-REPOSITORIO> aula-libre
   cd aula-libre/server-installer
   sudo ./install-server.sh
   ```
5. **Valores sugeridos para el laboratorio de pruebas:**
   - **Nombre del servidor:** `dc01`
   - **Dominio AD:** `ad.prueba.lan` *(evita siempre `.local`)*
   - **Workgroup NetBIOS:** `PRUEBA`
   - **Interfaz LAN del aula:** la interfaz de la red interna (ej. `enp2s0`)
   - **IP LAN en CIDR:** `10.0.0.1/24`
   - **Interfaz WAN (compartir internet / NAT):** selecciona tu interfaz externa (`enp1s0`) para que los clientes de la red interna tengan internet a través de `dc01`
   - **Prefijo de equipos:** `LAB-` (cantidad: `5` o `10`)
   - **Perfil de contraseñas AD:** **Escolar** (claves sencillas sin caducidad) o **Estricto**, según quieras probar
   - **Módulos a marcar:** `1. Samba AD DC`, `2. ISC DHCP + DDNS`, `3. Cockpit + Aula Vigía + GPO`
6. Al finalizar, abre en el navegador de tu PC anfitrión:
   ```text
   https://<IP-EXTERNA-DE-DC01>:9090
   ```
   Inicia sesión con tu usuario `sudo` de `dc01`, activa **Acceso administrativo** y verifica que aparezcan los tres módulos: **Directorio AD**, **Políticas AD (GPO)** y **Aula Vigía v2**.

---

## 5. Preparar los equipos clientes (`LAB-01`, `LAB-02`)

1. Instala tu distribución favorita con **KDE Plasma 6** (**Arch Linux**, **Fedora KDE**, **Debian 13 KDE / Kubuntu** u **openSUSE Leap 16 / Tumbleweed**) en la VM conectada **únicamente a `lab-interna`**.
   - Asigna hostname `LAB-01` (y `LAB-02` en la segunda VM) y crea un usuario local administrador (ej. `estudiante` con permisos `sudo`).
   - Gracias al DHCP + NAT de `dc01`, la VM recibirá automáticamente una IP `10.0.0.x`, DNS `10.0.0.1` y salida a internet.
2. Ejecuta en la terminal del cliente **la única línea de preparación** según su distro para habilitar SSH:
   - **Arch Linux / EndeavourOS:**
     ```bash
     sudo pacman -S --noconfirm openssh && sudo systemctl enable --now sshd
     ```
   - **Debian 13 / Kubuntu:**
     ```bash
     sudo apt update && sudo apt install -y openssh-server
     ```
   - **Fedora KDE:**
     ```bash
     sudo systemctl enable --now sshd && sudo firewall-cmd --permanent --add-service=ssh --add-service=mdns && sudo firewall-cmd --reload
     ```
   - **openSUSE Leap 16 / Tumbleweed:**
     ```bash
     sudo systemctl enable --now sshd && sudo firewall-cmd --permanent --add-service=ssh --add-service=mdns && sudo firewall-cmd --reload
     ```

---

## 6. Desplegar el dominio y políticas desde `dc01`

En `dc01` (en la carpeta del repositorio `aula-libre`):

1. Crea tu archivo `aula.conf` para el laboratorio virtual:
   ```bash
   cp aula.conf.example aula.conf
   nano aula.conf
   ```
   Asegúrate de ajustar estos campos a tu prueba:
   ```bash
   DOMAIN="ad.prueba.lan"
   DC_HOSTNAME="dc01"
   SERVER_IP="10.0.0.1"
   HOST_PREFIX="LAB-"
   EQUIPOS_TOTAL=5
   USUARIO="estudiante"
   ```
2. Copia el token de seguridad API generado por `dc01`:
   ```bash
   sudo cat /etc/aula-vigia/token > aula.token && chmod 600 aula.token
   ```
3. Lanza el orquestador interactivo:
   - **Si tus clientes son Arch Linux:**
     ```bash
     ./aula.sh
     ```
   - **Si estás probando Fedora, Debian/Kubuntu, openSUSE o un laboratorio mixto:**
     ```bash
     cd client-multidistro && ./aula-md.sh
     ```
4. Marca las tareas iniciales:
   - `0.` Unir equipo al dominio Active Directory
   - `1.` Base, SDDM institucional y rendimiento (ZRAM, Btrfs, I/O)
   - `2.` Políticas KDE (GPO)
   - `3.` / `4.` Aula Vigía y sincronizador GPO AD
   - `6.` Instalar clave SSH `ed25519` (para que las siguientes ejecuciones no pidan clave SSH)
   - `9.` Reiniciar al finalizar

Al reiniciar, `LAB-01` mostrará la pantalla institucional **SDDM** con el letrero **`LAB-01`** arriba a la derecha y la pastilla verde **`● Red y servidor conectados`** abajo a la izquierda.

---

## 7. Qué probar en 5 minutos (recorrido completo)

Abre Cockpit (`https://<IP-EXTERNA-DE-DC01>:9090`) y prueba cada capacidad una por una:

1. **Crear usuarios de prueba (en *Directorio AD*):**
   - Crea `601-01` en `OU=Estudiantes`, grupo `Estudiantes`, estación permitida **`LAB-01`**.
   - Crea `601-02` en `OU=Estudiantes`, grupo `Estudiantes`, estación permitida **`LAB-02`**.
   - Crea `invitado` en `OU=Estudiantes`, grupo `Estudiantes`, estación permitida **vacía (Cualquiera)**.
   - Crea `profe.demo` en `OU=Docentes`, grupo `Docentes`, estación permitida **vacía (Cualquiera)**.
2. **Restricción por estación en SDDM:**
   - En `LAB-01`, intenta entrar con **`601-02`** → debe rechazarlo indicando que la cuenta no está asignada a `LAB-01`.
   - Ahora entra con **`601-01`** → abre escritorio KDE Plasma 6 limpio con su carpeta personal creada al instante.
3. **GPO de escritorio y navegador (en *Políticas AD (GPO)*):**
   - Edita `02 - Escritorio Seguro Estudiantes`: activa bloqueo de Konsole/terminales, bloqueo de incógnito/extensiones, una página de inicio (ej. `es.wikipedia.org`) y **arrastra una imagen** al recuadro de fondo de pantalla. Guarda la GPO.
   - En `LAB-01` (con `601-01`), comprueba que el escritorio no deja desbloquear widgets/panel, Konsole desaparece, Dolphin no abre terminal `F4` y Chrome/Chromium/Firefox abren en la página configurada sin incógnito.
   - Cierra sesión (vuelve al instante a SDDM) y entra con **`profe.demo`** en el **mismo `LAB-01`**: comprueba que el docente sí tiene Konsole y navegación sin restricciones.
4. **Control en vivo (en *Aula Vigía v2*):**
   - Mira la miniatura en tiempo real de `LAB-01`.
   - Prueba **Atención al Tablero** (congela la pantalla en pantalla completa), **Modo Evaluación** (solo URLs permitidas), **Silenciar** y **Apagar equipo**.
5. **Indicador de red en SDDM:**
   - En la pantalla de login SDDM de `LAB-01`, desconecta virtualmente el cable de red de la VM en `virt-manager` / VirtualBox: en ≤8 segundos la pastilla inferior izquierda cambiará a rojo (**`Sin conexión al servidor`**). Al reconectar el cable volverá a verde.

---

## 8. Errores típicos en pruebas con VMs

| Síntoma | Causa habitual | Solución |
| --- | --- | --- |
| `LAB-01` recibe IP `192.168.122.x` en lugar de `10.0.0.x` | La VM cliente está conectada a `default` (NAT) en vez de `lab-interna`, o dejaste DHCP activo en `lab-interna`. | Cambia la NIC del cliente a `lab-interna` y desactiva el DHCP del hipervisor en esa red. |
| `LAB-01` tiene IP `10.0.0.x` pero no tiene salida a internet | No se activó el enmascaramiento NAT en `dc01` o la interfaz WAN estaba mal elegida. | Verifica en `dc01` `sysctl net.ipv4.ip_forward` (`= 1`) y `sudo nft list ruleset`. |
| `ssh` da *Connection refused* o *timeout* hacia el cliente | `sshd` apagado o `firewalld` bloqueando SSH/mDNS (típico en Fedora y openSUSE). | Ejecuta el comando de preparación de la sección 5 dentro del cliente. |
| Cockpit no abre desde tu PC anfitrión | Estás intentando abrir `https://10.0.0.1:9090` (red aislada) en vez de la IP externa de `dc01`. | Usa la IP de la **NIC 1 (Externa/NAT)** de `dc01` (ej. `https://192.168.122.40:9090`). |
