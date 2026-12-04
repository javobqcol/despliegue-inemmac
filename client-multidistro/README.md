# Aula Libre — Orquestador de Clientes Multi-Distro (`aula-md.sh`, Beta)

> **Aislamiento total:** esta carpeta es independiente de `../aula.sh` y `../lib/` (tu instalador estable de producción para Arch Linux **no se modifica en absoluto**). Comparte automáticamente `../aula.conf`, `../aula.token` y `../files/`.

## Distribuciones cliente soportadas (con KDE Plasma 6)
| Distribución | Gestor | Notas |
| --- | --- | --- |
| **Arch Linux / EndeavourOS** | `pacman` | Equivalente a `../aula.sh` + caché Pacman opcional |
| **Fedora KDE Spin** | `dnf` | Re-etiquetado automático SELinux (`restorecon`) y soporte `chronyd` |
| **Debian 13 KDE / Kubuntu** | `apt` | Fallback automático `magick` → `convert` y nombres de paquetes Debian |

## Cómo probar en una VM con Fedora KDE (o Debian/Kubuntu KDE)
1. Asegúrate de tener `sshd` activo en la VM cliente (`sudo systemctl enable --now sshd`) y un usuario con `sudo`.
2. Si vas a probar políticas de dominio, une la VM al dominio Samba AD (`realm join <dominio>` o SSSD).
3. Desde tu equipo de administración ejecuta:
   ```bash
   cd client-multidistro
   ./aula-md.sh
   ```
4. En el selector de equipos elige **`+ Ingresar IP o hostname manual (ej. VM Fedora KDE)`** para apuntar directamente a tu VM sin tocar `aula.conf`.

## Nota sobre SELinux en Fedora
El módulo `00-pkg-compat.sh` ejecuta `restorecon -RF` sobre todos los scripts y reglas instaladas (`/usr/local/bin/*`, `/etc/pam.d/*`, `/etc/polkit-1/*`, `/etc/systemd/*`). Si en pruebas en Fedora notas algún bloqueo de `pam_exec` o `polkit`, revisa con:

```bash
sudo ausearch -m avc -ts recent
```
