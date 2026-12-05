import QtQuick
import ZCarPlay.Core

/*!
    AndroidDisplay —— 安卓窗口的"虚拟显示器"控制器

    分工（这是整个工程里唯一一条动态分辨率通道，全部逻辑都收在这一个文件里）：

      ZUI 桌面    有自己的锁定分辨率（见 Main.qml），**不**跟着窗口变窄变高
                  而重新排版；所以桌面永远不会"被拉成竖的"。
      安卓窗口    单窗口模式下只是一整块 Wayland 表面，它该按多大渲染，由这里
                  决定：窗口（槽位）多大，虚拟显示器的分辨率就多大。
                  半屏窄高 → 宽 < 高 → Android 自己就会走竖屏配置。

    行为约定（改动时请保持，这些是踩过坑的结论）：
      · 全屏 → wm size = 整块内容区；分屏 → wm size = 安卓那一半；
      · 400ms 防抖：拖动窗口 / 拖动分隔缝过程中零命令，停下才提交一次；
      · 与当前值相同直接跳过，避免无意义的配置变更（安卓会重建 Activity）；
      · 失败时 Platform 保留旧尺寸，画面继续按旧尺寸等比缩放 —— 绝不黑屏，
        也绝不按一个没生效的尺寸去拉伸画面；
      · 回主页 / 被收起时不发命令（保留最后一次尺寸，回来不用再变一次）；
      · 安卓会话重启、新表面出现 → forceSync() 重新对齐。
*/
QtObject {
    id: ctrl

    // 安卓这一块在**桌面逻辑坐标**里的矩形；onScreen=false 表示它不在桌面上
    property rect area: Qt.rect(0, 0, 0, 0)
    property bool onScreen: false

    // 成功下发一次新尺寸（调试日志 / 界面展示用）
    signal committed(int width, int height)

    // 有任何输入变化就重启防抖；停止变化 400ms 后才提交
    onAreaChanged: commitTimer.restart()
    onOnScreenChanged: commitTimer.restart()

    function request() { commitTimer.restart() }

    // 会话重启 / 新表面出现时立刻排一次（同样走防抖，不会打断拖动）
    function forceSync() { commitTimer.restart() }

    function commit() {
        if (!ctrl.onScreen || DesktopState.splitDragging)
            return
        const w = Math.round(ctrl.area.width)
        const h = Math.round(ctrl.area.height)
        if (w <= 0 || h <= 0)
            return
        if (Platform.androidDisplayWidth === w && Platform.androidDisplayHeight === h)
            return
        Platform.waydroidSetDisplaySize(w, h)
        ctrl.committed(w, h)
    }

    property Timer commitTimer: Timer {
        interval: 400
        onTriggered: ctrl.commit()
    }

    // 槽位 / 前台 / 收起状态变了 → 重新排
    property Connections desktopLinks: Connections {
        target: DesktopState
        function onSplitActiveChanged() { ctrl.request() }
        function onSplitLeftChanged() { ctrl.request() }
        function onSplitRightChanged() { ctrl.request() }
        function onSplitDraggingChanged() {
            if (!DesktopState.splitDragging)
                ctrl.request()
        }
        function onForegroundAppChanged() { ctrl.request() }
        function onClientsHiddenChanged() { ctrl.request() }
    }

    // 安卓会话重启（或刚起来）会把显示尺寸打回原生；还在桌面上就再对齐一次
    property Connections platformLinks: Connections {
        target: Platform
        function onWaydroidStateChanged() {
            if (Platform.waydroidState === "running")
                ctrl.forceSync()
        }
    }
}
