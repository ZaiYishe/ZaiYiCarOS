import QtQuick
import QtQuick.Window
import ZUI

/*!
    AppWindow —— ZUI 应用的标准窗口壳（对外形态）

    这是一个**无系统装饰**的窗口：
      · 没有系统标题栏、标题栏边框；
      · 没有原生的关闭 / 最小化 / 最大化按钮；
      · 但保留窗口自身的视觉框架（圆角 + 1px 描边），内容由应用填充。

    它与「全屏」是两回事：窗口仍然是一个独立的窗口（有窗口框架、有自己的
    内容与标签页），只是把系统默认的窗口控制组件去掉了。

    用法（独立运行时）：

        AppWindow {
            width: 960
            height: 600
            AppScaffold {
                anchors.fill: parent
                title: "Notes"
            }
        }

    车机内嵌运行时不需要它 —— 合成器会直接把应用内容铺在内容区里；
    两种形态共用同一个应用入口 QML（见 README「ZUI 应用包」）。

    开发 zip 应用包时可以一行拉起入口 QML：

        AppWindow {
            width: 960
            height: 600
            source: "main.qml"      // 与 manifest.json 的 entry 相同
        }
*/
Window {
    id: root

    // 无系统标题栏 / 边框 / 控制按钮
    flags: Qt.Window | Qt.FramelessWindowHint
    color: "transparent"

    // 窗口框架（可由应用覆盖）
    property int frameRadius: Tokens.radiusLg
    property color frameColor: Tokens.surface
    property color frameBorderColor: Tokens.border
    property int frameBorderWidth: 1

    //! 可选：应用入口 QML。设置后直接加载，适合开发期独立运行；
    //! 不设置时用默认属性 content 直接填内容。
    property url source: ""

    // 应用内容都放进 frame（默认属性）
    default property alias content: frame.data

    Rectangle {
        id: frame
        anchors.fill: parent
        radius: root.frameRadius
        color: root.frameColor
        border.width: root.frameBorderWidth
        border.color: root.frameBorderColor
        clip: true

        Loader {
            anchors.fill: parent
            visible: root.source != ""
            source: root.source
        }
    }
}
