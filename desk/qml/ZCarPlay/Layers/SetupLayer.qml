import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay
import ZCarPlay.Core

/*!
    SetupLayer —— 首次开机设置向导（OOBE）

    整机第一次开机时全屏覆盖桌面，用五步把机器配置好：
        ① 语言 ② 网络与安卓 ③ 外观 ④ 安全防护 ⑤ 就绪
    完成后写 Settings.setupDone，之后开机直接进桌面。

    · 视觉沿用 ZUI：Tokens 的颜色 / 圆角 / 字号 / 时长，不出现任何发行版元素；
    · 交互按触控设计：按钮最小 52dp，分段选择器 44dp，整行可点；
    · 动效：步骤横向滑入（OutCubic）、进度点宽度过渡、整层淡入淡出。
*/
Item {
    id: root

    // 完成前一直显示；Settings.setupDone 一置位就淡出。
    // 已完成过向导，或出厂后预置了任何设置痕迹（hasAnySetting），都直接进桌面。
    // 开发者选项 Settings.forceSetup 为 true 时，无论是否完成过向导都强制再进一次。
    property bool active: (!Settings.setupDone && !Settings.hasAnySetting) || Settings.forceSetup
    property int step: 0
    readonly property int stepCount: 5
    readonly property bool lastStep: step === stepCount - 1

    visible: opacity > 0.001
    opacity: active ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: 360; easing.type: Easing.OutCubic } }

    // 入场时卡片整体上浮一点（Windows 安装向导那种"卡片浮起"的观感）
    property real rise: active ? 0 : Tokens.dp(28)
    Behavior on rise { NumberAnimation { duration: 460; easing.type: Easing.OutCubic } }

    function nextStep() {
        if (lastStep) {
            Settings.setSetupDone(true)
            DesktopState.showTips()   // 向导完成 → 自动打开「提示」引导页
            return
        }
        step = step + 1
    }

    function prevStep() {
        if (step > 0) step = step - 1
    }

    // ── 摘要文案（第 4 步用，跟随设置实时变化）────────────
    function languageName() {
        return Settings.language === "zh" ? "中文" : "English"
    }
    function themeName() {
        return Settings.dark ? Lang.t("dark") : Lang.t("light")
    }
    function wallpaperName() {
        for (var i = 0; i < Settings.wallpapers.length; ++i)
            if (Settings.wallpapers[i].id === Settings.wallpaper)
                return Lang.t(Settings.wallpapers[i].key)
        return ""
    }
    function androidName() {
        return Settings.androidAutostart ? Lang.t("setup_on") : Lang.t("setup_off")
    }
    function securityName() {
        return Lang.t("security_level_" + Settings.securityLevel)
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

    // 氛围光：上方极光青、右下暖琥珀（纯装饰）
    Rectangle {
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.leftMargin: Tokens.dp(120)
        anchors.topMargin: -Tokens.dp(260)
        width: Tokens.dp(640)
        height: width
        radius: width / 2
        color: Tokens.glowSoft
    }
    Rectangle {
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.rightMargin: Tokens.dp(80)
        anchors.bottomMargin: -Tokens.dp(220)
        width: Tokens.dp(520)
        height: width
        radius: width / 2
        color: Tokens.warmSoft
        opacity: 0.30
    }

    // 吃掉所有点击，避免设置向导后面的桌面被误触
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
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
        height: Math.min(Tokens.dp(640), root.height - Tokens.spacingXl * 2)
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

        // 顶部：品牌 + 步骤指示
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

            // 步骤点：当前步是长条，其余是圆点
            Row {
                anchors.right: parent.right
                anchors.rightMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                spacing: Tokens.spacingSm

                Repeater {
                    model: root.stepCount

                    delegate: Rectangle {
                        required property int index
                        width: index === root.step ? Tokens.dp(22) : Tokens.dp(8)
                        height: Tokens.dp(8)
                        radius: height / 2
                        color: index === root.step ? Tokens.accent
                                                   : (index < root.step ? Tokens.textSecondary
                                                                        : Tokens.surfaceAlt)
                        // 当前步：极光青 → 长春花蓝渐变
                        gradient: index === root.step ? dotGrad : null
                        Gradient {
                            id: dotGrad
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0.0; color: Tokens.accentGradTop }
                            GradientStop { position: 1.0; color: Tokens.accent2 }
                        }
                        Behavior on width { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }
                        Behavior on color { ColorAnimation { duration: Tokens.durationBase } }

                        // 当前步外圈辉光
                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: -Tokens.dp(3)
                            radius: height / 2
                            color: Tokens.glowSoft
                            visible: index === root.step
                            z: -1
                        }
                    }
                }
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

        // 底部：上一步 / 下一步
        Item {
            id: footer
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Tokens.dp(88)

            Button {
                anchors.left: parent.left
                anchors.leftMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                width: Tokens.dp(140)
                height: Tokens.dp(52)
                kind: "secondary"
                objectName: "setup:back"
                title: Lang.t("setup_back")
                visible: root.step > 0
                onClicked: root.prevStep()
            }

            Button {
                anchors.right: parent.right
                anchors.rightMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                width: Tokens.dp(180)
                height: Tokens.dp(52)
                kind: "primary"
                objectName: "setup:next"
                title: root.lastStep ? Lang.t("setup_start") : Lang.t("setup_next")
                onClicked: root.nextStep()
            }

            Text {
                anchors.left: parent.left
                anchors.leftMargin: Tokens.spacingXl
                anchors.verticalCenter: parent.verticalCenter
                visible: root.step === 0
                text: Lang.t("setup_step", String(root.step + 1), String(root.stepCount))
                color: Tokens.textMuted
                font.pixelSize: Tokens.fontCaption
            }
        }

        // 步骤内容：横向滑动
        Item {
            id: viewport
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: headerLine.bottom
            anchors.bottom: footer.top
            clip: true

            Row {
                id: strip
                y: 0
                x: -root.step * viewport.width
                Behavior on x { NumberAnimation { duration: 340; easing.type: Easing.OutCubic } }

                // ── ① 语言 ────────────────────────────────
                Item {
                    width: viewport.width
                    height: viewport.height

                    Column {
                        anchors.fill: parent
                        anchors.leftMargin: Tokens.spacingXl
                        anchors.rightMargin: Tokens.spacingXl
                        anchors.topMargin: Tokens.spacingLg
                        spacing: Tokens.spacingMd

                        Text {
                            text: Lang.t("setup_welcome_title")
                            color: Tokens.textPrimary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontTitle
                            font.bold: true
                        }
                        Text {
                            text: Lang.t("setup_welcome_sub")
                            color: Tokens.textSecondary
                            font.pixelSize: Tokens.fontBody
                            wrapMode: Text.WordWrap
                            width: viewport.width - Tokens.spacingXl * 2
                        }
                        Item { width: 1; height: Tokens.spacingSm }

                        Text {
                            text: Lang.t("setup_language")
                            color: Tokens.textMuted
                            font.pixelSize: Tokens.fontCaption
                        }
                        Segmented {
                            objectName: "setup:language"
                            width: Tokens.dp(300)
                            height: Tokens.dp(44)
                            options: [ { key: "zh", text: "中文" }, { key: "en", text: "English" } ]
                            current: Settings.language
                            onSelected: (k) => Settings.setLanguage(k)
                        }
                        Text {
                            text: Lang.t("setup_language_hint")
                            color: Tokens.textMuted
                            font.pixelSize: Tokens.fontCaption
                            wrapMode: Text.WordWrap
                            width: viewport.width - Tokens.spacingXl * 2
                        }
                    }
                }

                // ── ② 网络与安卓 ──────────────────────────
                Item {
                    width: viewport.width
                    height: viewport.height

                    Column {
                        anchors.fill: parent
                        anchors.leftMargin: Tokens.spacingXl
                        anchors.rightMargin: Tokens.spacingXl
                        anchors.topMargin: Tokens.spacingLg
                        spacing: Tokens.spacingMd

                        Text {
                            text: Lang.t("setup_net_title")
                            color: Tokens.textPrimary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontTitle
                            font.bold: true
                        }
                        Text {
                            text: Lang.t("setup_net_sub")
                            color: Tokens.textSecondary
                            font.pixelSize: Tokens.fontBody
                            wrapMode: Text.WordWrap
                            width: viewport.width - Tokens.spacingXl * 2
                        }

                        // 网络状态卡
                        Rectangle {
                            width: viewport.width - Tokens.spacingXl * 2
                            height: Tokens.dp(78)
                            radius: Tokens.radiusMd
                            color: Tokens.surfaceAlt
                            border.width: 1
                            border.color: Tokens.border

                            // 顶部发丝高光
                            Rectangle {
                                anchors.top: parent.top
                                anchors.topMargin: 1
                                anchors.horizontalCenter: parent.horizontalCenter
                                width: parent.width * 0.5
                                height: 1
                                radius: 1
                                color: Tokens.hairline
                            }

                            Rectangle {
                                id: netDot
                                anchors.left: parent.left
                                anchors.leftMargin: Tokens.spacingLg
                                anchors.verticalCenter: parent.verticalCenter
                                width: Tokens.dp(12)
                                height: width
                                radius: width / 2
                                color: Platform.networkOnline ? Tokens.success : Tokens.warning
                            }
                            Column {
                                anchors.left: netDot.right
                                anchors.leftMargin: Tokens.spacingMd
                                anchors.right: parent.right
                                anchors.rightMargin: Tokens.spacingMd
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Tokens.dp(2)

                                Text {
                                    text: Platform.networkOnline
                                          ? Lang.t("setup_net_online",
                                                   Platform.networkIp !== ""
                                                   ? Platform.networkIp : Platform.networkInterface)
                                          : Lang.t("setup_net_offline")
                                    color: Tokens.textPrimary
                                    font.pixelSize: Tokens.fontBody
                                    font.bold: true
                                }
                                Text {
                                    text: Platform.networkOnline ? Lang.t("setup_net_hint_ok")
                                                                 : Lang.t("setup_net_hint")
                                    color: Tokens.textSecondary
                                    font.pixelSize: Tokens.fontCaption
                                    elide: Text.ElideRight
                                    width: parent.width
                                }
                            }
                        }

                        Item { width: 1; height: Tokens.dp(4) }

                        // 安卓支持开关
                        Rectangle {
                            width: viewport.width - Tokens.spacingXl * 2
                            height: Tokens.dp(78)
                            radius: Tokens.radiusMd
                            color: Tokens.surfaceAlt
                            border.width: 1
                            border.color: Tokens.border

                            // 顶部发丝高光
                            Rectangle {
                                anchors.top: parent.top
                                anchors.topMargin: 1
                                anchors.horizontalCenter: parent.horizontalCenter
                                width: parent.width * 0.5
                                height: 1
                                radius: 1
                                color: Tokens.hairline
                            }

                            Column {
                                anchors.left: parent.left
                                anchors.leftMargin: Tokens.spacingLg
                                anchors.right: androidSwitch.left
                                anchors.rightMargin: Tokens.spacingMd
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: Tokens.dp(2)

                                Text {
                                    text: Lang.t("setup_android")
                                    color: Tokens.textPrimary
                                    font.pixelSize: Tokens.fontBody
                                    font.bold: true
                                }
                                Text {
                                    text: Lang.t("setup_android_hint")
                                    color: Tokens.textSecondary
                                    font.pixelSize: Tokens.fontCaption
                                    width: parent.width
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                }
                            }

                            Toggle {
                                id: androidSwitch
                                objectName: "setup:android"
                                anchors.right: parent.right
                                anchors.rightMargin: Tokens.spacingLg
                                anchors.verticalCenter: parent.verticalCenter
                                checked: Settings.androidAutostart
                                onToggled: (v) => Settings.setAndroidAutostart(v)
                            }
                        }
                    }
                }

                // ── ③ 外观 ────────────────────────────────
                Item {
                    width: viewport.width
                    height: viewport.height

                    Column {
                        anchors.fill: parent
                        anchors.leftMargin: Tokens.spacingXl
                        anchors.rightMargin: Tokens.spacingXl
                        anchors.topMargin: Tokens.spacingLg
                        spacing: Tokens.spacingMd

                        Text {
                            text: Lang.t("setup_look_title")
                            color: Tokens.textPrimary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontTitle
                            font.bold: true
                        }
                        Text {
                            text: Lang.t("setup_look_sub")
                            color: Tokens.textSecondary
                            font.pixelSize: Tokens.fontBody
                        }

                        Text {
                            text: Lang.t("theme_mode")
                            color: Tokens.textMuted
                            font.pixelSize: Tokens.fontCaption
                        }
                        Segmented {
                            objectName: "setup:theme"
                            width: Tokens.dp(300)
                            height: Tokens.dp(44)
                            options: [ { key: "dark", text: Lang.t("dark") },
                                       { key: "light", text: Lang.t("light") } ]
                            current: Settings.dark ? "dark" : "light"
                            onSelected: (k) => Settings.setDark(k === "dark")
                        }

                        Text {
                            text: Lang.t("wallpaper")
                            color: Tokens.textMuted
                            font.pixelSize: Tokens.fontCaption
                        }
                        Row {
                            spacing: Tokens.spacingMd

                            Repeater {
                                model: Settings.wallpapers

                                delegate: Rectangle {
                                    required property var modelData
                                    objectName: "setup:wallpaper:" + modelData.id
                                    width: Tokens.dp(104)
                                    height: Tokens.dp(68)
                                    radius: Tokens.radiusSm
                                    border.width: Settings.wallpaper === modelData.id ? 2 : 1
                                    border.color: Settings.wallpaper === modelData.id
                                                  ? Tokens.accent : Tokens.border
                                    gradient: Gradient {
                                        GradientStop { position: 0.0; color: modelData.top }
                                        GradientStop { position: 1.0; color: modelData.bottom }
                                    }

                                    Text {
                                        anchors.left: parent.left
                                        anchors.bottom: parent.bottom
                                        anchors.margins: Tokens.spacingSm
                                        text: Lang.t(modelData.key)
                                        color: "#FFFFFF"
                                        font.pixelSize: Tokens.dp(11)
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: Settings.setWallpaper(modelData.id)
                                    }
                                }
                            }
                        }

                        Text {
                            text: Lang.t("accent_color")
                            color: Tokens.textMuted
                            font.pixelSize: Tokens.fontCaption
                        }
                        Row {
                            height: Tokens.dp(30)
                            spacing: Tokens.spacingSm

                            Repeater {
                                // 12 个等距色相的预览色标（取自氛围灯色条）
                                model: 12

                                delegate: Rectangle {
                                    required property int index
                                    readonly property int accentIdx:
                                        Math.round(index * (Tokens.accentCount - 1) / 11)
                                    objectName: "setup:accent:" + index
                                    width: Tokens.dp(30)
                                    height: Tokens.dp(30)
                                    radius: Tokens.dp(15)
                                    color: Tokens.accentPalette[accentIdx]
                                    border.width: Settings.accentIndex === accentIdx ? 2 : 1
                                    border.color: Settings.accentIndex === accentIdx
                                                  ? Tokens.textPrimary : Tokens.border
                                    opacity: Settings.accentAuto ? 0.35 : 1

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: Tokens.dp(8)
                                        height: Tokens.dp(8)
                                        radius: Tokens.dp(4)
                                        color: Tokens.textPrimary
                                        visible: Settings.accentIndex === parent.accentIdx
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        enabled: !Settings.accentAuto
                                        onClicked: Settings.setAccentIndex(parent.accentIdx)
                                    }
                                }
                            }
                        }
                        RowLayout {
                            height: Tokens.dp(44)
                            width: parent.width
                            spacing: Tokens.spacingMd

                            Column {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                spacing: 2

                                Text {
                                    text: Lang.t("accent_auto")
                                    color: Tokens.textPrimary
                                    font.pixelSize: Tokens.fontBody
                                    font.bold: true
                                }
                                Text {
                                    text: Lang.t("accent_auto_hint")
                                    color: Tokens.textSecondary
                                    font.pixelSize: Tokens.fontCaption
                                    width: parent.width
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                }
                            }

                            Toggle {
                                id: autoAccentSwitch
                                objectName: "setup:accentAuto"
                                Layout.alignment: Qt.AlignVCenter
                                checked: Settings.accentAuto
                                onToggled: (v) => Settings.setAccentAuto(v)
                            }
                        }
                    }
                }

                // ── ④ 安全防护 ────────────────────────────
                Item {
                    width: viewport.width
                    height: viewport.height

                    Column {
                        anchors.fill: parent
                        anchors.leftMargin: Tokens.spacingXl
                        anchors.rightMargin: Tokens.spacingXl
                        anchors.topMargin: Tokens.spacingLg
                        spacing: Tokens.spacingMd

                        Text {
                            text: Lang.t("security_setup_title")
                            color: Tokens.textPrimary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontTitle
                            font.bold: true
                        }
                        Text {
                            text: Lang.t("security_setup_sub")
                            color: Tokens.textSecondary
                            font.pixelSize: Tokens.fontBody
                            wrapMode: Text.WordWrap
                            width: viewport.width - Tokens.spacingXl * 2
                        }

                        Grid {
                            width: parent.width
                            columns: 2
                            spacing: Tokens.spacingMd
                            // 安全防护级别属于系统安全，不允许 Agent 的元素级 Intent 读取或改写
                            property bool agentHidden: true

                            Repeater {
                                model: Security.levelDefs

                                delegate: Rectangle {
                                    id: setupLevelCard

                                    required property var modelData
                                    readonly property bool selected:
                                        Settings.securityLevel === modelData.key

                                    objectName: "setup:security:" + modelData.key
                                    width: (parent.width - Tokens.spacingMd) / 2
                                    height: Tokens.dp(96)
                                    radius: Tokens.radiusMd
                                    color: selected ? Tokens.accentSoft : Tokens.surfaceAlt
                                    border.width: selected ? 2 : 1
                                    border.color: selected ? Tokens.accent : Tokens.border

                                    Column {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.margins: Tokens.spacingMd
                                        spacing: Tokens.dp(3)

                                        Row {
                                            spacing: Tokens.dp(6)

                                            Text {
                                                text: Lang.t("security_level_" + setupLevelCard.modelData.key)
                                                color: Tokens.textPrimary
                                                font.pixelSize: Tokens.fontBody
                                                font.bold: true
                                            }

                                            Rectangle {
                                                visible: setupLevelCard.modelData.requireSignature === true
                                                width: setupSigText.implicitWidth + Tokens.dp(12)
                                                height: Tokens.dp(18)
                                                radius: Tokens.dp(9)
                                                color: Tokens.accentSoft

                                                Text {
                                                    id: setupSigText
                                                    anchors.centerIn: parent
                                                    text: Lang.t("security_signature_required")
                                                    color: Tokens.accent
                                                    font.pixelSize: Tokens.dp(10)
                                                }
                                            }
                                        }

                                        Text {
                                            width: parent.width
                                            text: Lang.t("security_level_" + setupLevelCard.modelData.key + "_desc")
                                            color: Tokens.textSecondary
                                            font.pixelSize: Tokens.fontCaption
                                            wrapMode: Text.WordWrap
                                            maximumLineCount: 2
                                            elide: Text.ElideRight
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        // 向导里的选择已由用户当面确认；直接经安全门面下发，
                                        // 避免只改本地镜像导致真正的防护级别没有生效。
                                        onClicked: Security.setLevel(setupLevelCard.modelData.key, true)
                                    }
                                }
                            }
                        }

                        Text {
                            text: Lang.t("security_setup_note")
                            color: Tokens.textMuted
                            font.pixelSize: Tokens.fontCaption
                            wrapMode: Text.WordWrap
                            width: viewport.width - Tokens.spacingXl * 2
                        }
                        Text {
                            text: Lang.t("security_setup_hint")
                            color: Tokens.textMuted
                            font.pixelSize: Tokens.fontCaption
                            wrapMode: Text.WordWrap
                            width: viewport.width - Tokens.spacingXl * 2
                        }
                    }
                }

                // ── ⑤ 就绪 ────────────────────────────────
                Item {
                    width: viewport.width
                    height: viewport.height

                    Column {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.top: parent.top
                        anchors.topMargin: Tokens.dp(12)
                        width: viewport.width - Tokens.spacingXl * 2
                        spacing: Tokens.spacingMd

                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: Tokens.dp(64)
                            height: width
                            radius: width / 2
                            color: Qt.rgba(0.19, 0.82, 0.35, 0.18)

                            // 外圈成功色光环
                            Rectangle {
                                anchors.centerIn: parent
                                width: parent.width + Tokens.dp(12)
                                height: width
                                radius: width / 2
                                color: "transparent"
                                border.width: Tokens.dp(2)
                                border.color: Tokens.success
                                opacity: 0.35
                            }

                            Text {
                                anchors.centerIn: parent
                                text: "✓"
                                color: Tokens.success
                                font.pixelSize: Tokens.dp(30)
                                font.bold: true
                            }
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: Lang.t("setup_done_title")
                            color: Tokens.textPrimary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontTitle
                            font.bold: true
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: Lang.t("setup_done_sub")
                            color: Tokens.textSecondary
                            font.pixelSize: Tokens.fontBody
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            width: parent.width
                        }

                        Rectangle {
                            width: parent.width
                            height: Tokens.dp(182)
                            radius: Tokens.radiusMd
                            color: Tokens.surfaceAlt
                            border.width: 1
                            border.color: Tokens.border

                            Column {
                                anchors.fill: parent
                                anchors.margins: Tokens.spacingLg
                                spacing: Tokens.dp(10)

                                Repeater {
                                    model: [
                                        { k: "setup_language", v: root.languageName() },
                                        { k: "theme_mode", v: root.themeName() },
                                        { k: "wallpaper", v: root.wallpaperName() },
                                        { k: "setup_android", v: root.androidName() },
                                        { k: "security_level", v: root.securityName() }
                                    ]

                                    delegate: Item {
                                        required property var modelData
                                        width: parent.width
                                        height: Tokens.dp(22)

                                        Text {
                                            anchors.left: parent.left
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: Lang.t(modelData.k)
                                            color: Tokens.textSecondary
                                            font.pixelSize: Tokens.fontBody
                                        }
                                        Text {
                                            anchors.right: parent.right
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: modelData.v
                                            color: Tokens.textPrimary
                                            font.pixelSize: Tokens.fontBody
                                            font.bold: true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
