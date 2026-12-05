import QtQuick
import ZUI
import ZCarPlay

/*!
    AppIcon —— 应用图标（CarPlay 风：圆角卡片 + 下方名称）

    有 icon 就画矢量图标，没有就用名称首字母做字母块。
*/
Item {
    id: root

    property var app: null
    property int tileSize: Theme.appTileSize

    signal clicked()

    // Agent 可读语义：应用名作为名称，objectName 作为跨版本稳定的选择器
    Accessible.role: Accessible.Button
    Accessible.name: root.app ? root.app.name : ""
    objectName: root.app && root.app.id ? "appTile:" + root.app.id : ""

    implicitWidth: tileSize
    implicitHeight: tileSize + Tokens.spacingSm + Tokens.dp(20)

    readonly property bool hasIcon: app && app.icon !== undefined && app.icon !== ""
    readonly property bool hasIconSource: app && app.iconSource !== undefined && app.iconSource !== ""

    Rectangle {
        id: tile
        width: root.tileSize
        height: root.tileSize
        radius: Tokens.dp(26)
        color: root.app && root.app.accent !== undefined ? root.app.accent : Tokens.surfaceAlt
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        scale: pressArea.pressed ? 0.92 : 1.0
        Behavior on scale { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }

        // 卡片投影（左右内缩 + 底边下探，避免贴边暗轮廓）
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(6)
            anchors.leftMargin: Tokens.dp(3)
            anchors.rightMargin: Tokens.dp(3)
            radius: parent.radius
            color: Tokens.shadowSoft
            z: -1
        }

        // 真实应用图标（比如从 APK 里解出来的）
        // ★ 必须内缩绘制：图片是方的，铺满圆角卡片会把四角重新填成直角，
        //   看上去就是"圆角外面套了一层完整矩形"的鬼影。缩进 10% 后
        //   方形四角落在圆角轮廓内部，不再越界。
        Image {
            anchors.fill: parent
            anchors.margins: Math.round(root.tileSize * 0.1)
            visible: root.hasIconSource
            source: root.hasIconSource ? "file://" + root.app.iconSource : ""
            sourceSize.width: root.tileSize
            sourceSize.height: root.tileSize
            fillMode: Image.PreserveAspectFit
            asynchronous: true
        }

        Icon {
            anchors.centerIn: parent
            visible: !root.hasIconSource && root.hasIcon
            name: root.hasIcon ? root.app.icon : ""
            size: Math.round(root.tileSize * 0.42)
            color: "#FFFFFF"
        }

        Text {
            anchors.centerIn: parent
            visible: !root.hasIconSource && !root.hasIcon
            text: root.app && root.app.name ? root.app.name.charAt(0) : ""
            color: "#FFFFFF"
            font.family: Tokens.fontDisplay
            font.pixelSize: Math.round(root.tileSize * 0.4)
            font.bold: true
        }

        // 顶部玻璃高光：贴着卡片内缘的渐隐白纱
        // ★ 必须填满整块并沿用同样的 radius：只画上半段的无圆角矩形，
        //   会在左右上角溢出圆角轮廓，渲染成一块完整的直角"残影"。
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            visible: !root.hasIconSource
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#26FFFFFF" }
                GradientStop { position: 0.45; color: "#00FFFFFF" }
                GradientStop { position: 1.0; color: "#00FFFFFF" }
            }
        }
    }

    Text {
        id: label
        anchors.top: tile.bottom
        anchors.topMargin: Tokens.spacingSm
        anchors.horizontalCenter: parent.horizontalCenter
        width: parent.width
        text: root.app ? root.app.name : ""
        color: Tokens.textPrimary
        font.family: Tokens.fontText
        font.pixelSize: Tokens.fontCaption
        horizontalAlignment: Text.AlignHCenter
        elide: Text.ElideRight
        style: Text.Outline
        styleColor: Tokens.shadowHard
    }

    MouseArea {
        id: pressArea
        anchors.fill: parent
        onClicked: root.clicked()
    }
}
