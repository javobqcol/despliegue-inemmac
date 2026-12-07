#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Módulo 01: payload_base (zona horaria, teclado, SDDM Wayland, tema institucional configurable y wallpaper timer)

payload_base() {
cat << 'BASESCRIPT'
set -e
EQ_NAME=$(uname -n | cut -d. -f1)
SCHOOL_NAME="${SCHOOL_NAME:-Laboratorio de Informática}"
LAB_SUBTITLE="${LAB_SUBTITLE:-Laboratorio de Tecnología e Informática}"
DOMAIN="${DOMAIN:-ad.colegio.lan}"
REALM="${REALM:-${DOMAIN^^}}"
DC_FQDN="${DC_FQDN:-dc01.${DOMAIN}}"
SERVER_URL="${SERVER_URL:-http://${SERVER_IP:-${DC_FQDN}}:8765}"
TIMEZONE="${TIMEZONE:-America/Bogota}"
KEYMAP_CONSOLE="${KEYMAP_CONSOLE:-la-latin1}"
KEYMAP_X11="${KEYMAP_X11:-latam}"
LOCALE="${LOCALE:-es_CO.UTF-8}"
SDDM_THEME_ID="${SDDM_THEME_ID:-aula-libre}"
PACMAN_CACHE_URL="${PACMAN_CACHE_URL:-}"

# Si hay caché local de Pacman configurada, ponerla primero en mirrorlist (conservando mirrors originales de respaldo)
if [ -n "$PACMAN_CACHE_URL" ] && [ -f /etc/pacman.d/mirrorlist ]; then
    CACHE_LINE="Server = ${PACMAN_CACHE_URL%/}/\$repo/os/\$arch"
    if ! grep -qxF "$CACHE_LINE" /etc/pacman.d/mirrorlist; then
        TMP_ML=$(mktemp)
        {
            echo "# Caché local Aula Libre (respaldo automático con mirrors originales debajo)"
            echo "$CACHE_LINE"
            cat /etc/pacman.d/mirrorlist
        } > "$TMP_ML"
        install -m 0644 -o root -g root "$TMP_ML" /etc/pacman.d/mirrorlist
        rm -f "$TMP_ML"
        echo "[$EQ_NAME] ✔ Caché local de Pacman activada: ${PACMAN_CACHE_URL}"
    fi
fi

echo "[$EQ_NAME] Aplicando configuración base, teclado (${KEYMAP_X11}) y SDDM (tema ${SDDM_THEME_ID})..."

timedatectl set-timezone "$TIMEZONE" 2>/dev/null || true
systemctl enable --now systemd-timesyncd 2>/dev/null || true

localectl set-keymap "$KEYMAP_CONSOLE" 2>/dev/null || true
localectl set-x11-keymap "$KEYMAP_X11" 2>/dev/null || true
localectl set-locale "LANG=${LOCALE}" 2>/dev/null || true

pacman -S --noconfirm --needed sddm sddm-kcm avahi nss-mdns earlyoom ethtool gwenview okular zram-generator pacman-contrib >/dev/null
if [ -f /etc/nsswitch.conf ] && ! grep -qE '^hosts:.*mdns(_minimal|4_minimal)' /etc/nsswitch.conf; then
    sed -i -E 's/^hosts:[[:space:]]*mymachines[[:space:]]+/hosts: mymachines mdns_minimal [NOTFOUND=return] /; t; s/^hosts:[[:space:]]*files[[:space:]]+/hosts: files mdns_minimal [NOTFOUND=return] /' /etc/nsswitch.conf
fi
systemctl enable --now avahi-daemon.service 2>/dev/null || true

# Habilitar Wake-on-LAN (Magic Packet) en tarjetas Ethernet cableadas al arrancar
cat << 'EOF_WOL_SH' > /usr/local/bin/aula-enable-wol.sh
#!/usr/bin/env bash
for dev in /sys/class/net/*; do
    iface=$(basename "$dev")
    [ "$iface" = "lo" ] && continue
    [ -d "$dev/wireless" ] && continue
    [ -e "$dev/device" ] || continue
    ethtool -s "$iface" wol g 2>/dev/null || true
done
EOF_WOL_SH
chmod 0755 /usr/local/bin/aula-enable-wol.sh
cat << 'EOF_WOL_SVC' > /etc/systemd/system/aula-wol.service
[Unit]
Description=Habilitar Wake-on-LAN en interfaces Ethernet de Aula Libre
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/aula-enable-wol.sh

[Install]
WantedBy=multi-user.target
EOF_WOL_SVC
systemctl daemon-reload 2>/dev/null || true
systemctl enable --now aula-wol.service 2>/dev/null || true

# Optimización de memoria y disco para portátiles (ZRAM zstd + anti-tirones + Btrfs + I/O scheduler)
if [ ! -f /etc/systemd/zram-generator.conf ]; then
    cat << 'EOF_ZRAM_GEN' > /etc/systemd/zram-generator.conf
[zram0]
zram-size = min(ram, 4096)
compression-algorithm = zstd
swap-priority = 100
EOF_ZRAM_GEN
    systemctl daemon-reload 2>/dev/null || true
    swapon --show=NAME 2>/dev/null | grep -q zram0 || systemctl start systemd-zram-setup@zram0.service 2>/dev/null || true
    echo "[$EQ_NAME] ✔ ZRAM (zstd, hasta 4 GB) configurado y activo."
fi

cat << 'EOF_ZRAM_SYSCTL' > /etc/sysctl.d/99-aula-zram.conf
# Evitar leer 8 páginas por consulta en ZRAM (ahorra CPU en Celeron)
vm.page-cluster = 0
# Aprovechar ZRAM con agilidad sin abusar del swap en disco mecánico
vm.swappiness = 80
# Reclamo de memoria más fluido sin micro-congelamientos
vm.watermark_boost_factor = 0
vm.watermark_scale_factor = 125
# Evitar congelamientos por volcado masivo a disco en HDD/4 GB RAM
vm.dirty_ratio = 10
vm.dirty_background_ratio = 3
# Mantener metadatos de archivos (inodes/dentries) más tiempo en RAM
vm.vfs_cache_pressure = 50
EOF_ZRAM_SYSCTL
sysctl --system >/dev/null 2>&1 || true

# Planificador de disco óptimo según hardware (NVMe=none, SSD=mq-deadline, HDD=bfq)
mkdir -p /etc/udev/rules.d
cat << 'EOF_IOSCHED' > /etc/udev/rules.d/60-aula-iosched.rules
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none"
ACTION=="add|change", KERNEL=="sd[a-z]|mmcblk[0-9]*", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="mq-deadline"
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="bfq"
EOF_IOSCHED
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --subsystem-match=block 2>/dev/null || true

# Evitar que volcados de memoria (coredumps), logs o cierres de sesión lentos frenen el equipo
mkdir -p /etc/systemd/coredump.conf.d /etc/systemd/journald.conf.d /etc/systemd/user.conf.d /etc/systemd/system.conf.d
cat << 'EOF_NOCOREDUMP' > /etc/systemd/coredump.conf.d/99-aula-nocoredump.conf
[Coredump]
Storage=none
ProcessSizeMax=0
EOF_NOCOREDUMP
cat << 'EOF_JRNL_SIZE' > /etc/systemd/journald.conf.d/99-aula-size.conf
[Journal]
SystemMaxUse=100M
MaxRetentionSec=14day
EOF_JRNL_SIZE
cat << 'EOF_FAST_LOGOUT' > /etc/systemd/user.conf.d/99-aula-fast-logout.conf
[Manager]
DefaultTimeoutStopSec=5s
EOF_FAST_LOGOUT
cat << 'EOF_FAST_SHUTDOWN' > /etc/systemd/system.conf.d/99-aula-fast-shutdown.conf
[Manager]
DefaultTimeoutStopSec=10s
EOF_FAST_SHUTDOWN
systemctl enable fstrim.timer 2>/dev/null || true
systemctl enable paccache.timer 2>/dev/null || true

# Optimización segura de particiones Btrfs en /etc/fstab (noatime, compress=zstd:1, space_cache=v2 y discard=async en SSD)
if [ -f /etc/fstab ] && grep -qE '^[^#].*\bbtrfs\b' /etc/fstab; then
    cp -n /etc/fstab /etc/fstab.pre-aula-perf 2>/dev/null || true
    python3 - << 'PYBTRFS' || true
import os, re, shutil, subprocess
from pathlib import Path

fstab = Path("/etc/fstab")
backup = Path("/etc/fstab.pre-aula-perf")
orig = fstab.read_text(encoding="utf-8")

def is_ssd_mount(mnt: str) -> bool:
    try:
        src = subprocess.check_output(["findmnt", "-n", "-o", "SOURCE", mnt], text=True, stderr=subprocess.DEVNULL).strip()
        src = src.split("[", 1)[0]
        if not src.startswith("/dev/"):
            return False
        rota = subprocess.check_output(["lsblk", "-ndo", "ROTA", src], text=True, stderr=subprocess.DEVNULL).strip()
        return rota == "0"
    except Exception:
        return False

new_lines = []
changed = False
btrfs_mounts = []
for line in orig.splitlines():
    s = line.strip()
    if not s or s.startswith("#"):
        new_lines.append(line)
        continue
    parts = line.split()
    if len(parts) < 4 or parts[2] != "btrfs":
        new_lines.append(line)
        continue
    mnt = parts[1]
    opts = [o for o in parts[3].split(",") if o]
    orig_opts = list(opts)
    # Reemplazar relatime/atime/strictatime por noatime
    opts = [o for o in opts if o not in ("relatime", "atime", "strictatime", "noatime")]
    opts.append("noatime")
    if not any(o.startswith("compress=") or o.startswith("compress-force=") or o == "compress" for o in opts):
        opts.append("compress=zstd:1")
    if not any(o.startswith("space_cache") or o == "nospace_cache" for o in opts):
        opts.append("space_cache=v2")
    if is_ssd_mount(mnt) and not any(o.startswith("discard") for o in opts):
        opts.append("discard=async")
    if opts != orig_opts:
        changed = True
        parts[3] = ",".join(opts)
        new_lines.append("\t".join(parts))
        btrfs_mounts.append(mnt)
    else:
        new_lines.append(line)

if changed:
    tmp = Path("/etc/.fstab.aula.tmp")
    tmp.write_text("\n".join(new_lines) + "\n", encoding="utf-8")
    os.chmod(tmp, 0o644)
    os.replace(tmp, fstab)
    chk = subprocess.run(["findmnt", "--verify", "--tab-file", str(fstab)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if chk.returncode != 0 and backup.is_file():
        shutil.copy2(backup, fstab)
        print("[BTRFS] AVISO: validación de fstab falló; respaldo restaurado sin cambios.")
    else:
        for m in btrfs_mounts:
            subprocess.run(["mount", "-o", "remount,noatime,compress=zstd:1", m], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
        print(f"[BTRFS] ✔ Opciones optimizadas (noatime, compress=zstd:1, space_cache=v2) en: {', '.join(btrfs_mounts)}")
PYBTRFS
fi

# Protección anti-congelamiento: mata pestañas pesadas de navegador antes de saturar el disco
mkdir -p /etc/default
cat << 'EOF_EARLYOOM' > /etc/default/earlyoom
EARLYOOM_ARGS="-r 60 -m 5 -s 10 --avoid '(^|/)(systemd|sshd|sssd|plasmashell|kwin_wayland|sddm|aula-vigia)' --prefer '(^|/)(chrome|chromium|firefox)'"
EOF_EARLYOOM
systemctl enable --now earlyoom.service 2>/dev/null || true

# Snapper Seek & Destroy: apagar snapshots automáticos y liberar espacio en discos de 100 GB (sin tocar fstab)
if command -v snapper >/dev/null 2>&1; then
    systemctl disable --now snapper-timeline.timer snapper-cleanup.timer snapper-boot.timer 2>/dev/null || true
    for _scfg in $(snapper --csvout list-configs 2>/dev/null | awk -F, 'NR>1 && $1!="" {print $1}'); do
        snapper -c "$_scfg" set-config TIMELINE_CREATE=no NUMBER_CLEANUP=no TIMELINE_CLEANUP=no 2>/dev/null || true
        _sids=$(snapper -c "$_scfg" --csvout list 2>/dev/null | awk -F, 'NR>1 && $3 != "0" && $3 ~ /^[0-9]+$/ {print $3}')
        if [ -n "$_sids" ]; then
            # shellcheck disable=SC2086
            snapper -c "$_scfg" delete --sync $_sids 2>/dev/null || true
        fi
        snapper -c "$_scfg" delete-config 2>/dev/null || true
    done
    echo "[$EQ_NAME] ✔ Snapper desactivado y snapshots liberados."
fi

# Limpieza de servicios/scripts heredados que interfieren con GPO AD o bloquean pacman (db.lck)
_LEGACY_FOUND=0
for _lunit in sync-domain.service sync-domain.timer actualizacion-quincenal.timer actualizacion-quincenal.service; do
    if [ -f "/etc/systemd/system/${_lunit}" ] || systemctl is-enabled "$_lunit" >/dev/null 2>&1; then
        systemctl disable --now "$_lunit" 2>/dev/null || true
        rm -f "/etc/systemd/system/${_lunit}"
        _LEGACY_FOUND=1
    fi
done
for _lfile in \
    /etc/xdg/autostart/fondo-dominio.desktop \
    /usr/local/bin/sync-domain.sh \
    /usr/local/bin/actualizacion-quincenal.sh \
    /usr/local/bin/aplicar-fondo-dominio.sh
do
    if [ -e "$_lfile" ]; then
        rm -f "$_lfile"
        _LEGACY_FOUND=1
    fi
done
if [ "$_LEGACY_FOUND" = "1" ]; then
    systemctl daemon-reload 2>/dev/null || true
    echo "[$EQ_NAME] ✔ Servicios heredados (sync-domain, actualizacion-quincenal, fondo-dominio) eliminados."
fi

# Desactivar montajes heredados de pam_mount (~/Red/*) que duplican recursos compartidos e ignoran GPO AD
if [ -f /etc/security/pam_mount.conf.xml ] && grep -q 'mountpoint="~/Red/' /etc/security/pam_mount.conf.xml 2>/dev/null; then
    cp -n /etc/security/pam_mount.conf.xml /etc/security/pam_mount.conf.xml.pre-aula-gpo 2>/dev/null || true
    cat << 'EOF_PM_CLEAN' > /etc/security/pam_mount.conf.xml
<?xml version="1.0" encoding="utf-8" ?>
<!DOCTYPE pam_mount SYSTEM "pam_mount.conf.xml.dtd">
<pam_mount>
<debug enable="0" />
<mntoptions allow="nosuid,nodev,loop,encryption,fsck,nonempty,allow_root,allow_other" />
<mntoptions require="nosuid,nodev" />
<logout wait="0" hup="no" term="no" kill="no" />
<mkmountpoint enable="1" remove="true" />
</pam_mount>
EOF_PM_CLEAN
    for _pf in /etc/pam.d/system-login /etc/pam.d/sddm; do
        [ -f "$_pf" ] && sed -i -E 's/^([[:space:]]*(auth|session)[[:space:]]+.*pam_mount\.so.*)$/# \1/' "$_pf"
    done
    for _old_red in /home/*/Red/*; do
        if mountpoint -q "$_old_red" 2>/dev/null; then
            umount -l "$_old_red" 2>/dev/null || true
        fi
    done
    echo "[$EQ_NAME] ✔ Montajes heredados de pam_mount (~/Red/*) desactivados (ahora gestionados por GPO AD)."
fi

THEME_DIR="/usr/share/sddm/themes/${SDDM_THEME_ID}"
BG_DIR="/usr/local/share/backgrounds"
mkdir -p "$THEME_DIR" "$BG_DIR" /etc/sddm.conf.d

if [ -f /tmp/sddm-login.jpg ]; then
    install -m 644 /tmp/sddm-login.jpg "$BG_DIR/.sddm-login-default.jpg"
    if [ ! -f "$BG_DIR/sddm-login.jpg" ]; then
        install -m 644 /tmp/sddm-login.jpg "$BG_DIR/sddm-login.jpg"
    fi
    rm -f /tmp/sddm-login.jpg
elif [ ! -f "$BG_DIR/sddm-login.jpg" ]; then
    echo "[$EQ_NAME] AVISO: no se encontró /tmp/sddm-login.jpg" >&2
fi

cat << EOF_META > "$THEME_DIR/metadata.desktop"
[SddmGreeterTheme]
Name=${SCHOOL_NAME}
Description=Tema institucional para laboratorio escolar
Version=1.0
Type=sddm-theme
MainScript=Main.qml
ConfigFile=theme.conf
TranslationsDirectory=translations
Theme-Id=${SDDM_THEME_ID}
Theme-API=2.0
QtVersion=6
EOF_META

cat << 'EOF_TCONF' > "$THEME_DIR/theme.conf"
[General]
background=/usr/local/share/backgrounds/sddm-login.jpg
type=image
EOF_TCONF

SCHOOL_QML=$(printf '%s' "$SCHOOL_NAME" | sed 's/\\/\\\\/g; s/"/\\"/g')
SUBTITLE_QML=$(printf '%s' "$LAB_SUBTITLE" | sed 's/\\/\\\\/g; s/"/\\"/g')

cat << 'EOF_QML' > "$THEME_DIR/Main.qml"
import QtQuick
import QtQuick.Controls as Controls
import SddmComponents 2.0

Rectangle {
    id: root
    width: 1920
    height: 1080
    color: "#0b1120"

    property int sessionIndex: (typeof sessionModel !== "undefined" && sessionModel.lastIndex >= 0) ? sessionModel.lastIndex : 0
    property int waylandPlasmaIndex: -1
    property string stationName: (typeof sddm !== "undefined" && sddm.hostName) ? sddm.hostName : ""
    property string lastAuthError: ""
    property string netState: "checking"
    property string netProbeUrl: "__SERVER_URL_QML__/api/config"
    property var activeXhr: null

    Repeater {
        model: typeof sessionModel !== "undefined" ? sessionModel : null
        delegate: Item {
            visible: false
            Component.onCompleted: {
                var f = String(model.file || "").toLowerCase()
                var n = String(model.name || "").toLowerCase()
                if (root.waylandPlasmaIndex < 0 && f.indexOf("wayland-sessions") !== -1 && (f.indexOf("plasma") !== -1 || n.indexOf("plasma") !== -1)) {
                    root.waylandPlasmaIndex = index
                    root.sessionIndex = index
                }
            }
        }
    }

    function checkServerNet() {
        try {
            if (root.activeXhr) {
                try { root.activeXhr.abort() } catch (e) {}
                root.activeXhr = null
            }
            var xhr = new XMLHttpRequest()
            root.activeXhr = xhr
            netTimeoutTimer.restart()
            xhr.onreadystatechange = function() {
                if (xhr.readyState === XMLHttpRequest.DONE) {
                    netTimeoutTimer.stop()
                    if (root.activeXhr === xhr) root.activeXhr = null
                    root.netState = (xhr.status >= 200 && xhr.status < 500) ? "online" : "offline"
                }
            }
            xhr.open("GET", root.netProbeUrl + "?_t=" + Date.now(), true)
            xhr.send()
        } catch (e) {
            netTimeoutTimer.stop()
            root.netState = "offline"
        }
    }

    Timer {
        id: netTimeoutTimer
        interval: 3000
        repeat: false
        onTriggered: {
            if (root.activeXhr) {
                try { root.activeXhr.abort() } catch (e) {}
                root.activeXhr = null
            }
            root.netState = "offline"
        }
    }

    Timer {
        id: netPollTimer
        interval: 8000
        running: true
        repeat: true
        onTriggered: root.checkServerNet()
    }

    Image {
        id: bgImage
        anchors.fill: parent
        source: (typeof config !== "undefined" && config.background) ? "file://" + config.background : ""
        fillMode: Image.PreserveAspectCrop
        smooth: true
    }

    Rectangle {
        anchors.fill: parent
        color: "#55060b16"
    }

    Column {
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.margins: 32
        spacing: 4

        Text {
            id: clockText
            anchors.right: parent.right
            color: "#e2e8f0"
            font.pixelSize: 28
            font.bold: true
            text: Qt.formatDateTime(new Date(), "hh:mm ap")
            Timer {
                interval: 1000
                running: true
                repeat: true
                onTriggered: clockText.text = Qt.formatDateTime(new Date(), "hh:mm ap")
            }
        }

        Rectangle {
            id: hostBadge
            anchors.right: parent.right
            visible: root.stationName.length > 0
            width: hostText.implicitWidth + 28
            height: hostText.implicitHeight + 12
            radius: 10
            color: "#cc0f172a"
            border.color: "#38bdf8"
            border.width: 2

            Text {
                id: hostText
                anchors.centerIn: parent
                text: root.stationName.toUpperCase()
                color: "#38bdf8"
                font.pixelSize: 28
                font.bold: true
            }
        }
    }

    Rectangle {
        id: loginBox
        width: 420
        height: 380
        anchors.centerIn: parent
        radius: 16
        color: "#d9111827"
        border.color: "#38bdf8"
        border.width: 1

        Column {
            width: parent.width - 56
            anchors.centerIn: parent
            spacing: 12

            Text {
                text: "__SCHOOL_QML__"
                color: "#38bdf8"
                font.pixelSize: 18
                font.bold: true
            }

            Text {
                text: "__SUBTITLE_QML__"
                color: "#94a3b8"
                font.pixelSize: 13
            }

            Item { width: 1; height: 4 }

            Controls.TextField {
                id: userField
                width: parent.width
                height: 42
                placeholderText: "Usuario del dominio"
                color: "#f8fafc"
                placeholderTextColor: "#64748b"
                font.pixelSize: 14
                focus: true
                background: Rectangle {
                    radius: 8
                    color: "#1e293b"
                    border.color: userField.activeFocus ? "#38bdf8" : "#334155"
                    border.width: 1
                }
                KeyNavigation.tab: passField
                Keys.onReturnPressed: passField.forceActiveFocus()
                Keys.onEnterPressed: passField.forceActiveFocus()
            }

            Controls.TextField {
                id: passField
                width: parent.width
                height: 42
                placeholderText: "Contraseña"
                echoMode: TextInput.Password
                color: "#f8fafc"
                placeholderTextColor: "#64748b"
                font.pixelSize: 14
                background: Rectangle {
                    radius: 8
                    color: "#1e293b"
                    border.color: passField.activeFocus ? "#38bdf8" : "#334155"
                    border.width: 1
                }
                KeyNavigation.tab: loginBtn
                Keys.onReturnPressed: { root.lastAuthError = ""; statusMsg.text = ""; sddm.login(userField.text.trim(), passField.text, root.sessionIndex) }
                Keys.onEnterPressed: { root.lastAuthError = ""; statusMsg.text = ""; sddm.login(userField.text.trim(), passField.text, root.sessionIndex) }
            }

            Text {
                id: statusMsg
                width: parent.width
                text: ""
                color: "#f87171"
                font.pixelSize: 12
                wrapMode: Text.WordWrap
            }

            Controls.Button {
                id: loginBtn
                width: parent.width
                height: 42
                text: "Iniciar sesión"
                contentItem: Text {
                    text: loginBtn.text
                    color: "#0f172a"
                    font.pixelSize: 14
                    font.bold: true
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
                background: Rectangle {
                    radius: 8
                    color: loginBtn.pressed ? "#0284c7" : (loginBtn.hovered ? "#7dd3fc" : "#38bdf8")
                }
                onClicked: { root.lastAuthError = ""; statusMsg.text = ""; sddm.login(userField.text.trim(), passField.text, root.sessionIndex) }
            }
        }
    }

    Rectangle {
        id: netBadge
        anchors.bottom: parent.bottom
        anchors.left: parent.left
        anchors.margins: 28
        height: 36
        width: netRow.implicitWidth + 24
        radius: 18
        color: root.netState === "offline" ? "#d9450a0a" : "#cc0f172a"
        border.color: root.netState === "online" ? "#22c55e" : (root.netState === "offline" ? "#ef4444" : "#f59e0b")
        border.width: 1

        Row {
            id: netRow
            anchors.centerIn: parent
            spacing: 8

            Rectangle {
                width: 10
                height: 10
                radius: 5
                anchors.verticalCenter: parent.verticalCenter
                color: root.netState === "online" ? "#22c55e" : (root.netState === "offline" ? "#ef4444" : "#f59e0b")
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.netState === "online"
                    ? "Red y servidor conectados"
                    : (root.netState === "offline" ? "Sin conexión al servidor" : "Verificando red...")
                color: root.netState === "online" ? "#dcfce7" : (root.netState === "offline" ? "#fecaca" : "#fde68a")
                font.pixelSize: 13
                font.bold: true
            }
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                root.netState = "checking"
                root.checkServerNet()
            }
        }
    }

    Row {
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.margins: 28
        spacing: 10

        Controls.Button {
            id: rebootBtn
            height: 36
            padding: 14
            text: "Reiniciar"
            visible: (typeof sddm !== "undefined") ? sddm.canReboot : true
            contentItem: Text {
                text: rebootBtn.text
                color: rebootBtn.hovered ? "#38bdf8" : "#e2e8f0"
                font.pixelSize: 13
                font.bold: true
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
            background: Rectangle {
                radius: 8
                color: rebootBtn.pressed ? "#1e293b" : "#d9111827"
                border.color: rebootBtn.hovered ? "#38bdf8" : "#334155"
                border.width: 1
            }
            onClicked: sddm.reboot()
        }

        Controls.Button {
            id: poweroffBtn
            height: 36
            padding: 14
            text: "Apagar"
            visible: (typeof sddm !== "undefined") ? sddm.canPowerOff : true
            contentItem: Text {
                text: poweroffBtn.text
                color: poweroffBtn.hovered ? "#f87171" : "#e2e8f0"
                font.pixelSize: 13
                font.bold: true
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
            }
            background: Rectangle {
                radius: 8
                color: poweroffBtn.pressed ? "#1e293b" : "#d9111827"
                border.color: poweroffBtn.hovered ? "#f87171" : "#334155"
                border.width: 1
            }
            onClicked: sddm.powerOff()
        }
    }

    Connections {
        target: sddm
        function onInformationMessage(message) {
            var m = String(message || "")
            if (/permission denied|permiso denegado|access denied|acceso denegado|not allowed|no permitid/i.test(m)) {
                var st = root.stationName ? " (" + root.stationName.toUpperCase() + ")" : ""
                root.lastAuthError = "Acceso denegado: tu cuenta no tiene permiso para usar este equipo" + st + "."
                statusMsg.text = root.lastAuthError
            } else if (/lock|bloquead/i.test(m)) {
                root.lastAuthError = "Cuenta bloqueada temporalmente por demasiados intentos."
                statusMsg.text = root.lastAuthError
            } else if (/expired|caducad|expirad/i.test(m)) {
                root.lastAuthError = "Tu cuenta o contraseña ha expirado. Consulta con el docente."
                statusMsg.text = root.lastAuthError
            }
        }
        function onLoginFailed() {
            var st = root.stationName ? " (" + root.stationName.toUpperCase() + ")" : ""
            statusMsg.text = root.lastAuthError !== ""
                ? root.lastAuthError
                : "Acceso denegado: clave incorrecta o tu cuenta no está asignada a este equipo" + st + "."
            root.lastAuthError = ""
            passField.text = ""
            passField.forceActiveFocus()
        }
    }

    Component.onCompleted: {
        userField.forceActiveFocus()
        root.checkServerNet()
    }
}
EOF_QML
SERVER_URL_QML=$(printf '%s' "${SERVER_URL%/}" | sed 's/\\/\\\\/g; s/"/\\"/g')
sed -i "s|__SCHOOL_QML__|${SCHOOL_QML}|g; s|__SUBTITLE_QML__|${SUBTITLE_QML}|g; s|__SERVER_URL_QML__|${SERVER_URL_QML}|g" "$THEME_DIR/Main.qml"

rm -f /etc/sddm.conf.d/20-theme-maldives.conf
cat << EOF_CONF > /etc/sddm.conf.d/10-aula-login.conf
[General]
DisplayServer=wayland

[Wayland]
CompositorCommand=env XKB_DEFAULT_LAYOUT=${KEYMAP_X11} LANG=${LOCALE} kwin_wayland --drm --no-lockscreen

[Theme]
Current=${SDDM_THEME_ID}

[Users]
RememberLastUser=false
RememberLastSession=true
EOF_CONF

for _wl_sess in /usr/share/wayland-sessions/plasmawayland.desktop /usr/share/wayland-sessions/plasma.desktop; do
    if [ -f "$_wl_sess" ] && [ -f /var/lib/sddm/state.conf ]; then
        sed -i -E "s|^Session=/usr/share/xsessions/.*|Session=${_wl_sess}|" /var/lib/sddm/state.conf 2>/dev/null || true
        break
    fi
done

systemctl disable plasmalogin.service plasma-login-manager.service gdm.service lightdm.service 2>/dev/null || true
systemctl enable --force sddm.service

if [ -f "$BG_DIR/sddm-login.jpg" ] && [ ! -f "$BG_DIR/.sddm-login-default.jpg" ]; then
    cp -f "$BG_DIR/sddm-login.jpg" "$BG_DIR/.sddm-login-default.jpg"
    chmod 644 "$BG_DIR/.sddm-login-default.jpg"
fi

mkdir -p /etc/aula-gpo-ad
cat << EOF_SDDM_ENV > /etc/aula-gpo-ad/sddm-sync.conf
DC_FQDN="${DC_FQDN}"
DOMAIN="${DOMAIN}"
REALM="${REALM}"
EOF_SDDM_ENV
chmod 0644 /etc/aula-gpo-ad/sddm-sync.conf

cat << 'EOF_SYNC_SH' > /usr/local/bin/aula-sddm-wallpaper.sh
#!/usr/bin/env bash
set -euo pipefail
export KRB5CCNAME="FILE:/tmp/krb5cc_0"

DC_FQDN="dc01.ad.colegio.lan"
DOMAIN="ad.colegio.lan"
REALM="AD.COLEGIO.LAN"
[ -r /etc/aula-gpo-ad/sddm-sync.conf ] && source /etc/aula-gpo-ad/sddm-sync.conf
SHARE_WP="//${DC_FQDN}/wallpaper"
SHARE_SYSVOL="//${DC_FQDN}/sysvol"

BG_DEST="/usr/local/share/backgrounds/sddm-login.jpg"
BG_DEFAULT="/usr/local/share/backgrounds/.sddm-login-default.jpg"
MNT_BASE="/run/aula-sddm-sync"
MNT_WP="${MNT_BASE}/wp"
MNT_SYS="${MNT_BASE}/sysvol"
TMP_FILE="/tmp/aula-sddm-wp.img"
BACKOFF_FILE="/run/aula-wallpaper-backoff.ts"
BACKOFF_SEC=1800

# Limpiar puntos de montaje heredados si quedaron atascados
for old_mnt in /run/aula-sysvol-mnt /run/aula-wallpaper-mnt; do
    if mountpoint -q "$old_mnt" 2>/dev/null; then
        umount -l "$old_mnt" 2>/dev/null || true
    fi
    rmdir "$old_mnt" 2>/dev/null || true
done

HOST_SHORT=$(uname -n | cut -d. -f1 | tr '[:lower:]' '[:upper:]')
[ -n "$HOST_SHORT" ] || exit 1

NOW=$(date +%s)
BACKOFF_UNTIL=$(cat "$BACKOFF_FILE" 2>/dev/null || echo 0)
if [ "$NOW" -lt "$BACKOFF_UNTIL" ]; then
    exit 0
fi

[ -f "$BG_DEST" ] && [ ! -f "$BG_DEFAULT" ] && cp -f "$BG_DEST" "$BG_DEFAULT" && chmod 644 "$BG_DEFAULT"

export KRB5CCNAME=/tmp/krb5cc_0
timeout 10 kinit -k "${HOST_SHORT}\$@${REALM}" 2>/dev/null || true

install -dm700 "$MNT_BASE"
mkdir -p "$MNT_WP" "$MNT_SYS"
cleanup() {
    umount -l "$MNT_WP" 2>/dev/null || true
    umount -l "$MNT_SYS" 2>/dev/null || true
    rm -f "$TMP_FILE" 2>/dev/null || true
}
trap cleanup EXIT

ENABLED="true"
REL_PATH="sddm-login.jpg"
DC_REACHABLE=0

for _try in 1 2 3; do
    if mountpoint -q "$MNT_SYS" || timeout 15 mount -t cifs "$SHARE_SYSVOL" "$MNT_SYS" -o ro,sec=krb5,vers=3.0 2>/dev/null; then
        DC_REACHABLE=1
        break
    fi
    timeout 10 kinit -k "${HOST_SHORT}\$@${REALM}" 2>/dev/null || true
    sleep 2
done

if [ "$DC_REACHABLE" -eq 0 ]; then
    printf '%s' "$((NOW + BACKOFF_SEC))" > "$BACKOFF_FILE"
    exit 0
fi
rm -f "$BACKOFF_FILE"

if mountpoint -q "$MNT_SYS"; then
    POL_FILE="${MNT_SYS}/${DOMAIN}/linux-policies/policies/01-optimizacion-hardware.json"
    if [ -r "$POL_FILE" ]; then
        eval "$(python3 - "$POL_FILE" << 'PYPOL' 2>/dev/null || true
import json, shlex, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
    r = d.get("rules") or {}
    en = r.get("sddm_login_wallpaper", True)
    wp = r.get("sddm_login_wallpaper_path") or "sddm-login.jpg"
    print("ENABLED=" + ("true" if en is not False else "false"))
    print("REL_PATH=" + shlex.quote(str(wp).lstrip("/")))
except Exception:
    pass
PYPOL
)"
    fi
fi

if [ "$ENABLED" != "true" ]; then
    if [ -f "$BG_DEFAULT" ]; then
        cp -f "$BG_DEFAULT" "$BG_DEST"
        chmod 644 "$BG_DEST"
    fi
    exit 0
fi

WP_MOUNTED=0
for _try in 1 2 3; do
    if mountpoint -q "$MNT_WP" || timeout 15 mount -t cifs "$SHARE_WP" "$MNT_WP" -o ro,sec=krb5,vers=3.0 2>/dev/null; then
        WP_MOUNTED=1
        break
    fi
    timeout 10 kinit -k "${HOST_SHORT}\$@${REALM}" 2>/dev/null || true
    sleep 2
done

has_active_domain_session() {
    for sid in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{print $1}' || true); do
        active=$(loginctl show-session "$sid" -p Active --value 2>/dev/null || echo "no")
        uid=$(loginctl show-session "$sid" -p User --value 2>/dev/null || echo 0)
        if [ "$active" = "yes" ] && [ "$uid" -ge 10000 ] 2>/dev/null; then
            return 0
        fi
    done
    return 1
}

if [ "$WP_MOUNTED" -eq 1 ] && [ -f "${MNT_WP}/${REL_PATH}" ]; then
    cp -f "${MNT_WP}/${REL_PATH}" "$TMP_FILE"
    if [ -s "$TMP_FILE" ]; then
        NEW_HASH=$(sha256sum "$TMP_FILE" | awk '{print $1}')
        OLD_HASH=$( [ -f "$BG_DEST" ] && sha256sum "$BG_DEST" | awk '{print $1}' || echo "" )
        if [ -n "$NEW_HASH" ] && [ "$NEW_HASH" != "$OLD_HASH" ]; then
            cp -f "$TMP_FILE" "$BG_DEST"
            chmod 644 "$BG_DEST"
            if ! has_active_domain_session; then
                systemctl restart sddm.service 2>/dev/null || true
            fi
        fi
    fi
fi
EOF_SYNC_SH
chmod 755 /usr/local/bin/aula-sddm-wallpaper.sh

cat << 'EOF_WP_SVC' > /etc/systemd/system/aula-sddm-wallpaper.service
[Unit]
Description=Sincroniza fondo de login SDDM desde recurso Samba wallpaper
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/aula-sddm-wallpaper.sh
EOF_WP_SVC

cat << 'EOF_WP_TMR' > /etc/systemd/system/aula-sddm-wallpaper.timer
[Unit]
Description=Ejecuta periódicamente la sincronización del fondo de login SDDM

[Timer]
OnBootSec=25s
OnUnitActiveSec=5m
AccuracySec=30s

[Install]
WantedBy=timers.target
EOF_WP_TMR

systemctl daemon-reload
systemctl enable --now aula-sddm-wallpaper.timer
echo "[$EQ_NAME] ✔ SDDM Wayland, teclado (${KEYMAP_X11}) y tema '${SDDM_THEME_ID}' desplegados."
BASESCRIPT
}
