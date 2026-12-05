import QtQuick
import QtQuick.Window
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Layers

/*!
    Zaiyi CarOS 桌面 —— 纯 QML 原型入口（开发时快速看效果用）

    真正的产品形态是 system/ 里的 Wayland 合成器；两者共用同一批 ZCarPlay 层与 ZUI 组件。
    层级顺序与合成器里的 Main.qml 保持一致。
*/
Window {
    id: root

    // 无系统标题栏 / 边框 / 关闭-最小化-最大化按钮：
    // 保留窗口本身（不是全屏），只去掉系统默认的窗口控制组件。
    flags: Qt.Window | Qt.FramelessWindowHint

    // ── 分辨率锁定（与合成器 Main.qml 同一套公式）──────────────
    // 初始大小 = 设计画布等比放进屏幕可用区（不超过 1:1），这就是锁定基准 lockW×lockH。
    // · 窗口 ≥ 基准：桌面逻辑分辨率固定在基准，内容整体等比放大贴合窗口；
    // · 窗口 < 基准：照旧随窗口自由自适应。
    // ★ 锁定的目的是"美观"：ZUI 的排版比例始终是设计稿那一套，不会因为
    //   窗口被拉成竖条就整块重新排版。需要自己适应尺寸的只有安卓窗口
    //   （合成器侧 system/qml/AndroidDisplay.qml 那条独立通道）。
    readonly property bool portraitScreen: width > 0 && height > 0
                                          ? height > width
                                          : Screen.height > Screen.width
    // 设计画布随方向旋转：竖屏用 834×1194，横屏仍是 1194×834
    readonly property real designW: portraitScreen ? Theme.designHeight : Theme.designWidth
    readonly property real designH: portraitScreen ? Theme.designWidth : Theme.designHeight

    readonly property real initialScale: Math.min(
        1, Screen.width / designW, Screen.height / designH)
    readonly property real lockW: Math.round(designW * initialScale)
    readonly property real lockH: Math.round(designH * initialScale)

    visible: true
    title: "Zaiyi CarOS Desktop"
    color: Tokens.background

    // 桌面逻辑尺寸：横屏逐轴封顶在锁定分辨率；竖屏直接铺满窗口
    // （竖屏内容区本来就要随宽高重新排布，锁死反而会留黑边）
    readonly property real deskW: Math.max(1, portraitScreen ? width : Math.min(width, lockW))
    readonly property real deskH: Math.max(1, portraitScreen ? height : Math.min(height, lockH))
    // 整体缩放系数：超过锁定分辨率时 >1（只放大、不改分辨率），否则恒为 1
    readonly property real pixelScale: Math.min(width / deskW, height / deskH)

    // ── 自适应分辨率 ──────────────────────────────────────
    // 桌面逻辑尺寸相对设计画布（1194×834）的比例。写进 Tokens 之后，
    // 所有间距 / 圆角 / 字号 / 几何令牌都会跟着变；窗口超过锁定分辨率后
    // 逻辑尺寸固定，uiScale 也就不再变（整体缩放交给 pixelScale）。
    readonly property real uiScale: Math.max(0.35, Math.min(
        deskW / designW, deskH / designH))
    onUiScaleChanged: Tokens.uiScale = uiScale
    // 视口尺寸写进 DisplayLayout：方向判定与导航栏 / 内容区几何都由它计算
    onDeskWChanged: DisplayLayout.viewportWidth = deskW
    onDeskHChanged: DisplayLayout.viewportHeight = deskH
    Component.onCompleted: {
        // 初始尺寸按锁定基准；启动脚本仍可在加载后覆盖（--size）
        if (width <= 1 || height <= 1) {
            width = lockW
            height = lockH
        }
        Tokens.uiScale = uiScale
        DisplayLayout.viewportWidth = deskW
        DisplayLayout.viewportHeight = deskH
        registerSystemIntents()
        // 模拟触控：注册场景根、应用窗口层与主屏 / 消息中心扫描根
        TouchSim.registerRoots(desk, appWindowLayer, null, homeLayer, notificationLayer)
        // 纯 QML 原型里没有 C++ AgentBridge，typeof 保护一下
        if (typeof Agent !== "undefined")
            Agent.attach(root, desk)
    }

    // ── 对外接口：供测试脚本 / 键盘 / 滚轮调用 ──────────────
    function nextPage() {
        DesktopState.currentPage = Math.min(DesktopState.currentPage + 1, Apps.pageCount - 1)
    }
    function prevPage() {
        DesktopState.currentPage = Math.max(DesktopState.currentPage - 1, 0)
    }
    function closeTop() {
        if (DesktopState.notifOpen)
            DesktopState.closeNotifications()
        else if (DesktopState.dockPopupVisible)
            DesktopState.dockPopupVisible = false
        else if (DesktopState.panelOpen)
            DesktopState.closePanel()
    }
    // 供 run.py --open / --play 截图核对用
    function openSettings() { DesktopState.openPanel("settings", Lang.t("app_settings")) }
    function openStore()    { DesktopState.openPanel("store", Lang.t("app_store")) }
    function openMedia()    { DesktopState.openPanel("media", Lang.t("app_media")) }
    // 安全中心不在应用列表里，唯一入口是设置；这里只供 run.py --open security 截图核对
    function openSecurity() { DesktopState.openPanel("security", Lang.t("app_security_center")) }
    function openControls() { DesktopState.dockPopupVisible = true }
    function openKeyboard() { Keyboard.show() }
    // 分屏预览（截图核对用）：媒体全屏 → 右缘轻拉变成半屏
    function openSplit() {
        openMedia()
        DesktopState.enterSplit()
    }
    // 分屏 + 已经选好右半屏的应用
    function openSplitPicked() {
        openSplit()
        const files = Apps.findById("files")
        if (files)
            DesktopState.openInSplit(files)
    }

    // ── AI Agent 扩展点 ────────────────────────────────────────
    // 与合成器 Main.qml 保持同一套协议：C++ AgentBridge 只采集 / 传输，
    // 业务语义在下面的 Intent 注册表里（见 README「AI Agent 接口」）。
    function agentIntents() {
        return Intents.list()
    }

    function agentPerform(request) {
        if (!request)
            return { ok: false, code: "bad-request", message: "缺少 request" }

        if (request.action === "invoke")
            return Intents.invoke(request.intent, request.params || {})

        return {
            ok: false,
            code: "not-implemented",
            action: request.action !== undefined ? request.action : "",
            target: request.target !== undefined ? request.target : "",
            message: "动作已预留协议与架构；可在 QML 根对象的 agentPerform() 中补齐实现。"
        }
    }

    function registerSystemIntents() {
        Intents.register({
            id: "system.openApp",
            title: "打开应用",
            description: "按应用 id 打开桌面上的应用（内置 / ZUI 应用包 / 安卓）",
            parameters: {
                type: "object",
                properties: { id: { type: "string" } },
                required: ["id"]
            },
            perform: function (params) {
                const app = Apps.findById(params.id)
                if (!app)
                    return { ok: false, code: "app-not-found", id: params.id }
                DesktopState.openApp(app)
                return { ok: true, id: params.id }
            }
        })
        Intents.register({
            id: "system.listApps",
            title: "列出已安装应用",
            description: "返回桌面注册表里的全部已安装应用",
            perform: function () {
                return { ok: true, apps: Platform.installedApps }
            }
        })
        Intents.register({
            id: "system.installPackage",
            title: "安装应用包",
            description: "按绝对路径安装本地安装包（.zip 应用包 / .deb / .rpm / .AppImage / .tar.gz / .apk）",
            parameters: {
                type: "object",
                properties: { path: { type: "string" } },
                required: ["path"]
            },
            perform: function (params) {
                if (!params || !params.path)
                    return { ok: false, code: "bad-params", message: "缺少 path" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                // 安装入口先过一遍安全策略（级别 / 签名），Host 侧还有完整闸门 + ClamAV
                const check = Security.policyCheck(params.path, Security.kindOf(params.path))
                if (check && check.ok === false)
                    return { ok: false, code: check.code || "policy-blocked",
                             message: check.message || "" }
                Host.installAuto(params.path)
                return { ok: true, path: params.path }
            }
        })
        Intents.register({
            id: "system.uninstallApp",
            title: "卸载应用",
            description: "按注册表 id 卸载应用（zip 应用包会删除安装目录）",
            parameters: {
                type: "object",
                properties: { id: { type: "string" } },
                required: ["id"]
            },
            perform: function (params) {
                if (!params || !params.id)
                    return { ok: false, code: "bad-params", message: "缺少 id" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                Host.uninstallApp(params.id)
                return { ok: true, id: params.id }
            }
        })
        Intents.register({
            id: "system.goHome",
            title: "回到主页",
            description: "关闭当前应用并回到主屏第一页",
            perform: function () {
                DesktopState.goHome()
                return { ok: true }
            }
        })
        Intents.register({
            id: "system.closeApp",
            title: "关闭当前应用",
            description: "关闭当前打开的 Shell 应用窗口",
            perform: function () {
                DesktopState.closePanel()
                return { ok: true }
            }
        })
        Intents.register({
            id: "system.testWake",
            title: "模拟语音唤醒（调试）",
            description: "不经过麦克风，直接触发一次唤醒提示（无音频环境验证 UI 用）",
            perform: function () {
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                Platform.simulateWakeWord()
                return { ok: true }
            }
        })
        // ── 文件管理器 / 本地媒体库 ─────────────────────────────
        Intents.register({
            id: "files.list",
            title: "列目录",
            description: "列出目录下的条目（目录在前、名称排序；字段含 name/file/ext/kind/size/sizeText/mtimeText/path/url）",
            parameters: {
                type: "object",
                properties: { dir: { type: "string" } },
                required: ["dir"]
            },
            perform: function (params) {
                if (!params || !params.dir)
                    return { ok: false, code: "bad-params", message: "缺少 dir" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                return { ok: true, dir: params.dir, items: Files.list(params.dir) }
            }
        })
        Intents.register({
            id: "files.search",
            title: "搜索文件",
            description: "在目录树下按名称异步搜索（上限 200 条）。首次调用返回 started:true；同参数再调一次取回结果",
            parameters: {
                type: "object",
                properties: { root: { type: "string" }, query: { type: "string" } },
                required: ["root", "query"]
            },
            perform: function (params) {
                if (!params || !params.root || params.query === undefined)
                    return { ok: false, code: "bad-params", message: "缺少 root/query" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                var q = String(params.query)
                // 同一搜索已经完成：直接给结果（Agent「再查」语义）
                if (!Platform.searching && Platform.searchRoot === params.root
                        && Platform.searchQuery === q)
                    return { ok: true, done: true, root: params.root, query: q,
                             items: Platform.searchResults }
                Files.search(params.root, q)
                return { ok: true, started: true, root: params.root, query: q }
            }
        })
        Intents.register({
            id: "files.open",
            title: "打开文件",
            description: "按绝对路径走后缀→应用关联（openwith.json）打开；没有关联时进入「选择打开方式」模式",
            parameters: {
                type: "object",
                properties: { path: { type: "string" } },
                required: ["path"]
            },
            perform: function (params) {
                if (!params || !params.path)
                    return { ok: false, code: "bad-params", message: "缺少 path" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                var p = params.path
                var idx = p.lastIndexOf("/")
                var items = Files.list(idx > 0 ? p.substring(0, idx) : "/")
                var name = p.substring(idx + 1)
                for (var i = 0; i < items.length; ++i) {
                    if (items[i].file === name) {
                        if (items[i].dir)
                            return { ok: false, code: "is-dir", message: "目录请用 files.list" }
                        Files.open(items[i])
                        return { ok: true, path: p, ext: items[i].ext, kind: items[i].kind }
                    }
                }
                return { ok: false, code: "not-found", path: p }
            }
        })
        Intents.register({
            id: "files.saveTo",
            title: "存到媒体库",
            description: "把一个文件异步分片复制进本地媒体库（同名自动加 ' (2)' 序号）；立即返回目标路径",
            parameters: {
                type: "object",
                properties: { path: { type: "string" } },
                required: ["path"]
            },
            perform: function (params) {
                if (!params || !params.path)
                    return { ok: false, code: "bad-params", message: "缺少 path" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                var dst = Files.saveTo(params.path)
                if (dst === "")
                    return { ok: false, code: "copy-failed", message: "复制未启动（源不存在 / 已有任务在跑）" }
                return { ok: true, dst: dst, message: "异步复制已启动" }
            }
        })
        Intents.register({
            id: "files.delete",
            title: "删除文件",
            description: "删除单个文件（目录一律拒绝）",
            parameters: {
                type: "object",
                properties: { path: { type: "string" } },
                required: ["path"]
            },
            perform: function (params) {
                if (!params || !params.path)
                    return { ok: false, code: "bad-params", message: "缺少 path" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                return Files.remove(params.path)
                       ? { ok: true, path: params.path }
                       : { ok: false, code: "delete-failed", message: "删除失败（只允许删文件，目录一律拒绝）" }
            }
        })
        Intents.register({
            id: "files.pick",
            title: "打开文件选择器",
            description: "以选择模式打开文件管理器（kind: image/audio/video/document/other，空串=全部）。Agent 经 elements/click 操控列表与确认按钮（filesPickConfirm）；选定结果写入 toast",
            parameters: {
                type: "object",
                properties: { kind: { type: "string" } },
                required: ["kind"]
            },
            perform: function (params) {
                if (!params || params.kind === undefined)
                    return { ok: false, code: "bad-params", message: "缺少 kind" }
                DesktopState.startPick(String(params.kind), function (item) {
                    Platform.showToast(item ? Lang.t("files_pick_confirm") + ": " + item.path
                                            : Lang.t("files_cancel"))
                }, "")
                return { ok: true, kind: String(params.kind) }
            }
        })
        Intents.register({
            id: "files.setAssoc",
            title: "设置后缀关联",
            description: "写 / 清一条 openwith.json 关联（appId 传空串 = 清除；后缀带不带点都可以）",
            parameters: {
                type: "object",
                properties: { ext: { type: "string" }, appId: { type: "string" } },
                required: ["ext", "appId"]
            },
            perform: function (params) {
                if (!params || !params.ext)
                    return { ok: false, code: "bad-params", message: "缺少 ext" }
                if (!Platform.hasHost)
                    return { ok: false, code: "no-host" }
                var e = String(params.ext).toLowerCase()
                if (e.charAt(0) === ".")
                    e = e.substring(1)
                var app = String(params.appId || "")
                if (!Platform.assocSet(e, app))
                    return { ok: false, code: "assoc-failed", ext: e }
                return { ok: true, ext: e, appId: app }
            }
        })
    }

    // 预览媒体播放形态（Dock 胶囊会切成"上一首 / 播放暂停 / 下一首"）：
    // 由 run.py --play <真实文件> 填入路径后调用，塞的是真文件，不是假状态。
    property string previewMediaPath: ""
    property string previewMediaName: ""
    function openMediaPlaying() {
        if (previewMediaPath !== "") {
            Media.playList([{ name: previewMediaName, path: previewMediaPath,
                               kind: "audio", sizeText: "" }], 0)
        }
        DesktopState.openPanel("media", Lang.t("app_media"))
    }

    // 窗口余量底色：比桌面底色再深一档的"座舱黑"渐变边框（纯装饰）
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: "#05080C" }
            GradientStop { position: 1.0; color: Tokens.background }
        }
    }

    // 桌面内容根：锁定分辨率下整体等比缩放，居中，余量露出窗口底色
    // （与合成器 Main.qml 的 desk Item 同构，保证模拟端与部署端一致）
    Item {
        id: desk
        anchors.centerIn: parent
        width: root.deskW
        height: root.deskH
        scale: root.pixelScale
        transformOrigin: Item.Center

        BackgroundLayer { anchors.fill: parent; z: 10 }
        HomeLayer       { id: homeLayer; anchors.fill: parent; z: 20 }
        AppWindowLayer  { id: appWindowLayer; anchors.fill: parent; z: 30 }
        SplitGestureLayer { anchors.fill: parent; z: 31 }
        DockLayer       { anchors.fill: parent; z: 40 }
        DockPopupLayer  { anchors.fill: parent; z: 50 }
        KeyboardLayer   { z: 58 }
        ToastLayer      { anchors.fill: parent; z: 60 }
        WakeHintLayer   { anchors.fill: parent; z: 62 }
        // 下拉消息中心（含顶部手势与辅助胶囊入口）
        NotificationLayer { id: notificationLayer; anchors.fill: parent; z: 64 }

        // 全局提示面板：只盖内容区，从下往上滑入（Prompts.show(...) 触发）
        PromptLayer {
            x: DisplayLayout.contentX
            y: DisplayLayout.contentY
            width: DisplayLayout.contentWidth
            height: DisplayLayout.contentHeight
            z: 70
        }

        // 首次开机设置向导：全屏覆盖，完成后不再出现（Settings.setupDone = true）
        SetupLayer { anchors.fill: parent; z: 80 }

        // 辅助触控压在所有内容之上（除安装层），消息中心 / 提示面板打开时也能操作
        TouchSimLayer { anchors.fill: parent; z: 72 }
    }
}
