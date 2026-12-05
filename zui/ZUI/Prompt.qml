import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Prompt —— 系统级「提示」面板（右侧应用区自下而上滑入）

    结构固定：顶部图标 · 标题（加粗）· 富文本正文 · 扩展内容（图片 / 输入框…）· 底部操作栏。
    底部操作栏固定有「确定」；配了 jumpText 才显示「跳转」。

        Prompt {
            shown: true
            icon: "info"
            title: "更新完成"
            text: "新版本 <b>0.4.0</b> 已安装。"     // 支持富文本
            jumpText: "去设置"
            onConfirmed: ...
            onJumped: ...
            Picture { Layout.fillWidth: true; Layout.preferredHeight: 120 }   // 扩展内容
        }

    一般不必直接用，走全局单例即可：Prompts.show({ ... })（见 PromptLayer）。
*/
Rectangle {
    id: root

    // ── 数据 ─────────────────────────────────────────────
    property bool shown: true
    property string icon: ""
    property string iconSource: ""
    property color iconColor: Tokens.accent
    property string title: ""
    property string text: ""
    property string confirmText: "确定"
    property string confirmKind: "primary"      // primary / danger
    property string jumpText: ""                // 留空则「跳转」自动隐藏
    property string confirmObjectName: "promptConfirm"   // 供 Agent / 自动化定位
    property string jumpObjectName: "promptJump"

    // 默认属性 = 扩展内容（图片 / 输入框 / 任意表单元素，用 Layout.* 描述尺寸）
    default property alias content: extras.data

    signal confirmed()
    signal jumped()

    readonly property real pad: Tokens.spacingLg
    readonly property real actionsH: Tokens.dp(44)
    readonly property bool hasIcon: icon !== "" || iconSource !== ""
    property real maxHeight: 999999

    implicitWidth: Tokens.dp(460)
    implicitHeight: Math.min(pad * 2 + body.implicitHeight
                             + Tokens.spacingLg + actionsH, maxHeight)
    width: implicitWidth
    radius: Tokens.radiusLg
    gradient: Gradient {
        GradientStop { position: 0.0; color: Tokens.surfaceAlt }
        GradientStop { position: 0.18; color: Tokens.surface }
        GradientStop { position: 1.0; color: Tokens.surface }
    }
    border.width: 1
    border.color: Tokens.border
    clip: true

    // ── 自下而上滑入 / 滑出 ──────────────────────────────
    opacity: shown ? 1 : 0
    visible: opacity > 0.01
    transform: Translate {
        y: root.shown ? 0 : Tokens.dp(32)
        Behavior on y { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }
    }
    Behavior on opacity { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

    // ── 滚动区：图标 / 标题 / 正文 / 扩展内容 ─────────────
    Flickable {
        id: scroll
        x: root.pad
        y: root.pad
        width: root.width - root.pad * 2
        height: root.height - root.pad * 2 - Tokens.spacingLg - root.actionsH
        contentWidth: width
        contentHeight: body.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        VStack {
            id: body
            width: scroll.width
            spacing: Tokens.spacingMd

            // ① 顶部图标
            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: root.hasIcon ? Tokens.dp(60) : 0
                visible: root.hasIcon

                Rectangle {
                    anchors.centerIn: parent
                    width: Tokens.dp(60)
                    height: width
                    radius: width / 2
                    color: Tokens.accentSoft
                    border.width: 1
                    border.color: Tokens.glowSoft

                    // 外圈辉光
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: -Tokens.dp(6)
                        radius: width / 2
                        color: Tokens.glowSoft
                        z: -1
                    }

                    Icon {
                        anchors.centerIn: parent
                        visible: root.iconSource === ""
                        name: root.icon
                        size: Tokens.dp(30)
                        color: root.iconColor
                    }
                    Picture {
                        anchors.centerIn: parent
                        visible: root.iconSource !== ""
                        source: root.iconSource
                        width: Tokens.dp(34)
                        height: width
                        fillMode: Image.PreserveAspectFit
                    }
                }
            }

            // ② 标题（黑体加粗）
            Text {
                Layout.fillWidth: true
                visible: root.title !== ""
                text: root.title
                color: Tokens.textPrimary
                font.pixelSize: Tokens.fontHeadline
                font.bold: true
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }

            // ③ 富文本正文
            Text {
                Layout.fillWidth: true
                visible: root.text !== ""
                text: root.text
                textFormat: Text.RichText
                color: Tokens.textSecondary
                font.pixelSize: Tokens.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }

            // ④ 扩展内容（图片 / 输入框 / 任意表单元素）
            VStack {
                id: extras
                Layout.fillWidth: true
                spacing: Tokens.spacingMd
            }
        }
    }

    // ── 底部操作栏：固定「确定」+ 可选「跳转」─────────────
    Row {
        id: actions
        x: root.pad
        y: root.height - root.pad - height
        width: root.width - root.pad * 2
        height: root.actionsH
        layoutDirection: Qt.RightToLeft
        spacing: Tokens.spacingSm

        Button {
            objectName: root.confirmObjectName
            title: root.confirmText
            kind: root.confirmKind
            anchors.verticalCenter: parent.verticalCenter
            onClicked: root.confirmed()
        }
        Button {
            objectName: root.jumpObjectName
            visible: root.jumpText !== ""
            title: root.jumpText
            kind: "ghost"
            anchors.verticalCenter: parent.verticalCenter
            onClicked: root.jumped()
        }
    }
}
