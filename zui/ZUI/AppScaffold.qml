import QtQuick
import ZUI

/*!
    AppScaffold —— 内置应用外壳：顶栏 + 内容区

        AppScaffold {
            title: Lang.t("settings")
            VStack {
                anchors.fill: parent        // 内容项自行铺满 body
            }
        }

    · body 是普通 Item（顶栏下方），内容项一律自己定位：
      整页内容用 anchors.fill: parent，多块内容各自写 anchors 上下相接。
      外壳不做任何自动铺满 —— QML 里读不到子项的 anchors，猜出来的接管
      会盖住后面声明的兄弟项（提示 / 文件两个应用曾因此错位）。
*/
Rectangle {
    id: root

    property string title: ""
    property bool showBack: false

    signal back()

    default property alias content: body.data
    color: Tokens.background

    Item {
        id: header
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Tokens.dp(64)

        // 顶栏：玻璃渐变 + 底部发丝线
        Rectangle {
            anchors.fill: parent
            gradient: Gradient {
                GradientStop { position: 0.0; color: Tokens.glassTop }
                GradientStop { position: 1.0; color: Tokens.surface }
            }
        }

        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: Tokens.separator
        }

        IconButton {
            visible: root.showBack
            anchors.left: parent.left
            anchors.leftMargin: Tokens.spacingSm
            anchors.verticalCenter: parent.verticalCenter
            icon: "chevron"
            rotation: 180
            onClicked: root.back()
        }

        Text {
            anchors.centerIn: parent
            text: root.title
            color: Tokens.textPrimary
            font.family: Tokens.fontDisplay
            font.pixelSize: Tokens.fontHeadline
            font.bold: true
            font.letterSpacing: Tokens.dp(0.6)
        }
    }

    Item {
        id: body
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
    }
}
