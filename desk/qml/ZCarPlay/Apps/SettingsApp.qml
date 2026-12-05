import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    SettingsApp —— 内置「设置」

    外观 · 系统 · 应用 · 安全 · 关于（用 Tabs 做 APP 内栏切换）
    「安全」只是配置入口：真正的安全服务是独立模块（system/security）。
    卸载确认走全局提示面板 Prompts（统一的弹窗交互规范）。
*/
AppScaffold {
    id: root

    title: root.updateOpen
           ? Lang.t("update_title")
           : (root.storageApp !== null
              ? Lang.t("app_storage")
              : (root.menuMode && root.inSection ? root.tabTitle(root.tab) : Lang.t("app_settings")))
    showBack: root.updateOpen || root.storageApp !== null || (root.menuMode && root.inSection)
    onBack: {
        if (root.updateOpen)
            root.closeUpdatePage()
        else if (root.storageApp !== null)
            root.closeAppStorage()
        else
            root.inSection = false
    }

    readonly property var tabKeys: ["appearance", "system", "bluetooth", "apps", "appsettings", "assistant", "security", "about"]
    property string tab: "appearance"

    // 导航方式："list" 列表菜单（Apple 设置式，所有分栏集中在一页）/ "tabs" 顶部标签栏
    readonly property bool menuMode: Settings.navStyle !== "tabs"
    // 列表菜单模式下是否已进入某一栏（false = 停在菜单首页）
    property bool inSection: false

    Component.onCompleted: {
        // 媒体页「前往设置」的深链：直接进蓝牙栏
        if (DesktopState.runningArg === "bluetooth") {
            root.tab = "bluetooth"
            root.inSection = true
            DesktopState.runningArg = ""
        }
    }

    // 分栏清单：列表菜单与顶部标签栏共用同一份数据（bg 是菜单行里的图标底色）
    readonly property var tabItems: {
        return [
            { key: "appearance", text: Lang.t("appearance"), icon: "sun", bg: "#FF9F0A" },
            { key: "system", text: Lang.t("tab_system"), icon: "cpu", bg: "#5E5CE6" },
            { key: "bluetooth", text: Lang.t("tab_bluetooth"), icon: "bluetooth", bg: "#0A84FF" },
            { key: "apps", text: Lang.t("tab_apps"), icon: "store", bg: "#0A84FF" },
            { key: "appsettings", text: Lang.t("tab_app_settings"), icon: "gear", bg: "#30B0C7" },
            // 载异智能（本机中枢 AI）与语音助手 Zinnia 合并在同一页
            { key: "assistant", text: Lang.t("assistant"), icon: "cpu", bg: "#BF5AF2" },
            { key: "security", text: Lang.t("tab_security"), icon: "shield-check", bg: "#30B0C7" },
            { key: "about", text: Lang.t("about"), icon: "info", bg: "#8E8E93" }
        ]
    }

    // 某一栏的标题（列表菜单模式下作为顶栏标题）
    function tabTitle(key) {
        for (var i = 0; i < tabItems.length; ++i)
            if (tabItems[i].key === key)
                return tabItems[i].text
        return Lang.t("app_settings")
    }

    // ── 安全页 ──────────────────────────────────────────
    // 防护级别是「选择 → 保存 → 确认」三步：卡片点击只改待保存值，
    // 只有确认弹窗里点「保存」才会真正调用安全服务。
    property string pendingLevel: Security.level
    // 是否由用户亲手选过：服务端同步当前级别时会改 Security.level，
    // 只比较两个值会把「同步」误判成「有未保存更改」，让保存按钮自己亮起来。
    property bool levelPicked: false
    readonly property bool levelDirty: root.levelPicked && root.pendingLevel !== Security.level
    // 服务首次连接失败时自动重试一次，避免开机早期一次抖动就停在离线态
    property int securityRetryLeft: 1

    function resetPendingLevel() {
        root.pendingLevel = Security.level
        root.levelPicked = false
    }

    // 安全服务是独立进程，按需查询：页面真正显示时才拉状态与审计。
    // 只有「响应异常 / 启动失败」这类瞬时故障才自动重试一次；
    // 超时、脚本缺失、Python 缺失都是确定性故障，重试只会让界面再卡一次。
    function refreshSecurity() {
        var r = Security.refresh()
        // 审计只在还没拉到过时补拉：每进一次页面就多起一个 Python 进程，
        // 在车机上会把主线程多卡一段，点到即感。
        if (r && r.ok && Security.auditItems.length === 0)
            Security.loadAudit(8)
        if (r && r.ok) {
            root.securityRetryLeft = 1
            return
        }
        var retryable = r && (r.code === "security-bad-response"
                              || r.code === "security-start-failed")
        if (retryable && root.securityRetryLeft > 0) {
            root.securityRetryLeft--
            securityRetry.restart()
        }
    }

    function confirmLevelChange() {
        if (!root.levelDirty || Security.busy)
            return
        Prompts.show({
            icon: "shield-check",
            iconColor: Tokens.accent,
            title: Lang.t("security_confirm_title"),
            text: Lang.t("security_confirm_body",
                         Security.levelLabel(Security.level),
                         Security.levelLabel(root.pendingLevel)),
            confirmText: Lang.t("security_save"),
            onConfirm: () => root.applyLevel(root.pendingLevel)
        })
    }

    function applyLevel(key) {
        // 这里已经弹过保存确认框（含降级提示），因此直接标记为已确认，
        // 避免 Security.setLevel 再弹一次确认。
        var res = Security.setLevel(key, true)
        // 成功：level 已切换，待保存值跟随；失败：保留选择并显示服务错误
        if (res && res.ok)
            root.resetPendingLevel()
        return res
    }

    Connections {
        target: Security
        function onLevelChanged() {
            if (!root.levelPicked)
                root.resetPendingLevel()
        }
    }

    Timer {
        id: securityRetry
        interval: 1500
        onTriggered: root.refreshSecurity()
    }

    function _scanThreatCount(s) {
        if (!s || !s.threats)
            return 0
        return Array.isArray(s.threats) ? s.threats.length : Number(s.threats)
    }

    function scanSummary() {
        var s = Security.lastScanResult || ({})
        if (!s || !s.time)
            return Lang.t("security_scan_none")
        var count = _scanThreatCount(s)
        if (count > 0)
            return Lang.t("security_scan_threats", count)
        if (s.clean === false)
            return s.message ? String(s.message) : Lang.t("security_scan_failed")
        return Lang.t("security_scan_clean")
    }

    function scanClean() {
        var s = Security.lastScanResult || ({})
        return !!(s.time && s.clean !== false && _scanThreatCount(s) === 0)
    }

    // AI 状态 / 上下文变化的刷新计数（AI 单例里的快照是命令式函数）
    property int aiRev: 0

    readonly property var aiModels: AI.models
    readonly property var aiContexts: {
        aiRev
        return AI.contexts()
    }

    // 声明了设置项或权限的 ZUI 应用（来自注册表，重新安装后自动出现）
    readonly property var appsWithSettings: {
        var out = []
        var list = Platform.installedApps
        for (var i = 0; i < list.length; ++i) {
            var app = list[i]
            var hasSettings = app.settings && app.settings.length > 0
            var hasPermissions = app.permissions && app.permissions.length > 0
            if (app.kind === "zui" && (hasSettings || hasPermissions))
                out.push(app)
        }
        return out
    }

    // 应用设置值的读写；rev 用于让绑定在写入后重新求值
    property int settingsRev: 0

    function appValue(appId, spec) {
        settingsRev
        var v = Platform.appSettingGet(appId, spec.key, spec.default)
        return v === undefined || v === null ? spec.default : v
    }

    function setAppValue(appId, spec, value) {
        Platform.appSettingSet(appId, spec.key, value)
        settingsRev++
    }

    // 应用设置的命名空间：manifest.id（注册表 id 带 zui: 前缀，这里剥掉）
    function settingsIdOf(app) {
        if (!app)
            return ""
        if (app.settingsId !== undefined && app.settingsId !== "")
            return String(app.settingsId)
        return String(app.id || "").replace(/^zui:/, "")
    }

    // ── 应用存储 ─────────────────────────────────────────
    property var storageApp: null
    property var storageInfo: ({})
    property string storageBusy: ""

    function openAppStorage(app) {
        if (!app)
            return
        storageApp = app
        storageInfo = Platform.appStorageInfo(app.id)
    }

    function closeAppStorage() {
        if (storageBusy !== "")
            return
        storageApp = null
        storageInfo = ({})
    }

    // AI 服务用 settingsId 作为上下文键（与 manifest 中的 id 一致）
    function refreshAppStorage() {
        if (storageApp === null)
            return
        storageInfo = Platform.appStorageInfo(storageApp.id)
    }

    function clearStorage(scope) {
        if (storageApp === null || storageBusy !== "")
            return
        storageBusy = scope
        Platform.clearAppStorage(storageApp.id, scope)
    }

    // ── 系统更新 ─────────────────────────────────────────
    // 更新包（*.zcupd）由 system/make-update.sh 生成，安装器只替换 build/system/desk/zui；
    // 个人设置、ZUI 用户应用、模型与安卓子系统数据由安装器保证不删（见 update-system.sh）。
    property bool updateOpen: false
    property var updatePackages: []
    property string updatePath: ""
    property bool updateScanning: false

    function openUpdatePage() {
        if (Platform.systemUpdating)
            return
        updateOpen = true
        updatePath = ""
        Platform.clearSystemUpdate()
        refreshUpdatePackages()
    }

    function closeUpdatePage() {
        if (Platform.systemUpdating)
            return
        updateOpen = false
        updatePath = ""
        Platform.clearSystemUpdate()
    }

    function refreshUpdatePackages() {
        if (Platform.systemUpdating)
            return
        updateScanning = true
        updatePackages = Platform.scanSystemUpdates() || []
        updateScanning = false

        var still = false
        for (var i = 0; i < updatePackages.length; ++i)
            if (updatePackages[i].path === updatePath)
                still = true
        if (!still) {
            updatePath = ""
            Platform.clearSystemUpdate()
        }
        // 只有一个包时直接选中，省一次点击
        if (updatePath === "" && updatePackages.length === 1)
            selectUpdatePackage(updatePackages[0].path)
    }

    function selectUpdatePackage(path) {
        if (Platform.systemUpdating || !path)
            return
        updatePath = String(path)
        Platform.checkSystemUpdate(updatePath)
    }

    function updateCandidate() {
        var c = Platform.systemUpdateCandidate
        return (c && typeof c === "object") ? c : ({})
    }

    readonly property bool updateCanInstall: {
        var c = root.updateCandidate()
        return root.updatePath !== ""
                && !Platform.systemUpdating
                && Platform.systemUpdatePhase !== "done"
                && c.ok === true
                && c.compatible !== false
                && c.newer === true
    }

    // 详情卡里的「字段 → 值」行
    function updateInfoRows() {
        var c = root.updateCandidate()
        if (!c || c.ok !== true)
            return []
        var rows = []
        rows.push({ label: Lang.t("version"), value: String(c.version || "—") })
        rows.push({ label: Lang.t("update_arch"), value: String(c.arch || "—") })
        rows.push({ label: Lang.t("update_size"),
                    value: String(c.sizeText || Platform.bytesText(c.sizeBytes)) })
        if (c.builtAt)
            rows.push({ label: Lang.t("update_built"),
                        value: String(c.builtAt).replace("T", " ").replace("Z", "") })
        return rows
    }

    function confirmInstallUpdate() {
        if (!root.updateCanInstall)
            return
        var c = root.updateCandidate()
        Prompts.show({
            icon: "cloud-arrow-down",
            iconColor: Tokens.accent,
            title: Lang.t("update_confirm_title"),
            text: Lang.t("update_confirm_body",
                         c.name || root.updatePath,
                         c.version || "?",
                         c.currentVersion || Platform.version),
            confirmText: Lang.t("update_confirm_action"),
            confirmKind: "primary",
            onConfirm: () => {
                if (root.updateOpen)
                    Platform.applySystemUpdate(root.updatePath)
            }
        })
    }

    // AI 上下文状态文案：预算 / 已预热 / 预热中 / 未预热
    function storageAiText(info) {
        if (!info || !info.found)
            return Lang.t("storage_ai_none")
        // 没声明 ai、也没产生过上下文的普通应用：不该显示"缓存未预热"
        if (!info.aiDeclared && (info.aiMessages || 0) <= 0)
            return Lang.t("storage_ai_none")
        if (info.aiWarmed)
            return Lang.t("storage_ai_warmed", info.aiWarmTokens || 0)
        if (info.aiWarming)
            return Lang.t("storage_ai_warming")
        if ((info.aiMessages || 0) > 0)
            return Lang.t("storage_ai_messages", info.aiMessages)
        return Lang.t("storage_ai_cold")
    }

    function storageAiHint(info) {
        if (!info || !info.aiDeclared)
            return ""
        if ((info.aiDeclaredTokens || 0) <= 0)
            return ""      // 只声明了 system / warmup，没有给出预算
        return Lang.t("storage_ai_declared", info.aiDeclaredTokens)
    }

    function choiceOptions(spec) {
        var out = []
        var opts = spec.options || []
        for (var i = 0; i < opts.length; ++i) {
            out.push({
                key: String(opts[i].value),
                text: opts[i].text !== undefined ? String(opts[i].text) : String(opts[i].value)
            })
        }
        return out
    }

    // ── 应用权限 ─────────────────────────────────────────
    function permissionValue(appId, name) {
        settingsRev
        return Platform.permissionGet(appId, name)
    }

    function setPermissionValue(appId, name, key, value) {
        Platform.permissionSet(appId, name, key, value)
        settingsRev++
    }

    function permissionTitle(spec) {
        if (spec.title !== undefined && spec.title !== "")
            return String(spec.title)
        switch (String(spec.name || "")) {
        case "notifications": return Lang.t("permission_notifications")
        case "bluetooth": return Lang.t("permission_bluetooth")
        case "wifi": return Lang.t("permission_wifi")
        case "location": return Lang.t("permission_location")
        case "system": return Lang.t("permission_system")
        default: return String(spec.name || "")
        }
    }

    function permissionDescription(spec) {
        if (spec.description !== undefined && spec.description !== "")
            return String(spec.description)
        switch (String(spec.name || "")) {
        case "notifications": return Lang.t("permission_notifications_desc")
        case "bluetooth": return Lang.t("permission_bluetooth_desc")
        case "wifi": return Lang.t("permission_wifi_desc")
        case "location": return Lang.t("permission_location_desc")
        case "system": return Lang.t("permission_system_desc")
        default: return ""
        }
    }

    function permissionOptions() {
        return [
            { key: "low", text: Lang.t("permission_importance_low") },
            { key: "default", text: Lang.t("permission_importance_default") },
            { key: "high", text: Lang.t("permission_importance_high") }
        ]
    }

    // ── 本机 AI ──────────────────────────────────────────
    function aiModelStateText(model) {
        switch (String(model.state || "")) {
        case "ready": return Lang.t("ai_state_ready")
        case "loading": return Lang.t("ai_state_loading")
        case "error": return Lang.t("ai_state_error")
        case "unavailable": return Lang.t("ai_state_unavailable")
        default: return Lang.t("ai_state_stopped")
        }
    }

    function aiModelStateColor(model) {
        switch (String(model.state || "")) {
        case "ready": return Tokens.success
        case "loading": return Tokens.accent
        case "error": return Tokens.danger
        default: return Tokens.textMuted
        }
    }

    // 常驻 / 按需 · 体积 · 端口（运行中才显示）
    function aiModelDetail(model) {
        var parts = [model.resident ? Lang.t("ai_resident") : Lang.t("ai_on_demand")]
        parts.push(model.modelFound ? formatBytes(model.bytes) : Lang.t("ai_file_missing"))
        if (model.state === "ready")
            parts.push(":" + model.port)
        if (model.state === "error" && model.error)
            parts.push(String(model.error))
        return parts.join(" · ")
    }

    function formatBytes(bytes) {
        var n = Number(bytes || 0)
        if (n <= 0)
            return "—"
        if (n >= 1024 * 1024 * 1024)
            return (n / (1024 * 1024 * 1024)).toFixed(2) + " GB"
        return Math.round(n / (1024 * 1024)) + " MB"
    }

    function aiIdleOptions() {
        return [
            { key: "60", text: Lang.t("ai_minutes", 1) },
            { key: "180", text: Lang.t("ai_minutes", 3) },
            { key: "300", text: Lang.t("ai_minutes", 5) },
            { key: "900", text: Lang.t("ai_minutes", 15) }
        ]
    }

    function clearAllAiContexts() {
        const list = AI.contexts()
        for (let i = 0; i < list.length; ++i)
            AI.clearContext(list[i].appId)
    }

    // AI 状态 / 上下文变化时刷新页面上的列表
    Connections {
        target: AI
        function onStateChanged() { root.aiRev++ }
        function onContextChanged(appId) { root.aiRev++ }
        function onWarmChanged(appId) {
            root.aiRev++
            if (root.storageApp !== null && root.settingsIdOf(root.storageApp) === appId)
                root.refreshAppStorage()
        }
    }

    // 存储清理完成（安卓 pm clear 是异步的）
    Connections {
        target: Platform
        function onAppStorageCleared(id, scope, ok, message) {
            if (root.storageApp === null || id !== root.storageApp.id)
                return
            root.storageBusy = ""
            root.refreshAppStorage()
            Platform.showToast(ok ? Lang.t("storage_cleared") : Lang.t("storage_clear_failed"))
        }
    }

    VStack {
        anchors.fill: parent
        spacing: 0

        // ── 列表菜单：所有分栏集中在一页（Apple 设置式导航）──
        Flickable {
            id: menuFlick
            Layout.fillWidth: true
            Layout.fillHeight: true
            visible: root.menuMode && !root.inSection
            clip: true
            contentWidth: width
            contentHeight: menuCol.implicitHeight + Tokens.spacingLg * 2
            boundsBehavior: Flickable.StopAtBounds

            VStack {
                id: menuCol
                x: Tokens.spacingLg
                y: Tokens.spacingLg
                width: menuFlick.width - Tokens.spacingLg * 2
                spacing: 0

                Repeater {
                    model: root.tabItems

                    delegate: Column {
                        required property var modelData
                        required property int index
                        Layout.fillWidth: true
                        spacing: 0

                        ListRow {
                            objectName: "settingsMenu:" + modelData.key
                            width: parent.width
                            icon: modelData.icon
                            iconBg: modelData.bg
                            title: modelData.text
                            // AI 限制与系统安全不允许被 Agent 的元素级 Intent 操作
                            property bool agentHidden:
                                modelData.key === "assistant" || modelData.key === "security"
                            onClicked: {
                                root.tab = modelData.key
                                root.inSection = true
                            }
                        }

                        Divider {
                            visible: index < root.tabItems.length - 1
                            width: parent.width
                        }
                    }
                }
            }
        }

        // ── APP 内栏切换（顶部标签栏模式）──────────────
        Tabs {
            Layout.fillWidth: true
            visible: !root.menuMode
            model: root.tabItems
            current: root.tab
            hiddenKeys: ["assistant", "security"]
            onSelected: (key) => root.tab = key
        }

        StackLayout {
            visible: !root.menuMode || root.inSection
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: Math.max(0, root.tabKeys.indexOf(root.tab))

            // ══ 外观 ═══════════════════════════════════
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: lookCol.implicitHeight + Tokens.spacingLg * 2

                VStack {
                    id: lookCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingLg

                    // 主题
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("theme_mode")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Segmented {
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "light", text: Lang.t("light") },
                                { key: "dark", text: Lang.t("dark") }
                            ]
                            current: Settings.dark ? "dark" : "light"
                            onSelected: (key) => Settings.setDark(key === "dark")
                        }
                    }

                    // 主题色（氛围灯色条，128 色）
                    AccentPicker {
                        Layout.fillWidth: true
                    }

                    // 背景
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("wallpaper")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }

                        Row {
                            spacing: Tokens.spacingMd

                            Repeater {
                                model: Settings.wallpapers

                                delegate: Item {
                                    required property var modelData

                                    width: Tokens.dp(108)
                                    height: Tokens.dp(68)

                                    // 装饰：选中时主色辉光
                                    Rectangle {
                                        visible: Settings.wallpaper === modelData.id
                                                 && Settings.wallpaperImage === ""
                                        anchors.fill: parent
                                        anchors.margins: -1
                                        anchors.topMargin: Tokens.dp(4)
                                        radius: Tokens.radiusSm
                                        color: Tokens.glow
                                        z: -1
                                    }

                                    Rectangle {
                                        anchors.fill: parent
                                        radius: Tokens.radiusSm
                                        border.width: Settings.wallpaper === modelData.id
                                                      && Settings.wallpaperImage === "" ? 3 : 1
                                        border.color: Settings.wallpaper === modelData.id
                                                      && Settings.wallpaperImage === "" ? Tokens.accent : Tokens.border
                                        gradient: Gradient {
                                            GradientStop { position: 0; color: modelData.top }
                                            GradientStop { position: 1; color: modelData.bottom }
                                        }

                                        // 装饰：玻璃上缘发丝高光
                                        Rectangle {
                                            anchors.top: parent.top
                                            anchors.topMargin: 1
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            width: Math.max(0, parent.width - parent.radius * 1.4)
                                            height: 1
                                            radius: 1
                                            color: Tokens.hairline
                                        }
                                    }

                                    Text {
                                        anchors.bottom: parent.bottom
                                        anchors.bottomMargin: Tokens.dp(6)
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: Lang.t(modelData.key)
                                        color: "#FFFFFF"
                                        font.family: Tokens.fontDisplay
                                        font.bold: true
                                        font.pixelSize: Tokens.fontCaption
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: Settings.setWallpaper(modelData.id)
                                    }
                                }
                            }
                        }

                        // 从文件管理器选一张图片当壁纸。
                        // ★ 回调只引用单例（Settings）：打开 files 面板会
                        //   销毁 SettingsApp 实例，捕获它会踩空。
                        Button {
                            objectName: "settingsWallpaperPick"
                            title: Lang.t("wallpaper_pick_from_files")
                            kind: "secondary"
                            onClicked: Files.pick("image", function (item) {
                                if (item)
                                    Settings.setWallpaperFile(item.path)
                            }, { returnPanel: "settings" })
                        }
                    }

                    // 语言
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("language")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Segmented {
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "zh", text: "中文" },
                                { key: "en", text: "English" }
                            ]
                            current: Settings.language
                            onSelected: (key) => Settings.setLanguage(key)
                        }
                    }

                    // 导航方式：列表菜单（Apple 设置式）/ 顶部标签栏
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("nav_style")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Segmented {
                            objectName: "settingsNavStyle"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "list", text: Lang.t("nav_list") },
                                { key: "tabs", text: Lang.t("nav_tabs") }
                            ]
                            current: Settings.navStyle
                            onSelected: (key) => Settings.setNavStyle(key)
                        }
                    }

                    // 屏幕方向：竖屏 / 横屏各有一套独立的导航栏配置，
                    // 主页键舵向横竖屏共用；修改后由 DisplayLayout 实时生效。
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("display_section")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Label {
                            objectName: "settingsOrientationCurrent"
                            Layout.fillWidth: true
                            text: Lang.t("orientation_current") + "：" +
                                  (DisplayLayout.portrait ? Lang.t("orientation_portrait")
                                                          : Lang.t("orientation_landscape"))
                            role: "caption"
                            color: Tokens.textSecondary
                            wrapMode: Text.WordWrap
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("dock_portrait")
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                        Segmented {
                            objectName: "settingsDockPortrait"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "top", text: Lang.t("dock_top") },
                                { key: "bottom", text: Lang.t("dock_bottom") }
                            ]
                            current: Settings.dockPortrait
                            onSelected: (key) => Settings.setDockPortrait(key)
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("dock_landscape")
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                        Segmented {
                            objectName: "settingsDockLandscape"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "bottom", text: Lang.t("dock_bottom") },
                                { key: "left", text: Lang.t("dock_left") },
                                { key: "right", text: Lang.t("dock_right") }
                            ]
                            current: Settings.dockLandscape
                            onSelected: (key) => Settings.setDockLandscape(key)
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("steering")
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                        Segmented {
                            objectName: "settingsSteering"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "left", text: Lang.t("steering_left") },
                                { key: "right", text: Lang.t("steering_right") }
                            ]
                            current: Settings.steering
                            onSelected: (key) => Settings.setSteering(key)
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("display_hint")
                            role: "caption"
                            color: Tokens.textSecondary
                            wrapMode: Text.WordWrap
                        }
                    }

                    // 分屏：默认尊重应用自己声明的 half（false = 不允许半屏），
                    // 这里可以强制让所有应用都可半屏（开启前先警告代价）
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("split_section")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        SettingToggle {
                            objectName: "settingsSplitForceAll"
                            Layout.fillWidth: true
                            title: Lang.t("split_force_all")
                            description: Lang.t("split_force_all_desc")
                            checked: Settings.splitForceAll
                            onToggled: (value) => {
                                if (!value) {
                                    Settings.setSplitForceAll(false)
                                    return
                                }
                                // 打开 = 忽略应用的「不允许半屏」声明，先说清代价再落盘
                                Prompts.show({
                                    icon: "exclamation-triangle",
                                    iconColor: Tokens.danger,
                                    title: Lang.t("split_force_all_warn_title"),
                                    text: Lang.t("split_force_all_warn_body"),
                                    confirmText: Lang.t("split_force_all_warn_ok"),
                                    confirmKind: "danger",
                                    onConfirm: () => Settings.setSplitForceAll(true)
                                })
                            }
                        }
                    }
                }
            }

            // ══ 系统 ═══════════════════════════════════
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: systemCol.implicitHeight + Tokens.spacingLg * 2

                VStack {
                    id: systemCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingMd

                    // 安卓：随桌面启动 / 运行测试
                    SettingToggle {
                        objectName: "settingsAndroidAutostart"
                        Layout.fillWidth: true
                        title: Lang.t("android_autostart")
                        description: Lang.t("android_autostart_desc")
                        checked: Settings.androidAutostart
                        onToggled: (value) => Settings.setAndroidAutostart(value)
                    }

                    SettingToggle {
                        objectName: "settingsAndroidRunTest"
                        Layout.fillWidth: true
                        title: Lang.t("android_run_test")
                        description: Lang.t("android_run_test_desc")
                        checked: Settings.androidRunTest
                        onToggled: (value) => Settings.setAndroidRunTest(value)
                    }

                    VStack {
                        Layout.fillWidth: true
                        visible: Settings.androidRunTest
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("android_test_delay")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Segmented {
                            objectName: "settingsAndroidRunTestDelay"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "3", text: Lang.t("seconds_value", 3) },
                                { key: "5", text: Lang.t("seconds_value", 5) },
                                { key: "10", text: Lang.t("seconds_value", 10) }
                            ]
                            current: String(Settings.androidRunTestDelay)
                            onSelected: (key) => Settings.setAndroidRunTestDelay(parseInt(key))
                        }
                    }

                    Divider {}

                    // ── 辅助功能（从控制中心移入）──────────────
                    Label {
                        text: Lang.t("accessibility")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    SettingToggle {
                        objectName: "settingsSimTouch"
                        Layout.fillWidth: true
                        title: Lang.t("sim_touch")
                        description: Lang.t("sim_touch_desc")
                        checked: Settings.simTouch
                        onToggled: (value) => Settings.setSimTouch(value)
                    }

                    SettingToggle {
                        objectName: "settingsSimTouchPin"
                        Layout.fillWidth: true
                        title: Lang.t("sim_touch_pin")
                        description: Lang.t("sim_touch_pin_desc")
                        checked: Settings.simTouchAlwaysOpen
                        onToggled: (value) => Settings.setSimTouchAlwaysOpen(value)
                    }

                    // 方向键 / 返回键的「明显程度」
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.dp(6)
                        opacity: Settings.simTouch ? 1 : 0.45

                        HStack {
                            spacing: Tokens.spacingSm

                            Icon {
                                name: "sun"
                                size: Tokens.dp(18)
                                color: Settings.simTouch ? Tokens.accent : Tokens.textSecondary
                                Layout.alignment: Qt.AlignVCenter
                            }
                            Label {
                                text: Lang.t("sim_touch_opacity")
                                role: "body"
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                            }
                            Label {
                                text: Math.round(Settings.simTouchOpacity * 100) + "%"
                                role: "caption"
                                color: Tokens.textSecondary
                                Layout.alignment: Qt.AlignVCenter
                            }
                        }

                        Item {
                            id: simTouchOpacitySlider
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(26)

                            // 0.2（很淡）… 1（最明显）映射到轨道两端
                            readonly property real ratio: (Settings.simTouchOpacity - 0.2) / 0.8

                            Rectangle {
                                id: simTouchOpacityTrack
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width
                                height: Tokens.dp(4)
                                radius: height / 2
                                color: Tokens.border
                            }
                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: simTouchOpacityTrack.width * simTouchOpacitySlider.ratio
                                height: simTouchOpacityTrack.height
                                radius: height / 2
                                color: Tokens.accent
                            }
                            Rectangle {
                                width: Tokens.dp(16)
                                height: width
                                radius: width / 2
                                anchors.verticalCenter: parent.verticalCenter
                                x: Math.max(0, Math.min(simTouchOpacitySlider.width - width,
                                                        simTouchOpacitySlider.width * simTouchOpacitySlider.ratio - width / 2))
                                color: "#FFFFFF"
                                border.width: 1
                                border.color: Tokens.accent
                            }
                            MouseArea {
                                anchors.fill: parent
                                enabled: Settings.simTouch
                                preventStealing: true

                                function apply(px) {
                                    var v = Math.max(0, Math.min(1, px / width))
                                    Settings.setSimTouchOpacity(0.2 + 0.8 * v, false)
                                }
                                onPressed: (mouse) => apply(mouse.x)
                                onPositionChanged: (mouse) => { if (pressed) apply(mouse.x) }
                                onReleased: Settings.setSimTouchOpacity(Settings.simTouchOpacity, true)
                            }
                        }
                    }

                    Divider {}

                    // ── 通知与专注 ─────────────────────────
                    Label {
                        text: Lang.t("notif_section")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    SettingToggle {
                        objectName: "settingsFocusMode"
                        Layout.fillWidth: true
                        title: Lang.t("focus_mode")
                        description: Lang.t("focus_mode_hint")
                        checked: Settings.focusMode
                        onToggled: (value) => Settings.setFocusMode(value)
                    }

                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm
                        opacity: Settings.focusMode ? 1 : 0.45
                        // "智能"级别会让 AI 判定通知，属于 AI 限制，不对 Agent 开放
                        property bool agentHidden: true

                        Label {
                            text: Lang.t("focus_level")
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                        Segmented {
                            objectName: "settingsFocusLevel"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "traditional", text: Lang.t("focus_level_traditional") },
                                { key: "smart", text: Lang.t("focus_level_smart") }
                            ]
                            current: Settings.focusLevel
                            onSelected: (key) => Settings.setFocusLevel(key)
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Settings.focusLevel === "smart"
                                  ? Lang.t("focus_smart_desc")
                                  : Lang.t("focus_traditional_desc")
                            role: "caption"
                            color: Settings.focusLevel === "smart" ? Tokens.accent : Tokens.textMuted
                            wrapMode: Text.WordWrap
                        }
                    }

                    Divider {}

                    // ── AI 通知总结 ─────────────────────────
                    Label {
                        text: Lang.t("ai_summary")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("ai_summary_desc")
                        role: "caption"
                        color: Tokens.textMuted
                        wrapMode: Text.WordWrap
                    }

                    Segmented {
                        objectName: "settingsAiSummaryMode"
                        // AI 通知总结决定 AI 能否读取通知内容，不对 Agent 开放
                        property bool agentHidden: true
                        Layout.fillWidth: true
                        implicitHeight: Tokens.dp(40)
                        options: [
                            { key: "manual", text: Lang.t("ai_summary_manual") },
                            { key: "auto", text: Lang.t("ai_summary_auto") }
                        ]
                        current: Settings.aiSummaryMode
                        onSelected: (key) => Settings.setAiSummaryMode(key)
                    }

                    Label {
                        Layout.fillWidth: true
                        text: Settings.aiSummaryMode === "auto"
                              ? Lang.t("ai_summary_auto_desc")
                              : Lang.t("ai_summary_manual_desc")
                        role: "caption"
                        color: Tokens.textMuted
                        wrapMode: Text.WordWrap
                    }

                    VStack {
                        Layout.fillWidth: true
                        visible: Settings.aiSummaryMode === "auto"
                        spacing: Tokens.spacingSm
                        // AI 通知总结频率同样属于 AI 限制
                        property bool agentHidden: true

                        Label {
                            text: Lang.t("ai_summary_interval")
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                        Segmented {
                            objectName: "settingsAiSummaryInterval"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: [
                                { key: "900", text: Lang.t("ai_minutes", 15) },
                                { key: "1800", text: Lang.t("ai_minutes", 30) },
                                { key: "3600", text: Lang.t("ai_hours", 1) }
                            ]
                            current: String(Settings.aiSummaryInterval)
                            onSelected: (key) => Settings.setAiSummaryInterval(parseInt(key))
                        }
                    }

                    Divider {}

                    // 开发者选项：一次性引导 —— 下次开机重进首启向导，进系统后自动关闭
                    SettingToggle {
                        objectName: "settingsDevSetupOnce"
                        Layout.fillWidth: true
                        title: Lang.t("dev_setup_once")
                        description: Lang.t("dev_setup_once_desc")
                        checked: Settings.devSetupOnce
                        onToggled: (value) => Settings.setDevSetupOnce(value)
                    }
                }
            }

            // ══ 蓝牙 ═══════════════════════════════════
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: btCol.implicitHeight + Tokens.spacingLg * 2

                VStack {
                    id: btCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingMd

                    // 适配器不可用：如实说明，不伪造设备列表
                    Rectangle {
                        Layout.fillWidth: true
                        visible: !Bluetooth.available
                        implicitHeight: btUnavailable.implicitHeight + Tokens.spacingMd * 2
                        radius: Tokens.radiusMd
                        color: Tokens.surfaceAlt

                        RowLayout {
                            id: btUnavailable
                            anchors.fill: parent
                            anchors.margins: Tokens.spacingMd
                            spacing: Tokens.spacingMd

                            Icon {
                                name: "bluetooth"
                                size: Tokens.dp(22)
                                color: Tokens.textMuted
                            }
                            Column {
                                Layout.fillWidth: true
                                spacing: Tokens.dp(2)

                                Text {
                                    width: parent.width
                                    text: Lang.t("bt_unavailable")
                                    color: Tokens.textPrimary
                                    font.family: Tokens.fontText
                                    font.pixelSize: Tokens.fontBody
                                }
                                Text {
                                    width: parent.width
                                    text: Lang.t("bt_unavailable_hint")
                                    color: Tokens.textMuted
                                    font.family: Tokens.fontText
                                    font.pixelSize: Tokens.fontCaption
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }

                    // 开关
                    SettingToggle {
                        objectName: "settingsBluetoothPower"
                        Layout.fillWidth: true
                        visible: Bluetooth.available
                        title: Lang.t("bt_enable")
                        description: Lang.t("bt_enable_desc")
                        checked: Bluetooth.powered
                        onToggled: (value) => Bluetooth.setPowered(value)
                    }

                    // 扫描
                    HStack {
                        Layout.fillWidth: true
                        visible: Bluetooth.available
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("bt_devices")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Item { Layout.fillWidth: true }
                        Button {
                            objectName: "settingsBluetoothScan"
                            visible: Bluetooth.powered
                            title: Bluetooth.discovering ? Lang.t("bt_stop_scan") : Lang.t("bt_scan")
                            kind: Bluetooth.discovering ? "secondary" : "primary"
                            implicitHeight: Tokens.dp(36)
                            onClicked: Bluetooth.setDiscovering(!Bluetooth.discovering)
                        }
                        // 配对新设备：只打开受控的「配对窗口」，BlueZ 代理在窗口
                        // 关闭时会拒绝一切配对请求（H-03）。
                        Button {
                            objectName: "settingsBluetoothPairWindow"
                            visible: Bluetooth.powered
                            title: Bluetooth.pairingArmed
                                   ? Lang.t("bt_pair_window_close")
                                   : Lang.t("bt_pair_new")
                            kind: Bluetooth.pairingArmed ? "secondary" : "primary"
                            implicitHeight: Tokens.dp(36)
                            onClicked: Bluetooth.setPairing(!Bluetooth.pairingArmed)
                        }
                    }

                    // 配对窗口状态（Host 负责 120 秒后自动关闭）
                    Label {
                        Layout.fillWidth: true
                        visible: Bluetooth.available && Bluetooth.pairingArmed
                        text: Lang.t("bt_pair_window_on")
                        role: "caption"
                        color: Tokens.accent
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: Bluetooth.available
                                 && (Bluetooth.discovering || !Bluetooth.powered)
                        text: Bluetooth.discovering ? Lang.t("bt_discovering") : Lang.t("bt_powered_off")
                        role: "caption"
                        color: Bluetooth.discovering ? Tokens.accent : Tokens.textMuted
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: Bluetooth.available && Bluetooth.powered && !Bluetooth.discovering
                                 && Bluetooth.devices.length > 0
                        text: Lang.t("bt_scan_hint")
                        role: "caption"
                        color: Tokens.textMuted
                    }

                    // 手机已把音频送到车机
                    Label {
                        Layout.fillWidth: true
                        visible: Bluetooth.audioConnected
                        text: Lang.t("bt_audio_hint")
                        role: "caption"
                        color: Tokens.accent
                    }

                    // 失败原因（BlueZ 返回的一句话）
                    Label {
                        Layout.fillWidth: true
                        visible: Bluetooth.error !== ""
                        text: Bluetooth.error
                        role: "caption"
                        color: "#FF453A"
                    }

                    // 设备列表
                    Repeater {
                        model: Bluetooth.devices

                        delegate: BtDeviceRow {
                            Layout.fillWidth: true
                            device: modelData
                        }
                    }

                    Column {
                        Layout.fillWidth: true
                        visible: Bluetooth.available && Bluetooth.powered
                                 && !Bluetooth.discovering && Bluetooth.devices.length === 0
                        spacing: Tokens.dp(4)

                        Label {
                            width: parent.width
                            text: Lang.t("bt_no_devices")
                            role: "body"
                            strong: true
                            horizontalAlignment: Text.AlignHCenter
                        }
                        Label {
                            width: parent.width
                            text: Lang.t("bt_no_devices_hint")
                            role: "caption"
                            color: Tokens.textMuted
                            horizontalAlignment: Text.AlignHCenter
                        }
                    }
                }
            }

            // ══ 应用 ═══════════════════════════════════
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: appsCol.implicitHeight + Tokens.spacingLg * 2

                VStack {
                    id: appsCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingLg

                    // 应用商城
                    ListRow {
                        Layout.fillWidth: true
                        icon: "store"
                        iconBg: Tokens.accent
                        title: Lang.t("settings_store_row")
                        value: Platform.usbHasPackages
                               ? Lang.t("usb_count", Platform.usbPackages.length)
                               : Lang.t("settings_store_desc")
                        onClicked: DesktopState.openPanel("store", Lang.t("app_store"))
                    }

                    Divider {}

                    // 安卓（Waydroid）
                    ListRow {
                        Layout.fillWidth: true
                        visible: Platform.waydroidState !== "unsupported"
                                 && Platform.waydroidState !== "notinstalled"
                        icon: "store"
                        iconBg: Tokens.success
                        title: Lang.t("wd_settings")
                        value: Platform.waydroidReady ? "" : Lang.t("wd_stopped")
                        onClicked: root.openAndroid()
                    }

                    Divider {}

                    // 已安装的应用（在这里卸载）
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("installed_apps")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }

                        Label {
                            visible: Platform.installedApps.length === 0
                            text: Lang.t("no_installed_apps")
                            role: "body"
                            color: Tokens.textMuted
                        }

                        Repeater {
                            model: Platform.installedApps

                            delegate: Item {
                                id: appRow
                                required property var modelData

                                Layout.fillWidth: true
                                implicitHeight: Tokens.dp(62)

                                Rectangle {
                                    anchors.fill: parent
                                    radius: Tokens.radiusMd
                                    color: "transparent"
                                    gradient: Gradient {
                                        GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.08) }
                                        GradientStop { position: 1.0; color: Tokens.surfaceAlt }
                                    }

                                    // 装饰：双层投影（柔影 + 硬影）
                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.bottomMargin: -Tokens.dp(8)
                                        anchors.leftMargin: Tokens.dp(2)
                                        anchors.rightMargin: Tokens.dp(2)
                                        radius: parent.radius
                                        color: Tokens.shadowSoft
                                        z: -1
                                    }
                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.bottomMargin: -Tokens.dp(3)
                                        anchors.leftMargin: Tokens.dp(3)
                                        anchors.rightMargin: Tokens.dp(3)
                                        radius: parent.radius
                                        color: Tokens.shadowHard
                                        z: -1
                                    }
                                    // 装饰：玻璃上缘发丝高光
                                    Rectangle {
                                        anchors.top: parent.top
                                        anchors.topMargin: 1
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        width: Math.max(0, parent.width - parent.radius * 1.2)
                                        height: 1
                                        radius: 1
                                        color: Tokens.hairline
                                    }
                                }

                                Rectangle {
                                    id: appBadge
                                    width: Tokens.dp(34)
                                    height: Tokens.dp(34)
                                    radius: Tokens.dp(9)
                                    color: appRow.modelData.accent || Tokens.accent
                                    anchors.left: parent.left
                                    anchors.leftMargin: Tokens.spacingMd
                                    anchors.verticalCenter: parent.verticalCenter

                                    // 装饰：上亮下深同色渐变 + 底部投影
                                    gradient: Gradient {
                                        GradientStop { position: 0.0; color: Qt.lighter(appRow.modelData.accent || Tokens.accent, 1.18) }
                                        GradientStop { position: 1.0; color: Qt.darker(appRow.modelData.accent || Tokens.accent, 1.12) }
                                    }

                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.bottomMargin: -Tokens.dp(3)
                                        anchors.leftMargin: Tokens.dp(3)
                                        anchors.rightMargin: Tokens.dp(3)
                                        radius: parent.radius
                                        color: Tokens.shadowHard
                                        z: -1
                                    }

                                    Icon {
                                        anchors.centerIn: parent
                                        name: "store"
                                        size: Tokens.dp(17)
                                        color: "#FFFFFF"
                                    }
                                }

                                // 点击整行进入应用存储详情；右侧删除按钮在更上层，优先响应
                                MouseArea {
                                    anchors.fill: parent
                                    enabled: !Platform.uninstalling
                                    onClicked: root.openAppStorage(appRow.modelData)
                                }

                                Column {
                                    anchors.left: appBadge.right
                                    anchors.leftMargin: Tokens.spacingMd
                                    anchors.right: removeBtn.left
                                    anchors.rightMargin: Tokens.spacingSm
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: Tokens.dp(2)

                                    Text {
                                        width: parent.width
                                        text: appRow.modelData.name
                                        color: Tokens.textPrimary
                                        font.family: Tokens.fontText
                                        font.pixelSize: Tokens.fontBody
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        width: parent.width
                                        text: Platform.kindLabel(appRow.modelData.kind)
                                              + " · " + Lang.t("app_storage")
                                        color: Tokens.textMuted
                                        font.family: Tokens.fontText
                                        font.pixelSize: Tokens.fontCaption
                                        elide: Text.ElideRight
                                    }
                                }

                                IconButton {
                                    id: removeBtn
                                    anchors.right: parent.right
                                    anchors.rightMargin: Tokens.spacingSm
                                    anchors.verticalCenter: parent.verticalCenter
                                    icon: "trash"
                                    iconColor: Tokens.danger
                                    enabled: !Platform.uninstalling
                                    opacity: enabled ? 1 : 0.35
                                    onClicked: root.confirmUninstall(appRow.modelData)
                                }
                            }
                        }
                    }
                }
            }

            // ══ 应用设置（ZUI 声明式接入的聚合页）═══════════
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: appSettingsCol.implicitHeight + Tokens.spacingLg * 2

                VStack {
                    id: appSettingsCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingLg

                    Label {
                        Layout.fillWidth: true
                        visible: root.appsWithSettings.length === 0
                        text: Lang.t("appsettings_empty")
                        role: "body"
                        color: Tokens.textMuted
                        horizontalAlignment: Text.AlignHCenter
                    }
                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("appsettings_hint")
                        role: "caption"
                        color: Tokens.textMuted
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        model: root.appsWithSettings

                        delegate: VStack {
                            id: appBlock
                            required property var modelData

                            Layout.fillWidth: true
                            spacing: Tokens.spacingSm

                            RowLayout {
                                spacing: Tokens.spacingSm

                                Icon {
                                    Layout.alignment: Qt.AlignVCenter
                                    name: appBlock.modelData.icon || "store"
                                    size: Tokens.dp(18)
                                    color: appBlock.modelData.accent || Tokens.accent
                                }
                                Text {
                                    Layout.alignment: Qt.AlignVCenter
                                    text: appBlock.modelData.name
                                    color: Tokens.textPrimary
                                    font.family: Tokens.fontDisplay
                                    font.pixelSize: Tokens.fontBody
                                    font.bold: true
                                }
                            }

                            Repeater {
                                model: appBlock.modelData.settings || []

                                delegate: Item {
                                    id: settingItem
                                    required property var modelData

                                    Layout.fillWidth: true
                                    implicitHeight: modelData.type === "choice"
                                                    ? choiceBox.implicitHeight
                                                    : toggleRow.implicitHeight

                                    // toggle（默认形态）
                                    SettingToggle {
                                        id: toggleRow
                                        anchors.fill: parent
                                        visible: settingItem.modelData.type !== "choice"
                                        objectName: "settingsAppToggle:"
                                                    + root.settingsIdOf(appBlock.modelData) + ":" + settingItem.modelData.key
                                        title: settingItem.modelData.title || settingItem.modelData.key
                                        description: settingItem.modelData.description || ""
                                        checked: root.appValue(root.settingsIdOf(appBlock.modelData), settingItem.modelData)
                                        onToggled: (value) => root.setAppValue(
                                            root.settingsIdOf(appBlock.modelData), settingItem.modelData, value)
                                    }

                                    // choice（带 options 的分段选择）
                                    VStack {
                                        id: choiceBox
                                        anchors.fill: parent
                                        visible: settingItem.modelData.type === "choice"
                                        spacing: Tokens.spacingSm

                                        Label {
                                            text: settingItem.modelData.title || settingItem.modelData.key
                                            role: "caption"
                                            color: Tokens.textSecondary
                                        }
                                        Segmented {
                                            objectName: "settingsAppChoice:"
                                                        + root.settingsIdOf(appBlock.modelData) + ":" + settingItem.modelData.key
                                            Layout.fillWidth: true
                                            implicitHeight: Tokens.dp(40)
                                            options: root.choiceOptions(settingItem.modelData)
                                            current: String(root.appValue(root.settingsIdOf(appBlock.modelData),
                                                                          settingItem.modelData))
                                            onSelected: (key) => root.setAppValue(
                                                root.settingsIdOf(appBlock.modelData), settingItem.modelData, key)
                                        }
                                    }
                                }
                            }

                            // ── 权限（manifest.json 的 permissions）──
                            VStack {
                                Layout.fillWidth: true
                                visible: appBlock.modelData.permissions !== undefined
                                         && appBlock.modelData.permissions.length > 0
                                spacing: Tokens.spacingSm

                                Divider {}

                                Label {
                                    text: Lang.t("permission_section")
                                    role: "caption"
                                    color: Tokens.textSecondary
                                    strong: true
                                    font.family: Tokens.fontDisplay
                                    font.letterSpacing: Tokens.dp(1)
                                }

                                Repeater {
                                    model: appBlock.modelData.permissions || []

                                    delegate: VStack {
                                        id: permissionBlock
                                        required property var modelData
                                        readonly property string appId: root.settingsIdOf(appBlock.modelData)
                                        readonly property string permissionId: String(modelData.name || "")
                                        readonly property var state: root.permissionValue(appId, permissionId)

                                        Layout.fillWidth: true
                                        spacing: Tokens.spacingSm

                                        SettingToggle {
                                            objectName: "settingsAppPermission:"
                                                        + permissionBlock.appId + ":"
                                                        + permissionBlock.permissionId + ":granted"
                                            Layout.fillWidth: true
                                            title: root.permissionTitle(permissionBlock.modelData)
                                            description: root.permissionDescription(permissionBlock.modelData)
                                            checked: permissionBlock.state.granted === true
                                            onToggled: (value) => root.setPermissionValue(
                                                permissionBlock.appId, permissionBlock.permissionId,
                                                "granted", value)
                                        }

                                        // 通知权限的细项：横幅 + 重要程度
                                        // 权限关闭时保留可见但置灰，用户能直接看到可调项
                                        VStack {
                                            Layout.fillWidth: true
                                            visible: permissionBlock.permissionId === "notifications"
                                            opacity: permissionBlock.state.granted === true ? 1 : 0.45
                                            spacing: Tokens.spacingSm

                                            SettingToggle {
                                                objectName: "settingsAppPermission:"
                                                            + permissionBlock.appId + ":"
                                                            + permissionBlock.permissionId + ":banner"
                                                Layout.fillWidth: true
                                                enabled: permissionBlock.state.granted === true
                                                title: Lang.t("permission_banner")
                                                description: Lang.t("permission_banner_desc")
                                                checked: permissionBlock.state.banner === true
                                                onToggled: (value) => root.setPermissionValue(
                                                    permissionBlock.appId, permissionBlock.permissionId,
                                                    "banner", value)
                                            }

                                            Label {
                                                text: Lang.t("permission_importance")
                                                role: "caption"
                                                color: Tokens.textSecondary
                                            }

                                            Segmented {
                                                objectName: "settingsAppPermission:"
                                                            + permissionBlock.appId + ":"
                                                            + permissionBlock.permissionId + ":importance"
                                                Layout.fillWidth: true
                                                enabled: permissionBlock.state.granted === true
                                                implicitHeight: Tokens.dp(40)
                                                options: root.permissionOptions()
                                                current: String(permissionBlock.state.importance || "default")
                                                onSelected: (key) => root.setPermissionValue(
                                                    permissionBlock.appId, permissionBlock.permissionId,
                                                    "importance", key)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ══ 载异智能与 Zinnia（中枢 AI · 语音助手）═════
            Flickable {
                clip: true
                // AI 相关配置对 Agent 隐去：AI 不能读取或改写自己的限制
                property bool agentHidden: true
                contentWidth: width
                contentHeight: aiCol.implicitHeight + Tokens.spacingLg * 2

                onVisibleChanged: if (visible) AI.refreshStatus()

                VStack {
                    id: aiCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingLg

                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("assistant_intro")
                        role: "caption"
                        color: Tokens.textMuted
                        wrapMode: Text.WordWrap
                    }

                    // ── 语音助手 Zinnia ────────────────────
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("assistant_voice")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }

                        // 语音唤醒：独立开关，控制检测进程启停
                        SettingToggle {
                            objectName: "settingsVoiceWake"
                            Layout.fillWidth: true
                            title: Lang.t("voice_wake")
                            description: Lang.t("voice_wake_desc")
                            checked: Settings.voiceWake
                            onToggled: (value) => Settings.setVoiceWake(value)
                        }

                        Label {
                            Layout.fillWidth: true
                            visible: Settings.voiceWake
                            text: Platform.voiceWakeStatus === "running" ? Lang.t("voice_wake_running")
                                : Platform.voiceWakeStatus === "starting" ? Lang.t("voice_wake_starting")
                                : Platform.voiceWakeStatus === "unavailable" ? Lang.t("voice_wake_unavailable")
                                : Lang.t("voice_wake_off")
                            role: "caption"
                            color: Platform.voiceWakeStatus === "running" ? Tokens.accent
                                 : Platform.voiceWakeStatus === "unavailable" ? Tokens.warning
                                 : Tokens.textMuted
                        }
                    }

                    Divider {}

                    // ── 中枢 AI（本机模型）─────────────────
                    Label {
                        text: Lang.t("assistant_hub")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    // ── 服务状态 ──────────────────────────
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("ai_service")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }

                        ListRow {
                            objectName: "settingsAiService"
                            Layout.fillWidth: true
                            icon: "cpu"
                            iconBg: AI.ready ? Tokens.success : Tokens.textMuted
                            title: AI.ready ? Lang.t("ai_service_ready")
                                            : (AI.binaryFound ? Lang.t("ai_service_idle")
                                                              : Lang.t("ai_service_no_engine"))
                            value: AI.pending > 0 ? Lang.t("ai_service_pending", AI.pending) : ""
                            showChevron: false
                        }

                        Label {
                            Layout.fillWidth: true
                            visible: AI.modelsRoot !== ""
                            text: Lang.t("ai_service_root") + " · " + AI.modelsRoot
                            role: "caption"
                            color: Tokens.textMuted
                            wrapMode: Text.WordWrap
                        }
                    }

                    // ── 本地模型 ──────────────────────────
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("ai_models")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }

                        Repeater {
                            model: root.aiModels

                            delegate: Rectangle {
                                id: modelCard
                                required property var modelData

                                Layout.fillWidth: true
                                implicitHeight: Tokens.dp(80)
                                radius: Tokens.radiusMd
                                color: "transparent"
                                gradient: Gradient {
                                    GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.08) }
                                    GradientStop { position: 1.0; color: Tokens.surfaceAlt }
                                }

                                // 装饰：玻璃上缘发丝高光
                                Rectangle {
                                    anchors.top: parent.top
                                    anchors.topMargin: 1
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    width: Math.max(0, parent.width - parent.radius * 1.2)
                                    height: 1
                                    radius: 1
                                    color: Tokens.hairline
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Tokens.spacingMd
                                    anchors.rightMargin: Tokens.spacingMd
                                    spacing: Tokens.spacingMd

                                    Rectangle {
                                        width: Tokens.dp(10)
                                        height: width
                                        radius: width / 2
                                        color: root.aiModelStateColor(modelCard.modelData)
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    Column {
                                        Layout.fillWidth: true
                                        spacing: Tokens.dp(2)

                                        Text {
                                            width: parent.width
                                            text: modelCard.modelData.label
                                            color: Tokens.textPrimary
                                            font.family: Tokens.fontText
                                            font.pixelSize: Tokens.fontBody
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            width: parent.width
                                            text: root.aiModelStateText(modelCard.modelData)
                                                  + " · " + root.aiModelDetail(modelCard.modelData)
                                            color: root.aiModelStateColor(modelCard.modelData)
                                            font.family: Tokens.fontText
                                            font.pixelSize: Tokens.fontCaption
                                            elide: Text.ElideRight
                                        }
                                    }

                                    Button {
                                        objectName: "settingsAiModel:" + modelCard.modelData.key
                                        Layout.alignment: Qt.AlignVCenter
                                        title: modelCard.modelData.state === "ready"
                                               ? Lang.t("ai_sleep") : Lang.t("ai_wake")
                                        kind: modelCard.modelData.state === "ready" ? "secondary" : "ghost"
                                        enabled: modelCard.modelData.modelFound === true
                                                 && modelCard.modelData.state !== "loading"
                                        onClicked: {
                                            if (modelCard.modelData.state === "ready")
                                                AI.sleep(modelCard.modelData.key)
                                            else
                                                AI.wake(modelCard.modelData.key)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ── 空闲休眠 ──────────────────────────
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("ai_idle")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Segmented {
                            objectName: "settingsAiIdle"
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(40)
                            options: root.aiIdleOptions()
                            current: String(AI.idleSeconds)
                            onSelected: (key) => AI.setIdleSeconds(Number(key))
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("ai_idle_hint")
                            role: "caption"
                            color: Tokens.textMuted
                            wrapMode: Text.WordWrap
                        }
                    }

                    // ── 应用上下文 ────────────────────────
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("ai_contexts")
                            role: "caption"
                            color: Tokens.textSecondary
                            strong: true
                            font.family: Tokens.fontDisplay
                            font.letterSpacing: Tokens.dp(1)
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("ai_context_hint")
                            role: "caption"
                            color: Tokens.textMuted
                            wrapMode: Text.WordWrap
                        }
                        Label {
                            Layout.fillWidth: true
                            visible: root.aiContexts.length === 0
                            text: Lang.t("ai_context_empty")
                            role: "body"
                            color: Tokens.textMuted
                            horizontalAlignment: Text.AlignHCenter
                        }

                        Repeater {
                            model: root.aiContexts

                            delegate: Rectangle {
                                id: contextCard
                                required property var modelData

                                Layout.fillWidth: true
                                implicitHeight: Tokens.dp(58)
                                radius: Tokens.radiusMd
                                color: Tokens.surfaceAlt

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Tokens.spacingMd
                                    anchors.rightMargin: Tokens.spacingSm
                                    spacing: Tokens.spacingSm

                                    Column {
                                        Layout.fillWidth: true
                                        spacing: Tokens.dp(2)

                                        Text {
                                            width: parent.width
                                            text: contextCard.modelData.name
                                            color: Tokens.textPrimary
                                            font.family: Tokens.fontText
                                            font.pixelSize: Tokens.fontBody
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            width: parent.width
                                            text: Lang.t("ai_context_row",
                                                         contextCard.modelData.count,
                                                         Number(contextCard.modelData.weight || 0).toFixed(1))
                                            color: Tokens.textMuted
                                            font.family: Tokens.fontText
                                            font.pixelSize: Tokens.fontCaption
                                            elide: Text.ElideRight
                                        }
                                    }

                                    IconButton {
                                        objectName: "settingsAiClear:" + contextCard.modelData.appId
                                        Layout.alignment: Qt.AlignVCenter
                                        icon: "trash"
                                        iconColor: Tokens.danger
                                        buttonSize: Tokens.dp(36)
                                        iconSize: Tokens.dp(18)
                                        onClicked: AI.clearContext(contextCard.modelData.appId)
                                    }
                                }
                            }
                        }

                        Button {
                            Layout.fillWidth: true
                            visible: root.aiContexts.length > 0
                            title: Lang.t("ai_clear_all")
                            kind: "secondary"
                            onClicked: root.clearAllAiContexts()
                        }
                    }
                }
            }

            // ══ 安全（独立安全模块的配置入口，平时不占用桌面）═══════
            Flickable {
                id: securityFlick
                clip: true
                // 系统安全配置对 Agent 隐去：AI 不能读取或改写防护等级
                property bool agentHidden: true
                contentWidth: width
                contentHeight: securityCol.implicitHeight + Tokens.spacingLg * 2
                onVisibleChanged: {
                    if (visible) {
                        root.resetPendingLevel()
                        root.refreshSecurity()
                    }
                }

                VStack {
                    id: securityCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingMd

                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("security_sub")
                        role: "caption"
                        color: Tokens.textSecondary
                        wrapMode: Text.WordWrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: Security.message !== ""
                        text: Security.message
                        role: "caption"
                        color: Security.messageCode !== "" ? Tokens.warning : Tokens.success
                        wrapMode: Text.WordWrap
                    }

                    // ── 防护级别 ─────────────────────────────
                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("security_level")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    Repeater {
                        model: Security.levelDefs
                        delegate: Rectangle {
                            id: levelCard

                            required property var modelData
                            // 高亮跟着「待保存」走，点卡片只是改选择
                            readonly property bool selected: root.pendingLevel === modelData.key
                            // 当前真正生效的级别（有待保存选择时用小徽章标出来）
                            readonly property bool isCurrent: Security.level === modelData.key

                            Layout.fillWidth: true
                            implicitHeight: levelContent.implicitHeight + Tokens.spacingMd * 2
                            radius: Tokens.radiusMd
                            color: selected ? Tokens.accentSoft : "transparent"
                            border.width: selected ? 2 : 1
                            border.color: selected ? Tokens.accent : Tokens.border

                            RowLayout {
                                id: levelContent
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.margins: Tokens.spacingMd
                                spacing: Tokens.spacingMd

                                // 单选圆点
                                Rectangle {
                                    Layout.alignment: Qt.AlignVCenter
                                    width: Tokens.dp(22)
                                    height: width
                                    radius: width / 2
                                    color: "transparent"
                                    border.width: 2
                                    border.color: levelCard.selected ? Tokens.accent : Tokens.border

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: Tokens.dp(10)
                                        height: width
                                        radius: width / 2
                                        color: Tokens.accent
                                        visible: levelCard.selected
                                    }
                                }

                                Column {
                                    Layout.fillWidth: true
                                    spacing: Tokens.dp(3)

                                    RowLayout {
                                        width: parent.width
                                        spacing: Tokens.dp(6)

                                        Label {
                                            text: Lang.t("security_level_" + levelCard.modelData.key)
                                            role: "body"
                                            strong: true
                                        }

                                        Rectangle {
                                            visible: levelCard.modelData.requireSignature === true
                                            implicitWidth: sigBadge.implicitWidth + Tokens.dp(14)
                                            implicitHeight: Tokens.dp(20)
                                            radius: Tokens.dp(10)
                                            color: Tokens.accentSoft

                                            Label {
                                                id: sigBadge
                                                anchors.centerIn: parent
                                                text: Lang.t("security_signature_required")
                                                color: Tokens.accent
                                                font.pixelSize: Tokens.dp(11)
                                            }
                                        }

                                        Rectangle {
                                            visible: levelCard.isCurrent && root.levelDirty
                                            implicitWidth: curBadge.implicitWidth + Tokens.dp(14)
                                            implicitHeight: Tokens.dp(20)
                                            radius: Tokens.dp(10)
                                            color: Tokens.material

                                            Label {
                                                id: curBadge
                                                anchors.centerIn: parent
                                                text: Lang.t("security_current")
                                                color: Tokens.textSecondary
                                                font.pixelSize: Tokens.dp(11)
                                            }
                                        }
                                    }

                                    Label {
                                        width: parent.width
                                        text: Lang.t("security_level_" + levelCard.modelData.key + "_desc")
                                        role: "caption"
                                        color: Tokens.textSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }

                                Icon {
                                    visible: levelCard.selected
                                    name: "check-circle"
                                    size: Tokens.dp(20)
                                    color: Tokens.accent
                                }
                            }

                            MouseArea {
                                objectName: "settingsSecurityLevel:" + levelCard.modelData.key
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                // 不设 preventStealing：点按照常进 onClicked，
                                // 拖动则交还给 Flickable 滚动，避免整页滑不动
                                onClicked: {
                                    root.pendingLevel = levelCard.modelData.key
                                    root.levelPicked = true
                                }
                            }
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("security_level_hint")
                        role: "caption"
                        color: Tokens.textMuted
                        wrapMode: Text.WordWrap
                    }

                    // 保存：只有改了待保存级别才可点，点后弹确认框才真正生效
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingMd

                        Button {
                            objectName: "settingsSecuritySave"
                            title: Security.busy ? Lang.t("security_saving")
                                                 : Lang.t("security_save")
                            kind: "primary"
                            enabled: root.levelDirty && !Security.busy
                            onClicked: root.confirmLevelChange()
                        }

                        Label {
                            Layout.fillWidth: true
                            visible: root.levelDirty
                            text: Lang.t("security_unsaved")
                            role: "caption"
                            color: Tokens.warning
                            wrapMode: Text.WordWrap
                        }
                    }

                    Divider {}

                    // ── 防病毒（内置 ZaiyiAV）──────────────────
                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("security_av")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: avCol.implicitHeight + Tokens.spacingLg * 2
                        radius: Tokens.radiusMd
                        color: "transparent"
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.08) }
                            GradientStop { position: 1.0; color: Tokens.surfaceAlt }
                        }

                        Column {
                            id: avCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spacingLg
                            spacing: Tokens.spacingSm

                            RowLayout {
                                width: parent.width
                                spacing: Tokens.spacingMd

                                Icon {
                                    name: Security.avAvailable ? "shield-check" : "shield-exclamation"
                                    size: Tokens.dp(26)
                                    color: Security.avAvailable ? Tokens.success : Tokens.warning
                                }

                                Column {
                                    Layout.fillWidth: true
                                    spacing: Tokens.dp(2)

                                    Label {
                                        text: Security.avEngine !== "" ? Security.avEngine : "ZaiyiAV"
                                        role: "body"
                                        strong: true
                                    }
                                    Label {
                                        width: parent.width
                                        text: Lang.t("security_av_desc")
                                        role: "caption"
                                        color: Tokens.textSecondary
                                        wrapMode: Text.WordWrap
                                    }
                                }

                                Rectangle {
                                    implicitWidth: avState.implicitWidth + Tokens.dp(16)
                                    implicitHeight: Tokens.dp(24)
                                    radius: Tokens.dp(12)
                                    color: Security.avAvailable ? Qt.rgba(Tokens.success.r, Tokens.success.g, Tokens.success.b, 0.16)
                                                                : Qt.rgba(Tokens.warning.r, Tokens.warning.g, Tokens.warning.b, 0.16)

                                    Label {
                                        id: avState
                                        anchors.centerIn: parent
                                        // 检测中 / 已连接但不支持引擎 / 真正连不上，三种状态分开显示
                                        text: Security.avAvailable ? Lang.t("security_av_ready")
                                              : Security.statusChecking ? Lang.t("security_av_checking")
                                              : Security.statusOffline ? Lang.t("security_av_offline")
                                              : Lang.t("security_av_missing")
                                        color: Security.avAvailable ? Tokens.success
                                               : Security.statusOffline ? Tokens.warning
                                               : Tokens.textMuted
                                        font.pixelSize: Tokens.dp(11)
                                    }
                                }

                                Button {
                                    visible: Security.statusOffline
                                    title: Lang.t("security_recheck")
                                    kind: "secondary"
                                    onClicked: root.refreshSecurity()
                                }
                            }

                            // 特征库信息：版本 / 样本 / 规则 / 更新时间
                            RowLayout {
                                width: parent.width
                                spacing: Tokens.spacingMd

                                Label {
                                    text: Lang.t("security_db_version") + " · "
                                          + (Security.avDatabase !== "" ? Security.avDatabase : "—")
                                    role: "caption"
                                    color: Tokens.textMuted
                                }
                                Label {
                                    text: Lang.t("security_db_signatures") + " · " + Security.avSignatures
                                    role: "caption"
                                    color: Tokens.textMuted
                                }
                                Label {
                                    text: Lang.t("security_db_rules") + " · " + Security.avRules
                                    role: "caption"
                                    color: Tokens.textMuted
                                }
                                Spacer {}
                                Label {
                                    text: Security.avOnline ? Lang.t("security_db_online_on")
                                                           : Lang.t("security_db_online_off")
                                    role: "caption"
                                    color: Security.avOnline ? Tokens.success : Tokens.textMuted
                                }
                            }

                            RowLayout {
                                width: parent.width
                                spacing: Tokens.spacingMd

                                Button {
                                    title: Security.busy && Security.busyAction === "scan"
                                           ? Lang.t("security_scanning_quick")
                                           : Lang.t("security_quick_scan")
                                    kind: "secondary"
                                    enabled: !Security.busy
                                    onClicked: Security.quickScan("")
                                }
                                Button {
                                    title: Security.busy && Security.busyAction === "scan"
                                           ? Lang.t("security_scanning_deep")
                                           : Lang.t("security_deep_scan")
                                    kind: "secondary"
                                    enabled: !Security.busy
                                    onClicked: Security.deepScan("")
                                }
                                Button {
                                    title: Security.busy && Security.busyAction === "update"
                                           ? Lang.t("security_updating")
                                           : Lang.t("security_update_db")
                                    kind: "secondary"
                                    enabled: !Security.busy
                                    onClicked: Security.updateAv()
                                }

                                Label {
                                    Layout.fillWidth: true
                                    text: root.scanSummary()
                                    role: "caption"
                                    color: root.scanClean() ? Tokens.success : Tokens.textSecondary
                                    wrapMode: Text.NoWrap
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    // 安全中心入口：独立窗口，只能从这里打开
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: centerRow.implicitHeight + Tokens.spacingMd * 2
                        radius: Tokens.radiusMd
                        color: Tokens.material
                        border.width: 1
                        border.color: centerMouse.containsMouse ? Tokens.accent : Tokens.separator

                        RowLayout {
                            id: centerRow
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.leftMargin: Tokens.spacingMd
                            anchors.rightMargin: Tokens.spacingMd
                            spacing: Tokens.spacingMd

                            Rectangle {
                                width: Tokens.dp(38)
                                height: width
                                radius: Tokens.dp(12)
                                color: Qt.rgba(Tokens.accent.r, Tokens.accent.g, Tokens.accent.b, 0.16)

                                Icon {
                                    anchors.centerIn: parent
                                    name: "shield-check"
                                    size: Tokens.dp(20)
                                    color: Tokens.accent
                                }
                            }

                            Column {
                                Layout.fillWidth: true
                                spacing: Tokens.dp(2)

                                Label {
                                    text: Lang.t("security_center_open")
                                    role: "body"
                                    strong: true
                                }
                                Label {
                                    width: parent.width
                                    text: Lang.t("security_center_open_desc")
                                    role: "caption"
                                    color: Tokens.textSecondary
                                    wrapMode: Text.NoWrap
                                    elide: Text.ElideRight
                                }
                            }

                            Icon {
                                name: "chevron"
                                size: Tokens.dp(16)
                                color: Tokens.textMuted
                            }
                        }

                        MouseArea {
                            id: centerMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: Security.openCenter()
                        }
                    }

                    // ── 签名与策略 ─────────────────────────────
                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("security_signature")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: policyCol.implicitHeight + Tokens.spacingLg * 2
                        radius: Tokens.radiusMd
                        color: "transparent"
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.08) }
                            GradientStop { position: 1.0; color: Tokens.surfaceAlt }
                        }

                        Column {
                            id: policyCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spacingLg
                            spacing: Tokens.spacingSm

                            RowLayout {
                                width: parent.width
                                spacing: Tokens.spacingMd

                                Label {
                                    Layout.fillWidth: true
                                    text: Lang.t("security_policy_source")
                                    role: "body"
                                }
                                Label {
                                    text: Security.policySource === "signed" ? Lang.t("security_policy_signed")
                                                                             : Lang.t("security_policy_builtin")
                                    role: "body"
                                    color: Security.policyVerified ? Tokens.success : Tokens.textSecondary
                                }
                                Icon {
                                    visible: Security.policyVerified
                                    name: "check-badge"
                                    size: Tokens.dp(18)
                                    color: Tokens.success
                                }
                            }

                            Label {
                                width: parent.width
                                visible: Security.policyExpires !== ""
                                text: Lang.t("security_policy_expires", Security.policyExpires)
                                role: "caption"
                                color: Tokens.textMuted
                            }

                            Label {
                                width: parent.width
                                text: Lang.t("security_trust_key")
                                role: "caption"
                                color: Tokens.textSecondary
                            }

                            Text {
                                width: parent.width
                                text: Security.keyId !== "" ? Security.keyId : Lang.t("security_trust_missing")
                                color: Security.keyId !== "" ? Tokens.textMuted : Tokens.warning
                                font.family: "monospace"
                                font.pixelSize: Tokens.dp(11)
                                wrapMode: Text.WrapAnywhere
                            }

                            Button {
                                width: parent.width
                                title: Lang.t("security_refresh_policy")
                                kind: "secondary"
                                enabled: !Security.busy
                                onClicked: {
                                    var res = Security.refreshPolicy()
                                    if (res && !res.ok)
                                        Security.message = Lang.t("security_policy_fail", res.message || res.code || "")
                                }
                            }
                        }
                    }

                    // ── 最近安全事件 ───────────────────────────
                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("security_audit")
                        role: "caption"
                        color: Tokens.textSecondary
                        strong: true
                        font.family: Tokens.fontDisplay
                        font.letterSpacing: Tokens.dp(1)
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: auditCol.implicitHeight + Tokens.spacingLg * 2
                        radius: Tokens.radiusMd
                        color: "transparent"
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.08) }
                            GradientStop { position: 1.0; color: Tokens.surfaceAlt }
                        }

                        Column {
                            id: auditCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.top: parent.top
                            anchors.margins: Tokens.spacingLg
                            spacing: Tokens.spacingSm

                            Label {
                                width: parent.width
                                visible: Security.auditItems.length === 0
                                text: Lang.t("security_audit_empty")
                                role: "caption"
                                color: Tokens.textMuted
                            }

                            Repeater {
                                model: Security.auditItems

                                delegate: RowLayout {
                                    required property var modelData
                                    width: parent.width
                                    spacing: Tokens.spacingMd

                                    Label {
                                        text: String(modelData.ts || "").replace("T", " ").substring(5, 16)
                                        role: "caption"
                                        color: Tokens.textMuted
                                    }
                                    Label {
                                        Layout.fillWidth: true
                                        text: Security.auditText(modelData)
                                        role: "caption"
                                        color: Tokens.textSecondary
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ══ 关于 ═══════════════════════════════════
            Flickable {
                clip: true
                contentWidth: width
                contentHeight: aboutCol.implicitHeight + Tokens.spacingLg * 2

                VStack {
                    id: aboutCol
                    x: Tokens.spacingLg
                    y: Tokens.spacingLg
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingLg

                    // 图库矢量图标（来自 zui/ZUI/assets/icons/，丢进去即可用）
                    Picture {
                        Layout.alignment: Qt.AlignHCenter
                        name: "logo"
                        width: Tokens.dp(72)
                        height: width
                        fillMode: Image.PreserveAspectFit
                    }
                    HStack {
                        Layout.alignment: Qt.AlignHCenter
                        spacing: Tokens.spacingLg
                        Picture { name: "car";    width: Tokens.dp(28); height: width }
                        Picture { name: "gauge";  width: Tokens.dp(28); height: width }
                        Picture { name: "bolt";   width: Tokens.dp(28); height: width }
                        Picture { name: "signal"; width: Tokens.dp(28); height: width }
                    }

                    Divider {}

                    HStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Icon {
                            name: "info"
                            size: Tokens.dp(18)
                            color: Tokens.textSecondary
                            Layout.alignment: Qt.AlignVCenter
                        }
                        Label {
                            text: Lang.t("version")
                            role: "body"
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter
                        }
                        Label {
                            text: Platform.version
                            role: "body"
                            color: Tokens.textSecondary
                            Layout.alignment: Qt.AlignVCenter
                        }
                    }

                    Divider {}

                    // 系统更新入口：安装 .zcupd 更新包，保留全部用户数据
                    ListRow {
                        Layout.fillWidth: true
                        visible: Platform.systemUpdateSupported
                        icon: "cloud-arrow-down"
                        iconBg: "#30B0C7"
                        title: Lang.t("update_row")
                        value: Lang.t("update_row_desc")
                        onClicked: root.openUpdatePage()
                    }

                    // 系统提示引导（TipsApp）：随时回来看
                    ListRow {
                        Layout.fillWidth: true
                        icon: "info"
                        iconBg: "#FF9F0A"
                        title: Lang.t("tips_row")
                        value: Lang.t("tips_row_desc")
                        onClicked: DesktopState.openPanel("tips", Lang.t("app_tips"))
                    }

                    Label {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        text: Platform.vendor
                        role: "caption"
                        color: Tokens.textSecondary
                        horizontalAlignment: Text.AlignHCenter
                    }
                }
            }
        }

        // ── 底部：淡灰辅助声明 ────────────────────────
        Label {
            Layout.fillWidth: true
            visible: !root.menuMode || root.inSection
            Layout.topMargin: Tokens.spacingSm
            Layout.bottomMargin: Tokens.spacingMd
            text: Lang.t("ai_notice")
            role: "caption"
            color: Tokens.textMuted
            horizontalAlignment: Text.AlignHCenter
        }
    }

    // ── 应用存储详情页（覆盖在设置内容之上）───────────────
    Rectangle {
        id: storagePage
        anchors.fill: parent
        visible: root.storageApp !== null
        color: Tokens.background
        z: 100

        Flickable {
            anchors.fill: parent
            clip: true
            contentWidth: width
            contentHeight: storageCol.implicitHeight + Tokens.spacingLg * 2
            boundsBehavior: Flickable.StopAtBounds

            VStack {
                id: storageCol
                x: Tokens.spacingLg
                y: Tokens.spacingLg
                width: parent.width - Tokens.spacingLg * 2
                spacing: Tokens.spacingLg

                // 应用信息
                HStack {
                    spacing: Tokens.spacingMd

                    Rectangle {
                        Layout.preferredWidth: Tokens.dp(44)
                        Layout.preferredHeight: Tokens.dp(44)
                        radius: Tokens.dp(12)
                        color: root.storageApp ? (root.storageApp.accent || Tokens.accent) : Tokens.accent
                        gradient: Gradient {
                            GradientStop {
                                position: 0.0
                                color: root.storageApp
                                       ? Qt.lighter(root.storageApp.accent || Tokens.accent, 1.18)
                                       : Tokens.accent
                            }
                            GradientStop {
                                position: 1.0
                                color: root.storageApp
                                       ? Qt.darker(root.storageApp.accent || Tokens.accent, 1.12)
                                       : Tokens.accent
                            }
                        }
                        Layout.alignment: Qt.AlignVCenter

                        Icon {
                            anchors.centerIn: parent
                            name: "store"
                            size: Tokens.dp(21)
                            color: "#FFFFFF"
                        }
                    }

                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.dp(2)

                        Label {
                            Layout.fillWidth: true
                            text: root.storageApp ? root.storageApp.name : ""
                            role: "body"
                            strong: true
                            elide: Text.ElideRight
                        }
                        Label {
                            Layout.fillWidth: true
                            text: root.storageApp
                                  ? Platform.kindLabel(root.storageApp.kind) + " · " + root.storageApp.id
                                  : ""
                            role: "caption"
                            color: Tokens.textMuted
                            elide: Text.ElideRight
                        }
                    }

                    Button {
                        Layout.alignment: Qt.AlignVCenter
                        title: Lang.t("storage_refresh")
                        kind: "ghost"
                        enabled: root.storageBusy === ""
                        onClicked: root.refreshAppStorage()
                    }
                }

                // 存储明细：本体不可删，数据 / 缓存 / AI 上下文可清理
                VStack {
                    Layout.fillWidth: true
                    spacing: 0

                    StorageRow {
                        label: Lang.t("storage_body")
                        value: Platform.bytesText(root.storageInfo.bodyBytes)
                        hint: Lang.t("storage_body_hint")
                    }

                    Divider {}

                    StorageRow {
                        label: Lang.t("storage_data")
                        value: Platform.bytesText(root.storageInfo.dataBytes)
                        hint: root.storageInfo.kind === "apk"
                              ? Lang.t("storage_android_managed")
                              : (root.storageInfo.canClearData
                                 ? Lang.t("storage_data_hint")
                                 : Lang.t("storage_managed_by_app"))
                    }

                    Divider {}

                    StorageRow {
                        label: Lang.t("storage_cache")
                        value: Platform.bytesText(root.storageInfo.cacheBytes)
                        hint: root.storageInfo.canClearCache
                              ? Lang.t("storage_cache_hint")
                              : Lang.t("storage_managed_by_app")
                    }

                    Divider {}

                    StorageRow {
                        label: Lang.t("storage_ai")
                        value: root.storageAiText(root.storageInfo)
                        valueColor: root.storageInfo.aiWarmed ? Tokens.success : Tokens.textSecondary
                        hint: root.storageAiHint(root.storageInfo)
                    }
                }

                // 清理操作
                Flow {
                    Layout.fillWidth: true
                    spacing: Tokens.spacingSm

                    Button {
                        visible: root.storageInfo.canClearCache === true
                        title: Lang.t("storage_clear_cache")
                        kind: "secondary"
                        enabled: root.storageBusy === ""
                        onClicked: root.clearStorage("cache")
                    }

                    Button {
                        visible: root.storageInfo.canClearData === true
                        title: Lang.t("storage_clear_all")
                        kind: "danger"
                        enabled: root.storageBusy === ""
                        onClicked: root.confirmClearStorage()
                    }

                    Button {
                        visible: root.storageInfo.canClearData !== true
                                && root.storageInfo.canClearAi === true
                        title: Lang.t("storage_clear_ai")
                        kind: "secondary"
                        enabled: root.storageBusy === ""
                        onClicked: root.clearStorage("ai")
                    }
                }
            }
        }
    }

    // ── 系统更新页（覆盖在设置内容之上）───────────────────
    Rectangle {
        id: updatePage
        anchors.fill: parent
        visible: root.updateOpen
        color: Tokens.background
        z: 100

        readonly property var candidate: root.updateCandidate()

        Flickable {
            anchors.fill: parent
            clip: true
            contentWidth: width
            contentHeight: updateCol.implicitHeight + Tokens.spacingLg * 2
            boundsBehavior: Flickable.StopAtBounds

            VStack {
                id: updateCol
                x: Tokens.spacingLg
                y: Tokens.spacingLg
                width: parent.width - Tokens.spacingLg * 2
                spacing: Tokens.spacingLg

                // 标题：图标 + 当前版本 + 重新扫描
                HStack {
                    spacing: Tokens.spacingMd

                    Rectangle {
                        Layout.preferredWidth: Tokens.dp(44)
                        Layout.preferredHeight: Tokens.dp(44)
                        radius: Tokens.dp(12)
                        color: "#30B0C7"
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Qt.lighter("#30B0C7", 1.18) }
                            GradientStop { position: 1.0; color: Qt.darker("#30B0C7", 1.12) }
                        }
                        Layout.alignment: Qt.AlignVCenter

                        Icon {
                            anchors.centerIn: parent
                            name: "cloud-arrow-down"
                            size: Tokens.dp(21)
                            color: "#FFFFFF"
                        }
                    }

                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.dp(2)

                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("update_title")
                            role: "body"
                            strong: true
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("update_current_version") + " " + Platform.version
                            role: "caption"
                            color: Tokens.textMuted
                        }
                    }

                    Button {
                        Layout.alignment: Qt.AlignVCenter
                        title: Lang.t("update_scan")
                        kind: "ghost"
                        enabled: !Platform.systemUpdating && !Platform.systemUpdateChecking
                        onClicked: root.refreshUpdatePackages()
                    }
                }

                // 数据保留说明：更新只动系统运行时
                Surface {
                    Layout.fillWidth: true
                    implicitHeight: keepNote.implicitHeight + Tokens.spacingMd * 2
                    mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusLg).background(Tokens.surface)

                    HStack {
                        id: keepNote
                        anchors.fill: parent
                        spacing: Tokens.spacingSm

                        Icon {
                            name: "shield-check"
                            size: Tokens.dp(18)
                            color: Tokens.success
                            Layout.alignment: Qt.AlignTop
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Lang.t("update_keep_note")
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                    }
                }

                // 更新包列表
                Label {
                    visible: root.updatePackages.length === 0
                    text: root.updateScanning ? Lang.t("update_scanning")
                                              : Lang.t("update_empty_title")
                    role: "body"
                    strong: true
                }
                Label {
                    visible: root.updatePackages.length === 0
                    text: Lang.t("update_empty_hint")
                    role: "caption"
                    color: Tokens.textMuted
                }

                VStack {
                    Layout.fillWidth: true
                    spacing: 0
                    visible: root.updatePackages.length > 0

                    Repeater {
                        model: root.updatePackages

                        delegate: VStack {
                            id: packageRow
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            spacing: 0

                            ListRow {
                                icon: "document-arrow-down"
                                iconBg: root.updatePath === packageRow.modelData.path ? Tokens.accent : "#8E8E93"
                                title: packageRow.modelData.name
                                value: packageRow.modelData.sizeText
                                onClicked: root.selectUpdatePackage(packageRow.modelData.path)
                            }

                            Divider {
                                visible: packageRow.index < root.updatePackages.length - 1
                            }
                        }
                    }
                }

                // 选中包详情
                Label {
                    visible: root.updatePath === "" && root.updatePackages.length > 0
                    text: Lang.t("update_pick_hint")
                    role: "caption"
                    color: Tokens.textMuted
                }

                Label {
                    visible: root.updatePath !== "" && Platform.systemUpdateChecking
                    text: Lang.t("update_checking")
                    role: "caption"
                    color: Tokens.textMuted
                }

                Surface {
                    Layout.fillWidth: true
                    visible: root.updatePath !== "" && updatePage.candidate.ok === true
                    implicitHeight: updateDetails.implicitHeight + Tokens.spacingMd * 2
                    mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusLg).background(Tokens.surface)

                    VStack {
                        id: updateDetails
                        anchors.fill: parent
                        spacing: Tokens.spacingSm

                        HStack {
                            Layout.fillWidth: true
                            spacing: Tokens.spacingSm

                            Label {
                                Layout.fillWidth: true
                                text: updatePage.candidate.version || ""
                                role: "headline"
                            }
                            Label {
                                text: updatePage.candidate.compatible === false
                                      ? Lang.t("update_package_invalid")
                                      : (updatePage.candidate.newer === true
                                         ? Lang.t("update_newer")
                                         : Lang.t("update_same"))
                                role: "caption"
                                strong: true
                                color: updatePage.candidate.compatible === false
                                       ? Tokens.danger
                                       : (updatePage.candidate.newer === true ? Tokens.success : Tokens.textMuted)
                            }
                        }

                        Repeater {
                            model: root.updateInfoRows()

                            delegate: HStack {
                                id: infoRow
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: Tokens.spacingSm

                                Label {
                                    Layout.fillWidth: true
                                    text: infoRow.modelData.label
                                    role: "caption"
                                    color: Tokens.textSecondary
                                }
                                Label {
                                    text: infoRow.modelData.value
                                    role: "caption"
                                    color: Tokens.textMuted
                                }
                            }
                        }

                        Label {
                            Layout.fillWidth: true
                            visible: updatePage.candidate.notes !== undefined
                                     && String(updatePage.candidate.notes || "") !== ""
                            text: Lang.t("update_notes") + "：" + String(updatePage.candidate.notes || "")
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                    }
                }

                // 安装按钮
                Button {
                    Layout.alignment: Qt.AlignHCenter
                    visible: !Platform.systemUpdating
                    title: Lang.t("update_install")
                    enabled: root.updateCanInstall
                    onClicked: root.confirmInstallUpdate()
                }

                // 进度
                VStack {
                    Layout.fillWidth: true
                    visible: Platform.systemUpdating
                             || Platform.systemUpdatePhase === "done"
                    spacing: Tokens.spacingSm

                    Label {
                        Layout.fillWidth: true
                        text: Platform.systemUpdatePhase === "done"
                              ? Lang.t("update_done_title")
                              : Lang.t("update_installing")
                        role: "body"
                        strong: true
                    }
                    ProgressBar {
                        Layout.fillWidth: true
                        value: Platform.systemUpdatePercent
                    }
                    HStack {
                        Layout.fillWidth: true
                        spacing: Tokens.spacingSm

                        Label {
                            text: Math.round(Platform.systemUpdatePercent * 100) + "%"
                            role: "caption"
                            color: Tokens.textSecondary
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Platform.systemUpdateDetail
                            role: "caption"
                            color: Tokens.textMuted
                            elide: Text.ElideRight
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        text: Lang.t("update_restart_hint")
                        role: "caption"
                        color: Tokens.textMuted
                    }
                }

                // 错误
                Label {
                    Layout.fillWidth: true
                    visible: Platform.systemUpdateError !== "" && !Platform.systemUpdating
                    text: Lang.t("update_failed") + "：" + Platform.systemUpdateError
                    role: "caption"
                    color: Tokens.danger
                }
            }
        }
    }

    // 清除应用数据确认（不包含应用本体）
    function confirmClearStorage() {
        if (root.storageApp === null)
            return
        Prompts.show({
            icon: "trash",
            iconColor: Tokens.danger,
            title: Lang.t("storage_clear_confirm_title"),
            text: Lang.t("storage_clear_confirm_body", root.storageApp.name),
            confirmText: Lang.t("storage_clear_confirm_action"),
            confirmKind: "danger",
            onConfirm: () => root.clearStorage("all")
        })
    }

    // 卸载确认：走全局提示面板（无「跳转」，按钮自动隐藏）
    function confirmUninstall(app) {
        if (!app)
            return
        Prompts.show({
            icon: "trash",
            iconColor: Tokens.danger,
            title: Lang.t("uninstall_confirm_title"),
            text: Lang.t("uninstall_confirm_body", app.name),
            confirmText: Lang.t("uninstall"),
            confirmKind: "danger",
            onConfirm: () => Platform.uninstall(app.id)
        })
    }

    // 打开安卓设置：没启动就先弹面板，可选「确定=启动」「跳转=仍然打开」
    function openAndroid() {
        const app = {
            id: "apk:com.android.settings",
            name: Lang.t("wd_settings"),
            kind: "apk",
            package: "com.android.settings"
        }
        if (Platform.waydroidReady) {
            DesktopState.openApp(app)
            return
        }
        Prompts.show({
            icon: "store",
            iconColor: Tokens.success,
            title: Lang.t("wd_stopped"),
            text: Lang.t("wd_start_prompt"),
            confirmText: Lang.t("wd_start"),
            jumpText: Lang.t("open_anyway"),
            onConfirm: () => Platform.waydroidStart(),
            onJump: () => DesktopState.openApp(app)
        })
    }

    // ── 主题色：128 色氛围灯色条（左 → 右 = 色相 0° → 360°）──
    component AccentPicker: VStack {
        id: picker

        Layout.fillWidth: true
        spacing: Tokens.spacingSm

        readonly property int count: Tokens.accentCount
        readonly property int index: Math.max(0, Math.min(count - 1, Settings.accentIndex))
        readonly property string hex: String(Tokens.accentPalette[index]).toUpperCase()

        function pickAt(x) {
            Settings.setAccentIndex(x / Math.max(1, strip.width) * count, false)
        }

        Label {
            text: Lang.t("accent_color")
            role: "caption"
            color: Tokens.textSecondary
            strong: true
            font.family: Tokens.fontDisplay
            font.letterSpacing: Tokens.dp(1)
        }

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: Tokens.dp(56)

            // 色条外圈柔光（用当前主题色，选中时整条会跟着染色）
            Rectangle {
                anchors.fill: parent
                anchors.margins: -Tokens.dp(3)
                radius: height / 2
                color: Tokens.glowSoft
                z: -1
            }

            // 128 色光谱：Canvas 一次性绘制，圆角用路径裁剪
            Item {
                id: strip
                anchors.fill: parent
                anchors.margins: Tokens.dp(3)
                clip: true

                Canvas {
                    id: spectrum
                    anchors.fill: parent
                    onWidthChanged: requestPaint()
                    onHeightChanged: requestPaint()

                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.reset()
                        var w = width, h = height, r = h / 2
                        // 圆角裁剪
                        ctx.beginPath()
                        ctx.moveTo(r, 0)
                        ctx.lineTo(w - r, 0)
                        ctx.arc(w - r, r, r, -Math.PI / 2, Math.PI / 2, false)
                        ctx.lineTo(r, h)
                        ctx.arc(r, r, r, Math.PI / 2, Math.PI * 1.5, false)
                        ctx.closePath()
                        ctx.clip()

                        var band = w / picker.count
                        for (var i = 0; i < picker.count; ++i) {
                            ctx.fillStyle = Tokens.accentPalette[i]
                            ctx.fillRect(Math.floor(i * band), 0, Math.ceil(band) + 1, h)
                        }
                    }
                }
            }

            // 选区指针：白环 + 当前色实心圆
            Rectangle {
                id: puck
                width: Tokens.dp(34)
                height: width
                radius: width / 2
                x: Math.max(strip.x, Math.min(strip.x + strip.width - width,
                          strip.x + (picker.index + 0.5) * strip.width / picker.count - width / 2))
                y: strip.y + (strip.height - height) / 2
                color: Tokens.accentPalette[picker.index]
                border.width: Tokens.dp(3)
                border.color: "#FFFFFF"
                Behavior on x { NumberAnimation { duration: Tokens.durationFast; easing.type: Easing.OutCubic } }

                // 指针投影，保证在浅色段上也能看清
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Tokens.dp(2)
                    radius: width / 2
                    color: Tokens.shadowSoft
                    z: -1
                }
            }

            MouseArea {
                id: pickArea
                objectName: "settingsAccentBar"
                anchors.fill: strip
                cursorShape: Qt.PointingHandCursor
                onPressed: (mouse) => picker.pickAt(mouse.x)
                onPositionChanged: (mouse) => { if (pressed) picker.pickAt(mouse.x) }
                onReleased: Settings.setAccentIndex(picker.index, true)
            }
        }

        HStack {
            spacing: Tokens.spacingSm

            Rectangle {
                width: Tokens.dp(14)
                height: width
                radius: width / 2
                // 与色条、hex 读数保持一致，显示色板原色
                color: Tokens.accentPalette[picker.index]
                Layout.alignment: Qt.AlignVCenter
            }
            Label {
                text: picker.hex
                role: "caption"
                color: Tokens.textSecondary
                Layout.alignment: Qt.AlignVCenter
            }
            Item { Layout.fillWidth: true }
            Label {
                text: Lang.t("accent_hint")
                role: "caption"
                color: Tokens.textMuted
                Layout.alignment: Qt.AlignVCenter
            }
        }

        // 主题色自适应壁纸：开启后从壁纸提取主色，手动选色会自动关掉它
        SettingToggle {
            objectName: "settingsAccentAuto"
            Layout.fillWidth: true
            title: Lang.t("accent_auto")
            description: Lang.t("accent_auto_hint")
            checked: Settings.accentAuto
            onToggled: (value) => Settings.setAccentAuto(value)
        }
    }

    // ── 复用的设置行：标题 + 说明 + 右侧开关 ──────────────
    component SettingToggle: Rectangle {
        id: settingRow

        property string title: ""
        property string description: ""
        property bool checked: false
        signal toggled(bool value)

        Layout.fillWidth: true
        implicitHeight: Tokens.dp(68)
        radius: Tokens.radiusMd
        color: "transparent"
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.08) }
            GradientStop { position: 1.0; color: Tokens.surfaceAlt }
        }

        // 装饰：双层投影（柔影 + 硬影），玻璃卡片浮起感
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(8)
            anchors.leftMargin: Tokens.dp(2)
            anchors.rightMargin: Tokens.dp(2)
            radius: parent.radius
            color: Tokens.shadowSoft
            z: -1
        }
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(3)
            anchors.leftMargin: Tokens.dp(3)
            anchors.rightMargin: Tokens.dp(3)
            radius: parent.radius
            color: Tokens.shadowHard
            z: -1
        }
        // 装饰：玻璃上缘发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(0, parent.width - parent.radius * 1.2)
            height: 1
            radius: 1
            color: Tokens.hairline
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Tokens.spacingMd
            anchors.rightMargin: Tokens.spacingMd
            spacing: Tokens.spacingMd

            Column {
                Layout.fillWidth: true
                spacing: Tokens.dp(2)

                Text {
                    width: parent.width
                    text: settingRow.title
                    color: Tokens.textPrimary
                    font.family: Tokens.fontText
                    font.pixelSize: Tokens.fontBody
                    elide: Text.ElideRight
                }
                Text {
                    width: parent.width
                    visible: settingRow.description !== ""
                    text: settingRow.description
                    color: Tokens.textMuted
                    font.family: Tokens.fontText
                    font.pixelSize: Tokens.fontCaption
                    wrapMode: Text.WordWrap
                }
            }

            Toggle {
                id: toggleControl
                // 供 Agent / 测试精确点击开关本体
                objectName: settingRow.objectName !== "" ? settingRow.objectName + ":switch" : ""
                Layout.alignment: Qt.AlignVCenter
                checked: settingRow.checked
                onToggled: (value) => {
                    settingRow.toggled(value)
                    // Toggle 点击时会给 checked 赋值并打断绑定，这里补回
                    checked = Qt.binding(function () { return settingRow.checked })
                }
            }
        }
    }

    // ── 蓝牙设备行：名称 + 状态 + 配对/连接/断开/忽略 ──────
    component BtDeviceRow: Rectangle {
        id: btRow

        property var device: null

        readonly property string address: device && device.address !== undefined
                                          ? String(device.address) : ""
        readonly property bool connected: device && device.connected === true
        readonly property bool paired: device && device.paired === true
        readonly property bool rowBusy: Bluetooth.busy === address

        function statusText() {
            if (btRow.rowBusy)
                return Lang.t("bt_busy")
            if (btRow.connected)
                return Lang.t("bt_connected")
            if (btRow.paired)
                return Lang.t("bt_paired")
            return btRow.address
        }

        Layout.fillWidth: true
        implicitHeight: Tokens.dp(68)
        radius: Tokens.radiusMd
        color: "transparent"
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.08) }
            GradientStop { position: 1.0; color: Tokens.surfaceAlt }
        }

        // 装饰：玻璃上缘发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(0, parent.width - parent.radius * 1.2)
            height: 1
            radius: 1
            color: Tokens.hairline
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Tokens.spacingMd
            anchors.rightMargin: Tokens.spacingMd
            spacing: Tokens.spacingSm

            Rectangle {
                implicitWidth: Tokens.dp(34)
                implicitHeight: Tokens.dp(34)
                radius: Tokens.dp(11)
                color: btRow.connected ? Tokens.accent : Tokens.surface
                Layout.alignment: Qt.AlignVCenter

                Icon {
                    anchors.centerIn: parent
                    name: "bluetooth"
                    size: Tokens.dp(17)
                    color: btRow.connected ? "#FFFFFF" : Tokens.textSecondary
                }
            }

            Column {
                Layout.fillWidth: true
                spacing: Tokens.dp(2)

                Text {
                    width: parent.width
                    text: btRow.device ? String(btRow.device.name || btRow.address) : ""
                    color: Tokens.textPrimary
                    font.family: Tokens.fontText
                    font.pixelSize: Tokens.fontBody
                    elide: Text.ElideRight
                }
                Text {
                    width: parent.width
                    text: btRow.statusText()
                    color: btRow.connected ? Tokens.accent : Tokens.textMuted
                    font.family: Tokens.fontText
                    font.pixelSize: Tokens.fontCaption
                    elide: Text.ElideRight
                }
            }

            Label {
                visible: btRow.device && btRow.device.battery !== undefined
                         && btRow.device.battery >= 0
                text: btRow.device ? btRow.device.battery + "%" : ""
                role: "caption"
                color: Tokens.textSecondary
                Layout.alignment: Qt.AlignVCenter
            }

            Button {
                objectName: btRow.connected ? "settingsBtDisconnect" : "settingsBtConnect"
                visible: btRow.connected || btRow.paired
                enabled: !btRow.rowBusy
                title: btRow.connected ? Lang.t("bt_disconnect") : Lang.t("bt_connect")
                kind: "secondary"
                implicitHeight: Tokens.dp(34)
                Layout.alignment: Qt.AlignVCenter
                onClicked: {
                    if (btRow.connected)
                        Bluetooth.disconnect(btRow.address)
                    else
                        Bluetooth.connect(btRow.address)
                }
            }

            Button {
                objectName: "settingsBtPair"
                visible: !btRow.connected && !btRow.paired
                enabled: !btRow.rowBusy
                title: Lang.t("bt_pair")
                kind: "primary"
                implicitHeight: Tokens.dp(34)
                Layout.alignment: Qt.AlignVCenter
                onClicked: Bluetooth.pair(btRow.address)
            }

            Button {
                objectName: "settingsBtForget"
                visible: btRow.paired || btRow.connected
                enabled: !btRow.rowBusy
                title: Lang.t("bt_forget")
                kind: "ghost"
                implicitHeight: Tokens.dp(34)
                Layout.alignment: Qt.AlignVCenter
                onClicked: Bluetooth.forget(btRow.address)
            }
        }
    }

    // ── 存储明细行：名称 + 体积 + 说明 ──────────────────────
    component StorageRow: VStack {
        id: storageRow

        property string label: ""
        property string value: ""
        property string hint: ""
        property color valueColor: Tokens.textPrimary

        Layout.fillWidth: true
        Layout.topMargin: Tokens.spacingMd
        Layout.bottomMargin: Tokens.spacingMd
        spacing: Tokens.dp(4)

        HStack {
            Layout.fillWidth: true
            spacing: Tokens.spacingMd

            Label {
                Layout.fillWidth: true
                text: storageRow.label
                role: "body"
                elide: Text.ElideRight
            }
            Label {
                text: storageRow.value
                role: "body"
                strong: true
                color: storageRow.valueColor
                horizontalAlignment: Text.AlignRight
            }
        }

        Label {
            Layout.fillWidth: true
            visible: storageRow.hint !== ""
            text: storageRow.hint
            role: "caption"
            color: Tokens.textMuted
            wrapMode: Text.WordWrap
        }
    }
}
