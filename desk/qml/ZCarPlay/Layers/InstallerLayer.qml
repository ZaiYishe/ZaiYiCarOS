import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay
import ZCarPlay.Core

/*!
    InstallerLayer —— 首次开机系统安装

    出厂镜像里的系统文件是压缩层，第一次开机由 Host 拉起安装脚本落盘，
    这个界面就是安装过程本身：全屏覆盖、不接受任何操作，装完自动进 OOBE。

    · 进度来源是真实安装步骤（预检 / 校验 / 解压 / 唯一化 / 收尾），
      不是假进度条；数字与进度条都做了缓动，看起来是连续的；
    · 动效沿用 ZUI 的时长与曲线，触控屏上不需要任何点击；
    · 出错时停在原地显示原因，并给一个「重新安装」按钮。
*/
Item {
    id: root

    readonly property var phases: ["precheck", "verify", "extract", "uniquify", "finalize"]
    readonly property int activeIndex: Math.max(0, phases.indexOf(Host.systemInstallPhase))
    readonly property bool finished: Host.systemInstallPhase === "done"
    readonly property bool failed: Host.systemInstallError !== ""
    readonly property bool running: Host.systemInstalling && !failed

    // 界面上显示的百分比：跟随真实值做缓动，数值不会瞬间跳到终点
    property real shown: 0
    Behavior on shown { NumberAnimation { duration: 420; easing.type: Easing.OutCubic } }

    visible: !Host.systemInstalled
    opacity: visible ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: 360; easing.type: Easing.OutCubic } }

    // 入场时整块卡片轻微上浮（与设置向导同一套观感）
    property real rise: visible ? 0 : Tokens.dp(24)
    Behavior on rise { NumberAnimation { duration: 460; easing.type: Easing.OutCubic } }

    Connections {
        target: Host
        function onSystemInstallChanged() {
            root.shown = Host.systemInstallPercent
        }
    }

    Component.onCompleted: {
        root.shown = Host.systemInstallPercent
        if (!Host.systemInstalled)
            Host.startSystemInstall()
    }

    function phaseLabel(key) {
        return Lang.t("install_phase_" + key)
    }

    // 阶段的三种状态：done / active / pending
    function phaseState(index) {
        if (failed && index === activeIndex)
            return "failed"
        if (finished || index < activeIndex)
            return "done"
        return index === activeIndex ? "active" : "pending"
    }

    // ── 铺底 ──────────────────────────────────────────────
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#0E1B2E" }
            GradientStop { position: 0.55; color: "#070A0E" }
            GradientStop { position: 1.0; color: "#040507" }
        }
    }

    // 顶部一抹品牌色光晕，避免整屏太"空"
    Rectangle {
        anchors.top: parent.top
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.topMargin: -Tokens.dp(300)
        width: Tokens.dp(720)
        height: width
        radius: width / 2
        color: Tokens.glowSoft
        opacity: 0.9
    }

    // 右下长春花蓝氛围光（纯装饰）
    Rectangle {
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.rightMargin: -Tokens.dp(140)
        anchors.bottomMargin: -Tokens.dp(240)
        width: Tokens.dp(560)
        height: width
        radius: width / 2
        color: Tokens.accent2Soft
        opacity: 0.5
    }

    // 安装期间不接受任何点击（连后面的桌面都摸不到）
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
    }

    // 双层投影：大范围柔影 + 贴近硬影。
    // 必须放在卡片外面 —— 卡片 clip:true 会把内部子项裁成直角框，
    // 投影留在里面只会在圆角缝隙里露出淡淡的暗角（视觉上像一圈脏轮廓）。
    // 声明在卡片之前以垫底，并直接锚定卡片，跟随浮入动画。
    Rectangle {
        anchors.fill: card
        anchors.bottomMargin: -Tokens.dp(14)
        anchors.leftMargin: Tokens.dp(4)
        anchors.rightMargin: Tokens.dp(4)
        radius: card.radius
        color: Tokens.shadowSoft
    }
    Rectangle {
        anchors.fill: card
        anchors.bottomMargin: -Tokens.dp(5)
        anchors.leftMargin: Tokens.dp(4)
        anchors.rightMargin: Tokens.dp(4)
        radius: card.radius
        color: Tokens.shadowHard
    }

    // ── 卡片 ──────────────────────────────────────────────
    Rectangle {
        id: card
        anchors.centerIn: parent
        anchors.verticalCenterOffset: root.rise
        width: Math.min(Tokens.dp(760), root.width - Tokens.spacingXl * 2)
        height: Math.min(Tokens.dp(560), root.height - Tokens.spacingXl * 2)
        radius: Tokens.radiusLg
        color: Tokens.surface
        gradient: Gradient {
            GradientStop { position: 0.0; color: Tokens.surfaceAlt }
            GradientStop { position: 0.16; color: Tokens.surface }
            GradientStop { position: 1.0; color: Tokens.surface }
        }
        border.width: 1
        border.color: Tokens.border
        clip: true

        // 顶部发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1.5
            anchors.horizontalCenter: parent.horizontalCenter
            width: parent.width * 0.6
            height: 1
            radius: 1
            color: Tokens.hairline
        }

        // 顶部：品牌 + 版本
        Item {
            id: header
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: Tokens.dp(104)

            Rectangle {
                id: brandMark
                anchors.left: parent.left
                anchors.leftMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                width: Tokens.dp(52)
                height: width
                radius: Tokens.dp(16)
                color: Tokens.accent
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Tokens.accentGradTop }
                    GradientStop { position: 1.0; color: Tokens.accentGradBottom }
                }

                // 主色辉光晕
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Tokens.dp(5)
                    radius: Tokens.dp(21)
                    color: Tokens.glowSoft
                    z: -1
                }

                // 顶部发丝高光
                Rectangle {
                    anchors.top: parent.top
                    anchors.topMargin: 1.5
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: parent.width * 0.5
                    height: 1
                    radius: 1
                    color: Tokens.hairline
                }

                Text {
                    anchors.centerIn: parent
                    text: "Z"
                    color: "#FFFFFF"
                    font.family: Tokens.fontDisplay
                    font.pixelSize: Tokens.dp(26)
                    font.bold: true
                }
            }

            Column {
                anchors.left: brandMark.right
                anchors.leftMargin: Tokens.spacingMd
                anchors.verticalCenter: parent.verticalCenter
                spacing: Tokens.dp(2)

                Text {
                    text: "Zaiyi CarOS"
                    color: Tokens.textPrimary
                    font.family: Tokens.fontDisplay
                    font.pixelSize: Tokens.fontHeadline
                    font.bold: true
                }
                Text {
                    text: Lang.t("setup_tagline")
                    color: Tokens.textMuted
                    font.pixelSize: Tokens.fontCaption
                }
            }

            Text {
                anchors.right: parent.right
                anchors.rightMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                text: "v" + Host.version
                color: Tokens.textMuted
                font.pixelSize: Tokens.fontCaption
            }
        }

        Rectangle {
            id: headerLine
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: header.bottom
            height: 1
            color: Tokens.separator
        }

        // 底部：进度提示 / 重新安装
        Item {
            id: footer
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Tokens.dp(88)

            Text {
                anchors.left: parent.left
                anchors.leftMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - Tokens.dp(260)
                text: root.failed ? Host.systemInstallError : Lang.t("install_keep_power")
                color: root.failed ? Tokens.danger : Tokens.textMuted
                font.pixelSize: Tokens.fontCaption
                elide: Text.ElideRight
            }

            Button {
                anchors.right: parent.right
                anchors.rightMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                width: Tokens.dp(180)
                height: Tokens.dp(52)
                kind: "primary"
                objectName: "install:retry"
                visible: root.failed
                title: Lang.t("install_retry")
                onClicked: Host.startSystemInstall()
            }
        }

        // 正文
        Item {
            id: body
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: headerLine.bottom
            anchors.bottom: footer.top

            Column {
                anchors.fill: parent
                anchors.leftMargin: Tokens.spacingXl
                anchors.rightMargin: Tokens.spacingXl
                anchors.topMargin: Tokens.spacingLg
                spacing: Tokens.dp(20)

                // 标题 + 大百分比
                Item {
                    width: parent.width
                    height: Tokens.dp(64)

                    Column {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        spacing: Tokens.dp(4)

                        Text {
                            text: root.finished ? Lang.t("install_completed") : Lang.t("install_title")
                            color: Tokens.textPrimary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontTitle
                            font.bold: true
                        }
                        Text {
                            text: Lang.t("install_sub")
                            color: Tokens.textSecondary
                            font.pixelSize: Tokens.fontBody
                        }
                    }

                    RowLayout {
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        spacing: Tokens.dp(2)

                        Text {
                            Layout.alignment: Qt.AlignBottom
                            text: root.finished ? 100 : Math.round(root.shown * 100)
                            color: root.failed ? Tokens.danger : Tokens.accent
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.dp(48)
                            font.bold: true
                        }
                        Text {
                            Layout.alignment: Qt.AlignBottom
                            Layout.bottomMargin: Tokens.dp(11)
                            text: "%"
                            color: root.failed ? Tokens.danger : Tokens.accent
                            font.pixelSize: Tokens.fontHeadline
                            font.bold: true
                        }
                    }
                }

                // 进度条（轨道 + 渐变填充 + 微光扫过）
                Rectangle {
                    id: track
                    width: parent.width
                    height: Tokens.dp(10)
                    radius: height / 2
                    color: Tokens.surfaceAlt

                    Rectangle {
                        id: fill
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: parent.width * Math.max(0.02, Math.min(1, root.shown))
                        radius: parent.radius
                        clip: true

                        gradient: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0.0; color: Tokens.accentGradBottom }
                            GradientStop { position: 1.0; color: Tokens.accent2 }
                        }

                        // 填充条顶部发丝高光
                        Rectangle {
                            anchors.top: parent.top
                            anchors.topMargin: 1
                            anchors.left: parent.left
                            anchors.right: parent.right
                            height: 1
                            radius: 1
                            color: Tokens.hairline
                        }

                        // 微光：只在安装中扫，完成/失败就停
                        Rectangle {
                            id: shimmer
                            width: Tokens.dp(90)
                            height: parent.height
                            opacity: root.running ? 0.55 : 0
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: "transparent" }
                                GradientStop { position: 0.5; color: "#66FFFFFF" }
                                GradientStop { position: 1.0; color: "transparent" }
                            }
                            SequentialAnimation on x {
                                running: root.running
                                loops: Animation.Infinite
                                NumberAnimation {
                                    from: -shimmer.width
                                    to: fill.width
                                    duration: 1100
                                    easing.type: Easing.InOutSine
                                }
                                PauseAnimation { duration: 240 }
                            }
                        }
                    }
                }

                // 阶段列表
                Column {
                    width: parent.width
                    spacing: Tokens.dp(2)

                    Repeater {
                        model: root.phases

                        delegate: Item {
                            id: row
                            required property int index
                            required property var modelData

                            readonly property string state: root.phaseState(index)

                            width: parent.width
                            height: Tokens.dp(44)

                            // 状态点：pending 空心，active 实心呼吸，done 打勾
                            Rectangle {
                                id: dot
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                width: Tokens.dp(20)
                                height: width
                                radius: width / 2
                                color: row.state === "done" ? Tokens.success
                                     : row.state === "active" ? Tokens.accent
                                     : row.state === "failed" ? Tokens.danger
                                                              : "transparent"
                                border.width: row.state === "pending" ? 1 : 0
                                border.color: Tokens.border

                                // 进行中 / 已完成：状态点外圈柔光
                                Rectangle {
                                    anchors.centerIn: parent
                                    width: parent.width + Tokens.dp(10)
                                    height: width
                                    radius: width / 2
                                    color: Tokens.glowSoft
                                    visible: row.state === "active"
                                    z: -1
                                }

                                Text {
                                    anchors.centerIn: parent
                                    visible: row.state === "done"
                                    text: "✓"
                                    color: "#0B0B0F"
                                    font.pixelSize: Tokens.dp(12)
                                    font.bold: true
                                }

                                // 进行中的呼吸光圈
                                Rectangle {
                                    anchors.centerIn: parent
                                    width: parent.width
                                    height: parent.height
                                    radius: width / 2
                                    color: "transparent"
                                    border.width: 1
                                    border.color: Tokens.accent
                                    visible: row.state === "active"
                                    opacity: 0

                                    SequentialAnimation on opacity {
                                        running: row.state === "active"
                                        loops: Animation.Infinite
                                        NumberAnimation { from: 0.7; to: 0.0; duration: 1200; easing.type: Easing.OutCubic }
                                    }
                                    SequentialAnimation on scale {
                                        running: row.state === "active"
                                        loops: Animation.Infinite
                                        NumberAnimation { from: 1.0; to: 2.1; duration: 1200; easing.type: Easing.OutCubic }
                                    }
                                }
                            }

                            Text {
                                anchors.left: dot.right
                                anchors.leftMargin: Tokens.spacingMd
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.phaseLabel(row.modelData)
                                color: row.state === "pending" ? Tokens.textMuted
                                     : row.state === "failed" ? Tokens.danger
                                                              : Tokens.textPrimary
                                font.pixelSize: Tokens.fontBody
                                font.bold: row.state === "active"
                            }

                            Text {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                text: row.state === "done" ? Lang.t("install_state_done")
                                    : row.state === "active" ? Lang.t("install_state_running")
                                    : row.state === "failed" ? Lang.t("install_state_failed")
                                                             : ""
                                color: row.state === "done" ? Tokens.textMuted
                                     : row.state === "failed" ? Tokens.danger
                                                              : Tokens.accent
                                font.pixelSize: Tokens.fontCaption
                            }
                        }
                    }
                }
            }
        }
    }
}
