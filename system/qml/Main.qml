import QtQuick
import QtQuick.Window
import QtWayland.Compositor
import QtWayland.Compositor.XdgShell
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Layers

/*!
    Main.qml —— Zaiyi CarOS 桌面合成器

    嵌套合成器：开发时作为普通 Qt 窗口嵌在 WSLg 里跑，真机上用 eglfs/DRM 全屏输出。
    分辨率锁定：桌面逻辑分辨率固定在设计基准，窗口超出后只整体等比缩放，
    保证 ZUI 排版比例始终是设计稿那一套（不会被窗口拉成竖的）。
    需要自己适应尺寸的只有安卓窗口 —— 见 AndroidDisplay.qml 的虚拟显示器通道。

    层级（z 从低到高）：
      10  BackgroundLayer   壁纸
      20  HomeLayer         应用网格 + 页码指示器
      25  clientLayer       ★ 客户端窗口（第三方应用 / Waydroid 的 Wayland 表面）
      30  AppWindowLayer    内置应用与系统面板（设置 / 应用商城）
      40  DockLayer         左侧 Dock
      50  DockPopupLayer    Dock 浮窗（控制中心）
      60  ToastLayer        提示条

    socketName 必须与 main.cpp 里的 kCompositorSocket 一致（wayland-zc）。
*/
WaylandCompositor {
    id: compositor

    socketName: "wayland-zc"

    // 第三方应用不要自己画标题栏（GTK/Qt 默认的 CSD 顶栏会被去掉）。
    // 协商为"服务端装饰"后，支持 xdg-decoration 的客户端就不再绘制 CSD；
    // 少数客户端（Chromium 系、部分 GTK）仍会画自己的 CSD 阴影/圆角，
    // 那些阴影不属于窗口内容 —— 客户端这边由 windowGeometry 去掉（见 clientComponent）。
    XdgDecorationManagerV1 {
        preferredMode: XdgToplevel.ServerSideDecoration
    }

    // ── 分屏槽位 ────────────────────────────────────────────
    // 分屏时左边一定是壳应用（媒体 / 设置 / ZUI 包），客户端窗口（第三方 /
    // 安卓）落在另一半；两个都是客户端的情况不会出现（安卓只有一个前台任务）。
    // 左半屏还是「半屏主页」时也一样：壳应用占左边，客户端占右边。
    readonly property bool clientOnLeft: DesktopState.splitActive
                                         && !(DesktopState.splitLeft
                                              && (DesktopState.splitLeft.kind === "builtin"
                                                  || DesktopState.splitLeft.kind === "zui"))

    // 客户端窗口该占哪一半（"" = 全屏）
    readonly property string clientPane: DesktopState.splitActive
                                         ? (clientOnLeft ? "left" : "right") : ""

    // 槽位矩形（相对内容区）；side 为空 = 整块内容区。
    // 竖屏统一上下分屏（首槽在上、尾槽在下），横屏仍是左右分屏。
    function paneRect(side) {
        const w = clientLayer ? clientLayer.width : 0
        const h = clientLayer ? clientLayer.height : 0
        if (!DesktopState.splitActive || side === "")
            return Qt.rect(0, 0, w, h)
        const r = Math.max(0.2, Math.min(0.8, DesktopState.splitRatio))
        if (DisplayLayout.splitVertical) {
            const th = Math.round(h * r)
            return side === "right" ? Qt.rect(0, th, w, h - th) : Qt.rect(0, 0, w, th)
        }
        const lw = Math.round(w * r)
        return side === "right" ? Qt.rect(lw, 0, w - lw, h) : Qt.rect(0, 0, lw, h)
    }

    // 分屏时安卓落在哪一半（"" = 不在分屏 / 这一半不是安卓）。
    // 安卓在单窗口模式下是一整块表面，Android 内部并不知道桌面窗口 / 槽位变了；
    // 所以全屏与分屏都要把安卓自己的"屏幕尺寸"跟上（见 androidTargetSize）。
    readonly property string androidPaneSide: {
        if (!DesktopState.splitActive)
            return ""
        if (DesktopState.splitLeft && DesktopState.splitLeft.kind === "apk")
            return "left"
        if (DesktopState.splitRight && DesktopState.splitRight.kind === "apk")
            return "right"
        return ""
    }

    // 安卓现在是否真的在桌面上：全屏时前台是安卓应用，或分屏里有一半是安卓。
    // 只有它确实在屏幕上才去调 wm size —— 回主页 / 被收起时不动，避免无谓的配置变更。
    readonly property bool androidOnScreen: {
        if (DesktopState.clientsHidden)
            return false
        if (DesktopState.splitActive)
            return androidPaneSide !== ""
        const app = DesktopState.foregroundApp
        return !!app && (app.kind === "apk" || !!app.package)
    }

    // 安卓这一块该按多大渲染：见 win.androidArea / win.androidRenderScale
    // （定义在窗口上，因为要读 pixelScale 与屏幕 DPR）。
    // 实例化放在文件末尾：那时窗口已经建好，绑定不会读到空 id。

    // 给客户端下发"应用区"配置：尺寸 = 它那一半（全屏时就是整个内容区），普通窗口状态。
    // ★ 不用 FullscreenState：那会让 Chromium 连自己的标签栏/工具栏一起隐藏。
    //   这里保留客户端自己的窗口内容（浏览器标签页等），只由合成器这一侧
    //   去掉系统默认装饰（标题栏 / 关闭、最小化、最大化按钮 / CSD 阴影）。
    function configureAppArea(toplevel) {
        if (!toplevel)
            return
        const r = paneRect(clientPane)
        toplevel.sendConfigure(Qt.size(r.width, r.height), [])
    }

    // ── AI Agent 扩展点 ────────────────────────────────────────
    // 协议与字段说明见 README「AI Agent 接口」。
    // C++ 的 AgentBridge 只负责采集 / 传输，业务语义全部在这里：
    //   新增能力 → Intents.register(...)，不需要改 C++，也不需要改 Shell 结构。

    //! 返回当前注册的全部 Intent 元数据（AgentBridge::intents 会调用它）
    function agentIntents() {
        return Intents.list()
    }

    /*!
        执行 Agent 动作请求（业务动作入口）。

        已实现：action === "invoke" → 调用应用注册的 Intent。
        说明  ：click / input / set 是元素级通用操作，由 C++ 的 AgentBridge
                直接实现（注入真实鼠标事件 / 写属性），不会转发到这里；
                这里只承接 invoke 等业务语义动作。
    */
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

    /*!
        Agent 降级操控的源码入口：返回应用的安装目录（AgentBridge::source 调用）。

        只有 ZUI 应用包（Shell 内加载的 QML 源码）可读；内置面板 / 外部进程
        应用返回 ""，AgentBridge 会如实报告 source-unavailable。
    */
    function agentAppDir(appId) {
        const app = Apps.findById(appId)
        if (!app || app.kind !== "zui")
            return ""
        return app.dest || ""
    }

    // 系统级 Intent：最小但真实可用的动作集，同时也是应用 Intent 的写法示例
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
                // 安装是异步的；结果通过 installFinished → 商城 / 注册表刷新体现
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
        Intents.register({
            id: "system.nextPage",
            title: "下一页",
            description: "主屏向后翻一页",
            perform: function () {
                DesktopState.currentPage = Math.min(DesktopState.currentPage + 1,
                                                    Apps.pageCount - 1)
                return { ok: true, page: DesktopState.currentPage }
            }
        })
        Intents.register({
            id: "system.prevPage",
            title: "上一页",
            description: "主屏向前翻一页",
            perform: function () {
                DesktopState.currentPage = Math.max(DesktopState.currentPage - 1, 0)
                return { ok: true, page: DesktopState.currentPage }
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

    WaylandOutput {
        compositor: compositor
        sizeFollowsWindow: true

        window: Window {
            id: win

            // 无系统标题栏 / 边框 / 关闭-最小化-最大化按钮：
            // 窗口框架仍然保留（不是全屏），只是不再有系统默认控制组件。
            // 真机 eglfs/DRM 下本来就没有装饰，这条主要影响开发时的 WSLg 窗口。
            flags: Qt.Window | Qt.FramelessWindowHint

            // ── 方向与分辨率锁定 ────────────────────────────────
            // 输出方向决定设计画布：竖屏用旋转后的 834×1194，横屏仍是 1194×834。
            // 初始大小 = 画布等比放进屏幕（不超过 1:1），这就是锁定基准 lockW×lockH。
            // · 窗口 ≥ 基准：桌面逻辑分辨率固定在基准，内容整体等比放大贴合窗口
            // · 窗口 < 基准：照旧随窗口自由自适应（竖屏直接铺满，避免留黑边）
            readonly property bool portraitScreen: Screen.height > Screen.width
            readonly property real designW: portraitScreen ? Theme.designHeight
                                                           : Theme.designWidth
            readonly property real designH: portraitScreen ? Theme.designWidth
                                                           : Theme.designHeight
            readonly property real initialScale: Math.min(
                1, Screen.width / designW, Screen.height / designH)
            readonly property real lockW: Math.round(designW * initialScale)
            readonly property real lockH: Math.round(designH * initialScale)

            width: lockW
            height: lockH
            visible: true
            title: "Zaiyi CarOS Desktop"
            color: Tokens.background

            // 桌面逻辑尺寸：横屏逐轴封顶在锁定分辨率；竖屏铺满窗口
            readonly property real deskW: Math.max(1, portraitScreen ? width
                                                                     : Math.min(width, lockW))
            readonly property real deskH: Math.max(1, portraitScreen ? height
                                                                     : Math.min(height, lockH))
            // 整体缩放系数：超过锁定分辨率时 >1（只放大、不改分辨率），否则恒为 1
            readonly property real pixelScale: Math.min(width / deskW, height / deskH)

            // ── 自适应分辨率 ──────────────────────────────────
            // 桌面逻辑尺寸相对设计画布的比例。写进 Tokens 之后，
            // 所有间距 / 圆角 / 字号 / 几何令牌都会跟着变；窗口超过锁定分辨率后
            // 逻辑尺寸固定，uiScale 也就不再变（整体缩放交给 pixelScale）。
            readonly property real uiScale: Math.max(0.35, Math.min(
                deskW / designW, deskH / designH))
            onUiScaleChanged: Tokens.uiScale = uiScale
            // 视口尺寸写进 DisplayLayout：方向判定与导航栏 / 内容区几何都由它计算
            onDeskWChanged: DisplayLayout.viewportWidth = deskW
            onDeskHChanged: DisplayLayout.viewportHeight = deskH
            Component.onCompleted: {
                Tokens.uiScale = uiScale
                DisplayLayout.viewportWidth = deskW
                DisplayLayout.viewportHeight = deskH
            }

            // ── 安卓虚拟显示器（唯一的分辨率来源，见 AndroidDisplay.qml）────
            // 渲染比例：桌面逻辑尺寸 → 安卓实际占用的像素。桌面锁定时窗口放大
            // 只是整体缩放，但这块画面本来就占那么多物理像素 —— 让安卓按物理
            // 像素渲染、合成器再缩回去，文字才不会跟着变糊（VMware 式）。
            // 上限 2×：再高对安卓只是白烧性能，肉眼也看不出差别。
            readonly property real androidRenderScale: Math.max(1, Math.min(
                2, pixelScale * (screen ? screen.devicePixelRatio : 1)))

            // 安卓这一块该按多大渲染：全屏 = 整块内容区，分屏 = 安卓那一半
            // （宽 < 高 → Android 自动走竖屏），再乘渲染比例。
            readonly property rect androidArea: {
                if (!compositor.androidOnScreen)
                    return Qt.rect(0, 0, 0, 0)
                const r = compositor.paneRect(compositor.androidPaneSide)
                const s = androidRenderScale
                return Qt.rect(0, 0, Math.round(r.width * s), Math.round(r.height * s))
            }

            // 桌面内容根：锁定分辨率下整体等比缩放，居中，余量露出窗口底色
            Item {
                id: desk
                anchors.centerIn: parent
                width: win.deskW
                height: win.deskH
                scale: win.pixelScale
                transformOrigin: Item.Center

                BackgroundLayer { anchors.fill: parent; z: 10 }
                HomeLayer       { id: homeLayer; anchors.fill: parent; z: 20 }

                // 客户端窗口层：第三方应用 / Waydroid 的表面渲染在这里。
                // 和内置应用窗口使用**完全相同的一套窗口行为**：
                //   · 同一块内容区（Dock 右侧，跟随窗口尺寸变化）；
                //   · 同样的入场/退场动画（只淡入淡出，不做位移）；
                //   · 同样受"同一时间只有一个前台应用"约束（面板打开时收起）。
                // clip 保证任何客户端窗口都不会压到 Dock。
                Item {
                    id: clientRoot
                    x: DisplayLayout.contentX
                    y: DisplayLayout.contentY
                    width: DisplayLayout.contentWidth
                    height: DisplayLayout.contentHeight
                    z: 25

                    // 与内置应用的窗口生命周期一致：Home / 打开内置应用时收起。
                    // ★ 只用透明度淡入淡出，不做位移 —— 第三方应用必须像 ZUI 应用
                    //   一样"就在这块区域里"，不能有窗口被甩来甩去的观感。
                    property real appear: DesktopState.clientsHidden ? 0 : 1
                    Behavior on appear {
                        NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
                    }
                    visible: appear > 0.001
                    opacity: appear

                    Item {
                        id: clientLayer
                        anchors.fill: parent
                        clip: true

                        // 内容区尺寸变了（换分辨率 / 改分屏比例）→ 重新告诉客户端它该多大。
                        // 注意：窗口超过锁定分辨率后 deskW/deskH 封顶不变，这里不会触发，
                        // 客户端 configure 尺寸跟着锁定；安卓的虚拟显示器由 AndroidDisplay
                        // 自己盯着 androidArea 变化，不需要在这里驱动。
                        onWidthChanged: reflowClients()
                        onHeightChanged: reflowClients()

                        function reflowClients() {
                            var list = compositor.liveClients()
                            for (var i = 0; i < list.length; ++i) {
                                if (list[i].reflow)
                                    list[i].reflow()
                            }
                        }
                    }
                }

                AppWindowLayer  { id: appWindowLayer; anchors.fill: parent; z: 30 }
                SplitGestureLayer { anchors.fill: parent; z: 31 }

                DockLayer       { anchors.fill: parent; z: 40 }

                DockPopupLayer  { anchors.fill: parent; z: 50 }
                KeyboardLayer   { z: 58 }
                ToastLayer      { anchors.fill: parent; z: 60 }
                WakeHintLayer   { anchors.fill: parent; z: 62 }
                // 下拉消息中心（含顶部手势与辅助胶囊入口）
                NotificationLayer { id: notificationLayer; anchors.fill: parent; z: 64 }

                // 辅助触控压在所有内容之上（除设置 / 安装层），
                // 消息中心、提示面板打开时同样可操作。
                TouchSimLayer   { anchors.fill: parent; z: 72 }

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

                // 首次开机安装：出厂镜像里的系统文件还没落盘时盖在最上层，
                // 装完（Host 重启进程）后自然不再出现。
                InstallerLayer { anchors.fill: parent; z: 85 }

                // 应用首次申请权限的确认弹窗：必须盖住一切，用户做出选择才能继续
                PermissionPromptLayer { anchors.fill: parent; z: 88 }
            }
        }
    }

    // 屏幕键盘要往合成器的默认 seat 注入按键；把 seat 交给平台层（Host）。
    // 这样键盘按下的键会送进当前获得键盘焦点的客户端 ——
    // Linux 原生应用和安卓窗口都是 Wayland 客户端，走的是同一条路。
    Component.onCompleted: {
        if (defaultSeat)
            Platform.setWaylandSeat(defaultSeat)

        // 系统级 Intent（Agent 通过 invoke 调用）
        registerSystemIntents()

        // 把"业务入口"与"元素采集起点"交给 AgentBridge。
        // typeof 保护：纯 QML 原型（run.py）里没有 Agent 这个 context property。
        if (typeof Agent !== "undefined")
            Agent.attach(compositor, desk)

        // 模拟触控：注册场景根 / 应用窗口层 / 客户端内容区；
        // 并把根窗口交给宿主，滑动手势以此为基准经 QPA 通道注入。
        TouchSim.registerRoots(desk, appWindowLayer, clientRoot, homeLayer, notificationLayer)
        Platform.setEventWindow(win)
    }
    // 默认 seat 可能稍后才就绪，补一次绑定
    onDefaultSeatChanged: {
        if (defaultSeat)
            Platform.setWaylandSeat(defaultSeat)
    }

    // ── 客户端窗口 ────────────────────────────────────────
    // 用一张显式的 键->item 表来跟踪客户端窗口。
    // 为什么不遍历 clientLayer.children：实测安卓的 ShellSurfaceItem 会被 Qt 从
    // children 里挪走（安卓带 subsurface），遍历 children 直接看不到它。
    // 为什么不在表面销毁回调里删表：那会在 Wayland 的信号栈里做 JS 求值，实测崩溃。
    //   → 改成：表里允许残留已销毁的 item，由主线程定时器"探测"后清理 ——
    //     item 被销毁后读它的属性只会得到 undefined / null，探测是安全可捕获的。
    property int nextClientId: 1
    property var clients: ({})        // key -> item
    property var reportedKeys: ({})   // 已经上报过"有内容"的 key

    // 返回所有还活着的客户端 item，顺手把已销毁的从表里摘掉
    function liveClients() {
        var out = []
        for (var key in clients) {
            var item = clients[key]
            var ok = false
            try { ok = !!item && item.clientKey === key } catch (e) { ok = false }
            if (ok)
                out.push(item)
            else
                delete clients[key]      // 已销毁（读属性会得到 undefined/null），摘掉即可
        }
        return out
    }

    function findItemForSurface(surface) {
        var list = liveClients()
        for (var i = 0; i < list.length; ++i) {
            if (list[i].shellSurface === surface)
                return list[i]
        }
        return null
    }

    // ★ "画面真的画出来了"的硬证据 —— 必须用**轮询**取，绝不能用信号回调：
    //   表面销毁时，Qt 一边发信号一边让 Connections.target 失效；
    //   在信号回调里重新求值 target（"shellSurface ? shellSurface.surface : null"）
    //   会把 Qt 的 notifier 端点链拆坏，实测直接 SIGSEGV（安卓表面销毁时必现）。
    //   所以整条上报路径都放进主线程的定时器里，永远不在 Wayland 的信号回调栈上。
    function syncSurfaceContent() {
        var alive = ({})
        var list = liveClients()
        for (var i = 0; i < list.length; ++i) {
            var item = list[i]
            alive[item.clientKey] = true
            var has = false
            if (item.shellSurface && item.shellSurface.surface)
                has = item.shellSurface.surface.hasContent
            if (item.reportedHas !== has) {
                item.reportedHas = has
                reportedKeys[item.clientKey] = true
                Platform.notifySurfaceContent(item.clientKey, has)
            }
        }
        // 已经消失（或被销毁）的窗口，补一条"没有内容"，别把旧状态一直挂在平台层
        for (var key in reportedKeys) {
            if (!alive[key]) {
                Platform.notifySurfaceContent(key, false)
                delete reportedKeys[key]
            }
        }
    }

    Timer {
        // 300ms：够快，能在客户端窗口刚画出内容时就发现；开销可以忽略（只读几个属性）
        interval: 300
        repeat: true
        running: true
        onTriggered: compositor.syncSurfaceContent()
    }

    XdgShell {
        onToplevelCreated: (toplevel, xdgSurface) => {
            // 关键：主动告诉客户端"你的应用区就是内容区这么大"。
            // 不发 configure 的话，客户端会按合成器输出的默认尺寸建 buffer，
            // 结果就是客户端窗口比内容区宽、只能靠缩放迁就，出现黑边或变形。
            compositor.configureAppArea(toplevel)

            const key = "c" + (compositor.nextClientId++)
                        + (toplevel.appId ? ":" + toplevel.appId : "")
            console.log("[shell] 新客户端窗口:", toplevel.title, toplevel.appId, "->", key)
            const item = clientComponent.createObject(clientLayer, {
                shellSurface: xdgSurface,
                toplevel: toplevel,
                appId: toplevel.appId,
                clientKey: key
            })
            if (item)
                clients[key] = item
            // 安卓的 wm size 可能比会话 / 窗口晚一步就绪：新表面出现时再补一次
            // （非安卓窗口这里是无害的空转，AndroidDisplay 会自行判断）
            androidDisplay.forceSync()
        }

        // 原生应用的下拉框 / 右键菜单 / 自动补全都是 xdg_popup。
        // 不处理的话 Qt 只打印 "xdg_popup_destroy Not implemented"，菜单完全不显示。
        onPopupCreated: (xdgPopup, xdgSurface) => {
            const owner = xdgPopup.parentXdgSurface
                          ? compositor.findItemForSurface(xdgPopup.parentXdgSurface) : null
            // popup 的坐标是"父表面的坐标"，必须挂在真正画表面的 item 上
            // （外层裁剪框的坐标系是槽位坐标，挂错了菜单会飘到别处）。
            const parentItem = owner && owner.surfaceItemRef ? owner.surfaceItemRef
                                                             : (owner || clientLayer)
            popupComponent.createObject(parentItem, {
                shellSurface: xdgSurface,
                x: xdgPopup.anchorRect.x + xdgPopup.offset.x,
                y: xdgPopup.anchorRect.y + xdgPopup.offset.y
            })
        }
    }

    Component {
        id: popupComponent

        ShellSurfaceItem {
            onSurfaceDestroyed: destroy()
        }
    }

    Component {
        id: clientComponent

        // 裁剪框：客户端表面画在里面，超出槽位的部分被裁掉。
        // 为什么外面还要套一层：Item.clip 裁的是"自身边界"，而安卓要裁的是
        // 表面内部的中间一块（逻辑画面），只有外层决定"露出哪一块"才做得到。
        Item {
            id: client

            // 由 XdgShell.onToplevelCreated 注入
            property var shellSurface: null
            property var toplevel: null
            property string appId: ""
            property string clientKey: ""
            // 上一次上报给平台层的"有没有画面"，轮询去重用
            property bool reportedHas: false

            // 供 xdg_popup 定位：真正画表面的 item（坐标系 = 表面坐标）
            readonly property var surfaceItemRef: surfaceItem

            readonly property rect paneRect: compositor.paneRect(compositor.clientPane)

            x: paneRect.x
            y: paneRect.y
            width: paneRect.width
            height: paneRect.height
            clip: true

            // 表面本身（窗口内容）
            ShellSurfaceItem {
                id: surfaceItem
                shellSurface: client.shellSurface

                // 画在"裁剪框"的坐标系里：先按 scale 缩放（原点左上），
                // 再把"要露出的那块"居中放进槽位，并按 windowGeometry 的偏移 +
                // 裁切偏移反向平移。CSD 阴影 / 安卓原生黑边因此落到槽位外，被 clip 掉。
                transformOrigin: Item.TopLeft
                scale: client.scaleX
                x: (client.paneRect.width - client.fittedW) / 2
                   - (client.contentRect.x + client.cropX) * client.scaleX
                y: (client.paneRect.height - client.fittedH) / 2
                   - (client.contentRect.y + client.cropY) * client.scaleY

                // 尺寸一稳定就记一行，方便对照内置应用窗口排查"大小不对"
                onWidthChanged: client.settle()
                onHeightChanged: client.settle()

                // 表面销毁：只做官方示例里那一件事（销毁自己）。
                // ★ 绝不在这个回调里访问单例 / 上下文对象 ——
                //   表面销毁时 QML 作用域正在被拆，那里做任何 JS 求值都可能踩空（实测崩溃）。
                //   "画面消失"的上报交给 compositor.syncSurfaceContent() 的轮询完成。
                onSurfaceDestroyed: client.destroy()
            }

            // 客户端真实内容矩形（xdg_surface.set_window_geometry）。
            // GTK / Chromium 这类客户端会自己画 CSD 阴影和圆角，它们的 buffer
            // 比"窗口"大一圈（例如 Edge 是 1095×876 里嵌 1063×834 的内容）。
            // windowGeometry 正好告诉我们内容在 buffer 里的位置和大小。
            readonly property rect contentRect:
                (surfaceItem.shellSurface && surfaceItem.shellSurface.windowGeometry
                 && surfaceItem.shellSurface.windowGeometry.width > 0)
                ? surfaceItem.shellSurface.windowGeometry
                : Qt.rect(0, 0, surfaceItem.width, surfaceItem.height)
            readonly property int contentW: contentRect.width
            readonly property int contentH: contentRect.height

            // 这个表面是不是安卓。安卓的尺寸**只**由 AndroidDisplay 那条通道决定，
            // 绝不能再用 configure 去改它 —— 两套尺寸互相拉扯就是以前花屏/闪屏的根源。
            readonly property bool androidClient: compositor.androidOnScreen

            // ── 安卓的显示区裁切 ──────────────────────────────
            // Waydroid 的 **Wayland 缓冲尺寸在会话启动时就定死了**
            // （persist.waydroid.width/height），`wm size` 只改 Android 的**逻辑分辨率**。
            // 所以分屏时缓冲还是 1063×834，Android 把 532×834 的逻辑画面 1:1
            // 居中画进缓冲里、四周留黑。把整块缓冲缩到槽位 → 安卓 UI 缩成一半、
            // 满屏黑边。正确做法：按逻辑分辨率把中间那块裁出来，1:1 显示。
            readonly property int logicalW: androidClient ? Platform.androidDisplayWidth : 0
            readonly property int logicalH: androidClient ? Platform.androidDisplayHeight : 0
            readonly property bool cropped: androidClient && appId === ""
                                            && logicalW > 0 && logicalH > 0
                                            && (logicalW < contentW || logicalH < contentH)
            // 逻辑画面在缓冲里的居中偏移
            readonly property int cropX: cropped
                                         ? Math.max(0, Math.round((contentW - logicalW) / 2)) : 0
            readonly property int cropY: cropped
                                         ? Math.max(0, Math.round((contentH - logicalH) / 2)) : 0
            // 实际要显示的那块区域有多大
            readonly property real visualW: cropped ? Math.min(contentW, logicalW) : contentW
            readonly property real visualH: cropped ? Math.min(contentH, logicalH) : contentH

            // 显示区等比缩放进槽位（两个轴同一个系数，绝不拉伸变形；只缩不放）。
            // · 能按 configure 重排的原生客户端：内容尺寸 = 槽位尺寸，scale 恒为 1；
            // · 安卓：wm size 是异步的，生效前拿到的还是旧逻辑尺寸 —— 先等比缩到槽位里，
            //   回填后自动回到 1:1，全程不黑屏、不跳变。
            // ★ 不再有"等对齐才显示"的透明度门控：窗口一有表面就画出来，
            //   尺寸没对齐由缩放兜住。这正是之前"窗口突然消失/闪一下"的来源。
            readonly property real scaleX: Math.min(
                1, Math.min(paneRect.width / Math.max(1, visualW),
                            paneRect.height / Math.max(1, visualH)))
            readonly property real scaleY: scaleX
            readonly property real fittedW: visualW * scaleX
            readonly property real fittedH: visualH * scaleY

            // 分屏状态 / 比例变化：重新下发槽位尺寸。
            // 拖动分隔缝时不下发（只靠缩放实时跟手），
            // 松手才发最终尺寸，避免一帧一次 configure 把安卓客户端拖垮。
            Connections {
                target: DesktopState
                function onSplitActiveChanged() { reflow() }
                function onSplitRatioChanged() {
                    if (!DesktopState.splitDragging)
                        reflow()
                }
                function onSplitDraggingChanged() {
                    if (!DesktopState.splitDragging)
                        reflow()
                }
                function onFullSlotChanged() { reflow() }
            }

            // 有些客户端（如 Chromium 系）会忽略首次 configure、自己挑一个默认窗口尺寸。
            // 等它把真实尺寸交上来之后，再发一次"你应该是这么大"，多数客户端就会归位，
            // 和内置应用窗口 1:1。最多试 3 次，防止来回抖动。
            property int settleAttempts: 0

            function settle() {
                logGeometry()
                if (!toplevel || contentW <= 0 || contentH <= 0)
                    return
                if (androidClient)
                    return          // 安卓的尺寸归 AndroidDisplay 管，configure 一律不发
                if (contentW === paneRect.width && contentH === paneRect.height)
                    return
                if (settleAttempts >= 3)
                    return
                settleAttempts++
                compositor.configureAppArea(toplevel)
            }

            // 内容区尺寸变了：允许重新尝试若干次 configure
            function reflow() {
                settleAttempts = 0
                geometryLogs = 0
                settle()
            }

            function logGeometry() {
                if (contentW <= 0 || contentH <= 0 || geometryLogs >= 5)
                    return
                geometryLogs++
                console.log("[shell] 客户端窗口 内容", contentW + "x" + contentH,
                            "放在", Math.round(surfaceItem.x) + "," + Math.round(surfaceItem.y),
                            "| buffer", surfaceItem.width + "x" + surfaceItem.height,
                            "| 内容区", paneRect.width + "x" + paneRect.height,
                            "| 显示", visualW + "x" + visualH,
                            "| 缩放", scaleX.toFixed(2),
                            cropped ? "（安卓：按逻辑分辨率裁切）"
                                    : (contentW === paneRect.width && contentH === paneRect.height)
                                      ? "（1:1 铺满）"
                                      : "（等比缩放到槽位：等它按 configure / wm size 重排）")
            }
            property int geometryLogs: 0
        }
    }

    // 安卓的"虚拟显示器"：桌面只告诉它该占多大（win.androidArea），其余
    // 防抖 / 提交 / 失败保留全部收在组件里（见 AndroidDisplay.qml）。
    // 以后修安卓显示问题只改那个文件。
    // 放在文件末尾：窗口与内容区此时都已建好，绑定不会读到空 id。
    AndroidDisplay {
        id: androidDisplay
        onScreen: compositor.androidOnScreen
        area: win.androidArea
        onCommitted: function (w, h) {
            console.log("[android] 虚拟显示器", w + "x" + h, h > w ? "（竖屏）" : "（横屏）")
        }
    }
}
