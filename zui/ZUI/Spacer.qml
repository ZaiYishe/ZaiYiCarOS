import QtQuick
import QtQuick.Layouts

/*!
    Spacer —— 弹性占位，把相邻内容挤到两端

        HStack { Label { text: "左" }; Spacer {}; Label { text: "右" } }
*/
Item {
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    Layout.fillWidth: true
    Layout.fillHeight: true
    implicitWidth: 0
    implicitHeight: 0
}
