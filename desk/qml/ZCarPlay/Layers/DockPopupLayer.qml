import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Views
import ZCarPlay.Controls

/*!
    DockPopupLayer —— 第 5 层：Dock 浮窗（控制中心，永远最上层）

    点 Dock 上按钮出现；点面板外内容区关闭。关闭用的 MouseArea 只覆盖内容区，
    所以 Dock 自身仍可点击。
    浮窗位置/尺寸都限制在内容区内，任意导航栏方向都不会压到导航栏或溢出屏幕。
*/
Item {
    id: root

    MouseArea {
        x: DisplayLayout.contentX
        y: DisplayLayout.contentY
        width: DisplayLayout.contentWidth
        height: DisplayLayout.contentHeight
        enabled: DesktopState.dockPopupVisible
        onClicked: DesktopState.dockPopupVisible = false
    }

    // 浮窗背后的主色氛围光（装饰，不拦截事件）
    Rectangle {
        x: panel.x - Tokens.dp(26)
        y: panel.y - Tokens.dp(26)
        width: panel.width + Tokens.dp(52)
        height: panel.height + Tokens.dp(52)
        radius: Tokens.radiusXl
        color: Tokens.glowSoft
        opacity: panel.appear
        visible: opacity > 0.001
    }

    FloatingPanel {
        id: panel

        readonly property real margin: Theme.popupEdgeMargin
        readonly property real availW: Math.max(0, DisplayLayout.contentWidth - 2 * margin)
        readonly property real availH: Math.max(0, DisplayLayout.contentHeight - 2 * margin)

        x: DisplayLayout.contentX + margin
        y: DisplayLayout.contentY + margin
        // 小窗口时收一收尺寸，保证浮窗始终在内容区内
        width: Math.min(Theme.popupWidth, availW)
        height: Math.min(Theme.popupHeight, availH)

        property real appear: DesktopState.dockPopupVisible ? 1 : 0
        Behavior on appear { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

        visible: appear > 0.001
        opacity: appear
        scale: 0.97 + 0.03 * appear
        // 竖条导航栏从左侧滑入；横条导航栏按贴上/贴下从对应方向滑入
        transform: Translate {
            x: DisplayLayout.dockVertical ? (1 - panel.appear) * -16 : 0
            y: DisplayLayout.dockVertical ? 0
               : (DisplayLayout.dockPosition === "bottom" ? (1 - panel.appear) * 16
                                                          : (1 - panel.appear) * -16)
        }

        ControlCenter {
            anchors.fill: parent
        }
    }
}
