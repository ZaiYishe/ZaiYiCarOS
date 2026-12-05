import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    HStack —— 横向布局（HStack）

        HStack {
            spacing: Tokens.spacingSm
            Label { text: "左" }
            Spacer {}
            Button { title: "右" }
        }
*/
RowLayout {
    readonly property bool zuiStack: true
    readonly property bool zuiVertical: false

    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    spacing: Tokens.spacingMd

    // 布局接管：放在 VStack 里默认横跨整行；放在 HStack 里保持自然宽度。
    // 父级不是 ZUI Stack（旧写法）时保持原有行为：横跨整行。
    Layout.fillWidth: parent !== null && parent.zuiVertical === false ? false : true
}
