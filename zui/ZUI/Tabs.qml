import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Tabs —— APP 内栏切换（车机风格的大触控标签栏）

        Tabs {
            model: [ { key: "basic", text: "基础", icon: "gear" },
                     { key: "apps",  text: "应用", icon: "store" } ]
            current: "basic"
            onSelected: (key) => page = key
        }

    · 触控友好：每个标签有最小宽度、整块可点、选中态加粗 + 强调色
    · 标签很多时横向可滑动，切到当前标签会自动滚进可视区
    · variant："underline"（下划线，默认）/ "pill"（药丸底）
*/
Item {
    id: root

    property var model: []
    property string current: ""
    property bool showIcon: false
    property string variant: "underline"    // underline / pill
    property var hiddenKeys: []             // 对 Agent 隐去的标签 key（见 AgentBridge 隐去机制）
    property real minTabWidth: Tokens.dp(104)
    property real tabHeight: Tokens.dp(56)
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    signal selected(string key)

    implicitHeight: tabHeight
    implicitWidth: Tokens.dp(360)

    // 布局接管：放在 VStack 里默认横跨整行，显式写 Layout.fillWidth 即可覆盖
    Layout.fillWidth: parent !== null && parent.zuiVertical === true

    // 当前选中的标签项（给指示器定位用）
    readonly property Item activeTab: {
        for (var i = 0; i < repeater.count; ++i) {
            var it = repeater.itemAt(i)
            if (it && it.tabKey === root.current)
                return it
        }
        return null
    }

    // 玻璃轨道：上浅下深的半透明渐变
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: Tokens.glassTop }
            GradientStop { position: 1.0; color: Tokens.surface }
        }
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: row.width
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.HorizontalFlick

        Row {
            id: row
            height: flick.height
            spacing: 0

            Repeater {
                id: repeater
                model: root.model

                delegate: Item {
                    id: tab
                    required property var modelData
                    readonly property string tabKey:
                        (modelData && modelData.key !== undefined) ? String(modelData.key) : ""
                    readonly property bool active: root.current === tabKey
                    readonly property bool hasIcon: root.showIcon
                                                    && modelData && modelData.icon !== undefined
                                                    && modelData.icon !== ""
                    readonly property real iconW: hasIcon ? Tokens.dp(20) + Tokens.spacingSm : 0

                    // Agent / 测试的稳定点击目标
                    objectName: "tab:" + tabKey
                    // 对 Agent 隐去：仍正常显示，但不出现在元素树里、也不可被点击
                    property bool agentHidden: root.hiddenKeys.indexOf(tabKey) >= 0

                    width: Math.max(root.minTabWidth,
                                    iconW + label.implicitWidth + Tokens.spacingLg * 2)
                    height: row.height

                    // 药丸底（variant: pill）
                    Rectangle {
                        anchors.fill: parent
                        anchors.margins: Tokens.dp(7)
                        radius: Tokens.radiusPill
                        visible: root.variant === "pill"
                        color: tab.active ? Tokens.accentSoft : "transparent"
                        Behavior on color { ColorAnimation { duration: Tokens.durationFast } }
                    }

                    Row {
                        anchors.centerIn: parent
                        spacing: Tokens.spacingSm

                        Icon {
                            visible: tab.hasIcon
                            name: (tab.modelData && tab.modelData.icon) ? tab.modelData.icon : ""
                            size: Tokens.dp(20)
                            color: tab.active ? Tokens.accent : Tokens.textSecondary
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Text {
                            id: label
                            anchors.verticalCenter: parent.verticalCenter
                            text: (tab.modelData && tab.modelData.text !== undefined)
                                  ? modelData.text : ""
                            color: tab.active ? Tokens.accent : Tokens.textSecondary
                            font.family: Tokens.fontDisplay
                            font.pixelSize: Tokens.fontBody
                            font.bold: tab.active
                            Behavior on color { ColorAnimation { duration: Tokens.durationFast } }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.selected(tab.tabKey)
                    }
                }
            }
        }
    }

    // 下划线指示器（variant: underline）：渐变 + 下方辉光
    Rectangle {
        id: indicator
        visible: root.variant === "underline"
        height: Tokens.dp(4)
        radius: height / 2
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Tokens.accent }
            GradientStop { position: 1.0; color: Tokens.accent2 }
        }
        y: root.height - height - Tokens.dp(6)
        width: root.activeTab ? root.activeTab.width - Tokens.spacingLg : 0
        x: root.activeTab
           ? root.activeTab.x - flick.contentX + (root.activeTab.width - width) / 2
           : 0
        Behavior on x { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: Tokens.durationFast } }

        // 辉光
        Rectangle {
            anchors.fill: parent
            anchors.margins: -1
            anchors.topMargin: 1
            radius: parent.radius
            color: Tokens.glowSoft
            z: -1
        }
    }

    onCurrentChanged: ensureVisible()

    // 切到当前标签时把它滚进可视区
    function ensureVisible() {
        var t = activeTab
        if (!t)
            return
        if (t.x < flick.contentX)
            flick.contentX = t.x
        else if (t.x + t.width > flick.contentX + flick.width)
            flick.contentX = Math.min(t.x + t.width - flick.width, flick.contentWidth - flick.width)
    }
}
