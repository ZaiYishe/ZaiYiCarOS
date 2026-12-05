import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Segmented —— 分段选择器（iOS 风格）

        Segmented {
            options: [{ key: "zh", text: "中文" }, { key: "en", text: "English" }]
            current: "zh"
            onSelected: (k) => ...
        }
*/
Item {
    id: root

    property var options: []
    property string current: ""
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    signal selected(string key)

    implicitHeight: Tokens.dp(36)
    implicitWidth: Tokens.dp(220)

    // 布局接管：放在 VStack 里默认横向撑满，显式写 Layout.fillWidth 即可覆盖
    Layout.fillWidth: parent !== null && parent.zuiVertical === true

    // 玻璃凹槽轨道
    Rectangle {
        anchors.fill: parent
        radius: Tokens.radiusPill
        color: Tokens.surfaceAlt
        border.width: 1
        border.color: Tokens.border
    }

    Row {
        id: row
        anchors.fill: parent
        anchors.margins: Tokens.dp(3)

        Repeater {
            model: root.options

            delegate: Item {
                required property var modelData

                // Agent / 测试的稳定点击目标
                objectName: "segment:" + modelData.key
                width: row.width / Math.max(1, root.options.length)
                height: row.height

                // 选中段：主色渐变药丸 + 发丝高光
                Rectangle {
                    anchors.fill: parent
                    radius: Tokens.radiusPill
                    gradient: selected ? segGrad : null
                    color: "transparent"

                    Gradient {
                        id: segGrad
                        GradientStop { position: 0.0; color: Tokens.accentGradTop }
                        GradientStop { position: 1.0; color: Tokens.accentGradBottom }
                    }

                    readonly property bool selected: root.current === modelData.key

                    Rectangle {
                        visible: parent.selected
                        anchors.top: parent.top
                        anchors.topMargin: 1
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: Math.max(0, parent.width - parent.radius)
                        height: 1
                        color: Tokens.hairline
                    }
                }

                Text {
                    anchors.centerIn: parent
                    text: modelData.text
                    color: root.current === modelData.key ? "#FFFFFF" : Tokens.textSecondary
                    font.family: Tokens.fontDisplay
                    font.pixelSize: Tokens.fontBody
                    font.bold: root.current === modelData.key
                    Behavior on color { ColorAnimation { duration: Tokens.durationFast } }
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: root.selected(modelData.key)
                }
            }
        }
    }
}
