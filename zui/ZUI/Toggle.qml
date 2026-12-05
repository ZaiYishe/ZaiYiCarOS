import QtQuick
import ZUI

/*!
    Toggle —— 开关
        Toggle { checked: true; onToggled: (v) => ... }
    开启态为极光青渐变轨道，旋钮带柔影。

    绘制约定：开启态的轨道 / 旋钮都用「纯色打底 + 独立渐变叠加层」。
    不要改回「color: transparent + gradient」—— 车机实机上该写法会让轨道
    整块不绘制，开启态只剩一个悬空的白点。
*/
Rectangle {
    id: root

    property bool checked: false
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    signal toggled(bool value)

    // Agent 可读语义：状态放在描述里，checked 属性本身也会被采集
    Accessible.role: Accessible.CheckBox
    Accessible.name: "Toggle"
    Accessible.description: root.checked ? "on" : "off"

    implicitWidth: Tokens.dp(56)
    implicitHeight: Tokens.dp(34)
    radius: height / 2
    // 开启态底色：始终可见的纯色主色打底，渐变只是叠加（见 trackFill）
    color: root.checked ? Tokens.accent : Tokens.surfaceAlt
    border.width: 1
    border.color: root.checked ? "transparent" : Tokens.border
    Behavior on color { ColorAnimation { duration: Tokens.durationFast } }

    Gradient {
        id: trackGrad
        orientation: Gradient.Horizontal
        GradientStop { position: 0.0; color: Tokens.accentGradBottom }
        GradientStop { position: 1.0; color: Tokens.accent2 }
    }

    // 开启态渐变层：叠在纯色底之上
    Rectangle {
        id: trackFill
        anchors.fill: parent
        radius: root.radius
        gradient: trackGrad
        opacity: root.checked ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Tokens.durationFast } }
    }

    // 关闭态内凹阴影感：顶部一条暗线
    Rectangle {
        visible: !root.checked
        anchors.top: parent.top
        anchors.topMargin: 1
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width - root.radius * 1.6
        height: 1
        color: Tokens.shadowHard
    }

    // 旋钮投影：必须是旋钮的**兄弟层**。
    // 写成旋钮内部的 z: -1 子项会被旋钮自身的不透明底色整块盖住，等于不渲染。
    Rectangle {
        anchors.fill: knob
        anchors.margins: -Tokens.dp(1)
        anchors.topMargin: 0
        radius: height / 2
        color: Tokens.shadowHard
    }

    Rectangle {
        id: knob
        width: parent.height - Tokens.dp(6)
        height: width
        radius: width / 2
        y: Tokens.dp(3)
        x: root.checked ? parent.width - width - Tokens.dp(3) : Tokens.dp(3)
        color: "#FFFFFF"
        Behavior on x { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

        Gradient {
            id: knobGrad
            GradientStop { position: 0.0; color: "#FFFFFF" }
            GradientStop { position: 1.0; color: "#DDE5EA" }
        }

        // 旋钮表面渐变（装饰性，渐变不可用时仍是纯白圆）
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            gradient: knobGrad
        }
    }

    MouseArea {
        anchors.fill: parent
        enabled: root.enabled
        onClicked: {
            root.checked = !root.checked
            root.toggled(root.checked)
        }
    }
}
