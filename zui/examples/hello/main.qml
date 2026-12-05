import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Hello ZUI —— 最小 ZUI 应用入口

    · 根节点就是页面内容，不用自己造窗口：车机里由 Shell 铺满内容区，
      开发时用 AppWindow { source: "main.qml" } 独立运行。
    · 只依赖 ZUI：不需要 import ZCarPlay，也不需要 C++。
    · Intent 在 Component.onCompleted 注册，Agent 通过
      `zc-desktop --agent intents` 就能发现 hello.greet。
*/
AppScaffold {
    id: app

    title: "Hello ZUI"

    // 与 manifest.json 的 id 一致：AppSettings 用它读写自己的设置项
    readonly property string appId: "dev.zcarplay.hello"
    property bool showGreeting: true
    property string greetingStyle: "exclaim"

    Component.onCompleted: {
        // 系统设置中心改完的值，下次打开应用时在这里读回
        showGreeting = AppSettings.get(appId, "showGreeting", true)
        greetingStyle = AppSettings.get(appId, "greetingStyle", "exclaim")

        Intents.register({
            id: "hello.greet",
            title: "打招呼",
            description: "把页面上的问候语改成 Hello, <name>!",
            parameters: {
                type: "object",
                properties: { name: { type: "string" } },
                required: []
            },
            perform: function (params) {
                greeting.text = "Hello, " + (params && params.name ? params.name : "ZUI") + "!"
                return { ok: true, text: greeting.text }
            }
        })
    }

    // 页面卸载时注销，避免 Agent 看到已经不存在的动作
    Component.onDestruction: Intents.unregister("hello.greet")

    Label {
        id: greeting
        anchors.centerIn: parent
        visible: app.showGreeting
        text: app.greetingStyle === "plain" ? "Hello, ZUI!" : "Hello, ZUI!!"
        role: "title"
    }

    // 通知权限示例：manifest.json 声明 "permissions": ["notifications"] 后，
    // 用户在「设置 → 应用设置」里可以关闭或调整横幅 / 重要程度。
    Button {
        id: notifyButton
        objectName: "helloNotifyButton"
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Tokens.spacingLg
        title: "发送测试通知"
        onClicked: Notifier.post(appId, {
            title: "Hello ZUI",
            body: "通知权限已生效",
            icon: "check"
        })
    }

    // ── 本机 AI 示例 ────────────────────────────────────
    // manifest.json 声明 "ai": { "context": true } 后即可调用；
    // 回复是流式的，chunk 信号里逐段追加。
    property string aiRequest: ""
    property string aiAnswer: ""
    property bool aiPending: false

    function askAi() {
        aiAnswer = ""
        aiPending = true
        aiRequest = AI.ask(appId, "用一句话介绍你自己。", {
            context: true,
            maxTokens: 128
        })
    }

    Connections {
        target: AI

        function onChunk(requestId, delta) {
            if (requestId !== app.aiRequest)
                return
            app.aiAnswer += delta
        }
        function onDone(requestId, text, meta) {
            if (requestId !== app.aiRequest)
                return
            app.aiPending = false
            if (text)
                app.aiAnswer = text
        }
        function onFailed(requestId, message) {
            if (requestId !== app.aiRequest)
                return
            app.aiPending = false
            app.aiAnswer = "AI 不可用：" + message
        }
    }

    // ── 系统信息权限示例 ─────────────────────────────────
    // 蓝牙 / 无线网络 / 定位 / 系统信息由系统自动挂载，缺省关闭；
    // 首次可以调 Permissions.request() 弹窗申请，之后只能在
    // 「设置 → 应用设置 → Hello ZUI」里修改。
    property string systemText: ""
    property string permissionStatus: ""

    function sectionText(label, info, detail) {
        if (info.granted !== true)
            return label + "：未授权"
        if (info.available !== true)
            return label + "：" + (info.reason === "no-adapter" ? "无适配器" : "不可用")
        return label + "：" + detail
    }

    function requestPermission(name) {
        const result = Permissions.request(appId, name)
        switch (result.status) {
        case "granted":
            permissionStatus = "已授权，正在读取…"
            readSystemInfo()
            break
        case "pending":
            permissionStatus = "已弹出授权确认，请选择"
            break
        case "must-use-settings":
            permissionStatus = "该权限已申请过，请到「设置 → 应用设置」中修改"
            break
        case "not-declared":
            permissionStatus = "manifest.json 未声明该权限"
            break
        default:
            permissionStatus = ""
        }
    }

    // 弹窗选择后自动刷新页面数据
    Connections {
        target: Permissions
        function onDecided(appId, name, granted) {
            if (appId !== app.appId || name !== "bluetooth")
                return
            app.permissionStatus = granted ? "用户已允许蓝牙权限" : "用户拒绝了蓝牙权限"
            app.readSystemInfo()
        }
    }

    function readSystemInfo() {
        const b = SystemInfo.bluetooth(appId)
        const w = SystemInfo.wifi(appId)
        const l = SystemInfo.location(appId)
        const s = SystemInfo.system(appId)
        systemText = [
            sectionText("蓝牙", b, b.powered ? (b.deviceCount + " 台配对设备") : "已关闭"),
            sectionText("Wi-Fi", w, w.connected
                        ? (w.ssid + " · " + w.signalPercent + "% · " + w.ip)
                        : "未连接"),
            sectionText("定位", l, (l.timezone || "未知时区") + " · " + (l.country || "未知区域")),
            sectionText("系统", s, s.product + " · CPU " + Math.round(s.cpuUsage * 100)
                        + "% · 内存 " + Math.round(s.memUsedMb) + "/"
                        + Math.round(s.memTotalMb) + " MB")
        ].join("\n")
    }

    VStack {
        width: Math.min(parent.width - Tokens.spacingLg * 2, Tokens.dp(520))
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: notifyButton.top
        anchors.bottomMargin: Tokens.spacingMd
        spacing: Tokens.spacingSm

        Label {
            objectName: "helloPermissionStatus"
            visible: app.permissionStatus !== ""
            text: app.permissionStatus
            role: "caption"
            color: Tokens.accent
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
        }

        Label {
            objectName: "helloSystemInfoText"
            visible: app.systemText !== ""
            text: app.systemText
            role: "caption"
            color: Tokens.textSecondary
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
        }

        Label {
            visible: app.aiAnswer !== ""
            text: app.aiAnswer
            role: "body"
            wrapMode: Text.WordWrap
            horizontalAlignment: Text.AlignHCenter
        }

        Button {
            objectName: "helloAiButton"
            title: app.aiPending ? "思考中…" : "问问本机 AI"
            kind: "secondary"
            enabled: !app.aiPending
            onClicked: app.askAi()
        }

        Button {
            objectName: "helloSystemInfoButton"
            title: "读取系统信息"
            kind: "secondary"
            onClicked: app.readSystemInfo()
        }

        Button {
            objectName: "helloRequestPermissionButton"
            title: "申请蓝牙权限"
            kind: "secondary"
            onClicked: app.requestPermission("bluetooth")
        }
    }
}
