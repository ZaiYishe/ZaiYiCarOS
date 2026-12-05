import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import ZUI
import ZCarPlay
import ZCarPlay.Core

/*!
    NotificationLayer —— 消息中心（z=64）

    两种打开方式：
    · 内容区顶部 24dp 细条向下拖 → 标准的"顶部下拉"；
    · 开启辅助触控时，顶部中央常驻一枚小胶囊，点一下即可打开。

    面板铺满 Dock 右侧的整个内容区（与 ZUI 应用的可视区域完全一致），Dock 始终可点；
    与 Dock 浮窗互斥。
*/
Item {
    id: root
    objectName: "notificationLayer"

    readonly property real contentLeft: DisplayLayout.contentX
    readonly property real contentTop: DisplayLayout.contentY
    readonly property real contentW: DisplayLayout.contentWidth
    readonly property real contentH: DisplayLayout.contentHeight

    property real openAmount: DesktopState.notifOpen ? 1 : 0
    Behavior on openAmount {
        NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
    }

    // ── 应用通知横幅 ──────────────────────────────────────
    // 是否弹、弹多久由应用的通知权限决定（Host 已经把低重要程度过滤掉）。
    property bool bannerShown: false
    readonly property var bannerData: Notifications.banner || ({})

    function showBanner() {
        if (!Notifications.banner) {
            bannerShown = false
            return
        }
        // 消息中心已经打开时不再盖一层横幅，直接并入列表
        if (DesktopState.notifOpen) {
            Notifications.clearBanner()
            bannerShown = false
            return
        }
        bannerShown = true
        bannerTimer.interval = Notifications.banner.importance === "high" ? 6500 : 3500
        bannerTimer.restart()
    }

    function hideBanner() {
        const id = Notifications.banner ? Notifications.banner.id : undefined
        bannerShown = false
        if (id !== undefined)
            Notifications.clearBanner(id)
    }

    Timer {
        id: bannerTimer
        onTriggered: root.hideBanner()
    }

    // ── AI 总结 ───────────────────────────────────────────
    // 手动档：点标题栏「AI 总结」，卡片浮在列表最上方；生成过程中文字逐字
    //         出现，卡片四周的描边色带在原地交融滚动（没有移动的闪光条）；
    // 自动档：按 Settings.aiSummaryInterval 定时刷新，常驻列表最上方。
    property bool summaryVisible: false
    property bool summaryStreaming: false
    property bool summaryGlow: false
    property bool summaryFailed: false
    property string summaryRequestId: ""
    property string summaryFull: ""     // 模型已返回的完整文本
    property string summaryShown: ""    // 正在逐字呈现的文本
    property double summaryStamp: 0     // 上次总结完成时间

    function _summaryPrompt() {
        const feed = Notifications.digest(8)
        if (Lang.code === "en")
            return "You are the in-car notification assistant. Read the recent notifications below and summarize in one or two short sentences (max 40 words) what the driver should notice and whether anything needs action now. Output only the summary: no list, no quotes, no markdown.\n" + feed
        return "你是车机的通知助理。请阅读下面最近的通知，用一两句中文（不超过 60 字）概括：用户需要关注什么、有没有需要现在处理的事。只输出概括正文，不要列表、不要引号、不要 Markdown。\n" + feed
    }

    function _cleanSummary(raw) {
        var t = String(raw || "").replace(/\r/g, "").trim()
        t = t.replace(/^```[a-zA-Z]*\s*/, "").replace(/```$/, "").trim()
        t = t.replace(/^\s*(总结|概括|摘要|summary)\s*[:：]\s*/i, "")
        t = t.replace(/^["“「']+/, "").replace(/["”」']+$/, "").trim()
        t = t.replace(/\*/g, "")
        if (t.length > 180)
            t = t.slice(0, 180) + "…"
        return t
    }

    function runSummary(manual) {
        if (!Notifications.hasItems) {
            summaryVisible = false
            return
        }
        if (summaryRequestId)
            AI.cancel(summaryRequestId)
        summaryRequestId = ""
        summaryFull = ""
        summaryShown = ""
        summaryFailed = false
        summaryStreaming = true
        summaryGlow = !!manual
        summaryVisible = true
        summaryRequestId = AI.ask("system.notifications", _summaryPrompt(),
                                  { model: "fast", temperature: 0.3, maxTokens: 160 })
        typeTimer.start()
    }

    function dismissSummary() {
        if (summaryRequestId)
            AI.cancel(summaryRequestId)
        summaryRequestId = ""
        summaryStreaming = false
        summaryGlow = false
        summaryVisible = false
    }

    // 逐字呈现：模型分块到达，这里按固定节奏吐字，避免大块文本瞬间铺满
    Timer {
        id: typeTimer
        interval: 24
        repeat: true
        onTriggered: {
            if (root.summaryShown.length < root.summaryFull.length) {
                root.summaryShown = root.summaryFull.slice(0, root.summaryShown.length + 1)
            } else if (!root.summaryStreaming) {
                // 文字吐完才收掉彩色光效，避免"光先灭、字未完"
                root.summaryGlow = false
                stop()
            }
        }
    }

    // 自动总结：只在消息中心打开、且有通知时按间隔刷新
    Timer {
        id: autoTimer
        interval: Math.max(15, Settings.aiSummaryInterval) * 1000
        repeat: true
        running: Settings.aiSummaryMode === "auto" && Notifications.hasItems && DesktopState.notifOpen
        onTriggered: root.runSummary(false)
    }

    Connections {
        target: AI
        function onChunk(requestId, delta) {
            if (requestId !== root.summaryRequestId)
                return
            root.summaryFull += delta
            if (!typeTimer.running)
                typeTimer.start()
        }
        function onDone(requestId, text, meta) {
            if (requestId !== root.summaryRequestId)
                return
            const clean = root._cleanSummary(text)
            root.summaryStreaming = false
            root.summaryStamp = Date.now()
            if (clean !== "")
                root.summaryFull = clean
            if (root.summaryFull === "") {
                root.summaryFailed = true
                root.summaryFull = Lang.t("ai_summary_failed")
            }
            if (root.summaryShown.length < root.summaryFull.length)
                typeTimer.start()
        }
        function onFailed(requestId, message) {
            if (requestId !== root.summaryRequestId)
                return
            root.summaryStreaming = false
            root.summaryGlow = false
            root.summaryFailed = true
            root.summaryFull = Lang.t("ai_summary_failed")
            if (root.summaryShown.length < root.summaryFull.length)
                typeTimer.start()
        }
    }

    Connections {
        target: DesktopState
        function onNotifOpenChanged() {
            if (DesktopState.notifOpen) {
                // 打开面板时若没有可用的旧总结，立刻跑一次
                if (Settings.aiSummaryMode === "auto" && Notifications.hasItems
                        && (!root.summaryVisible
                            || Date.now() - root.summaryStamp > Settings.aiSummaryInterval * 1000))
                    root.runSummary(false)
            } else {
                root.summaryGlow = false
            }
        }
    }

    Connections {
        target: Notifications
        function onBannerSeqChanged() { root.showBanner() }
        function onBannerChanged() {
            if (!Notifications.banner)
                root.bannerShown = false
        }
        function onHasItemsChanged() {
            if (Notifications.hasItems)
                return
            if (root.summaryRequestId)
                AI.cancel(root.summaryRequestId)
            root.summaryRequestId = ""
            root.summaryStreaming = false
            root.summaryGlow = false
            root.summaryVisible = false
        }
    }

    // ── 顶部下拉手势 ──────────────────────────────────────
    MouseArea {
        id: pullArea
        x: root.contentLeft
        y: root.contentTop
        width: root.contentW
        height: Math.max(Tokens.dp(24), Tokens.dp(8))
        visible: !DesktopState.notifOpen
        // 低于辅助胶囊（z=30）：胶囊区的点按交给胶囊，避免被下拉条抢走
        z: 10
        preventStealing: true

        property real pressY: 0
        property bool armed: false

        onPressed: (mouse) => {
            pressY = mouse.y
            armed = true
        }
        onPositionChanged: (mouse) => {
            if (armed && mouse.y - pressY > Tokens.dp(30)) {
                armed = false
                DesktopState.openNotifications()
            }
        }
        onReleased: armed = false
        onCanceled: armed = false
    }

    // ── 面板：铺满整个内容区，与 ZUI 应用的占位完全一致 ──
    Rectangle {
        id: panel
        objectName: "notificationPanel"
        x: root.contentLeft
        y: root.contentTop - (1 - root.openAmount) * panel.height
        width: root.contentW
        height: root.contentH
        visible: root.openAmount > 0.001
        radius: 0
        color: Tokens.background
        clip: true
        z: 20

        Item {
            id: content
            width: panel.width
            height: panel.height

            // 顶部玻璃高光：与卡片同圆角，避免四角方影
            Rectangle {
                anchors.fill: parent
                radius: parent.parent.radius
                gradient: Gradient {
                    GradientStop { position: 0.0; color: Tokens.glassTop }
                    GradientStop { position: 0.35; color: "#00000000" }
                }
            }

            // 下拉把手
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: Tokens.dp(8)
                width: Tokens.dp(38)
                height: Tokens.dp(4)
                radius: height / 2
                color: Tokens.separator
            }

            // 标题行
            Item {
                id: header
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: Tokens.dp(68)

                // 上滑收起
                MouseArea {
                    anchors.fill: parent
                    property real pressY: 0
                    property bool armed: false
                    onPressed: (mouse) => { pressY = mouse.y; armed = true }
                    onPositionChanged: (mouse) => {
                        if (armed && mouse.y - pressY < -Tokens.dp(28)) {
                            armed = false
                            DesktopState.closeNotifications()
                        }
                    }
                    onReleased: armed = false
                }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: Tokens.dp(22)
                    anchors.verticalCenter: parent.verticalCenter
                    text: Lang.t("notif_title")
                    color: Tokens.textPrimary
                    font.family: Tokens.fontDisplay
                    font.pixelSize: Tokens.dp(19)
                    font.bold: true
                }

                // 未读计数
                Rectangle {
                    visible: Notifications.unread > 0
                    anchors.left: parent.left
                    anchors.leftMargin: Tokens.dp(22) + Tokens.dp(88)
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(Tokens.dp(22), badgeText.implicitWidth + Tokens.dp(12))
                    height: Tokens.dp(20)
                    radius: height / 2
                    color: Tokens.accentSoft

                    Text {
                        id: badgeText
                        anchors.centerIn: parent
                        text: Notifications.unread
                        color: Tokens.accent
                        font.family: Tokens.fontText
                        font.pixelSize: Tokens.fontMicro
                        font.bold: true
                    }
                }

                Row {
                    anchors.right: parent.right
                    anchors.rightMargin: Tokens.dp(16)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Tokens.dp(6)

                    // AI 总结（手动档才出现；点击后卡片浮在列表最上方）
                    Rectangle {
                        id: aiBtn
                        objectName: "aiSummaryButton"
                        visible: Notifications.hasItems && Settings.aiSummaryMode === "manual"
                        width: Tokens.dp(86)
                        height: Tokens.dp(32)
                        radius: height / 2
                        color: aiBtnMa.pressed ? Tokens.surfaceAlt : "transparent"
                        border.width: 1
                        border.color: root.summaryStreaming ? Tokens.accent : Tokens.border

                        RowLayout {
                            anchors.centerIn: parent
                            spacing: Tokens.dp(5)

                            AiBadge {
                                Layout.alignment: Qt.AlignVCenter
                                badgeSize: Tokens.dp(15)
                            }

                            Text {
                                Layout.alignment: Qt.AlignVCenter
                                text: root.summaryStreaming ? Lang.t("ai_summary_busy")
                                                            : Lang.t("ai_summary")
                                color: root.summaryStreaming ? Tokens.accent : Tokens.textSecondary
                                font.family: Tokens.fontText
                                font.pixelSize: Tokens.fontMicro
                                font.bold: root.summaryStreaming
                            }
                        }

                        MouseArea {
                            id: aiBtnMa
                            anchors.fill: parent
                            enabled: !root.summaryStreaming
                            onClicked: root.runSummary(true)
                        }
                    }

                    // 清空
                    Rectangle {
                        visible: Notifications.hasItems
                        width: Tokens.dp(64)
                        height: Tokens.dp(32)
                        radius: height / 2
                        color: clearMa.pressed ? Tokens.surfaceAlt : "transparent"
                        border.width: 1
                        border.color: Tokens.border

                        Text {
                            anchors.centerIn: parent
                            text: Lang.t("notif_clear")
                            color: Tokens.textSecondary
                            font.family: Tokens.fontText
                            font.pixelSize: Tokens.fontMicro
                        }

                        MouseArea {
                            id: clearMa
                            anchors.fill: parent
                            onClicked: Notifications.clear()
                        }
                    }

                    // 关闭
                    Rectangle {
                        width: Tokens.dp(32)
                        height: width
                        radius: width / 2
                        color: closeMa.pressed ? Tokens.surfaceAlt : "transparent"

                        Icon {
                            anchors.centerIn: parent
                            name: "close"
                            size: Tokens.dp(16)
                            color: Tokens.textSecondary
                        }

                        MouseArea {
                            id: closeMa
                            anchors.fill: parent
                            onClicked: DesktopState.closeNotifications()
                        }
                    }
                }
            }

            Rectangle {
                anchors.top: header.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: Tokens.dp(16)
                anchors.rightMargin: Tokens.dp(16)
                height: 1
                color: Tokens.separator
            }

            // ── AI 总结卡片（浮在所有卡片最上方）──────────
            Item {
                id: summarySlot
                objectName: "aiSummaryCard"
                visible: root.summaryVisible && Notifications.hasItems
                anchors.top: header.bottom
                anchors.topMargin: Tokens.dp(10)
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: Tokens.dp(18)
                anchors.rightMargin: Tokens.dp(18)
                height: summaryCol.implicitHeight + Tokens.dp(26)

                // 彩色外发光：生成期间才亮起。
                // 不设移动的"闪光条"，只让描边这一圈的色带在原地来回交融、缓慢滚动。
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: -Tokens.dp(6)
                    radius: Tokens.dp(20)
                    opacity: root.summaryGlow ? 0.62 : 0
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop {
                            position: 0.0
                            color: "#FF5E7A"
                            SequentialAnimation on color {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                ColorAnimation { to: "#FFD36E"; duration: 3200; easing.type: Easing.InOutSine }
                                ColorAnimation { to: "#FF5E7A"; duration: 3200; easing.type: Easing.InOutSine }
                            }
                        }
                        GradientStop {
                            position: 0.28
                            color: "#A46BFF"
                            SequentialAnimation on position {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                NumberAnimation { to: 0.42; duration: 4200; easing.type: Easing.InOutSine }
                                NumberAnimation { to: 0.28; duration: 4200; easing.type: Easing.InOutSine }
                            }
                            SequentialAnimation on color {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                ColorAnimation { to: "#4CE0D2"; duration: 2800; easing.type: Easing.InOutSine }
                                ColorAnimation { to: "#A46BFF"; duration: 2800; easing.type: Easing.InOutSine }
                            }
                        }
                        GradientStop {
                            position: 0.54
                            color: "#5B8CFF"
                            SequentialAnimation on position {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                NumberAnimation { to: 0.64; duration: 3600; easing.type: Easing.InOutSine }
                                NumberAnimation { to: 0.54; duration: 3600; easing.type: Easing.InOutSine }
                            }
                            SequentialAnimation on color {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                ColorAnimation { to: "#FF6FD8"; duration: 3400; easing.type: Easing.InOutSine }
                                ColorAnimation { to: "#5B8CFF"; duration: 3400; easing.type: Easing.InOutSine }
                            }
                        }
                        GradientStop {
                            position: 0.78
                            color: "#4CE0D2"
                            SequentialAnimation on position {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                NumberAnimation { to: 0.86; duration: 4000; easing.type: Easing.InOutSine }
                                NumberAnimation { to: 0.78; duration: 4000; easing.type: Easing.InOutSine }
                            }
                            SequentialAnimation on color {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                ColorAnimation { to: "#FF5E7A"; duration: 3000; easing.type: Easing.InOutSine }
                                ColorAnimation { to: "#4CE0D2"; duration: 3000; easing.type: Easing.InOutSine }
                            }
                        }
                        GradientStop {
                            position: 1.0
                            color: "#FFD36E"
                            SequentialAnimation on color {
                                loops: Animation.Infinite
                                running: root.summaryGlow
                                ColorAnimation { to: "#A46BFF"; duration: 3600; easing.type: Easing.InOutSine }
                                ColorAnimation { to: "#FFD36E"; duration: 3600; easing.type: Easing.InOutSine }
                            }
                        }
                    }
                    layer.enabled: root.summaryGlow
                    layer.effect: MultiEffect {
                        blurEnabled: true
                        blur: 1.0
                        blurMax: 28
                    }
                    Behavior on opacity {
                        NumberAnimation { duration: 240 }
                    }
                }

                // 卡片本体（比发光层内缩 2dp，露出一圈彩色描边）
                Rectangle {
                    anchors.fill: parent
                    anchors.margins: Tokens.dp(2)
                    radius: Tokens.dp(16)
                    color: Tokens.surfaceAlt
                    border.width: 1
                    border.color: root.summaryGlow ? "transparent" : Tokens.border
                }

                Column {
                    id: summaryCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: Tokens.dp(14)
                    anchors.rightMargin: Tokens.dp(14)
                    anchors.topMargin: Tokens.dp(13)
                    spacing: Tokens.dp(7)

                    Item {
                        width: parent.width
                        height: Tokens.dp(18)

                        RowLayout {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: Tokens.dp(6)

                            AiBadge {
                                Layout.alignment: Qt.AlignVCenter
                                badgeSize: Tokens.dp(16)
                            }

                            Text {
                                Layout.alignment: Qt.AlignVCenter
                                text: Lang.t("ai_summary")
                                color: Tokens.textPrimary
                                font.family: Tokens.fontText
                                font.pixelSize: Tokens.fontCaption
                                font.bold: true
                            }

                            Rectangle {
                                Layout.alignment: Qt.AlignVCenter
                                visible: Settings.aiSummaryMode === "auto"
                                width: autoTag.implicitWidth + Tokens.dp(10)
                                height: Tokens.dp(16)
                                radius: height / 2
                                color: Tokens.accentSoft

                                Text {
                                    id: autoTag
                                    anchors.centerIn: parent
                                    text: Lang.t("ai_summary_auto_tag")
                                    color: Tokens.accent
                                    font.family: Tokens.fontText
                                    font.pixelSize: Tokens.dp(9)
                                    font.bold: true
                                }
                            }
                        }

                        // 收起总结卡片（不影响通知本身）
                        Rectangle {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: Tokens.dp(20)
                            height: width
                            radius: width / 2
                            color: dismissMa.pressed ? Tokens.surface : "transparent"

                            Icon {
                                anchors.centerIn: parent
                                name: "close"
                                size: Tokens.dp(11)
                                color: Tokens.textSecondary
                            }

                            MouseArea {
                                id: dismissMa
                                anchors.fill: parent
                                onClicked: root.dismissSummary()
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: root.summaryShown !== "" ? root.summaryShown
                              : (root.summaryStreaming ? Lang.t("ai_summary_busy")
                                                       : Lang.t("ai_summary_empty"))
                        color: root.summaryShown !== "" ? Tokens.textPrimary : Tokens.textSecondary
                        font.family: Tokens.fontText
                        font.pixelSize: Tokens.fontCaption
                        lineHeight: 1.35
                        wrapMode: Text.Wrap
                        maximumLineCount: 4
                        elide: Text.ElideRight
                    }
                }
            }

            // ── 列表 ─────────────────────────────────────
            ListView {
                id: list
                anchors.top: summarySlot.visible ? summarySlot.bottom : header.bottom
                anchors.topMargin: Tokens.dp(10)
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Tokens.dp(14)
                anchors.leftMargin: Tokens.dp(10)
                anchors.rightMargin: Tokens.dp(10)
                visible: Notifications.hasItems
                clip: true
                spacing: Tokens.dp(4)
                model: Notifications.items

                delegate: Item {
                    id: row
                    required property var modelData
                    width: list.width
                    height: Tokens.dp(72)

                    Rectangle {
                        anchors.fill: parent
                        radius: Tokens.radiusSm
                        color: rowMa.pressed ? Tokens.surfaceAlt : (rowMa.containsMouse
                                                                   ? Tokens.surfaceAlt : "transparent")
                        opacity: rowMa.containsMouse ? 0.7 : 1.0
                        Behavior on color { ColorAnimation { duration: Tokens.durationFast } }
                    }

                    Rectangle {
                        id: iconWrap
                        anchors.left: parent.left
                        anchors.leftMargin: Tokens.dp(10)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Tokens.dp(38)
                        height: width
                        radius: width / 2
                        color: Tokens.surfaceAlt

                        Icon {
                            anchors.centerIn: parent
                            name: row.modelData.icon
                            size: Tokens.dp(18)
                            color: row.modelData.read ? Tokens.textSecondary : Tokens.accent
                        }
                    }

                    Text {
                        id: titleText
                        anchors.left: iconWrap.right
                        anchors.leftMargin: Tokens.dp(12)
                        anchors.top: parent.top
                        anchors.topMargin: Tokens.dp(14)
                        anchors.right: timeText.left
                        anchors.rightMargin: Tokens.dp(8)
                        text: row.modelData.title
                        color: Tokens.textPrimary
                        font.family: Tokens.fontText
                        font.pixelSize: Tokens.fontBody
                        font.bold: !row.modelData.read
                        elide: Text.ElideRight
                    }

                    Text {
                        anchors.left: iconWrap.right
                        anchors.leftMargin: Tokens.dp(12)
                        anchors.top: titleText.bottom
                        anchors.topMargin: Tokens.dp(3)
                        anchors.right: timeText.left
                        anchors.rightMargin: Tokens.dp(8)
                        text: row.modelData.body
                        visible: text !== ""
                        color: Tokens.textSecondary
                        font.family: Tokens.fontText
                        font.pixelSize: Tokens.fontMicro
                        elide: Text.ElideRight
                    }

                    Text {
                        id: timeText
                        anchors.right: parent.right
                        anchors.rightMargin: Tokens.dp(12)
                        anchors.top: parent.top
                        anchors.topMargin: Tokens.dp(17)
                        text: Notifications.timeText(row.modelData.time)
                        color: Tokens.textSecondary
                        font.family: Tokens.fontText
                        font.pixelSize: Tokens.fontMicro
                        opacity: 0.8
                    }

                    MouseArea {
                        id: rowMa
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: Notifications.dismiss(row.modelData.id)
                    }
                }
            }

            // ── 空状态 ───────────────────────────────────
            Item {
                visible: !Notifications.hasItems
                anchors.top: header.bottom
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right

                Column {
                    anchors.centerIn: parent
                    spacing: Tokens.dp(10)

                    Icon {
                        anchors.horizontalCenter: parent.horizontalCenter
                        name: "info"
                        size: Tokens.dp(34)
                        color: Tokens.textSecondary
                        opacity: 0.55
                    }

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: Lang.t("notif_empty")
                        color: Tokens.textPrimary
                        font.family: Tokens.fontText
                        font.pixelSize: Tokens.fontBody
                        opacity: 0.8
                    }

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: Lang.t("notif_empty_hint")
                        color: Tokens.textSecondary
                        font.family: Tokens.fontText
                        font.pixelSize: Tokens.fontMicro
                        opacity: 0.7
                    }
                }
            }
        }
    }

    // ── 应用通知横幅（位于消息中心之上，点击进入消息中心）────
    Rectangle {
        id: banner
        objectName: "notificationBanner"
        z: 45
        width: Math.min(Tokens.dp(430), root.contentW - Tokens.dp(32))
        height: Tokens.dp(76)
        x: root.contentLeft + (root.contentW - width) / 2
        y: root.bannerShown ? root.contentTop + Tokens.dp(14)
                            : root.contentTop - height - Tokens.dp(20)
        opacity: root.bannerShown ? 1 : 0
        visible: opacity > 0.01
        radius: Tokens.radiusLg
        color: Tokens.surface
        border.width: root.bannerData.importance === "high" ? 2 : 1
        border.color: root.bannerData.importance === "high" ? Tokens.accent : Tokens.border
        clip: true

        Behavior on y {
            NumberAnimation { duration: Tokens.durationBase; easing.type: Easing.OutCubic }
        }
        Behavior on opacity {
            NumberAnimation { duration: Tokens.durationFast }
        }

        // 顶部高光
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            gradient: Gradient {
                GradientStop { position: 0.0; color: Tokens.glassTop }
                GradientStop { position: 0.4; color: "#00000000" }
            }
        }

        Rectangle {
            id: bannerIconWrap
            anchors.left: parent.left
            anchors.leftMargin: Tokens.dp(14)
            anchors.verticalCenter: parent.verticalCenter
            width: Tokens.dp(38)
            height: width
            radius: width / 2
            color: root.bannerData.accent && root.bannerData.accent !== ""
                   ? root.bannerData.accent : Tokens.accent

            Icon {
                anchors.centerIn: parent
                name: root.bannerData.icon || "info"
                size: Tokens.dp(18)
                color: "#FFFFFF"
            }
        }

        Column {
            anchors.left: bannerIconWrap.right
            anchors.leftMargin: Tokens.dp(12)
            anchors.right: bannerClose.left
            anchors.rightMargin: Tokens.dp(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Tokens.dp(2)

            Text {
                width: parent.width
                text: root.bannerData.appName && root.bannerData.appName !== ""
                      ? root.bannerData.appName : Lang.t("notif_title")
                color: root.bannerData.importance === "high" ? Tokens.accent : Tokens.textMuted
                font.family: Tokens.fontText
                font.pixelSize: Tokens.fontMicro
                font.bold: true
                elide: Text.ElideRight
            }

            Text {
                width: parent.width
                text: root.bannerData.title || ""
                color: Tokens.textPrimary
                font.family: Tokens.fontText
                font.pixelSize: Tokens.fontBody
                font.bold: true
                elide: Text.ElideRight
            }

            Text {
                width: parent.width
                visible: text !== ""
                text: root.bannerData.body || ""
                color: Tokens.textSecondary
                font.family: Tokens.fontText
                font.pixelSize: Tokens.fontCaption
                elide: Text.ElideRight
            }
        }

        // 关闭（只收横幅，消息仍留在消息中心）
        Rectangle {
            id: bannerClose
            anchors.right: parent.right
            anchors.rightMargin: Tokens.dp(8)
            anchors.top: parent.top
            anchors.topMargin: Tokens.dp(8)
            width: Tokens.dp(26)
            height: width
            radius: width / 2
            color: bannerCloseMa.pressed ? Tokens.surfaceAlt : "transparent"
            z: 2

            Icon {
                anchors.centerIn: parent
                name: "close"
                size: Tokens.dp(13)
                color: Tokens.textSecondary
            }

            MouseArea {
                id: bannerCloseMa
                anchors.fill: parent
                onClicked: root.hideBanner()
            }
        }

        MouseArea {
            anchors.fill: parent
            z: 1
            onClicked: {
                root.hideBanner()
                DesktopState.openNotifications()
            }
        }
    }

    // ── 辅助触控开启时的顶部小胶囊入口 ────────────────────
    Rectangle {
        id: entry
        objectName: "notifEntryCapsule"
        visible: Settings.simTouch && !DesktopState.notifOpen
        x: root.contentLeft + (root.contentW - width) / 2
        // 贴得更靠上：应用窗口的标题行从内容区顶部开始画，
        // 胶囊压到 26dp 以内就不会和标题文字打架。
        y: root.contentTop + Tokens.dp(2)
        width: Tokens.dp(112)
        height: Tokens.dp(24)
        radius: height / 2
        color: Qt.rgba(Tokens.surface.r, Tokens.surface.g, Tokens.surface.b, 0.92)
        border.width: 1
        border.color: entryMa.pressed ? Tokens.accent : Tokens.border
        z: 30

        RowLayout {
            anchors.centerIn: parent
            spacing: Tokens.dp(5)

            Text {
                Layout.alignment: Qt.AlignVCenter
                text: Lang.t("notif_title")
                color: Tokens.textPrimary
                font.family: Tokens.fontText
                font.pixelSize: Tokens.fontMicro
            }

            Icon {
                Layout.alignment: Qt.AlignVCenter
                name: "chevron"
                rotation: 90
                size: Tokens.dp(11)
                color: Tokens.textSecondary
            }
        }

        // 未读点
        Rectangle {
            visible: Notifications.unread > 0
            width: Tokens.dp(8)
            height: width
            radius: width / 2
            color: Tokens.accent
            anchors.right: parent.right
            anchors.rightMargin: Tokens.dp(8)
            anchors.verticalCenter: parent.verticalCenter
        }

        MouseArea {
            id: entryMa
            anchors.fill: parent
            // 点一下打开；从胶囊往下拖也能打开（与顶部下拉手势一致）
            property real pressY: 0
            property bool armed: false
            property bool suppressClick: false
            onPressed: (mouse) => { pressY = mouse.y; armed = true }
            onPositionChanged: (mouse) => {
                if (armed && mouse.y - pressY > Tokens.dp(26)) {
                    armed = false
                    suppressClick = true
                    DesktopState.openNotifications()
                }
            }
            onReleased: armed = false
            onClicked: {
                if (suppressClick) {
                    suppressClick = false
                    return
                }
                DesktopState.toggleNotifications()
            }
        }
    }

    // 未开辅助时的未读提示点（不占位、不可点，只提示下拉）
    Rectangle {
        visible: !Settings.simTouch && Notifications.unread > 0 && !DesktopState.notifOpen
        x: root.contentLeft + (root.contentW - width) / 2
        y: root.contentTop + Tokens.dp(5)
        width: Tokens.dp(9)
        height: width
        radius: width / 2
        color: Tokens.accent
        z: 30
    }

    // AI 标识：渐变底色的小圆牌，标题栏与总结卡片共用
    component AiBadge: Rectangle {
        property real badgeSize: Tokens.dp(16)
        width: badgeSize
        height: badgeSize
        radius: width / 2
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: "#7A5CFF" }
            GradientStop { position: 0.55; color: "#C86BFF" }
            GradientStop { position: 1.0; color: "#FF6FD8" }
        }

        Text {
            anchors.centerIn: parent
            text: "AI"
            color: "#FFFFFF"
            font.family: Tokens.fontText
            font.pixelSize: Math.max(Tokens.dp(7), parent.height * 0.52)
            font.bold: true
        }
    }
}
