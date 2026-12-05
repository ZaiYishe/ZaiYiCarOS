import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Views
import ZCarPlay.Apps

/*!
    AppWindowLayer —— 第 3 层：内置应用 / 系统面板窗口（支持左右分屏）

    只有内置应用、ZUI 应用包和系统面板会开在这里
    （第三方应用由合成器托管成 Wayland 客户端窗口）。

    布局用两个独立的槽位实现：
        slotA 左槽  slotB 右槽
    · 全屏：按 DesktopState.fullSlot 决定哪个槽位占满内容区（frac = 1 / 0）
    · 分屏：两槽按 splitRatio 分宽，右槽还没选应用时显示「半屏主页」选择器
    两个槽位各自持有 Loader，互相独立；全屏 ↔ 半屏切换时应用 id 不变，
    Loader 不会重建实例，所以设置页停在哪个二级页面都能原样保留。
*/
Item {
    id: root

    // 分屏比例：分屏时用 splitRatio；全屏时按 fullSlot 让一侧占满
    readonly property real frac: DesktopState.splitActive
                                 ? DesktopState.splitRatio
                                 : (DesktopState.fullSlot === "a" ? 1 : 0)

    // 当前正在运行的 Shell 应用描述（分屏收起后仍要能画出来）
    function _runningDescriptor() {
        if (DesktopState.runningId === "")
            return null
        return {
            id: DesktopState.runningId,
            name: DesktopState.runningName,
            kind: DesktopState.runningKind,
            entry: DesktopState.runningEntry
        }
    }

    readonly property var paneA: DesktopState.splitActive
                                 ? DesktopState.splitLeft
                                 : (DesktopState.fullSlot === "a" ? _runningDescriptor() : null)
    readonly property var paneB: DesktopState.splitActive
                                 ? DesktopState.splitRight
                                 : (DesktopState.fullSlot === "b" ? _runningDescriptor() : null)

    readonly property bool hasShellPane: paneA !== null || paneB !== null
    readonly property bool layerOpen: hasShellPane || DesktopState.splitActive

    // 创建/换槽后统一摆放：钉在槽位原点、跟随槽位尺寸，并把半屏信息告诉应用
    function placePane(loader, mode, layout) {
        loader.paneMode = mode
        loader.paneLayout = layout || "auto"
        const item = loader.item
        if (!item)
            return
        item.x = 0
        item.y = 0
        // 应用可以自己声明 paneMode / paneLayout 来适配半屏（可选，
        // ZUI 应用则读 parent.paneMode / parent.paneLayout）。
        // 没有声明时赋值会抛错，这里静默跳过。
        try { item.paneMode = mode } catch (e) {}
        try { item.paneLayout = layout || "auto" } catch (e) {}
        // 半屏必须跟着槽位变窄；全屏只补最大值，避免覆盖应用自己写的尺寸
        if (mode === "half" || item.width <= 0 || item.height <= 0) {
            item.width = Qt.binding(function () { return loader.width })
            item.height = Qt.binding(function () { return loader.height })
        }
    }

    function refreshPanes() {
        placePane(loaderA, DesktopState.splitActive ? "half" : "full",
                  paneA ? (paneA.halfLayout || "auto") : "auto")
        placePane(loaderB, "half", paneB ? (paneB.halfLayout || "auto") : "auto")
    }

    Item {
        id: win

        // 与 clientLayer 同区：撑满 Dock 之外的内容区，任意分辨率都严丝合缝
        x: DisplayLayout.contentX
        y: DisplayLayout.contentY
        width: DisplayLayout.contentWidth
        height: DisplayLayout.contentHeight

        property real appear: root.layerOpen && !DesktopState.workspaceHidden ? 1 : 0
        Behavior on appear { NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic } }

        visible: appear > 0.001
        opacity: appear
        // 竖屏元素只做纵向位移，避免出现横向滑动
        transform: Translate {
            x: DisplayLayout.splitVertical ? 0 : (1 - win.appear) * 48
            y: DisplayLayout.splitVertical ? (1 - win.appear) * 48 : 0
        }
        // 内容区硬边界：无论应用自己把根节点写成多大，都不允许画进导航栏
        clip: true

        // ── 左槽（竖屏时变为上槽）────────────────────────────
        Item {
            id: slotA
            x: 0
            y: 0
            height: DisplayLayout.splitVertical ? win.height * root.frac : win.height
            width: DisplayLayout.splitVertical ? win.width : win.width * root.frac
            clip: true
            visible: root.paneA !== null

            Behavior on width {
                enabled: !DesktopState.splitDragging
                NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
            }
            Behavior on height {
                enabled: !DesktopState.splitDragging
                NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
            }

            Loader {
                id: loaderA
                anchors.fill: parent
                clip: true
                // 槽位状态（应用可以读 parent.paneMode / parent.paneLayout）
                property string paneMode: "full"
                property string paneLayout: "auto"

                readonly property var pane: root.paneA

                // ZUI 应用包（.zip）：入口 QML 由 Host 解压后注册为绝对路径
                source: pane && pane.kind === "zui" && pane.entry ? "file://" + pane.entry : ""
                sourceComponent: !pane || pane.kind === "zui" ? null
                               : pane.id === "settings" ? settingsComp
                               : pane.id === "store" ? storeComp
                               : pane.id === "media" ? mediaComp
                               : pane.id === "files" ? filesComp
                               : pane.id === "tips" ? tipsComp
                               : pane.id === "security" ? securityComp
                               : null

                onStatusChanged: {
                    if (status === Loader.Error && pane && pane.kind === "zui")
                        Platform.showToast(Lang.t("launch_failed") + ": " + (pane.name || ""))
                }

                onLoaded: root.placePane(loaderA, DesktopState.splitActive ? "half" : "full",
                                         pane ? (pane.halfLayout || "auto") : "auto")
            }
        }

        // ── 右槽（竖屏时变为下槽）────────────────────────────
        Item {
            id: slotB
            x: DisplayLayout.splitVertical ? 0 : win.width * root.frac
            y: DisplayLayout.splitVertical ? win.height * root.frac : 0
            height: DisplayLayout.splitVertical ? win.height * (1 - root.frac) : win.height
            width: DisplayLayout.splitVertical ? win.width : win.width * (1 - root.frac)
            clip: true
            visible: root.paneB !== null || DesktopState.splitActive

            Behavior on width {
                enabled: !DesktopState.splitDragging
                NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
            }
            Behavior on height {
                enabled: !DesktopState.splitDragging
                NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
            }
            Behavior on x {
                enabled: !DesktopState.splitDragging
                NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
            }
            Behavior on y {
                enabled: !DesktopState.splitDragging
                NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
            }

            Loader {
                id: loaderB
                anchors.fill: parent
                clip: true
                visible: root.paneB !== null
                property string paneMode: "half"
                property string paneLayout: "auto"

                readonly property var pane: root.paneB

                source: pane && pane.kind === "zui" && pane.entry ? "file://" + pane.entry : ""
                sourceComponent: !pane || pane.kind === "zui" ? null
                               : pane.id === "settings" ? settingsComp
                               : pane.id === "store" ? storeComp
                               : pane.id === "media" ? mediaComp
                               : pane.id === "files" ? filesComp
                               : pane.id === "tips" ? tipsComp
                               : pane.id === "security" ? securityComp
                               : null

                onStatusChanged: {
                    if (status === Loader.Error && pane && pane.kind === "zui")
                        Platform.showToast(Lang.t("launch_failed") + ": " + (pane.name || ""))
                }

                onLoaded: root.placePane(loaderB, "half", pane ? (pane.halfLayout || "auto") : "auto")
            }

            // 右半屏还没选应用：显示「半屏主页」选择器。
            // 用 Loader 按需创建 —— 每次进入分屏都拿一份全新的候选列表，
            // 也避免应用还没进分屏时就白建一遍图标。
            Loader {
                id: pickerLoader
                anchors.fill: parent
                anchors.margins: Tokens.dp(10)
                active: DesktopState.splitActive && DesktopState.splitRight === null
                // Loader 卸载是延迟到下一轮事件循环的：选完应用的那一帧里
                // 旧的选择页实例还在，先隐藏掉，避免它在右半屏应用上闪一下。
                visible: active
                sourceComponent: pickerComp
            }
        }
    }

    // 分屏状态变化后，已经加载好的应用要按新槽位尺寸重新摆放
    Connections {
        target: DesktopState
        function onSplitActiveChanged() { root.refreshPanes() }
        function onSplitLeftChanged() { root.refreshPanes() }
        function onSplitRightChanged() { root.refreshPanes() }
        function onFullSlotChanged() { root.refreshPanes() }
    }

    // 打开瞬间的点击防护：面板刚出现时吞掉 400ms 左右的点击。
    // 图标双击 / 辅助触控连点 / 触摸残留的第二下点击会落在新页面上，
    // 例如打开设置时误触菜单里的某一项（表现为"一打开就秒跳到某某设置页"）。
    MouseArea {
        x: win.x
        y: win.y
        width: win.width
        height: win.height
        visible: openGuard.running
        enabled: visible
        acceptedButtons: Qt.AllButtons
        onPressed: (mouse) => mouse.accepted = true
        onWheel: (wheel) => wheel.accepted = true
    }

    Timer {
        id: openGuard
        interval: Tokens.durationBase + 180
    }

    Connections {
        target: DesktopState
        function onPanelOpenChanged() {
            if (DesktopState.panelOpen)
                openGuard.restart()
            else
                openGuard.stop()
        }
        function onSplitActiveChanged() {
            if (DesktopState.splitActive)
                openGuard.restart()
        }
    }

    // 导航栏投在内容区接缝处的纵深阴影（装饰，不拦截事件）
    Rectangle {
        readonly property bool vertical: DisplayLayout.dockVertical
        readonly property bool reverse: DisplayLayout.dockPosition === "right"
                                        || DisplayLayout.dockPosition === "bottom"
        x: DisplayLayout.dockPosition === "right" ? win.width - width
           : (DisplayLayout.dockPosition === "left" ? 0 : 0)
        y: DisplayLayout.dockPosition === "bottom" ? win.height - height
           : 0
        width: vertical ? Tokens.dp(22) : win.width
        height: vertical ? win.height : Tokens.dp(22)
        opacity: win.appear
        visible: opacity > 0.001
        gradient: Gradient {
            orientation: vertical ? Gradient.Horizontal : Gradient.Vertical
            GradientStop {
                position: reverse ? 1.0 : 0.0
                color: Qt.rgba(0, 0, 0, 0.30)
            }
            GradientStop {
                position: reverse ? 0.0 : 1.0
                color: "transparent"
            }
        }
    }

    Component {
        id: pickerComp
        SplitPicker {}
    }

    Component {
        id: settingsComp
        SettingsApp {}
    }

    Component {
        id: storeComp
        StoreApp {}
    }

    Component {
        id: mediaComp
        MediaApp {}
    }

    Component {
        id: filesComp
        FilesApp {}
    }

    Component {
        id: tipsComp
        TipsApp {}
    }

    // 安全中心：独立窗口，但只在「设置 → 安全」里打开（不注册 Apps 表）
    Component {
        id: securityComp
        SecurityApp {}
    }
}
