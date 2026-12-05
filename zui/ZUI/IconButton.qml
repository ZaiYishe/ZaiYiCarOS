import QtQuick
import ZUI

/*!
    IconButton —— 圆形图标按钮
        IconButton { icon: "gear"; onClicked: ... }
*/
Rectangle {
    id: root

    property string icon: "gear"
    property color iconColor: Tokens.textPrimary
    // 默认尺寸按设计像素给，内部随 uiScale 缩放；
    // 调用方若要改尺寸，也请用 Tokens.dp(...) 表达设计像素。
    property int buttonSize: Tokens.dp(40)
    property int iconSize: Tokens.dp(20)
    property bool filled: false
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    signal clicked()

    // Agent 可读语义：名称用图标名，配合 objectName 可作为稳定的点击目标
    Accessible.role: Accessible.Button
    Accessible.name: root.icon

    implicitWidth: buttonSize
    implicitHeight: buttonSize
    radius: buttonSize / 2
    color: root.filled ? Tokens.accentSoft
                       : (pressArea.containsMouse ? Tokens.material : "transparent")
    border.width: root.filled ? 1 : 0
    border.color: Tokens.glowSoft
    Behavior on color { ColorAnimation { duration: Tokens.durationFast } }

    Icon {
        anchors.centerIn: parent
        name: root.icon
        size: root.iconSize
        color: root.iconColor
    }

    MouseArea {
        id: pressArea
        anchors.fill: parent
        hoverEnabled: true
        enabled: root.enabled
        onClicked: root.clicked()
    }
}
