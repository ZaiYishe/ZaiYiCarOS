import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Controls

/*!
    AssistiveTouch —— 辅助触控悬浮球（Apple Watch AssistiveTouch 风格）

    · 常驻悬浮球：固定排在 Dock 的智能胶囊槽位（不可拖动），点一下展开方向菜单；
    · 方向菜单：OK 就是球本身，上 / 下 / 左 / 右 + 返回竖排在它正下方；
    · 「明显程度」滑条（控制中心）统一控制这五个键的不透明度；
    · 焦点环（在 TouchSimLayer 里）标出当前 OK 会命中的目标；
    · 每次注入成功后从落点扩散一圈波纹，明确告诉用户"动作已发出"。
*/
Item {
    id: root

    // 注入期间整体让开事件，避免点击 / 滑动落回自己身上
    enabled: !TouchSim.injecting

    readonly property int ballSize: Tokens.dp(58)
    readonly property int keySize: Tokens.dp(46)
    readonly property int backSize: Tokens.dp(40)
    /// 方向键竖列与球之间的间距、以及键与键之间的间距
    readonly property int menuGap: Tokens.dp(12)
    readonly property int keyGap: Tokens.dp(10)

    /// 固定位置：竖条导航栏时贴在导航栏胶囊槽位；
    /// 横条导航栏（顶部 / 底部 / 竖屏）时贴在内容区右侧，避开通栏与通知下拉条。
    /// 悬浮球不跟手拖动，位置永远不变。
    readonly property bool dockHorizontal: DisplayLayout.dockHorizontal
    readonly property string dockPosition: DisplayLayout.dockPosition
    /// 球靠近内容区下沿时方向菜单向上展开，避免溢出屏幕
    readonly property bool menuAbove: dockHorizontal && dockPosition === "bottom"

    readonly property real slotX: {
        if (!dockHorizontal) {
            return dockPosition === "right"
                    ? DisplayLayout.viewportWidth - Theme.dockWidth + (Theme.dockWidth - ballSize) / 2
                    : (Theme.dockWidth - ballSize) / 2
        }
        return DisplayLayout.contentX + DisplayLayout.contentWidth - ballSize - Tokens.dp(12)
    }
    readonly property real slotY: {
        if (!dockHorizontal)
            return Theme.dockEdgeMargin + Theme.dockButtonSize + Theme.dockProgressGap
        if (dockPosition === "top")
            return DisplayLayout.contentY + Tokens.dp(36)
        return DisplayLayout.contentY + DisplayLayout.contentHeight - ballSize - Tokens.dp(12)
    }

    property bool menuOpen: false

    /// 「始终不折叠」：方向菜单常驻展开（设置里可关）
    readonly property bool pinnedOpen: TouchSim.enabled && Settings.simTouchAlwaysOpen
    /// 对外统一的展开态：手动展开 或 常驻展开
    readonly property bool expanded: menuOpen || pinnedOpen

    // ── 悬浮球 ───────────────────────────────────────────
    Rectangle {
        id: ball
        objectName: "assistiveBall"
        width: root.ballSize
        height: width
        radius: width / 2
        x: root.slotX
        y: root.slotY
        color: root.expanded ? Tokens.accent : Qt.rgba(Tokens.surface.r, Tokens.surface.g,
                                                     Tokens.surface.b, 0.92)
        border.width: Tokens.dp(1.5)
        border.color: root.expanded ? Qt.lighter(Tokens.accent, 1.3) : Tokens.accent
        z: 20

        Behavior on color { ColorAnimation { duration: Tokens.durationFast } }

        // 底部柔影
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(4)
            anchors.leftMargin: Tokens.dp(3)
            anchors.rightMargin: Tokens.dp(3)
            radius: parent.radius
            color: Tokens.shadowSoft
            z: -1
        }

        // 关闭态：同心圆点（"点按"语义）；展开态：OK 字样
        Item {
            anchors.centerIn: parent
            width: Tokens.dp(24)
            height: width
            visible: !root.expanded

            Rectangle {
                anchors.fill: parent
                radius: width / 2
                color: "transparent"
                border.width: Tokens.dp(2)
                border.color: "#FFFFFF"
            }
            Rectangle {
                anchors.centerIn: parent
                width: Tokens.dp(7)
                height: width
                radius: width / 2
                color: "#FFFFFF"
            }
        }

        Text {
            anchors.centerIn: parent
            visible: root.expanded
            text: "OK"
            color: "#FFFFFF"
            font.family: Tokens.fontDisplay
            font.pixelSize: Tokens.dp(16)
            font.bold: true
            font.letterSpacing: Tokens.dp(0.5)
        }

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: {
                if (root.expanded)
                    root.commitOk()
                else
                    root.openMenu()
            }
        }
    }

    // ── 展开态：遮罩 + 四向 + 返回 ────────────────────────
    Rectangle {
        id: scrim
        anchors.fill: parent
        visible: root.expanded
        color: "#40000000"
        // 「始终不折叠」时不压暗：桌面保持原样，菜单只是常驻浮层
        opacity: (root.expanded && !root.pinnedOpen) ? 1 : 0
        z: 5
        Behavior on opacity { NumberAnimation { duration: Tokens.durationFast } }

        MouseArea {
            anchors.fill: parent
            // 展开态下点屏幕 = 选择 OK 的命中目标。
            // 普通展开：吞掉点击（遮罩挡住底层 UI，不会误触）。
            // 「始终不折叠」：只旁听落点、不拦截，桌面照常可直接操作。
            onPressed: (mouse) => {
                TouchSim.rememberAt(mouse.x, mouse.y)
                if (root.pinnedOpen)
                    mouse.accepted = false
            }
        }
    }

    // ── 展开态：方向键 / 返回键竖排在 OK 正下方 ────────────
    Item {
        id: menu
        // 与球水平居中，从球的底缘下方开始；球（OK）自己不动
        x: root.slotX + (root.ballSize - width) / 2
        y: root.menuAbove ? root.slotY - root.menuGap - height
                          : root.slotY + root.ballSize + root.menuGap
        width: root.keySize
        height: keys.implicitHeight
        visible: root.expanded
        // 「明显程度」：控制中心滑条统一调这五个键的不透明度
        opacity: Settings.simTouchOpacity
        z: 10

        Column {
            id: keys
            width: parent.width
            spacing: root.keyGap

            AssistiveKey {
                icon: "chevron"
                iconRotation: -90
                diameter: root.keySize
                x: (keys.width - width) / 2
                onActivated: root.commitDirection("up")
            }

            AssistiveKey {
                icon: "chevron"
                iconRotation: 90
                diameter: root.keySize
                x: (keys.width - width) / 2
                onActivated: root.commitDirection("down")
            }

            AssistiveKey {
                icon: "chevron"
                iconRotation: 180
                diameter: root.keySize
                x: (keys.width - width) / 2
                onActivated: root.commitDirection("left")
            }

            AssistiveKey {
                icon: "chevron"
                diameter: root.keySize
                x: (keys.width - width) / 2
                onActivated: root.commitDirection("right")
            }

            // 返回：用主色描边与滑动键区分
            AssistiveKey {
                icon: "back"
                diameter: root.backSize
                tint: Tokens.accentSoft
                fg: Tokens.accent
                border.color: Tokens.accent
                x: (keys.width - width) / 2
                onActivated: {
                    // 「始终不折叠」时菜单不收回，返回键只负责退出当前应用
                    root.menuOpen = false
                    if (DesktopState.panelOpen)
                        TouchSim.goBack()
                }
            }
        }
    }

    // 操作提示：贴在屏幕底部一行，不随「明显程度」一起变淡
    Text {
        width: Tokens.dp(260)
        x: DisplayLayout.contentX + (DisplayLayout.contentWidth - width) / 2
        y: DisplayLayout.contentY + DisplayLayout.contentHeight - height - Tokens.dp(26)
        visible: root.expanded
        text: root.pinnedOpen ? Lang.t("assistive_hint_pin") : Lang.t("assistive_hint")
        color: Tokens.textSecondary
        font.family: Tokens.fontText
        font.pixelSize: Tokens.fontMicro
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        style: Text.Outline
        styleColor: Tokens.shadowHard
    }

    // ── 动作反馈波纹 ──────────────────────────────────────
    Rectangle {
        id: ripple
        width: 0
        height: width
        radius: width / 2
        color: "transparent"
        border.width: Tokens.dp(2)
        border.color: Tokens.accent
        opacity: 0
        visible: opacity > 0.01
        z: 30

        function play(x, y) {
            ripple.width = Tokens.dp(26)
            ripple.x = x - ripple.width / 2
            ripple.y = y - ripple.width / 2
            ripple.opacity = 0.9
            rippleAnim.restart()
        }

        ParallelAnimation {
            id: rippleAnim
            NumberAnimation {
                target: ripple; property: "width"
                to: Tokens.dp(130); duration: Tokens.durationSlow
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: ripple; property: "x"
                to: TouchSim.lastActionPoint.x - Tokens.dp(65); duration: Tokens.durationSlow
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: ripple; property: "y"
                to: TouchSim.lastActionPoint.y - Tokens.dp(65); duration: Tokens.durationSlow
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: ripple; property: "opacity"
                to: 0; duration: Tokens.durationSlow
                easing.type: Easing.OutCubic
            }
        }
    }

    Connections {
        target: TouchSim
        function onActionCountChanged() {
            ripple.play(TouchSim.lastActionPoint.x, TouchSim.lastActionPoint.y)
        }
    }

    // 待执行动作：ok / up / down / left / right
    property string pendingAction: ""

    // 球固定在 Dock 胶囊槽位，展开菜单只切换菜单自身，不动球。
    function openMenu() {
        menuOpen = true
    }

    // ★ 必须延后注入：commitOk / commitSwipe 是在悬浮球自己的 mouse release
    //   处理里被调用的，此时 QQuickWindow 的鼠标抓取还没交还，立刻注入的
    //   press/release 会被重新派发回悬浮球自己（表现为"点了 OK 却把菜单又打开了"）。
    //   等一拍再注入，抓取已释放、遮罩也已不可见，事件才能落到目标组件上。
    Timer {
        id: injectTimer
        interval: 140
        repeat: false
        onTriggered: {
            const action = root.pendingAction
            root.pendingAction = ""
            if (action === "ok")
                TouchSim.tap()
            else if (action.length > 0)
                TouchSim.swipe(action)
        }
    }

    // 方向键：先移动框选位（Windows 方向键 / Tab 逻辑），
    // 当前层没有可框选目标（客户端前台盲区）时退化成滑动注入（Apple Watch 逻辑）。
    // 框选时不收菜单，可以连续按方向键走位。
    function commitDirection(dir) {
        if (TouchSim.moveFocus(dir))
            return
        commitSwipe(dir)
    }

    function commitSwipe(dir) {
        menuOpen = false
        pendingAction = dir
        injectTimer.restart()
    }

    function commitOk() {
        menuOpen = false
        pendingAction = "ok"
        injectTimer.restart()
    }

    // 关闭功能时收起菜单，避免下次打开遗留展开态
    Connections {
        target: TouchSim
        function onEnabledChanged() {
            if (!TouchSim.enabled)
                root.menuOpen = false
        }
    }
}
