import QtQuick
import ZUI

/*!
    Picture —— 图片（本地文件 / 图库名 / 网络 URL），SVG 矢量与 PNG/JPG 位图通吃

        Picture { name: "car" }                    // 图库：assets/icons/car.svg（没有则 .png）
        Picture { source: "/path/to/photo.png" }
        Picture { name: "logo"; fillMode: Image.PreserveAspectFit }

    · 图库是普通文件夹，开发时把 .svg / .png 丢进去即可，无需登记。
    · SVG 需要 Qt 的 svg 图片插件（Debian/Ubuntu：libqt6svg6）。
*/
Item {
    id: root

    // 直接给路径 / URL（字符串形式，url 也能赋进来）；为空时才用 name 去图库找
    property string source: ""
    property string name: ""
    property int fillMode: Image.PreserveAspectFit
    property bool asynchronous: true
    property alias status: img.status

    // 名字模式：先试 .svg，失败自动回退 .png（只回退一次）
    property bool tryPng: false
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    implicitWidth: img.implicitWidth
    implicitHeight: img.implicitHeight

    Image {
        id: img
        anchors.fill: parent
        asynchronous: root.asynchronous
        fillMode: root.fillMode
        sourceSize.width: root.width
        sourceSize.height: root.height
        source: root.source !== "" ? root.source
              : (root.name !== "" ? (root.tryPng ? Icons.png(root.name) : Icons.svg(root.name)) : "")
        onStatusChanged: {
            if (status === Image.Error && root.source === "" && root.name !== "" && !root.tryPng)
                root.tryPng = true
        }
    }
}
