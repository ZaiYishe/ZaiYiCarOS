import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Controls

/*!
    SplitPicker —— 分屏时的「半屏主页」

    分屏后右半屏还没选应用时出现：列出一批允许半屏的应用，
    点一个就把它放进右半屏（DesktopState.openInSplit）。

    · 声明 half: false 的应用不会出现在这里（由候选列表过滤）
    · 与左半屏不能并存的组合也不会出现（例如两个安卓应用）
    · 用 Flickable + Grid + Repeater 而不是 GridView：
      候选数量很少、也不需要复用，避免模型刷新时残留旧项
*/
Item {
    id: root

    objectName: "splitPicker"

    readonly property var apps: DesktopState.splitCandidates()
    readonly property int columns: 3
    readonly property int padding: Tokens.dp(18)
    readonly property int gap: Tokens.dp(10)
    readonly property int cellSize: Math.min(Tokens.dp(96),
                                             (width - padding * 2 - gap * (columns - 1)) / columns)

    // 入场：淡入 + 轻微上浮
    property real appear: 0
    opacity: appear
    transform: Translate { y: (1 - root.appear) * Tokens.dp(14) }
    Component.onCompleted: appear = 1
    Behavior on appear { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

    function openApp(app) {
        DesktopState.openInSplit(app)
    }

    // 兜底输入层：选择页占住的整块区域都必须吃掉点击。
    // 玻璃面板本身不响应输入，标题、图标之间的空隙、翻页空白处如果没有
    // 这一层，按下去会一路漏到下层（主屏网格 / 底层窗口）。
    // 放在最前面（最底层），只负责"吞掉"，不影响上面的 Flickable 和图标点击。
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onPressed: (mouse) => mouse.accepted = true
        onWheel: (wheel) => wheel.accepted = true
    }

    Rectangle {
        anchors.fill: parent
        radius: Tokens.radiusLg
        color: Tokens.material
        border.width: 1
        border.color: Tokens.hairline

        gradient: Gradient {
            orientation: Gradient.Vertical
            GradientStop { position: 0.0; color: Tokens.glassTop }
            GradientStop { position: 1.0; color: Tokens.glassBottom }
        }

        Column {
            id: header
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: root.padding
            anchors.rightMargin: root.padding
            anchors.topMargin: root.padding
            spacing: Tokens.dp(4)

            Text {
                width: parent.width
                text: Lang.t("split_pick_title")
                color: Tokens.textPrimary
                font.family: Tokens.fontDisplay
                font.pixelSize: Tokens.fontHeadline
                font.weight: Font.DemiBold
                elide: Text.ElideRight
            }

            Text {
                width: parent.width
                text: Lang.t("split_pick_hint")
                color: Tokens.textSecondary
                font.family: Tokens.fontText
                font.pixelSize: Tokens.fontCaption
                wrapMode: Text.WordWrap
            }
        }

        Flickable {
            id: flick
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: header.bottom
            anchors.bottom: parent.bottom
            anchors.leftMargin: root.padding
            anchors.rightMargin: root.padding
            anchors.topMargin: Tokens.dp(14)
            anchors.bottomMargin: root.padding
            clip: true
            contentWidth: width
            contentHeight: grid.height
            boundsBehavior: Flickable.StopAtBounds

            Grid {
                id: grid
                width: flick.width
                columns: root.columns
                columnSpacing: root.gap
                rowSpacing: root.gap

                Repeater {
                    model: root.apps

                    delegate: AppIcon {
                        required property var modelData
                        tileSize: root.cellSize
                        app: modelData
                        onClicked: root.openApp(modelData)
                    }
                }
            }
        }

        // 没有可选应用：说明清楚，而不是留一片空白
        Text {
            anchors.centerIn: parent
            visible: root.apps.length === 0
            text: Lang.t("split_pick_empty")
            color: Tokens.textMuted
            font.family: Tokens.fontText
            font.pixelSize: Tokens.fontBody
        }
    }
}
