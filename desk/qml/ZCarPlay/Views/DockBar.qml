import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Controls

/*!
    DockBar —— 导航栏（半透明材质 + 控制中心 + 主页 + 键盘）

    位置由 DisplayLayout 驱动：
      · 竖条（横屏贴左 / 贴右）：上按钮 / 胶囊 / 键盘 / 主页纵向排列
      · 横条（顶部 / 底部 / 竖屏）：控制中心与主页分列两端，胶囊居中
    主页键落在哪一端由舵向决定：左舵靠左（竖条为底部），右舵靠右（竖条为顶部）。

    长胶囊由 SmartCapsule 承担，形态按优先级自动切换：
      安卓启动中 > 安装中 > 媒体 App 播放中 > 外部播放中 > 空闲（系统音量）
    显隐由 CapsulePolicy 裁决：无关联任务且静默时自动隐藏，
    悬停 / 音量变化 / 任务活跃时平滑显现。任务栏本体常驻不消失。
*/
Item {
    id: root

    implicitWidth: DisplayLayout.dockVertical ? Theme.dockWidth : 0
    implicitHeight: DisplayLayout.dockHorizontal ? Theme.dockBarHeight : 0

    signal controlCenterClicked()
    signal homeClicked()
    signal keyboardClicked()

    readonly property bool horizontal: DisplayLayout.dockHorizontal
    readonly property bool homeAtStart: DisplayLayout.homeAtStart
    readonly property int edge: Theme.dockEdgeMargin
    readonly property int buttonSize: Theme.dockButtonSize
    readonly property int gap: Tokens.spacingMd
    readonly property int capsuleHorizontalWidth: Math.max(Tokens.dp(72),
        Math.min(Tokens.dp(420), horizontalCapsuleRight - horizontalCapsuleLeft))
    readonly property real horizontalCapsuleLeft: homeAtStart
        ? edge + 2 * buttonSize + 2 * gap
        : topButton.x + buttonSize + gap
    readonly property real horizontalCapsuleRight: homeAtStart
        ? topButton.x - gap
        : homeButton.x - 2 * buttonSize - 2 * gap

    // 胶囊当前形态（优先级从高到低）
    // 90% + 延迟收尾后 androidBootPromptMuted 置位：不再显示启动进度，
    // 让胶囊回到音量 / 媒体等正常形态（否则会一直停在 90%）。
    readonly property string capsuleMode: {
        if (Platform.androidBooting && !Platform.androidBootPromptMuted)
            return "boot"
        if (Platform.installing)
            return "install"
        if (Media.active)
            return "mediaApp"
        if (Platform.externalMediaActive)
            return "mediaExternal"
        return "volume"
    }

    // 音量变化 → 主动唤起胶囊：空闲隐藏后用户调音量必须看到反馈
    Connections {
        target: Platform
        function onSystemVolumeChanged() { CapsulePolicy.poke() }
    }

    // Dock 玻璃板：上亮下暗的纵向渐变
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: Tokens.glassTop }
            GradientStop { position: 0.35; color: Tokens.surface }
            GradientStop { position: 1.0; color: Tokens.surface }
        }
        opacity: 0.94
    }

    // 内容区一侧：发丝高光 + 分隔线
    Rectangle {
        readonly property bool onBottom: DisplayLayout.dockPosition === "top"
        width: horizontal ? parent.width : 1
        height: horizontal ? 1 : parent.height
        x: horizontal ? 0 : (DisplayLayout.dockPosition === "right" ? 0 : parent.width - 1)
        y: horizontal ? (onBottom ? parent.height - 1 : 0) : 0
        color: Tokens.hairline
    }

    Rectangle {
        readonly property bool onBottom: DisplayLayout.dockPosition === "top"
        width: horizontal ? parent.width : 1
        height: horizontal ? 1 : parent.height
        x: horizontal ? 0 : (DisplayLayout.dockPosition === "right" ? 1 : parent.width - 2)
        y: horizontal ? (onBottom ? parent.height - 2 : 1) : 0
        color: Tokens.separator
    }

    DockButton {
        id: topButton
        objectName: "dockControlButton"
        width: root.buttonSize
        height: root.buttonSize
        x: root.horizontal
           ? (root.homeAtStart ? parent.width - width - root.edge : root.edge)
           : (parent.width - width) / 2
        y: root.horizontal
           ? (parent.height - height) / 2
           : (root.homeAtStart ? parent.height - height - root.edge : root.edge)
        buttonSize: Theme.dockButtonSize
        iconSize: Theme.dockIconSize
        icon: "cpu"
        tint: Tokens.surfaceAlt
        onClicked: root.controlCenterClicked()
    }

    // 智能胶囊：显隐由 CapsulePolicy 裁决 —— 任务活跃 / 悬停锁定 / 交互冷却
    // 内常显，无任务且静默时自动隐藏。
    // 辅助触控开启时悬浮球固定占用这个槽位，智能胶囊让位（本项目里两者互斥）。
    // 显隐经 opacity 承载过渡动画，Behavior 在中途反转时自动重定向。
    SmartCapsule {
        id: capsule
        objectName: "dockCapsule"
        horizontal: root.horizontal
        x: root.horizontal ? root.horizontalCapsuleLeft : (parent.width - width) / 2
        y: root.horizontal ? (parent.height - height) / 2
                           : (parent.height - height) / 2
        width: root.horizontal ? root.capsuleHorizontalWidth : Theme.progressWidth
        height: root.horizontal ? Theme.progressWidth
                                : Math.max(Tokens.dp(160),
                                      Math.min(Theme.progressHeight,
                                               parent.height - 2 * (root.edge + root.buttonSize + root.gap)))
        mode: root.capsuleMode
        opacity: (CapsulePolicy.shown && !Settings.simTouch) ? 1 : 0
        Behavior on opacity {
            NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
        }
        // 隐去时向 Dock 边缘轻移，配合淡出形成"收起"的方向感
        transform: Translate {
            x: root.horizontal ? 0 : (1 - capsule.opacity) * -Tokens.dp(12)
            y: root.horizontal ? (1 - capsule.opacity) * (DisplayLayout.dockPosition === "bottom"
                                                         ? Tokens.dp(12) : -Tokens.dp(12)) : 0
        }
        visible: capsule.opacity > 0.001   // 完全隐藏后零渲染成本

        // 悬停锁定：指针停在胶囊上保持显示，移出才重新计时
        HoverHandler {
            enabled: !Settings.simTouch
            onHoveredChanged: CapsulePolicy.setPinned(hovered)
        }
    }

    DockButton {
        id: keyboardButton
        objectName: "dockKeyboardButton"
        width: root.buttonSize
        height: root.buttonSize
        x: root.horizontal
           ? (root.homeAtStart ? homeButton.x + homeButton.width + root.gap
                               : homeButton.x - root.gap - width)
           : (parent.width - width) / 2
        y: root.horizontal
           ? (parent.height - height) / 2
           : (root.homeAtStart ? homeButton.y + homeButton.height + root.gap
                               : homeButton.y - root.gap - height)
        buttonSize: Theme.dockButtonSize
        iconSize: Theme.dockIconSize
        icon: "keyboard"
        tint: Keyboard.visible ? Tokens.accent : Tokens.surfaceAlt
        onClicked: root.keyboardClicked()
    }

    DockButton {
        id: homeButton
        objectName: "dockHomeButton"
        width: root.buttonSize
        height: root.buttonSize
        x: root.horizontal
           ? (root.homeAtStart ? root.edge : parent.width - width - root.edge)
           : (parent.width - width) / 2
        y: root.horizontal
           ? (parent.height - height) / 2
           : (root.homeAtStart ? root.edge : parent.height - height - root.edge)
        buttonSize: Theme.dockButtonSize
        iconSize: Theme.dockIconSize
        icon: "home"
        tint: Tokens.accent
        onClicked: root.homeClicked()
    }
}
