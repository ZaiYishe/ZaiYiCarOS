import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    SecurityApp —— 安全中心（内置 ZaiyiAV 防病毒）

    独立应用，但不进应用列表：唯一入口是「设置 → 安全 → 打开安全中心」。
      · 快速查杀：离线启发式 + 内置样本哈希
      · 深度查杀：完整本地规则库 + 在线情报（OTX）比对
      · 病毒库更新 / 隔离区 / 查杀历史

    真正的扫描跑在 system/security/zcsecurity.py（内置 zcav 引擎），
    这里只做展示与交互，所有数据都来自 Security 单例。
*/
AppScaffold {
    id: root

    // 安全中心整体对 Agent 隐去：AI 不能读取或操作查杀/隔离/更新
    property bool agentHidden: true

    title: Lang.t("app_security_center")
    showBack: true
    onBack: DesktopState.closePanel()

    // 已在本页隔离过的威胁（按文件路径标记，避免重复隔离）
    property var handled: ({})
    property int handledRev: 0

    Component.onCompleted: root.reload()

    function reload() {
        Security.refresh()
        Security.loadQuarantine()
        Security.loadHistory(20)
    }

    // ── 数据整理 ────────────────────────────────────────
    function lastScan() {
        return Security.lastScanResult || ({})
    }

    function hasScan() {
        var s = root.lastScan()
        return s.time !== undefined && s.time !== null && s.time !== ""
    }

    function scanThreats() {
        var list = root.lastScan().threats
        return (list && list.length) ? list : []
    }

    function scanClean() {
        var s = root.lastScan()
        return s.clean === true
    }

    function scanStat() {
        var s = root.lastScan()
        if (!root.hasScan())
            return Lang.t("security_scan_none")
        return Lang.t("security_scan_stat", Number(s.scanned_files || s.scanned || 0),
                      root.formatDuration(s.duration_ms))
    }

    function scanModeText(mode) {
        return Lang.t(String(mode) === "deep" ? "security_scan_mode_deep"
                                             : "security_scan_mode_quick")
    }

    function dbStats() {
        return [
            { label: Lang.t("security_db_version"),
              value: Security.avDatabase !== "" ? Security.avDatabase : "—" },
            { label: Lang.t("security_db_signatures"), value: String(Security.avSignatures) },
            { label: Lang.t("security_db_rules"), value: String(Security.avRules) },
            { label: Lang.t("security_db_updated"),
              value: root.formatTime(Security.avUpdatedAt) || "—" }
        ]
    }

    // ── 小工具 ──────────────────────────────────────────
    function baseName(path) {
        var parts = String(path || "").split(/[\\/]/)
        return parts.length ? parts[parts.length - 1] : String(path || "")
    }

    function formatTime(value) {
        var text = String(value || "")
        if (text === "")
            return ""
        text = text.replace("T", " ").replace("Z", "")
        var dot = text.indexOf(".")
        return dot > 0 ? text.substring(0, dot) : text
    }

    function formatDuration(ms) {
        var n = Number(ms || 0)
        if (n >= 1000)
            return (n / 1000).toFixed(1) + "s"
        return n + "ms"
    }

    function formatBytes(bytes) {
        var n = Number(bytes || 0)
        if (n <= 0)
            return "—"
        if (n >= 1024 * 1024 * 1024)
            return (n / (1024 * 1024 * 1024)).toFixed(1) + " GB"
        if (n >= 1024 * 1024)
            return (n / (1024 * 1024)).toFixed(1) + " MB"
        if (n >= 1024)
            return (n / 1024).toFixed(1) + " KB"
        return n + " B"
    }

    function isHandled(threat) {
        root.handledRev
        return root.handled[String((threat && threat.file) || "")] === true
    }

    function threatSeverity(threat) {
        return String((threat && threat.severity) || "medium")
    }

    function severityColor(severity) {
        switch (String(severity)) {
        case "high": return Tokens.danger
        case "medium": return Tokens.warning
        default: return Tokens.textSecondary
        }
    }

    // ── 动作 ────────────────────────────────────────────
    function runScan(mode) {
        root.handled = ({})
        root.handledRev++
        if (String(mode) === "deep")
            Security.deepScan("")
        else
            Security.quickScan("")
        Security.loadHistory(20)
    }

    function scanButtonText(mode) {
        if (Security.busy && Security.busyAction === "scan")
            return Lang.t(String(mode) === "deep" ? "security_scanning_deep"
                                                 : "security_scanning_quick")
        return Lang.t(String(mode) === "deep" ? "security_deep_scan" : "security_quick_scan")
    }

    function updateDb() {
        Security.updateAv()
        Security.loadQuarantine()
        Security.loadHistory(20)
    }

    function quarantineThreat(threat) {
        var res = Security.quarantineItem(threat)
        if (res && res.ok) {
            root.handled[String(threat.file || "")] = true
            root.handledRev++
        }
        Security.loadQuarantine()
    }

    function restoreItem(item) {
        if (item && item.id)
            Security.restoreQuarantine(item.id)
    }

    function deleteItem(item) {
        if (item && item.id)
            Security.deleteQuarantine(item.id)
    }

    // ── 页面 ────────────────────────────────────────────
    Flickable {
        id: flick
        anchors.fill: parent
        clip: true
        contentWidth: width
        contentHeight: pageCol.implicitHeight + Tokens.spacingLg * 2
        boundsBehavior: Flickable.StopAtBounds

        VStack {
            id: pageCol
            x: Tokens.spacingLg
            y: Tokens.spacingLg
            width: flick.width - Tokens.spacingLg * 2
            spacing: Tokens.spacingLg

            // ── 引擎状态 ─────────────────────────────────
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: heroCol.implicitHeight + Tokens.spacingLg * 2
                radius: Tokens.radiusLg
                color: "transparent"
                border.width: 1
                border.color: Tokens.border
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.10) }
                    GradientStop { position: 1.0; color: Tokens.surfaceAlt }
                }

                Column {
                    id: heroCol
                    anchors.fill: parent
                    anchors.margins: Tokens.spacingLg
                    spacing: Tokens.spacingMd

                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingMd

                        Rectangle {
                            width: Tokens.dp(64)
                            height: width
                            radius: Tokens.dp(20)
                            color: Security.avAvailable ? Tokens.accent : Tokens.warning
                            opacity: 0.92

                            Icon {
                                anchors.centerIn: parent
                                name: Security.avAvailable ? "shield-check" : "shield-exclamation"
                                size: Tokens.dp(32)
                                color: "#FFFFFF"
                            }
                        }

                        Column {
                            Layout.fillWidth: true
                            spacing: Tokens.dp(2)

                            Label {
                                text: Security.avEngine !== "" ? Security.avEngine : "ZaiyiAV"
                                role: "headline"
                                color: Tokens.textPrimary
                            }
                            Label {
                                width: parent.width
                                text: Lang.t("security_center_sub")
                                role: "caption"
                                color: Tokens.textSecondary
                                wrapMode: Text.WordWrap
                            }
                        }

                        Rectangle {
                            implicitWidth: engineState.implicitWidth + Tokens.dp(18)
                            implicitHeight: Tokens.dp(26)
                            radius: Tokens.dp(13)
                            color: Security.avAvailable
                                   ? Qt.rgba(Tokens.success.r, Tokens.success.g, Tokens.success.b, 0.16)
                                   : Qt.rgba(Tokens.warning.r, Tokens.warning.g, Tokens.warning.b, 0.16)

                            Label {
                                id: engineState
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
                    }

                    // 病毒库统计
                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingMd

                        Repeater {
                            model: root.dbStats()

                            delegate: Column {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: Tokens.dp(2)

                                Label {
                                    width: parent.width
                                    text: modelData.value
                                    role: "body"
                                    strong: true
                                    color: Tokens.textPrimary
                                    wrapMode: Text.NoWrap
                                    elide: Text.ElideRight
                                }
                                Label {
                                    width: parent.width
                                    text: modelData.label
                                    role: "caption"
                                    color: Tokens.textMuted
                                    wrapMode: Text.NoWrap
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }

                    // 在线情报状态
                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingSm

                        Icon {
                            name: Security.avOnline ? "globe" : "lock-closed"
                            size: Tokens.dp(15)
                            color: Security.avOnline ? Tokens.success : Tokens.textMuted
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Security.avOnline ? Lang.t("security_db_online_on")
                                                    : Lang.t("security_db_online_off")
                            role: "caption"
                            color: Security.avOnline ? Tokens.success : Tokens.textMuted
                            wrapMode: Text.NoWrap
                            elide: Text.ElideRight
                        }
                        Label {
                            visible: Security.clamavAvailable
                            text: "ClamAV"
                            role: "caption"
                            color: Tokens.textMuted
                        }
                    }

                    // 操作按钮
                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingSm

                        Button {
                            title: root.scanButtonText("quick")
                            kind: "primary"
                            enabled: !Security.busy
                            onClicked: root.runScan("quick")
                        }
                        Button {
                            title: root.scanButtonText("deep")
                            kind: "secondary"
                            enabled: !Security.busy
                            onClicked: root.runScan("deep")
                        }
                        Button {
                            title: Security.busy && Security.busyAction === "update"
                                   ? Lang.t("security_updating")
                                   : Lang.t("security_update_db")
                            kind: "secondary"
                            enabled: !Security.busy
                            onClicked: root.updateDb()
                        }
                    }

                    Label {
                        width: parent.width
                        visible: Security.message !== ""
                        text: Security.message
                        role: "caption"
                        color: Security.messageCode !== "" ? Tokens.warning : Tokens.success
                        wrapMode: Text.WordWrap
                    }
                }
            }

            // ── 最近一次查杀 ─────────────────────────────
            Rectangle {
                Layout.fillWidth: true
                visible: root.hasScan()
                implicitHeight: resultCol.implicitHeight + Tokens.spacingLg * 2
                radius: Tokens.radiusLg
                color: Tokens.surfaceAlt
                border.width: 1
                border.color: Tokens.border

                Column {
                    id: resultCol
                    anchors.fill: parent
                    anchors.margins: Tokens.spacingLg
                    spacing: Tokens.spacingSm

                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("security_scan_result")
                            role: "body"
                            strong: true
                            color: Tokens.textPrimary
                        }

                        Rectangle {
                            implicitWidth: modeBadge.implicitWidth + Tokens.dp(14)
                            implicitHeight: Tokens.dp(20)
                            radius: Tokens.dp(10)
                            color: Tokens.accentSoft

                            Label {
                                id: modeBadge
                                anchors.centerIn: parent
                                text: root.scanModeText(root.lastScan().mode)
                                color: Tokens.accent
                                font.pixelSize: Tokens.dp(11)
                            }
                        }

                        Spacer {}

                        Label {
                            text: root.formatTime(root.lastScan().time)
                            role: "caption"
                            color: Tokens.textMuted
                        }
                    }

                    Label {
                        width: parent.width
                        text: root.scanStat()
                        role: "caption"
                        color: Tokens.textSecondary
                        wrapMode: Text.WordWrap
                    }

                    Label {
                        width: parent.width
                        visible: root.scanThreats().length === 0 && root.scanClean()
                        text: Lang.t("security_scan_clean_hint")
                        role: "caption"
                        color: Tokens.success
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        model: root.scanThreats()

                        delegate: Rectangle {
                            id: threatRow
                            required property var modelData
                            width: parent.width
                            implicitHeight: threatLayout.implicitHeight + Tokens.spacingMd * 2
                            radius: Tokens.radiusMd
                            color: Qt.rgba(Tokens.danger.r, Tokens.danger.g, Tokens.danger.b, 0.10)
                            border.width: 1
                            border.color: Qt.rgba(Tokens.danger.r, Tokens.danger.g, Tokens.danger.b, 0.28)

                            RowLayout {
                                id: threatLayout
                                anchors.fill: parent
                                anchors.margins: Tokens.spacingMd
                                spacing: Tokens.spacingMd

                                Icon {
                                    name: "exclamation-triangle"
                                    size: Tokens.dp(20)
                                    color: root.severityColor(root.threatSeverity(threatRow.modelData))
                                }

                                Column {
                                    Layout.fillWidth: true
                                    spacing: Tokens.dp(2)

                                    Label {
                                        width: parent.width
                                        text: root.baseName(threatRow.modelData.file)
                                        role: "body"
                                        strong: true
                                        color: Tokens.textPrimary
                                        wrapMode: Text.NoWrap
                                        elide: Text.ElideMiddle
                                    }
                                    Label {
                                        width: parent.width
                                        text: String(threatRow.modelData.threat || "Malware")
                                              + " · " + root.threatSeverity(threatRow.modelData)
                                        role: "caption"
                                        color: Tokens.danger
                                        wrapMode: Text.NoWrap
                                        elide: Text.ElideRight
                                    }
                                }

                                Button {
                                    visible: !root.isHandled(threatRow.modelData)
                                    title: Lang.t("security_quarantine_action")
                                    kind: "danger"
                                    enabled: !Security.busy
                                    onClicked: root.quarantineThreat(threatRow.modelData)
                                }
                                Label {
                                    visible: root.isHandled(threatRow.modelData)
                                    text: Lang.t("security_quarantined")
                                    role: "caption"
                                    color: Tokens.success
                                }
                            }
                        }
                    }
                }
            }

            // ── 隔离区 ───────────────────────────────────
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: quarantineCol.implicitHeight + Tokens.spacingLg * 2
                radius: Tokens.radiusLg
                color: Tokens.surfaceAlt
                border.width: 1
                border.color: Tokens.border

                Column {
                    id: quarantineCol
                    anchors.fill: parent
                    anchors.margins: Tokens.spacingLg
                    spacing: Tokens.spacingSm

                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingSm

                        Label {
                            text: Lang.t("security_quarantine")
                            role: "body"
                            strong: true
                            color: Tokens.textPrimary
                        }

                        Spacer {}

                        Label {
                            text: String(Security.quarantineCount)
                            role: "caption"
                            color: Tokens.textMuted
                        }
                    }

                    Label {
                        width: parent.width
                        visible: Security.quarantineCount === 0
                        text: Lang.t("security_quarantine_empty")
                        role: "caption"
                        color: Tokens.textMuted
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        model: Security.quarantine

                        delegate: Rectangle {
                            id: qRow
                            required property var modelData
                            width: parent.width
                            implicitHeight: qLayout.implicitHeight + Tokens.spacingMd * 2
                            radius: Tokens.radiusMd
                            color: Tokens.material

                            RowLayout {
                                id: qLayout
                                anchors.fill: parent
                                anchors.margins: Tokens.spacingMd
                                spacing: Tokens.spacingMd

                                Icon {
                                    name: "lock-closed"
                                    size: Tokens.dp(18)
                                    color: Tokens.textSecondary
                                }

                                Column {
                                    Layout.fillWidth: true
                                    spacing: Tokens.dp(2)

                                    Label {
                                        width: parent.width
                                        text: String(qRow.modelData.name || root.baseName(qRow.modelData.original))
                                        role: "body"
                                        strong: true
                                        color: Tokens.textPrimary
                                        wrapMode: Text.NoWrap
                                        elide: Text.ElideRight
                                    }
                                    Label {
                                        width: parent.width
                                        text: String(qRow.modelData.threat || "Malware")
                                              + " · " + root.formatTime(qRow.modelData.time)
                                        role: "caption"
                                        color: Tokens.textSecondary
                                        wrapMode: Text.NoWrap
                                        elide: Text.ElideRight
                                    }
                                    Label {
                                        width: parent.width
                                        visible: String(qRow.modelData.original || "") !== ""
                                        text: String(qRow.modelData.original || "")
                                        role: "caption"
                                        color: Tokens.textMuted
                                        wrapMode: Text.NoWrap
                                        elide: Text.ElideMiddle
                                    }
                                }

                                Button {
                                    title: Lang.t("security_quarantine_restore")
                                    kind: "secondary"
                                    enabled: !Security.busy
                                    onClicked: root.restoreItem(qRow.modelData)
                                }
                                Button {
                                    title: Lang.t("security_quarantine_delete")
                                    kind: "danger"
                                    enabled: !Security.busy
                                    onClicked: root.deleteItem(qRow.modelData)
                                }
                            }
                        }
                    }
                }
            }

            // ── 查杀历史 ─────────────────────────────────
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: historyCol.implicitHeight + Tokens.spacingLg * 2
                radius: Tokens.radiusLg
                color: Tokens.surfaceAlt
                border.width: 1
                border.color: Tokens.border

                Column {
                    id: historyCol
                    anchors.fill: parent
                    anchors.margins: Tokens.spacingLg
                    spacing: Tokens.spacingSm

                    Label {
                        text: Lang.t("security_history")
                        role: "body"
                        strong: true
                        color: Tokens.textPrimary
                    }

                    Label {
                        width: parent.width
                        visible: Security.avHistory.length === 0
                        text: Lang.t("security_history_empty")
                        role: "caption"
                        color: Tokens.textMuted
                        wrapMode: Text.WordWrap
                    }

                    Repeater {
                        model: Security.avHistory

                        delegate: RowLayout {
                            id: historyRow
                            required property var modelData
                            width: parent.width
                            spacing: Tokens.spacingSm

                            Icon {
                                name: historyRow.modelData.clean ? "check-circle"
                                                                 : "exclamation-triangle"
                                size: Tokens.dp(16)
                                color: historyRow.modelData.clean ? Tokens.success : Tokens.danger
                            }

                            Label {
                                Layout.fillWidth: true
                                text: root.scanModeText(historyRow.modelData.mode)
                                      + " · " + (historyRow.modelData.clean
                                                 ? Lang.t("security_scan_clean")
                                                 : Lang.t("security_history_threats",
                                                          Number(historyRow.modelData.threats || 0)))
                                role: "caption"
                                color: Tokens.textSecondary
                                wrapMode: Text.NoWrap
                                elide: Text.ElideRight
                            }

                            Label {
                                text: Lang.t("security_scan_stat",
                                             Number(historyRow.modelData.scanned || 0),
                                             root.formatDuration(historyRow.modelData.duration_ms))
                                role: "caption"
                                color: Tokens.textMuted
                                wrapMode: Text.NoWrap
                                elide: Text.ElideRight
                            }

                            Label {
                                text: root.formatTime(historyRow.modelData.time)
                                role: "caption"
                                color: Tokens.textMuted
                            }
                        }
                    }
                }
            }

        }
    }
}
