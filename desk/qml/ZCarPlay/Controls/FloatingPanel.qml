import QtQuick
import ZUI

/*!
    FloatingPanel —— Dock 浮窗容器（圆角 + 外阴影 + 细描边）

    业务内容直接作为子项写进来即可。
*/
Item {
    id: root

    default property alias content: contentArea.data

    // 双层外阴影：大范围柔影（左右内缩 + 底边下探，避免贴边暗轮廓）
    Rectangle {
        anchors.fill: body
        anchors.bottomMargin: -Tokens.dp(10)
        anchors.leftMargin: Tokens.dp(3)
        anchors.rightMargin: Tokens.dp(3)
        radius: Tokens.radiusLg
        color: Tokens.shadowSoft
    }

    // 双层外阴影：贴近硬影
    Rectangle {
        anchors.fill: body
        anchors.bottomMargin: -Tokens.dp(3)
        anchors.leftMargin: Tokens.dp(3)
        anchors.rightMargin: Tokens.dp(3)
        radius: Tokens.radiusLg
        color: Tokens.shadowHard
    }

    Rectangle {
        id: body
        anchors.fill: parent
        radius: Tokens.radiusLg
        color: Tokens.surface
        gradient: panelGrad
        border.width: 1
        border.color: Tokens.border

        Gradient {
            id: panelGrad
            orientation: Gradient.Vertical
            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surface, 1.35) }
            GradientStop { position: 1.0; color: Tokens.surface }
        }

        // 顶部发丝高光（玻璃上缘反光）
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1.5
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(0, parent.width - Tokens.radiusLg * 1.6)
            height: 1
            radius: 1
            color: Tokens.hairline
        }

        Item {
            id: contentArea
            anchors.fill: parent
        }
    }
}
