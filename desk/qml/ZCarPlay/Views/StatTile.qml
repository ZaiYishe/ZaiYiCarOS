import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    StatTile —— 控制中心的指标卡片（图标 + 名称 + 数值 + 进度条）
*/
Surface {
    id: root

    property string icon: "cpu"
    property string label: ""
    property real value: 0
    property string valueText: ""

    implicitHeight: Tokens.dp(132)
    mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusMd).background(Tokens.surfaceAlt)

    VStack {
        anchors.fill: parent
        spacing: Tokens.spacingXs

        HStack {
            spacing: Tokens.spacingXs

            Icon {
                name: root.icon
                size: Tokens.dp(16)
                color: Tokens.textSecondary
                Layout.alignment: Qt.AlignVCenter
            }
            Label {
                text: root.label
                role: "caption"
                color: Tokens.textSecondary
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
            }
        }

        Label {
            text: root.valueText
            size: Tokens.dp(24)
            strong: true
        }

        Spacer {}

        ProgressBar {
            Layout.fillWidth: true
            value: root.value
        }
    }
}
