pragma Singleton
import QtQuick
import ZUI

/*!
    Notifications —— 消息中心数据源

    只放"真正发生过的事"：安装 / 卸载结果、安卓环境就绪，
    以及各模块主动 push() 的提示。不写磁盘，重启即清空。

    条目结构：{ id, title, body, icon, time, read, appId, appName, accent, importance }
    最新的排在最前面，最多保留 50 条。

    第三方应用通过 ZUI Notifier → Host 投递，权限由 Host 统一校验；
    通过权限校验且允许横幅的通知，会额外进入 banner 状态供顶部横幅展示。
*/
QtObject {
    id: notify

    property var items: []
    // 当前要展示的应用通知横幅（null = 无）；NotificationLayer 消费
    property var banner: null
    // 每来一条新横幅自增，用来让横幅层重新计时（同一条重复投递也能刷新）
    property int bannerSeq: 0

    readonly property var _host: {
        try {
            return (typeof Host !== "undefined" && Host !== null) ? Host : null
        } catch (e) {
            return null
        }
    }
    readonly property int count: items.length
    readonly property int unread: {
        let n = 0
        for (let i = 0; i < items.length; ++i)
            if (!items[i].read) n++
        return n
    }
    readonly property bool hasItems: items.length > 0

    property int _seq: 0
    property bool _wasInstalling: false
    property string _lastUninstallingId: ""

    // ── 专注模式 ─────────────────────────────────────────
    // 交给本机模型判断的请求：requestId → 待判定的条目
    property var _focusPending: ({})

    //! 追加一条系统消息（最新在前）
    function push(title, body, icon) {
        const entry = {
            id: ++_seq,
            title: title || "",
            body: body || "",
            icon: icon || "info",
            time: Date.now(),
            read: false,
            appId: "",
            appName: "",
            accent: "",
            importance: "default"
        }
        const next = items.slice()
        next.unshift(entry)
        while (next.length > 50)
            next.pop()
        items = next
    }

    //! 追加一条应用通知（payload 已由 Host 做过权限校验）
    function pushApp(appId, payload) {
        if (!payload)
            return
        const app = Apps.findById("zui:" + appId)
        const importance = payload.importance || "default"
        const entry = {
            id: ++_seq,
            title: payload.title || "",
            body: payload.body || "",
            icon: payload.icon || "info",
            time: payload.time || Date.now(),
            read: false,
            appId: appId,
            appName: app ? app.name : "",
            accent: app ? app.accent : "",
            importance: importance
        }
        const next = items.slice()
        next.unshift(entry)
        while (next.length > 50)
            next.pop()
        items = next

        // 专注模式：高重要程度照常弹；其余按「传统挡 / 智能挡」决定
        const wants = _bannerWanted(payload, importance)
        if (wants === true) {
            banner = entry
            bannerSeq++
        } else if (wants === null) {
            _judgeFocus(entry)
        }
    }

    // true = 直接弹横幅；false = 静默；null = 交给本机 AI 判断
    function _bannerWanted(payload, importance) {
        if (!payload.banner)
            return false
        if (!Settings.focusMode)
            return true
        if (importance === "high")
            return true
        return Settings.focusLevel === "smart" ? null : false
    }

    // 智能挡：把「中 / 低」通知交给常驻的 0.8B 读内容判断。
    // 模型不可用 / 超时无结论时保持安静（专注优先，通知仍留在列表里）。
    function _judgeFocus(entry) {
        const requestId = AI.ask("system.focus", _focusPrompt(entry),
                                 { model: "fast", temperature: 0, maxTokens: 4 })
        if (requestId)
            _focusPending[requestId] = entry
    }

    function _focusPrompt(entry) {
        if (Lang.code === "en")
            return "You are the notification gatekeeper of a car head unit. "
                 + "Decide whether this notification is urgent enough to interrupt the driver right now. "
                 + "Answer with 1 (interrupt) or 0 (stay quiet), nothing else.\n"
                 + "Title: " + entry.title + "\nBody: " + entry.body
        return "你是车机通知的守门人。判断这条通知是否紧急到需要立刻打断正在开车的用户。"
             + "只回答 1（需要打断）或 0（保持安静），不要解释。\n"
             + "标题：" + entry.title + "\n内容：" + entry.body
    }

    function _focusVerdict(requestId, text) {
        const entry = _focusPending[requestId]
        if (!entry)
            return
        delete _focusPending[requestId]
        const urgent = /^\s*(1|是|yes)/i.test(text)
        if (!urgent || !_hasEntry(entry.id))
            return
        banner = entry
        bannerSeq++
    }

    function _hasEntry(id) {
        for (let i = 0; i < items.length; ++i)
            if (items[i].id === id) return true
        return false
    }

    //! 最近若干条通知的纯文本摘要（喂给 AI 总结，也是调试时的可读快照）
    function digest(limit) {
        const n = Math.min(limit > 0 ? limit : 8, items.length)
        const lines = []
        for (let i = 0; i < n; ++i) {
            const it = items[i]
            const tag = it.importance === "high" ? (Lang.code === "en" ? "[high] " : "[高] ") : ""
            let line = (i + 1) + ". " + tag + (it.title || "")
            if (it.body)
                line += " — " + it.body
            lines.push(line)
        }
        return lines.join("\n")
    }

    //! 收起横幅（传 id 时只收指定那条，避免旧定时器关掉新横幅）
    function clearBanner(id) {
        if (!banner)
            return
        if (id === undefined || banner.id === id)
            banner = null
    }

    function clear() {
        items = []
    }

    function dismiss(id) {
        const next = []
        for (let i = 0; i < items.length; ++i)
            if (items[i].id !== id) next.push(items[i])
        items = next
    }

    function markAllRead() {
        if (unread === 0)
            return
        const next = items.slice()
        for (let i = 0; i < next.length; ++i)
            next[i] = { id: next[i].id, title: next[i].title, body: next[i].body,
                        icon: next[i].icon, time: next[i].time, read: true }
        items = next
    }

    //! 相对时间：1 分钟内"刚刚"，1 小时内"N 分钟前"，否则 HH:mm
    function timeText(ms) {
        const diff = Date.now() - ms
        if (diff < 60000)
            return Lang.t("notif_just_now")
        if (diff < 3600000)
            return Math.floor(diff / 60000) + " " + Lang.t("notif_minutes")
        return Qt.formatTime(new Date(ms), "hh:mm")
    }

    // ── 事件接入 ────────────────────────────────────────
    // 应用通知：Host 侧校验权限后统一发到这里
    property Connections _hostConn: Connections {
        target: notify._host
        function onAppNotification(appId, payload) {
            notify.pushApp(appId, payload)
        }
    }

    // 智能挡判断结果（返回 1 / 0；失败当作「不值得打扰」）
    property Connections _aiConn: Connections {
        target: AI
        function onDone(requestId, text, meta) {
            notify._focusVerdict(requestId, String(text || ""))
        }
        function onFailed(requestId, message) {
            notify._focusVerdict(requestId, "")
        }
    }

    property Connections _platformConn: Connections {
        target: Platform

        // 安装：只认"曾经真的开始过"的那次结果
        function onInstallingChanged() {
            if (Platform.installing) {
                notify._wasInstalling = true
                return
            }
            if (!notify._wasInstalling)
                return
            notify._wasInstalling = false
            const name = notify._fileName(Platform.installPath)
            if (Platform.installOk)
                notify.push(Lang.t("notif_install_ok"), name, "check")
            else
                notify.push(Lang.t("notif_install_fail"),
                            Platform.installMessage !== "" ? Platform.installMessage : name,
                            "info")
        }

        function onUninstallingIdChanged() {
            const id = Platform.uninstallingId
            if (id !== "") {
                notify._lastUninstallingId = id
                return
            }
            if (notify._lastUninstallingId === "")
                return
            const app = Apps.findById(notify._lastUninstallingId)
            notify._lastUninstallingId = ""
            notify.push(Lang.t("notif_uninstall_ok"), app ? app.name : "", "trash")
        }

        function onWaydroidStateChanged() {
            if (Platform.waydroidState === "running")
                notify.push(Lang.t("notif_android_ready"), "", "cpu")
        }
    }

    function _fileName(path) {
        if (!path)
            return ""
        const s = String(path)
        const i = Math.max(s.lastIndexOf("/"), s.lastIndexOf("\\"))
        return i >= 0 ? s.slice(i + 1) : s
    }
}
