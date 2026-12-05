import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Button —— 按钮

        Button { title: "确定"; onClicked: doSomething() }
        Button { title: "取消"; kind: "secondary" }
        Button { title: "了解更多"; kind: "ghost" }
        Button { title: "卸载"; kind: "danger" }

    kind：primary（强调）/ secondary（次级）/ ghost（无底）/ danger（危险）
    primary 采用极光青渐变 + 主色辉光，其余为纯色 / 玻璃底。
*/
Rectangle {
    id: root

    property string title: ""
    property string kind: "primary"
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    signal clicked()

    // Agent 可读语义：所有 Button 自动带角色与名称，应用无需逐个标注
    Accessible.role: Accessible.Button
    Accessible.name: root.title

    readonly property bool isPrimary: root.kind === "primary"

    implicitWidth: Math.max(Tokens.dp(88), label.implicitWidth + Tokens.spacingLg * 2)
    implicitHeight: Tokens.dp(46)
    radius: Tokens.radiusPill
    opacity: enabled ? 1 : 0.4
    color: {
        switch (root.kind) {
        case "secondary": return Tokens.surfaceAlt
        case "ghost": return "transparent"
        case "danger": return Tokens.danger
        default: return "transparent"
        }
    }
    // primary：横向渐变（青 → 蓝青），其余无渐变
    gradient: root.isPrimary ? primaryGrad : null
    border.width: root.kind === "secondary" ? 1 : 0
    border.color: Tokens.border

    Gradient {
        id: primaryGrad
        orientation: Gradient.Horizontal
        GradientStop { position: 0.0; color: Tokens.accentGradTop }
        GradientStop { position: 1.0; color: Tokens.accent2 }
    }

    // 主按钮辉光：藏在渐变底下一圈主色柔光
    Rectangle {
        visible: root.isPrimary && root.enabled
        anchors.fill: parent
        anchors.margins: -1
        anchors.topMargin: Tokens.dp(5)
        radius: root.radius
        color: Tokens.glow
        z: -1
    }

    // 顶部发丝高光（玻璃质感）
    Rectangle {
        visible: root.kind !== "ghost"
        anchors.top: parent.top
        anchors.topMargin: 1
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.max(0, parent.width - root.radius * 1.4)
        height: 1
        radius: 1
        color: Tokens.hairline
    }

    Text {
        id: label
        anchors.centerIn: parent
        text: root.title
        color: {
            switch (root.kind) {
            case "ghost": return Tokens.accent
            case "secondary": return Tokens.textPrimary
            default: return "#FFFFFF"
            }
        }
        font.family: Tokens.fontDisplay
        font.pixelSize: Tokens.fontBody
        font.bold: true
        // 大写字距感仅对拉丁文有意义，中文自然忽略
        font.letterSpacing: Tokens.dp(0.5)
    }

    MouseArea {
        id: pressArea
        anchors.fill: parent
        enabled: root.enabled
        onClicked: root.clicked()
    }

    scale: pressArea.pressed ? 0.95 : 1.0
    Behavior on scale { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }

    // 布局接管：按钮保持自然宽度，放在 VStack 里默认水平居中；
    // 想让它撑满或靠左，显式写 Layout.fillWidth / Layout.alignment 即可覆盖。
    Layout.alignment: parent !== null && parent.zuiVertical === true ? Qt.AlignHCenter : 0
}
