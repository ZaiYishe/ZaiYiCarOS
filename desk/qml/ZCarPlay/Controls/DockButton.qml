import QtQuick
import ZUI

/*!
    DockButton —— Dock 上的圆形图标按钮
    圆形底块带同色渐变（上亮下暗）、顶部发丝高光与主色辉光。
*/
Rectangle {
    id: root

    property string icon: "home"
    property color tint: Tokens.accent
    property int buttonSize: Tokens.dp(64)
    property int iconSize: Tokens.dp(28)

    signal clicked()

    implicitWidth: buttonSize
    implicitHeight: buttonSize
    radius: buttonSize / 2
    color: root.tint
    gradient: btnGrad
    scale: pressArea.pressed ? 0.92 : 1.0
    Behavior on scale { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }

    Gradient {
        id: btnGrad
        GradientStop { position: 0.0; color: Qt.lighter(root.tint, 1.22) }
        GradientStop { position: 1.0; color: Qt.darker(root.tint, 1.14) }
    }

    // 底部投影（左右内缩 + 底边下探，避免贴边暗轮廓）
    Rectangle {
        anchors.fill: parent
        anchors.bottomMargin: -Tokens.dp(4)
        anchors.leftMargin: Tokens.dp(3)
        anchors.rightMargin: Tokens.dp(3)
        radius: parent.radius
        color: Tokens.shadowHard
        z: -1
    }

    // 顶部发丝高光
    Rectangle {
        anchors.top: parent.top
        anchors.topMargin: 1.5
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width * 0.55
        height: 1
        radius: 1
        color: Tokens.hairline
    }

    Icon {
        anchors.centerIn: parent
        name: root.icon
        size: root.iconSize
        color: "#FFFFFF"
    }

    MouseArea {
        id: pressArea
        anchors.fill: parent
        onClicked: root.clicked()
    }
}
