import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    ListRow —— 列表行（设置项那种）

        ListRow {
            icon: "globe"; iconBg: Tokens.accent
            title: "语言"; value: "中文"
            onClicked: ...
        }
*/
Item {
    id: root

    property string icon: ""
    property color iconBg: Tokens.accent
    property string title: ""
    property string value: ""
    property bool showChevron: true
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    signal clicked()

    // Agent 可读语义：标题是名称，当前值是描述
    Accessible.role: Accessible.ListItem
    Accessible.name: root.title
    Accessible.description: root.value

    implicitHeight: Tokens.dp(54)
    implicitWidth: Tokens.dp(240)

    // 按下反馈：整行轻亮
    Rectangle {
        anchors.fill: parent
        anchors.margins: Tokens.spacingXs
        radius: Tokens.radiusMd
        color: Tokens.material
        opacity: pressArea.pressed ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Tokens.durationFast } }
    }

    Rectangle {
        id: iconBox
        visible: root.icon !== ""
        width: Tokens.dp(32)
        height: Tokens.dp(32)
        radius: Tokens.dp(10)
        color: root.iconBg
        gradient: iconGrad
        anchors.left: parent.left
        anchors.leftMargin: Tokens.spacingMd
        anchors.verticalCenter: parent.verticalCenter

        // 图标底块：上亮下深的同色渐变 + 底部投影
        Gradient {
            id: iconGrad
            GradientStop { position: 0.0; color: Qt.lighter(root.iconBg, 1.18) }
            GradientStop { position: 1.0; color: Qt.darker(root.iconBg, 1.12) }
        }

        Rectangle {
            anchors.fill: parent
            anchors.topMargin: Tokens.dp(3)
            radius: parent.radius
            color: Tokens.shadowHard
            z: -1
        }

        Icon {
            anchors.centerIn: parent
            name: root.icon
            size: Tokens.dp(18)
            color: "#FFFFFF"
        }
    }

    Text {
        id: titleText
        anchors.left: root.icon !== "" ? iconBox.right : parent.left
        anchors.leftMargin: Tokens.spacingMd
        anchors.right: valueText.left
        anchors.rightMargin: Tokens.spacingSm
        anchors.verticalCenter: parent.verticalCenter
        text: root.title
        color: Tokens.textPrimary
        font.family: Tokens.fontText
        font.pixelSize: Tokens.fontBody
        elide: Text.ElideRight
    }

    Icon {
        id: chev
        visible: root.showChevron
        anchors.right: parent.right
        anchors.rightMargin: Tokens.spacingMd
        anchors.verticalCenter: parent.verticalCenter
        name: "chevron"
        size: Tokens.dp(16)
        color: Tokens.textMuted
    }

    Text {
        id: valueText
        anchors.right: root.showChevron ? chev.left : parent.right
        anchors.rightMargin: Tokens.spacingSm
        anchors.verticalCenter: parent.verticalCenter
        text: root.value
        color: Tokens.textSecondary
        font.pixelSize: Tokens.fontBody
    }

    MouseArea {
        id: pressArea
        anchors.fill: parent
        enabled: root.enabled
        onClicked: root.clicked()
    }

    // 布局接管：放在 VStack 里默认横向撑满，显式写 Layout.fillWidth 即可覆盖
    Layout.fillWidth: parent !== null && parent.zuiVertical === true
}
