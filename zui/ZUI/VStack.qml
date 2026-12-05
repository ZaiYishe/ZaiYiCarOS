import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    VStack —— 纵向布局（VStack）

        VStack {
            spacing: Tokens.spacingSm
            Label { text: "第一行" }
            Label { text: "第二行" }
        }

    · 布局接管：子项里 ZUI 控件未显式定位/未显式指定大小时，
      自动横向撑满整行；按钮类自动水平居中。
      想覆盖就照常写 Layout.fillWidth / Layout.alignment，显式值优先。
    · zuiVertical 是给子项识别的标记，应用代码不需要写。
*/
ColumnLayout {
    readonly property bool zuiStack: true
    readonly property bool zuiVertical: true

    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    spacing: Tokens.spacingMd
}
