import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Divider —— 分隔线（在 HStack/VStack 里自动撑满宽/高）
*/
Rectangle {
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    implicitWidth: 1
    implicitHeight: 1
    color: Tokens.border

    // 布局接管：VStack 里是横线（撑满宽），HStack 里是竖线（撑满高）；
    // 父级不是 ZUI Stack 时保持旧行为：横线。
    Layout.fillWidth: parent !== null && parent.zuiVertical === false ? false : true
    Layout.fillHeight: parent !== null && parent.zuiVertical === false
}
