import QtQuick
import ZUI

/*!
    AssistiveKey —— 辅助触控方向菜单里的圆形按键

    只负责外观与点击；动作由使用方连接 activated()。
*/
Rectangle {
    id: root

    property string icon: "chevron"
    property real iconRotation: 0
    property color tint: Tokens.surfaceAlt
    property color fg: Tokens.textPrimary
    property int diameter: Tokens.dp(46)

    signal activated()

    width: diameter
    height: diameter
    radius: diameter / 2
    color: tint
    border.width: 1
    border.color: Tokens.border
    scale: pressArea.pressed ? 0.88 : 1.0
    Behavior on scale { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }

    Icon {
        anchors.centerIn: parent
        name: root.icon
        rotation: root.iconRotation
        size: Math.round(root.diameter * 0.44)
        color: root.fg
    }

    MouseArea {
        id: pressArea
        anchors.fill: parent
        onClicked: root.activated()
    }
}
