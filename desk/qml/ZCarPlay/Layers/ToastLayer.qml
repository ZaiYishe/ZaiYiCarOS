import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core

/*!
    ToastLayer —— 最上层提示条
*/
Item {
    id: root

    Rectangle {
        id: toast

        // 居中对齐内容区，底部留出间距：导航栏在下方时不会盖住提示条
        x: DisplayLayout.contentX + (DisplayLayout.contentWidth - width) / 2
        y: DisplayLayout.contentY + DisplayLayout.contentHeight - height - Theme.toastBottomMargin

        width: toastText.implicitWidth + Tokens.spacingLg * 2
        height: Theme.toastHeight
        radius: height / 2
        color: Tokens.surface
        border.width: 1
        border.color: Tokens.hairline

        // 玻璃质感叠层：半透明渐变铺在实底上
        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            radius: parent.radius - 1
            gradient: Gradient {
                GradientStop { position: 0.0; color: Tokens.glassTop }
                GradientStop { position: 1.0; color: Tokens.glassBottom }
            }
        }

        // 双层投影：大范围柔影 + 贴近硬影（左右内缩 + 底边下探，避免贴边暗轮廓）
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(8)
            anchors.leftMargin: Tokens.dp(2)
            anchors.rightMargin: Tokens.dp(2)
            radius: parent.radius
            color: Tokens.shadowSoft
            z: -1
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

        // 顶部发丝高光（玻璃上缘反光）
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1.5
            anchors.horizontalCenter: parent.horizontalCenter
            width: parent.width * 0.5
            height: 1
            radius: 1
            color: Tokens.hairline
        }

        opacity: Platform.toast !== "" ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: Tokens.durationBase } }

        transform: Translate { y: (1 - toast.opacity) * Tokens.dp(12) }

        Text {
            id: toastText
            anchors.centerIn: parent
            text: Platform.toast
            color: Tokens.textPrimary
            font.family: Tokens.fontText
            font.pixelSize: Tokens.fontBody
        }
    }
}
