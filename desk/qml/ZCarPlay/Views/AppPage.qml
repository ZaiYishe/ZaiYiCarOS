import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Controls

/*!
    AppPage —— 单页应用网格（每页 Apps.columns × Apps.rows，只放真实存在的应用）
*/
Item {
    id: root

    property int pageIndex: 0
    property var pageApps: []

    signal appClicked(var app)

    // 中央氛围辉光（纯装饰，不参与布局）
    Rectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width, Tokens.dp(560))
        height: Math.min(parent.height, Tokens.dp(380))
        radius: height / 2
        color: Tokens.glowSoft
        opacity: 0.35
        z: -1
    }

    GridLayout {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        anchors.verticalCenterOffset: Theme.gridVerticalOffset

        columns: Apps.columns
        columnSpacing: Theme.gridColumnSpacing
        rowSpacing: Theme.gridRowSpacing

        Repeater {
            model: root.pageApps

            delegate: AppIcon {
                required property var modelData
                app: modelData
                onClicked: root.appClicked(modelData)
            }
        }
    }
}
