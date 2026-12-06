# Aula Libre — Orquestador de Clientes Multi-Distro (`aula-md.sh`, Beta)

> **Aislamiento total:** esta carpeta es independiente de `../aula.sh` y `../lib/` (tu instalador estable de producción para Arch Linux **no se modifica en absoluto**). Comparte automáticamente `../aula.conf`, `../aula.token` y `../files/`.

## Distribuciones cliente soportadas (con KDE Plasma 6)
| Distribución | Gestor | Notas |
| --- | --- | --- |
| **Arch Linux / EndeavourOS** | `pacman` | Equivalente a `../aula.sh` + caché Pacman opcional |
| **Fedora KDE Spin** | `dnf` | `authselect` + `oddjobd` + re-etiquetado SELinux (`restorecon`) |
| **Debian 13 KDE / Kubuntu** | `apt` | `pam-auth-update` + fallback `magick` → `convert` |
| **openSUSE Leap 16 / Tumbleweed KDE** | `zypper` | `pam-config` + SELinux (`restorecon`) + `ad_server` explícito (compatible con `c-ares 1.34+`) |

## Preparación previa en cada cliente recién instalado (1 sola línea local)
Antes de ejecutar `./aula-md.sh` desde el equipo administrador, el cliente necesita `sshd` activo y accesible en la LAN:

- **Arch Linux / EndeavourOS:** `sudo pacman -S --noconfirm openssh && sudo systemctl enable --now sshd`
- **Debian 13 / Kubuntu:** `sudo apt update && sudo apt install -y openssh-server`
- **Fedora KDE:** `sudo systemctl enable --now sshd && sudo firewall-cmd --permanent --add-service=ssh --add-service=mdns && sudo firewall-cmd --reload`
- **openSUSE Leap 16 / Tumbleweed:** `sudo systemctl enable --now sshd && sudo firewall-cmd --permanent --add-service=ssh --add-service=mdns && sudo firewall-cmd --reload`

## Cómo desplegar en un equipo cliente
1. Ejecuta el comando de preparación de arriba en el equipo cliente recién instalado.
2. Desde tu equipo de administración ejecuta:
   ```bash
   cd client-multidistro
   ./aula-md.sh
   ```
3. Marca **`0. Unir equipo al dominio Active Directory`** junto con `1..5` (y en el selector de equipos elige tu equipo o **`+ Ingresar IP o hostname manual`**) para unirlo al dominio y desplegar todo desde cero sin tocar `../aula.conf`.

## Nota sobre SELinux en Fedora y openSUSE Leap 16
El módulo `00-pkg-compat.sh` ejecuta `restorecon -RF` sobre todos los scripts y reglas instaladas (`/usr/local/bin/*`, `/etc/pam.d/*`, `/etc/polkit-1/*`, `/etc/systemd/*`). Si en pruebas notas algún bloqueo de `pam_exec` o `polkit`, revisa con:

```bash
sudo ausearch -m avc -ts recent
```
