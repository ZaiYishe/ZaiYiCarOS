import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Views

/*!
    DockLayer —— 第 4 层：智能侧栏 / 导航栏

    导航栏位置由 DisplayLayout 决定：横屏可「底部 / 左侧 / 右侧」，
    竖屏仅「顶部 / 底部」。任务栏本体常驻不消失；智能显隐的是
    Dock 中部的胶囊，显隐调度见 Core/CapsulePolicy 单例。
*/
Item {
    id: root

    DockBar {
        id: dock
        objectName: "dockBar"

        // 横屏贴左/右时为竖条，竖屏贴上/下时为横带
        width: DisplayLayout.dockVertical ? Theme.dockWidth : root.width
        height: DisplayLayout.dockVertical ? root.height : Theme.dockBarHeight
        x: DisplayLayout.dockPosition === "right" ? root.width - width : 0
        y: DisplayLayout.dockPosition === "bottom" ? root.height - height : 0

        onControlCenterClicked: DesktopState.toggleDockPopup()
        onHomeClicked: DesktopState.goHome()
        onKeyboardClicked: Keyboard.toggle()
    }

    // Dock 与内容区接缝处的主色发丝光（装饰，不拦截事件）
    Rectangle {
        readonly property bool alongVertical: DisplayLayout.dockVertical
        width: alongVertical ? 1 : root.width
        height: alongVertical ? root.height : 1
        x: DisplayLayout.dockPosition === "right" ? 0
           : (DisplayLayout.dockPosition === "left" ? Theme.dockWidth - 1 : 0)
        y: DisplayLayout.dockPosition === "top" ? Theme.dockBarHeight - 1
           : (DisplayLayout.dockPosition === "bottom" ? root.height - Theme.dockBarHeight : 0)
        gradient: Gradient {
            orientation: alongVertical ? Gradient.Vertical : Gradient.Horizontal
            GradientStop { position: 0.0; color: "transparent" }
            GradientStop { position: 0.5; color: Tokens.glow }
            GradientStop { position: 1.0; color: "transparent" }
        }
    }
}
