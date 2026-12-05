import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Surface —— 通用容器 / 表面

    外观全部通过链式修饰符 mod 描述，内部子项自动按 padding 内缩：
        Surface {
            mod: Style.padding(16).radius(14).background(Tokens.surface).shadow(true)
            Label { text: "内容" }
        }
*/
Rectangle {
    id: root

    // 链式修饰符：Style.padding(...).background(...) ...
    property var mod: null
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    default property alias content: inner.data

    // 由修饰符解析出的内边距
    property real padAll: 0
    property real padH: 0
    property real padV: 0

    color: "transparent"
    radius: Tokens.radiusMd

    // 外阴影：双层叠加（大范围柔影 + 贴近硬影），近似真实投影层次
    Item {
        id: shadowRect
        anchors.fill: parent
        visible: false
        z: -1

        // 左右内缩 + 底边下探：投影只从底边露出，绝不与卡片侧边重合 ——
        // 此前硬影贴边绘制，会在卡片抗锯齿边缘晕出一圈淡淡的暗轮廓
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(10)
            anchors.leftMargin: Tokens.dp(2)
            anchors.rightMargin: Tokens.dp(2)
            radius: root.radius
            color: Tokens.shadowSoft
        }
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(3)
            anchors.leftMargin: Tokens.dp(3)
            anchors.rightMargin: Tokens.dp(3)
            radius: root.radius
            color: Tokens.shadowHard
        }
    }

    // 顶部发丝高光：只在有背景色时出现，模拟玻璃上缘反光
    Rectangle {
        id: topHighlight
        visible: root.color.a > 0.02 && root.color.a < 0.98
        anchors.top: parent.top
        anchors.topMargin: 1
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.max(0, parent.width - root.radius * 1.2)
        height: 1
        radius: 1
        color: Tokens.hairline
    }

    // 内容区：按 padding 内缩
    Item {
        id: inner
        anchors.fill: parent
        anchors.leftMargin: root.padAll + root.padH
        anchors.rightMargin: root.padAll + root.padH
        anchors.topMargin: root.padAll + root.padV
        anchors.bottomMargin: root.padAll + root.padV
    }

    function applyModifiers() {
        // 先复位，再按 ops 顺序应用
        root.color = "transparent"
        root.radius = Tokens.radiusMd
        root.border.width = 0
        root.opacity = 1
        root.padAll = 0
        root.padH = 0
        root.padV = 0
        shadowRect.visible = false

        var m = root.mod
        if (!m || !m.ops)
            return

        for (var i = 0; i < m.ops.length; ++i) {
            var op = m.ops[i]
            var a = op.a
            switch (op.n) {
            case "padding":    root.padAll = a[0]; break
            case "paddingH":   root.padH = a[0]; break
            case "paddingV":   root.padV = a[0]; break
            case "background": root.color = a[0]; break
            case "radius":     root.radius = a[0]; break
            case "border":     root.border.color = a[0]; root.border.width = a[1]; break
            case "shadow":     shadowRect.visible = a[0]; break
            case "opacity":    root.opacity = a[0]; break
            case "size":
                root.implicitWidth = a[0]
                root.implicitHeight = a[1]
                break
            }
        }
    }

    onModChanged: applyModifiers()
    Component.onCompleted: applyModifiers()

    // 布局接管：放在 VStack 里默认横向撑满，显式写 Layout.fillWidth 即可覆盖
    Layout.fillWidth: parent !== null && parent.zuiVertical === true
}
