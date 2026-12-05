import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core

/*!
    KeyboardLayer —— 半屏屏幕键盘（中英文 / 拼音 26 键）

    · 只占内容区（Dock 右侧）下半屏，滑入滑出；Dock 仍可点（能随时按 Home 收键盘）。
    · 中文：全拼 + 候选词；英文：直接出字；还有数字/符号页。
    · 按键通过 Keyboard → Platform.sendKey → 合成器默认 seat 注入，
      所以无论焦点在 Linux 原生应用还是安卓窗口，都能打字。

    注意：这里**故意不用 QtQuick.Layouts**。键盘是一堆需要精确均分的行，
    用 Row + 手算宽度比 Layout + Repeater 更好预测（后者在这套 Qt 版本上
    出现过行高塌成 0、四行叠在一行的问题）。
*/
Item {
    id: root

    readonly property bool shown: Keyboard.visible
    readonly property real keyboardHeight: Math.max(Tokens.dp(240),
                                                    Math.round(DisplayLayout.contentHeight * 0.5))

    visible: slide > 0.001
    property real slide: shown ? 1 : 0
    Behavior on slide { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

    // 只覆盖内容区（不压 Dock），贴着内容区下沿。
    // ★ 使用方不要再给这个组件加 anchors.fill —— 会和这里的几何绑定冲突。
    x: DisplayLayout.contentX
    y: DisplayLayout.contentY + DisplayLayout.contentHeight - height
    width: DisplayLayout.contentWidth
    height: keyboardHeight

    transform: Translate { y: (1 - root.slide) * root.keyboardHeight }

    readonly property int gap: Tokens.dp(8)

    // ── 键位表 ───────────────────────────────────────────
    // a = 动作；不写 a 就是"输入自己的 label"
    readonly property var letterRows: [
        [
            { l: "q" }, { l: "w" }, { l: "e" }, { l: "r" }, { l: "t" },
            { l: "y" }, { l: "u" }, { l: "i" }, { l: "o" }, { l: "p" }
        ],
        [
            { l: "a" }, { l: "s" }, { l: "d" }, { l: "f" }, { l: "g" },
            { l: "h" }, { l: "j" }, { l: "k" }, { l: "l" }
        ],
        [
            { l: "⇧", k: "special", a: "shift", w: 1.5 },
            { l: "z" }, { l: "x" }, { l: "c" }, { l: "v" }, { l: "b" }, { l: "n" }, { l: "m" },
            { l: "⌫", k: "special", a: "backspace", w: 1.5 }
        ]
    ]

    readonly property var symbolRows: [
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'", "[", "]", "{", "}", "#"]
    ]

    // ── 动作分发 ─────────────────────────────────────────
    function runAction(action, label) {
        switch (action) {
        case "shift":
            Keyboard.shift = !Keyboard.shift
            return
        case "backspace":
            Keyboard.backspace()
            return
        case "space":
            Keyboard.space()
            return
        case "enter":
            Keyboard.enter()
            return
        case "lang":
            Keyboard.toggleLanguage()
            return
        case "symbols":
            Keyboard.symbols = true
            return
        case "letters":
            Keyboard.symbols = false
            return
        case "close":
            Keyboard.hide()
            return
        }
        // 普通字符
        if (label.length === 1) {
            var ch = (Keyboard.shift && Keyboard.language === "en") ? label.toUpperCase() : label
            Keyboard.typeChar(ch)
            Keyboard.shift = false
        }
    }

    // ── 背景 ─────────────────────────────────────────────
    Rectangle {
        anchors.fill: parent
        color: Tokens.surface
        border.width: 1
        border.color: Tokens.border

        // 玻璃质感叠层：顶缘略亮，向下渐隐
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: parent.radius
            gradient: Gradient {
                GradientStop { position: 0.0; color: Tokens.glassTop }
                GradientStop { position: 0.5; color: "transparent" }
            }
        }

        // 顶部发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 1
            color: Tokens.hairline
        }
    }

    // 键盘上沿投在内容区上的阴影（装饰，不拦截事件）
    Rectangle {
        anchors.bottom: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: Tokens.dp(26)
        gradient: Gradient {
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 1.0; color: Tokens.shadowSoft }
        }
    }

    // 拖动条：往下滑就收键盘
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: Tokens.spacingSm
        width: Tokens.dp(56)
        height: Tokens.dp(5)
        radius: height / 2
        color: Tokens.textMuted

        MouseArea {
            anchors.fill: parent
            anchors.margins: -Tokens.dp(10)
            property real startY: 0
            onPressed: (mouse) => startY = mouse.y
            onPositionChanged: (mouse) => {
                if (mouse.y - startY > Tokens.dp(30))
                    Keyboard.hide()
            }
        }
    }

    // ── 内容 ─────────────────────────────────────────────
    Column {
        id: content
        anchors.fill: parent
        anchors.margins: Tokens.spacingMd
        anchors.topMargin: Tokens.spacingLg
        spacing: root.gap

        // 顶栏：语言 / 拼音串 / 收起
        Row {
            id: topBar
            width: parent.width
            height: Tokens.dp(44)
            spacing: root.gap

            Button {
                width: Tokens.dp(96)
                height: parent.height
                title: Keyboard.language === "zh" ? Lang.t("kb_chinese")
                                                   : Lang.t("kb_english")
                kind: "secondary"
                onClicked: Keyboard.toggleLanguage()
            }

            Rectangle {
                id: display
                width: parent.width - Tokens.dp(96) - root.gap - parent.height - root.gap
                height: parent.height
                radius: Tokens.radiusSm
                color: Tokens.surfaceAlt
                border.width: 1
                border.color: Tokens.border

                // 顶部发丝高光
                Rectangle {
                    anchors.top: parent.top
                    anchors.topMargin: 1
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: parent.width * 0.6
                    height: 1
                    radius: 1
                    color: Tokens.hairline
                }

                Text {
                    anchors.fill: parent
                    anchors.leftMargin: Tokens.spacingMd
                    anchors.rightMargin: Tokens.spacingMd
                    verticalAlignment: Text.AlignVCenter
                    font.family: Tokens.fontText
                    text: Keyboard.composing
                          ? Keyboard.buffer
                          : (Keyboard.language === "zh" ? Lang.t("kb_hint_zh")
                                                         : Lang.t("kb_hint_en"))
                    color: Keyboard.composing ? Tokens.textPrimary : Tokens.textMuted
                    font.pixelSize: Tokens.fontBody
                    elide: Text.ElideRight
                }

                MouseArea {
                    anchors.fill: parent
                    enabled: Keyboard.composing
                    onClicked: Keyboard.commitRaw()      // 点一下把拼音原样上屏
                }
            }

            IconButton {
                width: parent.height
                height: parent.height
                buttonSize: parent.height
                iconSize: Tokens.dp(18)
                icon: "close"
                onClicked: Keyboard.hide()
            }
        }

        // 候选词
        Item {
            id: candidateArea
            width: parent.width
            height: Keyboard.composing ? Tokens.dp(52) : 0
            clip: true

            Row {
                anchors.fill: parent
                spacing: root.gap

                Repeater {
                    model: Keyboard.candidates

                    delegate: Rectangle {
                        required property var modelData
                        required property int index

                        width: Math.max(Tokens.dp(64), candText.implicitWidth + Tokens.spacingLg)
                        height: parent.height
                        radius: Tokens.radiusSm
                        color: index === 0 ? Tokens.accentSoft : Tokens.surfaceAlt
                        border.width: 1
                        border.color: index === 0 ? Tokens.accent : Tokens.border

                        // 首选候选：外圈主色辉光
                        Rectangle {
                            anchors.fill: parent
                            anchors.margins: -Tokens.dp(4)
                            radius: parent.radius + Tokens.dp(4)
                            color: Tokens.glowSoft
                            visible: index === 0
                            z: -1
                        }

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

                        Text {
                            id: candText
                            anchors.centerIn: parent
                            text: (index + 1) + " " + modelData.word
                            color: Tokens.textPrimary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontHeadline
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: Keyboard.choose(index)
                        }
                    }
                }
            }
        }

        // 字母页
        Column {
            id: letterPad
            width: parent.width
            height: content.height - topBar.height - candidateArea.height - content.spacing * 2
            spacing: root.gap
            visible: !Keyboard.symbols

            readonly property real rowHeight: (height - spacing * 3) / 4

            Repeater {
                model: root.letterRows

                delegate: RowKeys {
                    required property var modelData

                    width: letterPad.width
                    height: letterPad.rowHeight
                    keys: modelData
                }
            }

            // 底行：语言 / 符号 / 空格 / 回车
            RowKeys {
                width: letterPad.width
                height: letterPad.rowHeight
                keys: [
                    { l: Keyboard.language === "zh" ? "中/英" : "En/中", k: "special", a: "lang", w: 1.4 },
                    { l: "123", k: "special", a: "symbols", w: 1.2 },
                    { l: Lang.t("kb_space"), k: "letter", a: "space", w: 4 },
                    { l: Lang.t("kb_enter"), k: "accent", a: "enter", w: 1.6 }
                ]
            }
        }

        // 符号页
        Column {
            id: symbolPad
            width: parent.width
            height: content.height - topBar.height - candidateArea.height - content.spacing * 2
            spacing: root.gap
            visible: Keyboard.symbols

            readonly property real rowHeight: (height - spacing * 3) / 4

            Repeater {
                model: root.symbolRows

                delegate: RowKeys {
                    required property var modelData

                    width: symbolPad.width
                    height: symbolPad.rowHeight
                    keys: modelData.map(function (s) { return { l: s } })
                }
            }

            RowKeys {
                width: symbolPad.width
                height: symbolPad.rowHeight
                keys: [
                    { l: "ABC", k: "special", a: "letters", w: 1.5 },
                    { l: Lang.t("kb_space"), k: "letter", a: "space", w: 4 },
                    { l: "⌫", k: "special", a: "backspace", w: 1.4 },
                    { l: Lang.t("kb_enter"), k: "accent", a: "enter", w: 1.6 }
                ]
            }
        }
    }

    // ── 一行键：按权重均分整行宽度 ───────────────────────
    component RowKeys: Row {
        id: rowKeys

        property var keys: []
        spacing: root.gap

        readonly property real totalWeight: {
            var sum = 0
            for (var i = 0; i < keys.length; ++i)
                sum += (keys[i].w !== undefined ? keys[i].w : 1)
            return sum === 0 ? 1 : sum
        }

        Repeater {
            model: rowKeys.keys

            delegate: Rectangle {
                id: key

                required property var modelData
                required property int index

                readonly property string actionName: modelData.a !== undefined ? modelData.a : ""
                readonly property string labelText: {
                    if (actionName !== "")
                        return modelData.l
                    if (Keyboard.shift && Keyboard.language === "en")
                        return String(modelData.l).toUpperCase()
                    return modelData.l
                }

                width: (rowKeys.width - rowKeys.spacing * (rowKeys.keys.length - 1))
                       / rowKeys.totalWeight * (modelData.w !== undefined ? modelData.w : 1)
                height: rowKeys.height

                radius: Tokens.radiusSm
                color: modelData.k === "accent" ? Tokens.accent
                     : modelData.k === "special" ? Tokens.surfaceAlt
                     : Tokens.surface
                // 键帽渐变：上亮下暗
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.lighter(key.color, 1.16) }
                    GradientStop { position: 0.5; color: key.color }
                    GradientStop { position: 1.0; color: Qt.darker(key.color, 1.12) }
                }
                border.width: modelData.k === undefined ? 1 : 0
                border.color: Tokens.border
                scale: press.pressed ? 0.94 : 1.0
                Behavior on scale { NumberAnimation { duration: Tokens.durationFast } }

                // 底部硬影：键帽"浮"在键盘面上（左右内缩 + 底边下探，避免贴边暗轮廓）
                Rectangle {
                    anchors.fill: parent
                    anchors.bottomMargin: -Tokens.dp(3)
                    anchors.leftMargin: Tokens.dp(2)
                    anchors.rightMargin: Tokens.dp(2)
                    radius: parent.radius
                    color: Tokens.shadowHard
                    z: -1
                }

                // 顶部发丝高光
                Rectangle {
                    anchors.top: parent.top
                    anchors.topMargin: 1
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Math.max(0, parent.width - parent.radius * 1.2)
                    height: 1
                    radius: 1
                    color: Tokens.hairline
                }

                // 按下态辉光：键帽外圈亮起主色光环
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Tokens.dp(3)
                    radius: parent.radius + Tokens.dp(3)
                    color: "transparent"
                    border.width: Tokens.dp(2)
                    border.color: key.modelData.k === "accent" ? Tokens.glow : Tokens.glowSoft
                    opacity: press.pressed ? 1 : 0
                    Behavior on opacity { NumberAnimation { duration: Tokens.durationFast } }
                }

                Text {
                    anchors.centerIn: parent
                    text: key.labelText
                    color: key.modelData.k === "accent" ? "#FFFFFF" : Tokens.textPrimary
                    font.family: Tokens.fontDisplay
                    font.pixelSize: (key.modelData.k === undefined) ? Tokens.fontHeadline
                                                                   : Tokens.fontBody
                    font.bold: true
                }

                MouseArea {
                    id: press
                    anchors.fill: parent
                    onClicked: root.runAction(key.actionName, key.modelData.l)
                }
            }
        }
    }
}
