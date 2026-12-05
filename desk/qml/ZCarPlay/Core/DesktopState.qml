pragma Singleton
import QtQuick
import ZUI

/*!
    DesktopState —— 桌面交互状态

    · 内置应用 / 系统面板：开在 Shell 自己的窗口层里（runningId 有值）
    · 第三方已安装应用：交给合成器托管（真的把进程拉起来），Shell 不画窗口
*/
QtObject {
    id: state

    property int currentPage: 0
    property bool dockPopupVisible: false

    // 消息中心（顶部下拉）。与 Dock 浮窗互斥：都是"临时浮层"。
    property bool notifOpen: false

    function toggleNotifications() {
        if (notifOpen) {
            notifOpen = false
            return
        }
        dockPopupVisible = false
        notifOpen = true
        Notifications.markAllRead()
    }

    //! 顶部下拉手势直接打开（不切换，避免拖拽过程中反复开合）
    function openNotifications() {
        if (notifOpen)
            return
        dockPopupVisible = false
        notifOpen = true
        Notifications.markAllRead()
    }

    function closeNotifications() {
        notifOpen = false
    }

    // 当前打开的内置应用 / 面板（"" 表示没有）
    property string runningId: ""
    property string runningName: ""
    // 打开的是什么：builtin（内置面板）/ zui（zip 应用包，Shell 内加载入口 QML）
    property string runningKind: ""
    // zui 应用的入口 QML 绝对路径（由 Host 注册表提供）
    property string runningEntry: ""
    readonly property bool panelOpen: runningId !== ""

    // ── 工作区分屏（左右两半）────────────────────────────────
    // splitActive 时内容区一分为二：
    //   splitLeft  —— 左半屏应用（一定存在）
    //   splitRight —— 右半屏应用（null = 右半屏显示"半屏主页"选择器）
    // fullSlot 记录全屏时应用停在哪个槽位（"a" 左槽 / "b" 右槽）。
    // 两个槽位各自持有独立 Loader，收起分屏时让胜出的槽位原地放大，
    // 应用实例不会被重建（例如设置页还停在原来的二级页面）。
    property bool splitActive: false
    property real splitRatio: 0.5
    property bool splitDragging: false
    property var splitLeft: null
    property var splitRight: null
    property string fullSlot: "a"
    // 回主页只是遮住工作区，分屏布局保留：再点应用时恢复上一次的样子
    property bool workspaceHidden: false
    // appId → { mode: "full" | "split", partner: 对端 appId（空串 = 等待选择） }
    property var layoutMemory: ({})
    // 当前前台的外部客户端应用（安卓 / 本机第三方），分屏时用来生成左半屏描述
    property var foregroundApp: null

    // 右缘轻拉是否可用：只有全屏且声明了允许半屏的应用才响应
    readonly property bool canEnterSplit: {
        if (splitActive || workspaceHidden)
            return false
        const app = _runningApp()
        return !!app && allowsHalf(app)
    }

    // 应用是否允许只占半屏（manifest 里 "half": false 即拒绝。
    // 设置 → 显示与荧幕 →「强制所有应用可半屏」会忽略这条声明）
    function allowsHalf(app) {
        if (!app)
            return false
        return Settings.splitForceAll || app.half !== false
    }

    // 把注册表里的应用转成稳定的分屏槽位描述（不持有 app 对象引用）
    function _descriptor(app) {
        if (!app)
            return null
        return {
            id: app.id || "",
            name: app.name || "",
            kind: app.kind || "",
            entry: app.entry || app.exec || "",
            exec: app.exec || "",
            package: app.package || "",
            icon: app.icon || "",
            iconSource: app.iconSource || "",
            accent: app.accent || "",
            half: allowsHalf(app),
            halfLayout: app.halfLayout || "auto"
        }
    }

    // Shell 自己画的应用（内置 / ZUI）与外部客户端应用（安卓 / 本机第三方）的区分
    function _isShellApp(app) {
        return !!app && (app.kind === "builtin" || app.kind === "zui")
    }

    // 两个安卓应用不能同时并存（Waydroid 只保留一个前台任务）
    function _canPair(first, second) {
        if (!first || !second)
            return true
        const aApk = !!first.package || first.kind === "apk"
        const bApk = !!second.package || second.kind === "apk"
        return !(aApk && bApk)
    }

    function _runningApp() {
        if (runningId !== "")
            return Apps.findById(runningId)
        return foregroundApp
    }

    function _remember(id, mode, partner) {
        if (!id)
            return
        layoutMemory[id] = { mode: mode, partner: partner || "" }
    }

    // 半屏选择器候选：声明允许半屏、排除左半屏自己、排除不能并存的组合
    function splitCandidates() {
        const out = []
        const all = Apps.all
        for (let i = 0; i < all.length; ++i) {
            const app = all[i]
            if (!allowsHalf(app))
                continue
            if (splitLeft && splitLeft.id === app.id)
                continue
            if (!_canPair(splitLeft, app))
                continue
            out.push(app)
        }
        return out
    }

    // 客户端窗口（本地第三方应用 / 安卓应用）是否被 Home 键收起。
    // 收起只是不显示，表面仍然存活，所以再打开是秒回。
    // ★ 收起 = 安卓应用退到后台：通知宿主开始 15 秒宽限，
    //   期间重新打开会取消，超时则 force-stop，Android 里不留占用。
    property bool clientsHidden: false
    onClientsHiddenChanged: {
        if (clientsHidden)
            Platform.androidAppLeftForeground()
    }

    // ── 文件选择器（Files.pick 流程）────────────────────────
    // 调用方（设置 / ZUI 包）startPick 注册回调并打开文件管理器，
    // 用户选完 / 取消后结果经 resolvePick / cancelPick 回传。
    // ★ 回调约定：只允许引用单例（Settings / Files 等）——
    //   打开 files 面板会销毁调用方的组件实例，捕获它会踩空。
    property bool picking: false
    property string pickKind: ""           // image/audio/video/document/other/""（全部）
    property var pickCallback: null
    property string pickReturnPanel: ""    // 选完 / 取消后重新打开的面板 id（可选）

    // FilesApp「选择打开方式」模式的目标文件条目（null = 不在该模式）
    property var openWithTarget: null
    // FilesApp 图片预览浮层的目标条目（null = 不显示）
    property var previewFile: null
    // 传给前台 ZUI 应用的文件路径（Files.open 写入，包内 QML 读取）
    property string runningArg: ""
    // files.open Intent / 快捷位置指定的初始浏览目录（FilesApp 消费后清空）
    property string filesInitialDir: ""

    function startPick(kind, callback, returnPanel) {
        pickKind = kind || ""
        pickCallback = callback
        pickReturnPanel = returnPanel || ""
        picking = true
        openPanel("files", Apps.findById("files").name)
    }

    // 用户选定 item：先清 pick 状态（防 closePanel 二次触发回调）再关面板
    function resolvePick(item) {
        var cb = pickCallback
        var back = pickReturnPanel
        picking = false
        pickKind = ""
        pickCallback = null
        pickReturnPanel = ""
        closePanel()
        if (cb)
            cb(item)
        if (back !== "")
            _reopenPanel(back)
    }

    // 用户点「取消」：回调收到 null，按需回到调用方面板
    function cancelPick() {
        var back = pickReturnPanel
        _dropPick()
        pickReturnPanel = ""
        closePanel()
        if (back !== "")
            _reopenPanel(back)
    }

    // 丢弃当前选择器：清状态 + 回调收到 null（不动面板，由调用方决定后续）
    function _dropPick() {
        if (!picking)
            return
        var cb = pickCallback
        picking = false
        pickKind = ""
        pickCallback = null
        if (cb)
            cb(null)
    }

    function _reopenPanel(id) {
        const app = Apps.findById(id)
        if (app)
            openPanel(app.id, app.name)
    }

    // Dock 长胶囊的进度不再有"示意值" —— 它由 SmartCapsule 直接绑真实数据：
    // 安卓启动进度 / 安装进度 / 媒体播放 / 系统音量（见 Views/DockBar.qml）。

    function openApp(app) {
        if (!app)
            return
        workspaceHidden = false
        clientsHidden = false       // 打开任何应用都把客户端窗口放回来

        // 分屏里已经有它：直接恢复上一次的分屏布局
        if (splitActive && ((splitLeft && splitLeft.id === app.id)
                            || (splitRight && splitRight.id === app.id)))
            return

        // 上次是分屏：按布局记忆复原（含对端应用）
        if (_restoreSplit(app))
            return

        // 其它情况回到"单应用全屏"
        exitSplit()
        fullSlot = "a"

        if (app.kind === "builtin") {
            openPanel(app.id, app.name)
            return
        }

        // 打开客户端应用（本机第三方 / 安卓）前必须关掉 Shell 自己的面板，
        // 否则面板（z=30）会一直盖在客户端窗口层（z=25）上面，
        // 表现就是"点了别的应用，看到的还是设置"。
        closePanel()

        // ZUI 应用包：不拉起外部进程，直接在 Shell 的 AppWindowLayer 里
        // 加载包内入口 QML —— 与内置应用完全同一套布局 / 动画 / 生命周期。
        if (app.kind === "zui") {
            openZui(app)
            return
        }

        _remember(app.id, "full", "")
        foregroundApp = _descriptor(app)
        _launchClient(app, null)
    }

    // 启动外部客户端（安卓 / 本机第三方）。
    // otherPane 是另一半屏应用：安卓仍可见时不能标记"安卓已退到后台"。
    function _launchClient(app, otherPane) {
        if (!app)
            return
        if (app.kind === "apk" || app.package) {
            // 安卓应用：让 Waydroid 拉起，窗口会作为 Wayland 客户端落到桌面上。
            // 注意：如果安卓还没"画面就绪"，这里照样拉起（服务层可能已经能跑），
            // 但必须如实告诉用户 —— 不说清楚就是假装能用。
            if (!Platform.androidUsable)
                Platform.showToast(Lang.t("android_not_ready"))
            else
                Platform.showToast(Lang.t("launching") + " " + app.name)
            if (!Platform.waydroidLaunch(app.package))
                Platform.showToast(Lang.t("launch_failed") + ": " + app.name)
            return
        }
        // 本机应用：真的启动进程，它会作为 Wayland 客户端连到合成器。
        // 安卓应用被它盖住 = 退到后台，同样走 15 秒宽限。
        if (!(otherPane && (otherPane.kind === "apk" || otherPane.package)))
            Platform.androidAppLeftForeground()
        if (!Platform.launch(app.exec))
            Platform.showToast(Lang.t("launch_failed") + ": " + app.name)
    }

    // ── 分屏操作 ─────────────────────────────────────────────
    // 全屏应用 → 半屏 + 右半屏选择器（右缘轻拉 / 外部调用）
    function enterSplit() {
        if (splitActive || workspaceHidden)
            return
        const app = _runningApp()
        if (!app || !allowsHalf(app))
            return
        const desc = _descriptor(app)
        splitLeft = desc
        splitRight = null
        splitActive = true
        splitRatio = 0.5
        fullSlot = "a"
        workspaceHidden = false
        clientsHidden = false
        foregroundApp = _isShellApp(desc) ? null : desc
        _remember(desc.id, "split", "")
        // 槽位 A 已改由 splitLeft 驱动（id/kind/entry 与原来一致，Loader 不会重建），
        // 此时再清空单应用状态即可。
        runningId = ""
        runningName = ""
        runningKind = ""
        runningEntry = ""
        runningArg = ""
    }

    // 半屏选择器里点了应用：填进右半屏
    function openInSplit(app) {
        if (!splitActive || !splitLeft || !app || !allowsHalf(app))
            return
        if (splitLeft.id === app.id || !_canPair(splitLeft, app))
            return
        const desc = _descriptor(app)
        splitRight = desc
        workspaceHidden = false
        clientsHidden = false
        _remember(splitLeft.id, "split", desc.id)
        _remember(desc.id, "split", splitLeft.id)
        if (!_isShellApp(desc))
            _launchClient(app, splitLeft)
    }

    // 拖动中间缝：把胜出的一侧放大成全屏，另一侧关闭
    function collapseSplit(side) {
        if (!splitActive)
            return
        if (side === "right" && !splitRight)
            return
        const winner = side === "right" ? splitRight : splitLeft
        const loser = side === "right" ? splitLeft : splitRight
        if (!winner)
            return

        const shell = _isShellApp(winner)
        // 先写 running*/fullSlot：胜出槽位的 Loader 源与应用 id 相同，不会重建实例
        fullSlot = side === "right" ? "b" : "a"
        if (shell) {
            runningId = winner.id
            runningName = winner.name
            runningKind = winner.kind
            runningEntry = winner.entry || ""
            runningArg = ""
            foregroundApp = null
        } else {
            runningId = ""
            runningName = ""
            runningKind = ""
            runningEntry = ""
            runningArg = ""
            foregroundApp = winner
        }

        splitActive = false
        splitLeft = null
        splitRight = null
        splitRatio = 0.5
        workspaceHidden = false
        clientsHidden = shell
        _remember(winner.id, "full", "")
        if (loser)
            _remember(loser.id, "full", "")
    }

    // 彻底退出分屏（打开新的全屏应用 / 关闭工作区时）
    function exitSplit() {
        if (!splitActive)
            return
        const left = splitLeft
        const right = splitRight
        splitActive = false
        splitLeft = null
        splitRight = null
        splitRatio = 0.5
        fullSlot = "a"
        runningId = ""
        runningName = ""
        runningKind = ""
        runningEntry = ""
        runningArg = ""
        foregroundApp = null
        if (left)
            _remember(left.id, "full", "")
        if (right)
            _remember(right.id, "full", "")
    }

    // 按布局记忆复原分屏；没有记忆 / 对端不可用时返回 false
    function _restoreSplit(app) {
        const mem = layoutMemory[app.id]
        if (!mem || mem.mode !== "split" || !allowsHalf(app))
            return false
        let partner = null
        if (mem.partner !== "") {
            partner = Apps.findById(mem.partner)
            if (!partner || partner.id === app.id || !allowsHalf(partner)
                    || !_canPair(app, partner))
                return false
        }

        const left = _descriptor(app)
        splitLeft = left
        splitRight = partner ? _descriptor(partner) : null
        splitActive = true
        // 不重置 splitRatio：回主页再进来要跟上一回一模一样，
        // 包括用户拖出来的左右宽度（只有 enterSplit / collapseSplit / exitSplit 才归 50/50）。
        fullSlot = "a"
        workspaceHidden = false
        clientsHidden = false
        foregroundApp = _isShellApp(left) ? null : left
        runningId = ""
        runningName = ""
        runningKind = ""
        runningEntry = ""
        runningArg = ""
        _remember(left.id, "split", partner ? partner.id : "")
        if (partner) {
            _remember(partner.id, "split", left.id)
            if (!_isShellApp(partner))
                _launchClient(partner, left)
        }
        // 左半屏是外部应用时重新拉到前台（安卓可能已被回收）
        if (!_isShellApp(left))
            _launchClient(app, partner)
        return true
    }

    function openPanel(id, name) {
        exitSplit()
        workspaceHidden = false
        fullSlot = "a"
        runningId = id
        runningName = name
        runningKind = "builtin"
        runningEntry = ""
        foregroundApp = null
        // 内置应用也遵守"同一时间只有一个前台应用"：
        // 打开它就收起第三方客户端窗口，和客户端窗口互相切换时行为一致。
        clientsHidden = true
    }

    // ZUI 应用包：入口 QML 由 Host 从 manifest.json 解析后写进注册表。
    // 这里只负责"谁在前台"，加载交给 AppWindowLayer。
    function openZui(app) {
        exitSplit()
        workspaceHidden = false
        fullSlot = "a"
        runningId = app.id
        runningName = app.name
        runningKind = "zui"
        runningEntry = app.entry || app.exec || ""
        foregroundApp = null
        clientsHidden = true
        // 应用在 manifest.ai 里声明了上下文长度时，打开即预热其前缀缓存；
        // 首次 AI 调用就能命中缓存，避免重新计算整段系统提示词。
        try { AI.prewarm(app.id) } catch (e) {}
    }

    function closePanel() {
        // 所有关闭路径（goHome / openApp / system.closeApp）统一丢弃选择器：
        // 回调收到 null，绝不泄漏悬挂的回调。
        _dropPick()
        pickReturnPanel = ""
        openWithTarget = null
        previewFile = null
        runningArg = ""
        exitSplit()
        runningId = ""
        runningName = ""
        runningKind = ""
        runningEntry = ""
        foregroundApp = null
    }

    // 主页按钮：关掉单应用面板 + 回第一页 + 收起所有客户端窗口（含安卓应用）。
    // 分屏布局保留（splitLeft/splitRight 不动），只把工作区遮住，
    // 这样再点同一个应用时能恢复"跟上一回一样"的布局。
    function goHome() {
        _dropPick()
        pickReturnPanel = ""
        openWithTarget = null
        previewFile = null
        runningArg = ""
        runningId = ""
        runningName = ""
        runningKind = ""
        runningEntry = ""
        if (!splitActive)
            foregroundApp = null
        workspaceHidden = true
        currentPage = 0
        clientsHidden = true
        notifOpen = false
        dockPopupVisible = false
    }

    // ── 「提示」应用（类似 Windows「开始使用」/ macOS「提示」）──────
    // · OOBE 向导完成时立即打开（SetupLayer 调 showTips）；
    // · 老镜像升级（向导早已完成但还没看过提示）：开机 2.5 秒后自动弹一次。
    // 打开即记 tipsSeen，之后随时可从主屏网格或「设置 → 关于」进入。
    function showTips() {
        Settings.setTipsSeen(true)
        openPanel("tips", Lang.t("app_tips"))
    }

    // 老镜像升级（向导早已完成但还没看过提示）：开机 2.5 秒后自动弹一次。
    // 必须等桌面空闲再弹：否则用户刚打开设置/其它应用就会被 tips 抢走，
    // 看起来像「设置一打开就秒跳到别的页面」。
    property Timer _bootTipsTimer: Timer {
        interval: 2500
        running: Settings.setupDone && !Settings.tipsSeen
        onTriggered: {
            if (state.runningId === "")
                state.showTips()
            else
                restart()
        }
    }

    function toggleDockPopup() {
        if (!dockPopupVisible)
            notifOpen = false
        dockPopupVisible = !dockPopupVisible
    }
}
