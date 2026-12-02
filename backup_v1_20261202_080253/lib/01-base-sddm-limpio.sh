#!/usr/bin/env bash
# Módulo 01: payload_base (teclado latam, SDDM Wayland, tema inemmac, wallpaper)

payload_base() {
cat << 'BASESCRIPT'
EQ_NAME=$(uname -n | cut -d. -f1)
echo "[$EQ_NAME] Aplicando configuración base, teclado latam y SDDM (tema inemmac)..."

timedatectl set-timezone America/Bogota 2>/dev/null || true
systemctl enable --now systemd-timesyncd 2>/dev/null || true

localectl set-keymap la-latin1 2>/dev/null || true
localectl set-x11-keymap latam 2>/dev/null || true
localectl set-locale LANG=es_CO.UTF-8 2>/dev/null || true

pacman -Sy --noconfirm --needed sddm sddm-kcm >/dev/null

THEME_DIR="/usr/share/sddm/themes/inemmac"
BG_DIR="/usr/local/share/backgrounds"
mkdir -p "$THEME_DIR" "$BG_DIR" /etc/sddm.conf.d

if [ -f /tmp/sddm-login.jpg ]; then
    install -m 644 /tmp/sddm-login.jpg "$BG_DIR/sddm-login.jpg"
    rm -f /tmp/sddm-login.jpg
else
    echo "[$EQ_NAME] Advertencia: no se encontró /tmp/sddm-login.jpg" >&2
fi

cat << 'EOF_META' > "$THEME_DIR/metadata.desktop"
[SddmGreeterTheme]
Name=INEMMAC
Description=Tema institucional INEM Miguel Antonio Caro
Author=Ing. Jaime Velez
License=GPL
Type=sddm-theme
Version=1.0
MainScript=Main.qml
ConfigFile=theme.conf
Screenshot=sddm-login.jpg
EOF_META

cat << 'EOF_CONF' > "$THEME_DIR/theme.conf"
[General]
background=/usr/local/share/backgrounds/sddm-login.jpg
type=image
EOF_CONF

cat << 'EOF_QML' > "$THEME_DIR/Main.qml"
import QtQuick 2.15
import QtQuick.Controls 2.15
import SddmComponents 2.0

Rectangle {
    width: 1920
    height: 1080
    color: "#0d1117"

    Image {
        anchors.fill: parent
        source: config.background
        fillMode: Image.PreserveAspectCrop
    }

    Rectangle {
        anchors.centerIn: parent
        width: 380
        height: 280
        radius: 14
        color: "#cc0d1117"
        border.color: "#30363d"
        border.width: 1

        Column {
            anchors.centerIn: parent
            spacing: 14
            width: 310

            Text {
                text: "INEM Miguel Antonio Caro"
                color: "#f0f6fc"
                font.pixelSize: 18
                font.bold: true
                anchors.horizontalCenter: parent.horizontalCenter
            }

            TextField {
                id: userInput
                width: parent.width
                placeholderText: "Usuario (ej. estudiante)"
                text: userModel.lastUser
                color: "#f0f6fc"
                background: Rectangle {
                    color: "#161b22"
                    radius: 6
                    border.color: "#30363d"
                }
                Keys.onReturnPressed: passInput.forceActiveFocus()
            }

            TextField {
                id: passInput
                width: parent.width
                placeholderText: "Contraseña"
                echoMode: TextInput.Password
                color: "#f0f6fc"
                background: Rectangle {
                    color: "#161b22"
                    radius: 6
                    border.color: "#30363d"
                }
                Keys.onReturnPressed: sddm.login(userInput.text, passInput.text, sessionIndex)
            }

            Button {
                text: "Iniciar sesión"
                width: parent.width
                onClicked: sddm.login(userInput.text, passInput.text, sessionIndex)
            }

            Text {
                id: errorMsg
                text: ""
                color: "#f85149"
                font.pixelSize: 12
                anchors.horizontalCenter: parent.horizontalCenter
            }
        }
    }

    Connections {
        target: sddm
        function onLoginFailed() {
            errorMsg.text = "Usuario o contraseña incorrectos"
            passInput.text = ""
        }
    }

    Component.onCompleted: {
        if (userInput.text === "") userInput.forceActiveFocus()
        else passInput.forceActiveFocus()
    }
}
EOF_QML

cat << 'EOF_SDDM' > /etc/sddm.conf.d/10-inemmac.conf
[Theme]
Current=inemmac

[General]
DisplayServer=wayland
InputMethod=
EOF_SDDM

systemctl enable sddm >/dev/null 2>&1 || true
echo "[$EQ_NAME] ✔ Configuración base y SDDM (tema inemmac) aplicados."
BASESCRIPT
}
