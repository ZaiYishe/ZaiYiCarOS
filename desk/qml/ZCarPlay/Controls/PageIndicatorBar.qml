import QtQuick
import ZUI

/*!
    PageIndicatorBar —— 页码指示器（iOS 风：胶囊轨道 + 当前页高亮）
*/
Item {
    id: root

    property int count: 1
    property int currentIndex: 0

    readonly property real segment: width / Math.max(1, count)

    implicitWidth: Tokens.dp(208)
    implicitHeight: Tokens.dp(8)

    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: Tokens.surfaceAlt
        opacity: 0.9
        border.width: 1
        border.color: Tokens.border

        // 顶部发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(0, parent.width - parent.radius * 2)
            height: 1
            radius: 1
            color: Tokens.hairline
        }
    }

    Rectangle {
        y: 0
        width: root.segment
        height: parent.height
        radius: height / 2
        color: Tokens.accent
        gradient: hlGrad
        x: root.segment * root.currentIndex
        Behavior on x { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

        // 当前页：极光青→长春花蓝横向渐变
        Gradient {
            id: hlGrad
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Tokens.accentGradTop }
            GradientStop { position: 1.0; color: Tokens.accent2 }
        }

        // 主色辉光
        Rectangle {
            anchors.fill: parent
            anchors.margins: -1
            radius: parent.radius + 1
            color: Tokens.glow
            z: -1
        }

        // 顶部发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(0, parent.width - parent.radius * 2)
            height: 1
            radius: 1
            color: Tokens.hairline
        }
    }
}
