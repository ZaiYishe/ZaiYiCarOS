pragma Singleton
import QtQuick

/*!
    Platform —— 平台能力门面

    宿主（C++ 的 zc-desktop）会注入一个 context property 叫 Host；
    没有宿主时（纯 QML 原型 / PySide6）自动退化为内置模拟实现，
    所以同一套界面在原型和真机上都能跑。

    Host 需要提供的接口：
        属性  cpuUsage / memUsage / memUsedMb / memTotalMb / temperatureC
              networkOnline / networkInterface / networkIp
              netRxBytesPerSec / netTxBytesPerSec
        信号  statsChanged / usbChanged / installProgress(path, pct, msg)
              installFinished(path, ok, msg)
        方法  getString(key, def) / setString(key, value)
              scanUsbPackages() -> [{name, path, kind, sizeMb}]
              install(path, kind)
              installedApps() -> [{id, name, kind, exec, accent}]
              launchApp(exec) -> bool
              scanSystemUpdates() -> [{name, path, sizeBytes, sizeText}]
              checkSystemUpdate(path) / applySystemUpdate(path) / clearSystemUpdate()
              systemUpdateChecking / systemUpdating / systemUpdatePercent
              systemUpdatePhase / systemUpdateDetail / systemUpdateError
              systemUpdateCandidate -> {ok, version, arch, compatible, newer, ...}
*/
QtObject {
    id: platform

    readonly property bool hasHost: {
        try { return (typeof Host !== "undefined") && Host !== null }
        catch (e) { return false }
    }

    // ── 成品版本 / 出品方 ───────────────────────────────
    // 权威来源是 system/CMakeLists.txt 的 project(... VERSION ...)：
    // 合成器里由 Host 报上来；纯 QML 原型（run.py，没有宿主）用下面的兜底值。
    readonly property string version: hasHost ? Host.version : "0.3.8"
    readonly property string vendor: hasHost ? Host.vendor : "Zaiyi© 载异社"

    // ── 开发者模式 ──────────────────────────────────────
    // ZC_DEV=1 启动才为真；本机 AI 的调试页只在这里出现，普通用户看不到。
    readonly property bool developerMode: hasHost ? Host.developerMode : false

    // ── 系统负载 ────────────────────────────────────────
    property real cpuUsage: 0
    property real memUsage: 0
    property real memUsedMb: 0
    property real memTotalMb: 0
    property real temperatureC: -1

    // ── 网络 ───────────────────────────────────────────
    // 默认路由网卡 + 实时吞吐；历史数组供控制中心画流量折线缩略。
    property bool networkOnline: false
    property string networkInterface: ""
    property string networkIp: ""
    property real netRxBytesPerSec: 0
    property real netTxBytesPerSec: 0
    property var netRxHistory: []
    property var netTxHistory: []
    readonly property int netHistoryLength: 40

    // ── U 盘 ───────────────────────────────────────────
    property var usbPackages: []
    readonly property bool usbHasPackages: usbPackages.length > 0

    // ── 安装 ───────────────────────────────────────────
    property string installPath: ""
    property real installProgress: 0
    property string installMessage: ""
    property bool installing: false
    property bool installOk: true

    // ── 已安装应用注册表 ────────────────────────────────
    property var installedApps: []

    // ── 卸载 ───────────────────────────────────────────
    property string uninstallingId: ""
    readonly property bool uninstalling: uninstallingId !== ""

    // ── 提示条 ─────────────────────────────────────────
    property string toast: ""

    // ── 应用存储 ───────────────────────────────────────
    // 清理完成是异步的（安卓 pm clear），用信号把结果交回设置页。
    signal appStorageCleared(string id, string scope, bool ok, string message)

    // ── 系统更新 ───────────────────────────────────────
    // 更新包（*.zcupd）由 system/make-update.sh 生成；安装器只替换系统运行时，
    // 不会删除个人设置、已装应用、安卓子系统数据或模型。
    readonly property bool systemUpdateSupported: hasHost && typeof Host.applySystemUpdate === "function"
    readonly property bool systemUpdateChecking:
        (hasHost && Host.systemUpdateChecking !== undefined) ? Host.systemUpdateChecking : false
    readonly property bool systemUpdating:
        (hasHost && Host.systemUpdating !== undefined) ? Host.systemUpdating : false
    readonly property real systemUpdatePercent:
        (hasHost && Host.systemUpdatePercent !== undefined) ? Host.systemUpdatePercent : 0
    readonly property string systemUpdatePhase:
        (hasHost && Host.systemUpdatePhase !== undefined) ? Host.systemUpdatePhase : "idle"
    readonly property string systemUpdateDetail:
        (hasHost && Host.systemUpdateDetail !== undefined) ? Host.systemUpdateDetail : ""
    readonly property string systemUpdateError:
        (hasHost && Host.systemUpdateError !== undefined) ? Host.systemUpdateError : ""
    readonly property var systemUpdateCandidate:
        (hasHost && Host.systemUpdateCandidate !== undefined) ? Host.systemUpdateCandidate : ({})

    readonly property Timer _statsTimer: Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: platform.refreshStats()
    }

    readonly property Timer _toastTimer: Timer {
        interval: 2600
        onTriggered: platform.toast = ""
    }

    // 无宿主时的演示数据：平滑起伏，避免看起来像坏了
    property real _phase: 0

    function refreshStats() {
        if (!hasHost) {
            _phase += 0.12
            cpuUsage = 0.18 + 0.12 * Math.sin(_phase)
            memUsage = 0.46 + 0.03 * Math.sin(_phase * 0.7)
            memTotalMb = 8192
            memUsedMb = memTotalMb * memUsage
            temperatureC = 42 + 3 * Math.sin(_phase * 0.5)
            networkOnline = true
            networkInterface = "eth0"
            networkIp = "192.168.1.20"
            netRxBytesPerSec = 48000 + 36000 * Math.sin(_phase * 1.7)
            netTxBytesPerSec = 12000 + 9000 * Math.sin(_phase * 1.3 + 1.2)
        } else {
            try {
                cpuUsage = Host.cpuUsage
                memUsage = Host.memUsage
                memUsedMb = Host.memUsedMb
                memTotalMb = Host.memTotalMb
                temperatureC = Host.temperatureC
                networkOnline = Host.networkOnline
                networkInterface = Host.networkInterface
                networkIp = Host.networkIp
                netRxBytesPerSec = Host.netRxBytesPerSec
                netTxBytesPerSec = Host.netTxBytesPerSec
            } catch (e) {}
        }
        _pushNetHistory(netRxBytesPerSec, netTxBytesPerSec)
    }

    // 每秒一个采样点，保留最近 netHistoryLength 个（40 秒）
    function _pushNetHistory(rx, tx) {
        var rxh = netRxHistory.slice()
        var txh = netTxHistory.slice()
        rxh.push(Math.max(0, rx))
        txh.push(Math.max(0, tx))
        while (rxh.length > netHistoryLength) rxh.shift()
        while (txh.length > netHistoryLength) txh.shift()
        netRxHistory = rxh
        netTxHistory = txh
    }

    // 吞吐量的人话格式：B/s → KB/s → MB/s
    function netRateText(bps) {
        if (bps >= 1048576)
            return (bps / 1048576).toFixed(1) + " MB/s"
        if (bps >= 1024)
            return (bps / 1024).toFixed(1) + " KB/s"
        return Math.round(bps) + " B/s"
    }

    function scanUsb() {
        if (!hasHost) { usbPackages = []; return }
        try { usbPackages = Host.scanUsbPackages() } catch (e) { usbPackages = [] }
    }

    function install(pkg) {
        if (!hasHost || installing) return
        installing = true
        installOk = true
        installPath = pkg.path
        installProgress = 0.02
        installMessage = ""
        try { Host.install(pkg.path, pkg.kind) }
        catch (e) { installing = false; installOk = false; installMessage = String(e) }
    }

    function refreshInstalled() {
        if (!hasHost) { installedApps = []; return }
        try { installedApps = Host.installedApps() } catch (e) { installedApps = [] }
    }

    // 卸载：真正干活的是 Host，这里只负责节流 + 结果提示。
    // 结果是异步回来的，所以不能在这里把列表删掉充数，等 uninstallFinished 再刷新。
    function uninstall(id) {
        if (!hasHost || !id || uninstalling)
            return
        uninstallingId = id
        try { Host.uninstallApp(id) }
        catch (e) { uninstallingId = ""; showToast(String(e)) }
    }

    function launch(exec) {
        if (!hasHost || !exec) return false
        try { return Host.launchApp(exec) } catch (e) { return false }
    }

    // 应用存储：本体 / 数据 / 缓存 / AI 上下文（见 Host::appStorageInfo 注释）
    function appStorageInfo(id) {
        if (!hasHost || !id) return ({})
        try { return Host.appStorageInfo(String(id)) } catch (e) { return ({}) }
    }

    // scope: "data" | "cache" | "ai" | "all"
    function clearAppStorage(id, scope) {
        if (!hasHost || !id) return false
        try { return Host.clearAppStorage(String(id), String(scope || "all")) }
        catch (e) { return false }
    }

    // 扫描 U 盘 Carplay_App 与本地更新目录里的 *.zcupd
    function scanSystemUpdates() {
        if (!systemUpdateSupported) return []
        try { return Host.scanSystemUpdates() } catch (e) { return [] }
    }

    function checkSystemUpdate(path) {
        if (!systemUpdateSupported || !path) return
        try { Host.checkSystemUpdate(String(path)) } catch (e) {}
    }

    function applySystemUpdate(path) {
        if (!systemUpdateSupported || !path || systemUpdating) return
        try { Host.applySystemUpdate(String(path)) } catch (e) {}
    }

    function clearSystemUpdate() {
        if (!systemUpdateSupported) return
        try { Host.clearSystemUpdate() } catch (e) {}
    }

    function bytesText(bytes) {
        var value = Number(bytes)
        if (!isFinite(value) || value < 0) return "—"
        if (value < 1024) return value + " B"
        var kb = value / 1024
        if (kb < 1024) return kb.toFixed(1) + " KB"
        var mb = kb / 1024
        if (mb < 1024) return mb.toFixed(1) + " MB"
        return (mb / 1024).toFixed(1) + " GB"
    }

    // 该安装包对应的应用是否已经装过（按来源路径比对）
    function isInstalledPath(path) {
        for (var i = 0; i < installedApps.length; ++i)
            if (installedApps[i].srcPath === path)
                return true
        return false
    }

    // 安装包类型 → 短标签（角标用）
    function kindShort(kind) {
        switch (kind) {
        case "apk": return "APK"
        case "deb": return "DEB"
        case "rpm": return "RPM"
        case "appimage": return "APP"
        case "targz": return "TAR"
        case "zui": return "ZUI"
        default: return String(kind).toUpperCase()
        }
    }

    // 安装包类型 → 语言化名称
    function kindLabel(kind) {
        switch (kind) {
        case "apk": return Lang.t("android_app")
        case "deb": return "Debian"
        case "rpm": return "RPM"
        case "appimage": return "AppImage"
        case "targz": return "tar.gz"
        case "zui": return "ZUI App"
        default: return String(kind)
        }
    }

    // ── Android 侧（Waydroid）────────────────────────────
    // unsupported / notinstalled / stopped / running
    property string waydroidState: "unknown"
    property bool waydroidBusy: false
    property var waydroidAppsList: []

    readonly property bool waydroidReady: waydroidState === "running"

    // ── 安卓启动进度（真实数据，来自 C++ 侧状态机）──────────
    // phase: idle/starting/booting/ready/display/running/...
    // ★ 只有 running 才代表"应用真的能跑起来"：
    //   ready/display 都只是服务层就绪，画面还没到桌面。
    property real androidBootProgress: 0
    property string androidPhase: "idle"
    property string androidPhaseDetail: ""        // 为什么还没就绪（给人看的一句话）
    readonly property bool androidBooting: androidPhase === "starting"
                                           || androidPhase === "booting"
                                           || androidPhase === "ready"
                                           || androidPhase === "display"
    // 应用真的能跑起来了（画面已经到桌面）
    readonly property bool androidUsable: androidPhase === "running"

    // 加载到 90% 并等完设定秒数后由宿主置位：Dock 不再显示启动进度
    property bool androidBootPromptMuted: false

    // ── 语音唤醒 ─────────────────────────────────────────
    // 状态：off / starting / running / unavailable（运行时由宿主进程上报）
    property string voiceWakeStatus: "off"
    signal wakeWordDetected(double probability)

    // ── U 盘媒体文件 ─────────────────────────────────────
    property var usbMedia: []

    // ── 系统音量 / 外部播放（Linux wpctl + MPRIS，安卓 keyevent）─
    property real systemVolume: -1                // -1 = 未知
    property bool linuxMediaActive: false
    property string linuxMediaTitle: ""
    property string linuxMediaArtist: ""
    property bool androidMediaActive: false

    // "一般播放"（非本机媒体 App）是否正在发生 → Dock 胶囊切外部播放形态
    readonly property bool externalMediaActive: linuxMediaActive || androidMediaActive
    readonly property string externalMediaTitle:
        linuxMediaActive ? (linuxMediaArtist !== "" ? linuxMediaArtist + " · " + linuxMediaTitle
                                                    : linuxMediaTitle) : ""
    readonly property string externalMediaSource: linuxMediaActive ? "linux"
                                             : (androidMediaActive ? "android" : "")

    function _syncWaydroid() {
        if (!hasHost) { waydroidState = "unsupported"; return }
        try { waydroidState = Host.waydroidState } catch (e) {}
        // 会话没在跑：安卓的显示尺寸回到原生，清掉缓存（否则合成器会按旧尺寸铺满）
        if (waydroidState !== "running") {
            androidDisplayWidth = 0
            androidDisplayHeight = 0
        }
        if (waydroidState === "running") {
            waydroidBusy = false
            refreshWaydroidApps()
        }
    }

    // 只读缓存，不触发扫描：真正的扫描在 C++ 后台异步做，完成后推 waydroidAppsChanged。
    // 这样 UI 线程永远不会被 Waydroid 的 shell 调用冻住。
    function refreshWaydroidApps() {
        if (!hasHost) { waydroidAppsList = []; return }
        try { waydroidAppsList = Host.waydroidApps } catch (e) { waydroidAppsList = [] }
    }

    function waydroidStart() {
        if (!hasHost) return
        waydroidBusy = true
        try { Host.waydroidStartSession() } catch (e) { waydroidBusy = false }
    }

    function waydroidStop() {
        if (!hasHost) return
        waydroidBusy = false
        try { Host.waydroidStopSession() } catch (e) {}
    }

    function waydroidLaunch(pkg) {
        if (!hasHost || !pkg) return false
        try { return Host.waydroidLaunch(pkg) } catch (e) { return false }
    }

    // ── 安卓显示尺寸（分屏时让安卓按半屏重排）──────────
    // 0 = 原生尺寸（或者这次没改成）；非 0 表示安卓现在以为自己的屏幕是这个尺寸。
    // 合成器据此决定：安卓表面是"等比缩进槽位"，还是"铺满槽位"。
    property int androidDisplayWidth: 0
    property int androidDisplayHeight: 0

    // w / h 传 0 表示恢复原生尺寸
    function waydroidSetDisplaySize(w, h) {
        if (!hasHost) return
        try { Host.waydroidSetDisplaySize(w | 0, h | 0) } catch (e) {}
    }

    // 安卓应用不再前台（回主页 / 打开内置应用）：宿主开始 15 秒后台宽限，
    // 超时仍未重新打开就 force-stop —— 保证 Android 里不留占用。
    function androidAppLeftForeground() {
        if (!hasHost) return
        try { Host.waydroidAppLeftForeground() } catch (e) {}
    }

    // ── 语音唤醒 ────────────────────────────────────────
    function setVoiceWakeEnabled(on) {
        if (!hasHost) return
        try { Host.setVoiceWakeEnabled(!!on) } catch (e) {}
    }

    //! 仅调试：无麦克风环境模拟一次唤醒，验证底部提示 UI
    function simulateWakeWord() {
        if (!hasHost) return
        try { Host.simulateWakeWord() } catch (e) {}
    }

    // ── ZUI 应用设置（声明式，系统设置中心统一管理）────────
    function appSettingGet(appId, key, def) {
        if (!hasHost) return def
        try { return Host.appSettingGet(appId, key, def) } catch (e) { return def }
    }

    function appSettingSet(appId, key, value) {
        if (!hasHost) return
        try { Host.appSettingSet(appId, key, value) } catch (e) {}
    }

    // ── ZUI 应用权限（声明式，系统设置中心统一管理）────────
    function permissionGet(appId, name) {
        if (!hasHost)
            return { name: name, declared: false, granted: false,
                     banner: false, importance: "default" }
        try { return Host.permissionGet(appId, name) } catch (e) {
            return { name: name, declared: false, granted: false,
                     banner: false, importance: "default" }
        }
    }

    function permissionSet(appId, name, key, value) {
        if (!hasHost) return
        try { Host.permissionSet(appId, name, key, value) } catch (e) {}
    }

    function waydroidKey(name) {
        if (!hasHost) return
        try { Host.waydroidKey(name) } catch (e) {}
    }

    // ── 媒体 / 音量 ──────────────────────────────────────
    function refreshUsbMedia() {
        if (!hasHost) return
        try { Host.refreshUsbMedia() } catch (e) {}
    }

    // 外部（系统级）音量步进：Linux 走 PipeWire，安卓走 keyevent
    function volumeStep(delta) {
        if (!hasHost) return
        try {
            if (androidMediaActive && !linuxMediaActive)
                Host.androidMediaKey(delta > 0 ? "volumeUp" : "volumeDown")
            else
                Host.systemVolumeStep(delta)
        } catch (e) {}
    }

    function volumeSet(value) {
        if (!hasHost) return
        try { Host.systemVolumeSet(value) } catch (e) {}
    }

    function volumeToggleMute() {
        if (!hasHost) return
        try { Host.systemVolumeToggleMute() } catch (e) {}
    }

    // 控制"一般播放"：playpause / next / previous
    function mediaCommand(command) {
        if (!hasHost) return
        try {
            if (linuxMediaActive)
                Host.mprisCommand(command)
            else if (androidMediaActive)
                Host.androidMediaKey(command)
        } catch (e) {}
    }

    // ── 文件系统（文件管理器 / 本地媒体库）──────────────────
    // Host 的 fs* / assoc* / launchWithFile 门面。
    // 同步的只有 fsList/fileExists（本地小目录）；搜索与复制是异步的，
    // 结果经下面的属性与信号回来。无宿主时全部如实退化（空 / false）。
    property var searchResults: []
    property string searchRoot: ""
    property string searchQuery: ""
    property bool searching: false
    property real copyPct: -1            // -1 = 没有复制任务在跑
    property string copyDst: ""

    signal searchDone()                  // searchResults 已更新
    signal copyDone(string dst, bool ok, string msg)
    signal fsChangedAt(string dir)       // 某目录内容变了（删除 / 复制完成）

    function homeDir() {
        if (!hasHost) return ""
        try { return Host.homeDir() } catch (e) { return "" }
    }

    function storageRoot() {
        if (!hasHost) return ""
        try { return Host.storageRoot() } catch (e) { return "" }
    }

    function androidSharedDir() {
        if (!hasHost) return ""
        try { return Host.androidSharedDir() } catch (e) { return "" }
    }

    // 白名单根目录：[{key,path}]；系统目录 / 主目录本身不在此列
    function browseRoots() {
        if (!hasHost) return []
        try { return Host.browseRoots() } catch (e) { return [] }
    }

    // path 是否在可浏览范围内（文件管理器与 Files API 共用）
    function isBrowsable(path) {
        if (!hasHost) return false
        try { return Host.isBrowsablePath(path) } catch (e) { return false }
    }

    function fsList(dir) {
        if (!hasHost) return []
        try { return Host.fsList(dir) } catch (e) { return [] }
    }

    function fsSearch(root, query) {
        if (!hasHost) { searchResults = []; searchDone(); return }
        searching = true
        try { Host.fsSearch(root, query) }
        catch (e) { searching = false; searchResults = []; searchDone() }
    }

    function fsDelete(path) {
        if (!hasHost) return false
        try { return Host.fsDelete(path) } catch (e) { return false }
    }

    function fsCopy(srcPath, dstDir) {
        if (!hasHost) return ""
        try { return Host.fsCopy(srcPath, dstDir) } catch (e) { return "" }
    }

    function fileExists(path) {
        if (!hasHost) return false
        try { return Host.fileExists(path) } catch (e) { return false }
    }

    function assocAll() {
        if (!hasHost) return ({})
        try { return Host.assocAll() } catch (e) { return ({}) }
    }

    function assocSet(ext, appId) {
        if (!hasHost) return false
        try { return Host.assocSet(ext, appId) } catch (e) { return false }
    }

    function launchWithFile(exec, filePath) {
        if (!hasHost) return false
        try { return Host.launchWithFile(exec, filePath) } catch (e) { return false }
    }

    // ── 屏幕键盘：把按键交给合成器 seat ─────────────────
    function sendKey(qtKey, pressed) {
        if (!hasHost) return
        try { Host.sendKey(qtKey, pressed) } catch (e) {}
    }

    function setWaylandSeat(seat) {
        if (!hasHost) return
        try { Host.setWaylandSeat(seat) } catch (e) {}
    }

    // ── 模拟触控：QPA 通道注入触控事件 ───────────────────
    //! 注册事件窗口（根窗口），滑动注入以此为坐标基准；返回是否成功
    function setEventWindow(win) {
        if (!hasHost) return false
        try { return Host.setEventWindow(win) } catch (e) { return false }
    }

    //! 注入一次滑动（窗口像素坐标）；无宿主或注入忙时返回 false，如实退化
    function injectSwipe(x1, y1, x2, y2, durationMs) {
        if (!hasHost) return false
        try { return Host.injectSwipe(x1, y1, x2, y2, durationMs) } catch (e) { return false }
    }

    //! 注入一次点击（窗口像素坐标）—— 辅助触控的 OK / 确定键
    function injectClick(x, y, holdMs) {
        if (!hasHost) return false
        try { return Host.injectClick(x, y, holdMs === undefined ? 70 : holdMs) }
        catch (e) { return false }
    }

    // 合成器里的客户端表面"有没有真的画出东西" —— 安卓能否显示应用的硬证据
    function notifySurfaceContent(appId, hasContent) {
        if (!hasHost) return
        try { Host.notifySurfaceContent(appId, hasContent) } catch (e) {}
    }

    function showToast(text) {
        toast = text
        _toastTimer.restart()
    }

    Component.onCompleted: {
        refreshStats()
        refreshInstalled()
        _syncWaydroid()

        if (!hasHost)
            return
        try {
            // 首帧就取一次，避免胶囊/媒体 App 先显示空
            androidBootProgress = Host.androidBootProgress
            androidPhase = Host.androidPhase
            androidPhaseDetail = Host.androidPhaseDetail
            usbMedia = Host.usbMedia
            systemVolume = Host.systemVolume
            linuxMediaActive = Host.linuxMediaActive
            linuxMediaTitle = Host.linuxMediaTitle
            linuxMediaArtist = Host.linuxMediaArtist
            androidMediaActive = Host.androidMediaActive

            Host.installProgress.connect(function (path, pct, msg) {
                if (path === platform.installPath) {
                    platform.installProgress = pct
                    platform.installMessage = msg || ""
                }
            })
            Host.installFinished.connect(function (path, ok, msg) {
                platform.installing = false
                platform.installOk = ok
                platform.installProgress = ok ? 1 : platform.installProgress
                platform.installMessage = msg || ""
                if (ok) platform.refreshInstalled()
            })
            Host.usbChanged.connect(function () {
                platform.scanUsb()
            })
            Host.waydroidStateChanged.connect(function () {
                platform._syncWaydroid()
            })
            Host.waydroidAppsChanged.connect(function () {
                platform.refreshWaydroidApps()
            })
            Host.registryChanged.connect(function () {
                platform.refreshInstalled()
            })
            Host.uninstallFinished.connect(function (id, ok, msg) {
                platform.uninstallingId = ""
                platform.refreshInstalled()
                platform.showToast(msg && msg.length > 0
                                   ? msg
                                   : (ok ? Lang.t("uninstalled") : Lang.t("uninstall_failed")))
            })
            Host.appStorageChanged.connect(function (id, scope, ok, msg) {
                platform.appStorageCleared(id, scope, ok, msg || "")
            })
            Host.androidBootProgressChanged.connect(function () {
                platform.androidBootProgress = Host.androidBootProgress
                platform.androidPhase = Host.androidPhase
                platform.androidPhaseDetail = Host.androidPhaseDetail
            })
            platform.androidBootPromptMuted = Host.androidBootPromptMuted
            platform.voiceWakeStatus = Host.voiceWakeStatus
            Host.androidBootPromptMutedChanged.connect(function () {
                platform.androidBootPromptMuted = Host.androidBootPromptMuted
            })
            Host.voiceWakeStatusChanged.connect(function () {
                platform.voiceWakeStatus = Host.voiceWakeStatus
            })
            Host.wakeWordDetected.connect(function (probability) {
                platform.wakeWordDetected(probability)
            })
            Host.usbMediaChanged.connect(function () {
                platform.usbMedia = Host.usbMedia
            })
            Host.systemVolumeChanged.connect(function () {
                platform.systemVolume = Host.systemVolume
            })
            Host.linuxMediaChanged.connect(function () {
                platform.linuxMediaActive = Host.linuxMediaActive
                platform.linuxMediaTitle = Host.linuxMediaTitle
                platform.linuxMediaArtist = Host.linuxMediaArtist
            })
            Host.androidMediaChanged.connect(function () {
                platform.androidMediaActive = Host.androidMediaActive
            })
            Host.androidDisplayResized.connect(function (w, h) {
                platform.androidDisplayWidth = w
                platform.androidDisplayHeight = h
            })
            // ── 文件系统：异步搜索 / 分片复制的结果回传 ──────────
            Host.searchFinished.connect(function (root, query, items) {
                platform.searching = false
                platform.searchRoot = root
                platform.searchQuery = query
                platform.searchResults = items
                platform.searchDone()
            })
            Host.copyProgress.connect(function (dst, pct) {
                platform.copyDst = dst
                platform.copyPct = pct
            })
            Host.copyFinished.connect(function (dst, ok, msg) {
                platform.copyPct = -1
                platform.copyDst = ""
                platform.copyDone(dst, ok, msg)
            })
            Host.fsChanged.connect(function (dir) {
                platform.fsChangedAt(dir)
            })
        } catch (e) {}
    }
}
