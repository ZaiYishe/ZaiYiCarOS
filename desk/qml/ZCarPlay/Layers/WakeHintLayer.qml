import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    WakeHintLayer —— 语音唤醒反馈

    检测到唤醒词时，从屏幕底部弹出一个小的提示方框，短暂显示后自动收起。
    只做"看见了"这一件事，不承载任何后续交互（对话 / 指令入口都在别处）。
*/
Item {
    id: root

    property bool shown: false

    // 常驻加载 Zinnia 单例：注册 zinnia.ask Intent，Agent 随时可把话交给它
    property var zinnia: Zinnia

    Timer {
        id: hideTimer
        interval: 2600
        onTriggered: root.shown = false
    }

    Connections {
        target: Platform
        function onWakeWordDetected(probability) {
            root.shown = true
            hideTimer.restart()
            // Zinnia 的思考由本机千问负责：唤醒时先把 fast 模型拉进内存
            Zinnia.prewarm()
        }
    }

    Rectangle {
        id: card
        objectName: "wakeHint"

        // 居中对齐内容区，避免与底部导航栏重叠
        x: DisplayLayout.contentX + (DisplayLayout.contentWidth - width) / 2
        y: DisplayLayout.contentY + DisplayLayout.contentHeight - height - Tokens.dp(112)
        width: hintRow.implicitWidth + Tokens.spacingLg * 2
        height: Tokens.dp(48)
        radius: height / 2
        color: Tokens.surface
        border.width: 1
        border.color: Tokens.accent

        // 玻璃质感叠层
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: parent.radius - 1
            gradient: Gradient {
                GradientStop { position: 0.0; color: Tokens.glassTop }
                GradientStop { position: 1.0; color: Tokens.glassBottom }
            }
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

        // 背后主色柔光晕 + 贴近硬影
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Tokens.dp(10)
            radius: height / 2
            color: Tokens.glowSoft
            z: -1
        }
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(6)
            anchors.leftMargin: Tokens.dp(3)
            anchors.rightMargin: Tokens.dp(3)
            radius: parent.radius
            color: Tokens.shadowHard
            z: -2
        }

        // 呼吸辉光环：显示期间主色光圈缓慢明灭
        Rectangle {
            anchors.fill: parent
            anchors.margins: -Tokens.dp(3)
            radius: height / 2
            color: "transparent"
            border.width: Tokens.dp(2)
            border.color: Tokens.glow
            visible: root.shown
            SequentialAnimation on opacity {
                running: root.shown
                loops: Animation.Infinite
                NumberAnimation { from: 0.35; to: 1.0; duration: Tokens.durationSlow; easing.type: Easing.InOutSine }
                NumberAnimation { from: 1.0; to: 0.35; duration: Tokens.durationSlow; easing.type: Easing.InOutSine }
            }
        }

        opacity: root.shown ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: Tokens.durationBase } }
        // 从底部向上滑入（与透明度一起完成弹出）
        transform: Translate { y: (1 - card.opacity) * Tokens.dp(28) }

        RowLayout {
            id: hintRow
            anchors.centerIn: parent
            spacing: Tokens.spacingSm

            Icon {
                Layout.alignment: Qt.AlignVCenter
                name: "media"
                size: Tokens.dp(20)
                color: Tokens.accent
            }
            Text {
                Layout.alignment: Qt.AlignVCenter
                text: Lang.t("wake_detected")
                color: Tokens.textPrimary
                font.family: Tokens.fontDisplay
                font.pixelSize: Tokens.fontBody
                font.bold: true
            }
        }
    }
}
