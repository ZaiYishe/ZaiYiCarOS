pragma Singleton
import QtQuick
import ZUI

/*!
    Security —— 本机安全策略门面（独立模块，平时不可见）

    安全服务实际跑在 system/security/zcsecurity.py，由 Host.securityApply()
    通过一次性的 JSON-RPC 调用驱动；本单例只负责：
        · 读取 / 切换防护级别
        · 查询防病毒引擎（内置 ZaiyiAV，可选叠加 ClamAV）与信任根状态
        · 快速查杀 / 深度查杀 / 更新病毒库
        · 隔离区与扫描历史
        · 安装前的策略预检

    没有宿主（纯 QML 原型）时，run.py 会注册 SecurityHost；两者都没有时
    提供一份字段完整的演示快照，界面照常可用。
*/
QtObject {
    id: sec

    readonly property bool hasHost: {
        try {
            if (typeof Host !== "undefined" && Host !== null
                    && typeof Host.securityApply === "function")
                return true
            return (typeof SecurityHost !== "undefined") && SecurityHost !== null
                    && typeof SecurityHost.securityApply === "function"
        } catch (e) {
            return false
        }
    }

    // 四档防护水平，顺序与 zcsecurity.py 的 LEVEL_ORDER 一致。
    // allow 是安装类型 key；requireSignature 为 true 时必须有有效签名。
    readonly property var levelDefs: [
        { key: "low", titleKey: "security_level_low", descKey: "security_level_low_desc",
          allow: ["deb", "rpm", "appimage", "targz", "apk", "zui"], requireSignature: false },
        { key: "medium", titleKey: "security_level_medium", descKey: "security_level_medium_desc",
          allow: ["apk", "zui"], requireSignature: false },
        { key: "high", titleKey: "security_level_high", descKey: "security_level_high_desc",
          allow: ["zui"], requireSignature: false },
        { key: "extreme", titleKey: "security_level_extreme", descKey: "security_level_extreme_desc",
          allow: ["zui"], requireSignature: true }
    ]

    // 当前级别：安全服务是唯一权威来源，这里只是本地镜像（Security.refresh 同步）。
    readonly property string level: Settings.securityLevel

    // 服务端快照（status RPC 的原始结果）
    property var snapshot: ({})
    // 是否拿到过有效状态：用于区分"引擎不可用"与"安全服务没连上"
    readonly property bool hasStatus: !!(snapshot && snapshot.ok === true)
    property bool busy: false
    property string busyAction: ""
    property string message: ""
    property string messageCode: ""
    property var lastScanResult: ({})
    property var auditItems: []
    property var avHistory: []
    property var quarantine: []

    // ── 从快照派生的只读字段 ─────────────────────────────
    readonly property var levels: (snapshot.levels && snapshot.levels.length)
                                  ? snapshot.levels : levelDefs
    readonly property var av: snapshot.av ? snapshot.av : ({})
    readonly property bool avAvailable: av.available === true
    readonly property bool avBuiltin: av.builtin === true
    readonly property string avEngine: av.engine ? String(av.engine) : "ZaiyiAV"
    readonly property string avVersion: av.version ? String(av.version) : ""
    readonly property string avDatabase: av.database ? String(av.database) : ""
    readonly property string avUpdatedAt: av.updated_at ? String(av.updated_at) : ""
    readonly property int avSignatures: av.signatures !== undefined ? Number(av.signatures) : 0
    readonly property int avRules: av.rules !== undefined ? Number(av.rules) : 0
    readonly property bool avOnline: !!(av.online && av.online.enabled)
    readonly property bool clamavAvailable: av.clamav_available === true
    readonly property int quarantineCount: quarantine.length
    readonly property var trust: snapshot.trust ? snapshot.trust : ({})
    readonly property string keyId: trust.key_id ? trust.key_id : ""
    readonly property string policySource: snapshot.policy_source ? snapshot.policy_source : "builtin"
    readonly property bool policyVerified: snapshot.policy_verified === true
    readonly property string policyExpires: snapshot.policy_expires_at ? snapshot.policy_expires_at : ""
    readonly property int revokedCount: snapshot.revoked ? snapshot.revoked : 0

    // ── 小工具 ──────────────────────────────────────────
    function levelInfo(key) {
        var list = levels
        for (var i = 0; i < list.length; ++i) {
            if (list[i].key === key)
                return list[i]
        }
        return null
    }

    function levelLabel(key) {
        var info = levelInfo(key)
        return info ? Lang.t(info.titleKey || ("security_level_" + key)) : String(key || "")
    }

    function kindOf(path) {
        var lower = String(path || "").toLowerCase()
        if (lower.endsWith(".tar.gz") || lower.endsWith(".tgz"))
            return "targz"
        if (lower.endsWith(".deb"))
            return "deb"
        if (lower.endsWith(".rpm"))
            return "rpm"
        if (lower.endsWith(".appimage"))
            return "appimage"
        if (lower.endsWith(".zip"))
            return "zui"
        if (lower.endsWith(".apk"))
            return "apk"
        return ""
    }

    function _baseName(path) {
        var parts = String(path || "").split(/[\\/]/)
        return parts.length ? parts[parts.length - 1] : ""
    }

    function _call(action, args) {
        if (!hasHost)
            return ({ ok: false, code: "no-host", message: "" })
        try {
            // 复制一份参数再补语言，避免改到调用方传进来的对象
            var payload = {}
            var src = args || ({})
            for (var k in src)
                payload[k] = src[k]
            if (payload.lang === undefined)
                payload.lang = Settings.language
            var res = null
            if (typeof Host !== "undefined" && Host !== null
                    && typeof Host.securityApply === "function")
                res = Host.securityApply(action, payload)
            else
                res = SecurityHost.securityApply(action, payload)
            return res ? res : ({ ok: false, code: "empty" })
        } catch (e) {
            return ({ ok: false, code: "internal", message: String(e) })
        }
    }

    function _setMessage(res) {
        message = (res && res.message) ? String(res.message) : ""
        messageCode = (res && res.code) ? String(res.code) : ""
    }

    // 服务连接状态：unknown（尚未查询）/ checking（查询中）/ ok / error。
    // 界面据此区分「检测中」和真正的「服务未连接」，避免首帧或刷新期间误报。
    property string statusState: "unknown"
    property string statusError: ""
    readonly property bool statusChecking: statusState === "unknown" || statusState === "checking"
    readonly property bool statusOffline: statusState === "error"

    // ── 查询 ────────────────────────────────────────────
    function refresh() {
        if (!hasHost) {
            statusState = "ok"
            statusError = ""
            return snapshot
        }
        statusState = "checking"
        var res = _call("status", {})
        if (res && res.ok) {
            snapshot = res
            statusState = "ok"
            statusError = ""
            if (res.last_scan)
                lastScanResult = res.last_scan
            // 以服务端为准同步当前级别：配置可能被外部改过（或上次保存回退），
            // 不在这里对齐就会出现「界面说高、服务说中」的错位。
            if (res.level && res.level !== Settings.securityLevel)
                Settings.setSecurityLevel(String(res.level))
        } else {
            statusState = "error"
            statusError = (res && res.code) ? String(res.code) : "unknown"
            _setMessage(res)
        }
        return res
    }

    function loadAudit(limit) {
        if (!hasHost)
            return auditItems
        var res = _call("audit", { limit: limit || 10 })
        if (res && res.ok && res.items)
            auditItems = res.items
        return auditItems
    }

    // ── 级别 ────────────────────────────────────────────
    // 降级（新级别顺序低于当前级别）属于削弱防护，必须由用户确认；
    // confirmed=true 表示调用方已经弹过确认框（如设置页的保存确认）。
    // 注意：安全服务要求 setLevel 必须带 confirm:true 才生效，
    // 这里的 confirm 只是"调用方已确认"的语义，两者一起发过去。
    function _levelOrder(key) {
        var list = levels
        for (var i = 0; i < list.length; ++i) {
            if (list[i].key === key)
                return i
        }
        return -1
    }

    function setLevel(key, confirmed) {
        if (!levelInfo(key))
            return ({ ok: false, code: "bad-level" })

        // 降级且调用方没有确认过：先弹确认框，用户同意后再真正下发。
        var from = _levelOrder(level)
        var to = _levelOrder(key)
        if (to >= 0 && from >= 0 && to < from && confirmed !== true) {
            Prompts.show({
                icon: "shield-exclamation",
                iconColor: Tokens.danger,
                title: Lang.t("security_confirm_title"),
                text: Lang.t("security_confirm_body",
                             levelLabel(level), levelLabel(key)),
                confirmText: Lang.t("security_save"),
                confirmKind: "danger",
                onConfirm: () => sec.setLevel(key, true)
            })
            return ({ ok: false, code: "confirm-required" })
        }

        if (!hasHost) {
            // 纯 QML 原型：只更新本地镜像，没有安全服务可写。
            Settings.setSecurityLevel(key)
            return ({ ok: true, level: key })
        }
        busy = true
        var res = _call("setLevel", {
            level: key,
            confirm: true,
            reason: "user-confirmed"
        })
        busy = false
        _setMessage(res)
        if (res && res.ok) {
            // Settings.securityLevel 只是本地镜像，真正等级以安全服务为准。
            Settings.setSecurityLevel(key)
            refresh()
            loadAudit()
        }
        return res
    }

    // ── 安装预检 ────────────────────────────────────────
    // policyCheck 只判断级别 / 签名，不跑病毒扫描；用于安装入口的快速拦截。
    function policyCheck(path, kind) {
        return _call("policyCheck", {
            path: path || "",
            kind: kind || kindOf(path),
            level: level
        })
    }

    // checkInstall 是完整闸门（级别 + 签名 + 吊销 + 病毒扫描）。
    function checkInstall(path, kind) {
        return _call("checkInstall", {
            path: path || "",
            kind: kind || kindOf(path),
            level: level
        })
    }

    function verify(path) {
        return _call("verify", { path: path || "" })
    }

    // ── 防病毒 ──────────────────────────────────────────
    // mode: "quick"（离线启发式）/ "deep"（完整库 + 在线情报）
    function scan(path, mode, online) {
        if (!hasHost)
            return ({ ok: false, code: "no-host" })
        var deep = String(mode || "quick") === "deep"
        var args = { mode: deep ? "deep" : "quick", online: deep && !!online }
        if (path)
            args.path = path
        busy = true
        busyAction = "scan"
        var res = _call("scan", args)
        busy = false
        busyAction = ""
        if (res) {
            lastScanResult = res
            _setMessage(res)
        }
        return res
    }

    function quickScan(path) {
        return scan(path, "quick", false)
    }

    function deepScan(path) {
        return scan(path, "deep", avOnline)
    }

    function updateAv() {
        if (!hasHost)
            return ({ ok: false, code: "no-host" })
        busy = true
        busyAction = "update"
        var res = _call("avUpdate", {})
        busy = false
        busyAction = ""
        _setMessage(res)
        if (res && res.ok)
            refresh()
        return res
    }

    // ── 隔离区 ──────────────────────────────────────────
    function loadQuarantine() {
        if (!hasHost)
            return quarantine
        var res = _call("quarantineList", {})
        if (res && res.ok && res.items)
            quarantine = res.items
        return quarantine
    }

    // item 可直接传扫描结果里的一条 threat
    function quarantineItem(item) {
        if (!item)
            return ({ ok: false, code: "bad-item" })
        busy = true
        busyAction = "quarantine"
        var res = _call("quarantineAdd", {
            path: item.file || item.path || "",
            threat: item.threat || "Malware",
            detail: item.detail || "",
            severity: item.severity || ""
        })
        busy = false
        busyAction = ""
        _setMessage(res)
        if (res && res.ok) {
            loadQuarantine()
            refresh()
        }
        return res
    }

    function restoreQuarantine(id) {
        if (!hasHost || !id)
            return ({ ok: false, code: "no-host" })
        busy = true
        busyAction = "restore"
        var res = _call("quarantineRestore", { id: String(id) })
        busy = false
        busyAction = ""
        _setMessage(res)
        if (res && res.ok)
            loadQuarantine()
        return res
    }

    function deleteQuarantine(id) {
        if (!hasHost || !id)
            return ({ ok: false, code: "no-host" })
        busy = true
        busyAction = "delete"
        var res = _call("quarantineDelete", { id: String(id) })
        busy = false
        busyAction = ""
        _setMessage(res)
        if (res && res.ok)
            loadQuarantine()
        return res
    }

    // ── 扫描历史 ────────────────────────────────────────
    function loadHistory(limit) {
        if (!hasHost)
            return avHistory
        var res = _call("avHistory", { limit: limit || 20 })
        if (res && res.ok && res.items)
            avHistory = res.items
        return avHistory
    }

    // ── 安全中心入口 ────────────────────────────────────
    // 安全中心是独立应用，但不进应用列表；这是唯一的用户入口。
    function openCenter() {
        DesktopState.openPanel("security", Lang.t("app_security_center"))
    }

    function refreshPolicy() {
        if (!hasHost)
            return ({ ok: false, code: "no-host" })
        busy = true
        var res = _call("refreshPolicy", {})
        busy = false
        _setMessage(res)
        if (res && res.ok) {
            refresh()
            loadAudit()
        }
        return res
    }

    // ── 审计文案 ────────────────────────────────────────
    function auditText(item) {
        if (!item)
            return ""
        var action = String(item.action || "")
        if (action === "level-change")
            return Lang.t("security_audit_level_change",
                          levelLabel(item.from), levelLabel(item.to))
        if (action === "install") {
            var head = item.decision === "blocked" ? Lang.t("security_audit_blocked")
                                                   : Lang.t("security_audit_installed")
            var name = _baseName(item.path)
            return name !== "" ? head + " · " + name : head
        }
        if (action === "scan")
            return Lang.t("security_audit_scan")
        if (action === "policy")
            return Lang.t("security_audit_policy")
        if (action === "av-update")
            return Lang.t("security_audit_av_update")
        if (action === "quarantine")
            return Lang.t("security_audit_quarantine")
        if (action === "restore")
            return Lang.t("security_audit_restore")
        if (action === "quarantine-delete")
            return Lang.t("security_audit_quarantine_delete")
        return action !== "" ? action : Lang.t("security_audit_other")
    }

    Component.onCompleted: {
        // 纯 QML 原型：给出一份字段完整的演示快照
        if (!hasHost) {
            statusState = "ok"
            snapshot = {
                ok: true,
                level: Settings.securityLevel,
                levels: levelDefs,
                policy_source: "builtin",
                policy_verified: false,
                policy_expires_at: "",
                revoked: 0,
                av: { engine: "ZaiyiAV", available: true, builtin: true, detail: "no-host",
                      version: "", database: "", signatures: 0, rules: 0, updated_at: "",
                      online: { enabled: false }, sources: [] },
                trust: { present: false, key_id: "" },
                last_scan: {}
            }
        }
    }
}
