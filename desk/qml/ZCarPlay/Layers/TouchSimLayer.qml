import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Views

/*!
    TouchSimLayer —— 辅助触控层（z=72，压在所有内容之上）

    两块内容，全部不遮挡正常操作：
    · 焦点环：标出 OK / 确定键当前会命中的目标；
    · 悬浮球：Apple Watch 风格的辅助触控入口（Views/AssistiveTouch）。

    目标点选（rememberAt）由悬浮球展开后的遮罩接手：只在菜单展开时生效，
    此时底层 UI 本来就被遮罩挡住，不会像全屏探针那样抢走下拉 / 胶囊的点击。
*/
Item {
    id: root

    visible: TouchSim.active

    // ── 焦点框：OK 键将点击的目标（desk 坐标直接使用）────────
    Rectangle {
        visible: TouchSim.focusBounds.width > 0
        x: TouchSim.focusBounds.x - 7
        y: TouchSim.focusBounds.y - 7
        width: TouchSim.focusBounds.width + 14
        height: TouchSim.focusBounds.height + 14
        radius: Tokens.radiusSm + 4
        color: "transparent"
        border.color: Tokens.glowSoft
        border.width: Tokens.dp(7)
        opacity: 0.55

        Behavior on x { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
    }

    Rectangle {
        visible: TouchSim.focusBounds.width > 0
        x: TouchSim.focusBounds.x - 3
        y: TouchSim.focusBounds.y - 3
        width: TouchSim.focusBounds.width + 6
        height: TouchSim.focusBounds.height + 6
        radius: Tokens.radiusSm
        color: "transparent"
        border.color: Tokens.accent
        border.width: Tokens.dp(2)
        opacity: 0.95

        SequentialAnimation on opacity {
            loops: Animation.Infinite
            running: parent.visible
            NumberAnimation { to: 0.35; duration: 900; easing.type: Easing.InOutSine }
            NumberAnimation { to: 0.95; duration: 900; easing.type: Easing.InOutSine }
        }

        Behavior on x { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
        Behavior on y { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
        Behavior on width { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }
    }

    // ── 悬浮球 / 方向菜单 ──────────────────────────────────
    AssistiveTouch {
        anchors.fill: parent
    }
}
