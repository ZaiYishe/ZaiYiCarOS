import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    StoreApp —— 应用商城

    自动扫描 U 盘里的 Carplay_App 目录：
        .deb / .rpm / .AppImage / .tar.gz  → 走 Linux 侧安装
        .apk                               → 走 Android（Waydroid）侧安装
    只列真实存在的包；装完才出现在「已安装」和应用网格里。
*/
AppScaffold {
    id: root

    title: Lang.t("app_store")

    // 应用商城是从「设置」进来的，顶栏留一个返回
    showBack: true
    onBack: DesktopState.openPanel("settings", Lang.t("app_settings"))

    Component.onCompleted: Platform.scanUsb()

    Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight + Tokens.spacingXl * 2
        clip: true

        VStack {
            id: col
            x: Tokens.spacingLg
            y: Tokens.spacingLg
            width: parent.width - Tokens.spacingLg * 2
            spacing: Tokens.spacingMd

            // ── U 盘状态 ──────────────────────────────
            HStack {
                Layout.fillWidth: true
                spacing: Tokens.spacingSm

                Icon {
                    name: "usb"
                    size: Tokens.dp(20)
                    color: Tokens.textSecondary
                    Layout.alignment: Qt.AlignVCenter
                }
                Label {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    text: Platform.usbHasPackages
                          ? Lang.t("usb_count", Platform.usbPackages.length)
                          : Lang.t("no_usb")
                    role: "body"
                }
                IconButton {
                    icon: "refresh"
                    buttonSize: Tokens.dp(36)
                    iconSize: Tokens.dp(18)
                    onClicked: Platform.scanUsb()
                }
            }

            // ── 安卓侧状态（APK 走这里）─────────────────
            HStack {
                Layout.fillWidth: true
                spacing: Tokens.spacingSm

                Label {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    text: Platform.waydroidReady ? Lang.t("wd_running")
                          : Platform.waydroidState === "unsupported" ? Lang.t("wd_unsupported")
                          : Platform.waydroidState === "notinstalled" ? Lang.t("wd_notinstalled")
                          : Lang.t("wd_stopped")
                    role: "caption"
                    color: Platform.waydroidReady ? Tokens.success : Tokens.textSecondary
                }
                Button {
                    visible: Platform.waydroidState !== "unsupported"
                             && Platform.waydroidState !== "notinstalled"
                    Layout.alignment: Qt.AlignVCenter
                    kind: Platform.waydroidReady ? "secondary" : "primary"
                    title: Platform.waydroidReady ? Lang.t("wd_stop") : Lang.t("wd_start")
                    enabled: !Platform.waydroidBusy
                    onClicked: Platform.waydroidReady ? Platform.waydroidStop() : Platform.waydroidStart()
                }
            }

            Divider {}

            // ── 空态 ──────────────────────────────────
            VStack {
                Layout.fillWidth: true
                spacing: Tokens.spacingSm
                visible: !Platform.usbHasPackages

                Label {
                    text: Lang.t("empty_usb_title")
                    role: "headline"
                    Layout.alignment: Qt.AlignHCenter
                }
                Label {
                    text: Lang.t("no_usb_hint")
                    role: "caption"
                    color: Tokens.textSecondary
                    Layout.alignment: Qt.AlignHCenter
                }
                Label {
                    text: Lang.t("empty_usb_hint")
                    role: "caption"
                    color: Tokens.textMuted
                    Layout.alignment: Qt.AlignHCenter
                }
            }

            // ── 安装包列表 ────────────────────────────
            Repeater {
                model: Platform.usbPackages

                delegate: HStack {
                    required property var modelData

                    Layout.fillWidth: true
                    spacing: Tokens.spacingMd

                    Rectangle {
                        Layout.alignment: Qt.AlignVCenter
                        width: Tokens.dp(48)
                        height: Tokens.dp(48)
                        radius: Tokens.dp(12)
                        color: "transparent"
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.15) }
                            GradientStop { position: 1.0; color: Tokens.surfaceAlt }
                        }

                        // 装饰：底部贴合投影 + 上缘发丝高光
                        Rectangle {
                            anchors.fill: parent
                            anchors.bottomMargin: -Tokens.dp(3)
                            anchors.leftMargin: Tokens.dp(3)
                            anchors.rightMargin: Tokens.dp(3)
                            radius: parent.radius
                            color: Tokens.shadowHard
                            z: -1
                        }
                        Rectangle {
                            anchors.top: parent.top
                            anchors.topMargin: 1
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: Math.max(0, parent.width - parent.radius * 1.4)
                            height: 1
                            radius: 1
                            color: Tokens.hairline
                        }

                        Text {
                            anchors.centerIn: parent
                            text: Platform.kindShort(modelData.kind)
                            color: Tokens.accent
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.dp(10)
                            font.bold: true
                        }
                    }

                    VStack {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: Tokens.dp(2)

                        Label {
                            text: modelData.name
                            role: "body"
                            strong: true
                        }
                        Label {
                            text: Platform.kindLabel(modelData.kind) + " · " + modelData.sizeText
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                    }

                    Button {
                        Layout.alignment: Qt.AlignVCenter
                        enabled: !Platform.installing
                        kind: Platform.isInstalledPath(modelData.path) ? "secondary" : "primary"
                        title: (Platform.installing && Platform.installPath === modelData.path)
                               ? Lang.t("installing")
                               : (Platform.isInstalledPath(modelData.path) ? Lang.t("installed") : Lang.t("install"))
                        onClicked: Platform.install(modelData)
                    }
                }
            }

            // ── 安装进度 / 结果 ───────────────────────
            Surface {
                Layout.fillWidth: true
                visible: Platform.installing || Platform.installMessage !== ""
                implicitHeight: progressCol.implicitHeight + Tokens.spacingMd * 2
                mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusLg).background(Tokens.surfaceAlt).shadow(true)

                // 装饰：主色渐变描边环（外圈渐变 + 内圈同底色盖出 1px 边）
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Tokens.spacingMd
                    radius: Tokens.radiusLg
                    color: "transparent"
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: Tokens.accentGradTop }
                        GradientStop { position: 1.0; color: Tokens.accent2 }
                    }
                    z: -2
                }
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Tokens.spacingMd + 1
                    radius: Tokens.radiusLg - 1
                    color: Tokens.surfaceAlt
                    z: -1
                }

                VStack {
                    id: progressCol
                    anchors.fill: parent
                    spacing: Tokens.spacingSm

                    Label {
                        text: Platform.installing
                              ? Lang.t("installing")
                              : (Platform.installOk ? Lang.t("install_done") : Lang.t("install_failed"))
                        role: "body"
                        strong: true
                        font.family: Tokens.fontDisplay
                    }
                    ProgressBar {
                        Layout.fillWidth: true
                        value: Platform.installProgress
                    }
                    Label {
                        visible: Platform.installMessage !== ""
                        text: Platform.installMessage
                        role: "caption"
                        color: Tokens.textSecondary
                        Layout.fillWidth: true
                    }
                }
            }

            Divider {}

            // ── 已安装 ────────────────────────────────
            Label {
                text: Lang.t("installed")
                role: "caption"
                color: Tokens.textSecondary
                strong: true
                font.family: Tokens.fontDisplay
                font.letterSpacing: Tokens.dp(1)
            }

            Label {
                Layout.fillWidth: true
                visible: Platform.installedApps.length === 0
                text: "—"
                role: "body"
                color: Tokens.textMuted
                horizontalAlignment: Text.AlignHCenter
            }

            Repeater {
                model: Platform.installedApps

                delegate: HStack {
                    required property var modelData

                    Layout.fillWidth: true
                    spacing: Tokens.spacingSm

                    Rectangle {
                        Layout.alignment: Qt.AlignVCenter
                        width: Tokens.dp(34)
                        height: Tokens.dp(34)
                        radius: Tokens.dp(9)
                        color: modelData.accent !== undefined ? modelData.accent : Tokens.surfaceAlt

                        // 装饰：上亮下深同色渐变 + 底部投影
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Qt.lighter(modelData.accent !== undefined ? modelData.accent : Tokens.surfaceAlt, 1.18) }
                            GradientStop { position: 1.0; color: Qt.darker(modelData.accent !== undefined ? modelData.accent : Tokens.surfaceAlt, 1.12) }
                        }

                        Rectangle {
                            anchors.fill: parent
                            anchors.bottomMargin: -Tokens.dp(3)
                            anchors.leftMargin: Tokens.dp(3)
                            anchors.rightMargin: Tokens.dp(3)
                            radius: parent.radius
                            color: Tokens.shadowHard
                            z: -1
                        }

                        Text {
                            anchors.centerIn: parent
                            text: modelData.name.charAt(0)
                            color: "#FFFFFF"
                            font.family: Tokens.fontDisplay
                            font.bold: true
                        }
                    }

                    Label {
                        text: modelData.name
                        role: "body"
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                    }
                    Label {
                        text: Platform.kindLabel(modelData.kind)
                        role: "caption"
                        color: Tokens.textSecondary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }
            }
        }
    }
}
