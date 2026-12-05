import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    ProgressBar —— 进度条
        ProgressBar { value: 0.42 }
*/
Rectangle {
    id: root

    property real value: 0
    property color tint: Tokens.accent
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    implicitHeight: Tokens.dp(7)
    radius: height / 2
    color: Tokens.surfaceAlt
    border.width: 1
    border.color: Tokens.border

    // 布局接管：放在 VStack 里默认横向撑满，显式写 Layout.fillWidth 即可覆盖
    Layout.fillWidth: parent !== null && parent.zuiVertical === true

    Rectangle {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: parent.width * Math.max(0, Math.min(1, root.value))
        radius: parent.radius
        color: "transparent"
        gradient: fillGrad
        Behavior on width { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

        Gradient {
            id: fillGrad
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Qt.darker(root.tint, 1.15) }
            GradientStop { position: 1.0; color: Qt.lighter(root.tint, 1.15) }
        }

        // 头部亮点：进度末端的小辉光
        Rectangle {
            visible: root.value > 0.02
            anchors.right: parent.right
            anchors.rightMargin: Tokens.dp(1)
            anchors.verticalCenter: parent.verticalCenter
            width: parent.height + Tokens.dp(4)
            height: width
            radius: width / 2
            color: Tokens.glowSoft
        }
    }
}
