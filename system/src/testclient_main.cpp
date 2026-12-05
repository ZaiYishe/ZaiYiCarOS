#include <QGuiApplication>
#include <QQmlApplicationEngine>

/*!
    最小 Wayland 客户端

    作为合成器的一个普通 xdg 客户端窗口存在，用来验证：
      · 合成器能把客户端表面渲染进 Shell；
      · 能收发输入 —— 中间有个 TextInput，且有键盘焦点，
        用来验证"半屏屏幕键盘"注入的按键能不能真的打进去。
    用法（连到我们自己的合成器）：
        WAYLAND_DISPLAY=wayland-zc ./zc-testclient
*/
int main(int argc, char *argv[])
{
    QGuiApplication app(argc, argv);

    QQmlApplicationEngine engine;
    engine.loadData(R"qml(
import QtQuick
import QtQuick.Window

Window {
    width: 640
    height: 400
    visible: true
    color: "#14141A"

    Column {
        anchors.centerIn: parent
        spacing: 16

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Wayland 测试客户端 · 键盘输入验证"
            color: "white"
            font.pixelSize: 22
        }

        Rectangle {
            width: 520
            height: 60
            radius: 10
            color: "#2A2A31"
            border.width: 2
            border.color: input.activeFocus ? "#0A84FF" : "#3A3A44"

            TextInput {
                id: input
                anchors.fill: parent
                anchors.margins: 14
                color: "white"
                font.pixelSize: 24
                focus: true
                clip: true
                verticalAlignment: TextInput.AlignVCenter
                onAccepted: console.log("[testclient] 回车，最终内容 =", text)
                onTextChanged: console.log("[testclient] 当前文本 =", text)
            }
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "已输入：" + input.text
            color: "#A8A8B3"
            font.pixelSize: 18
        }
    }
}
)qml");

    if (engine.rootObjects().isEmpty())
        return -1;

    return app.exec();
}
