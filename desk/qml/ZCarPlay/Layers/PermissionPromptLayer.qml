import QtQuick
import ZCarPlay.Core
import ZUI

/*!
    PermissionPromptLayer —— 应用首次申请权限时的确认弹窗

    应用调用 Permissions.request(appId, name) → Host.permissionRequest()，
    只有第一次申请才会发 permissionRequested，这里把请求排队后逐个弹窗。
    用户点「允许 / 不允许」→ Host.permissionReply() 落盘，之后同一权限
    不会再弹窗（只能去「设置 → 应用设置」修改）。

    弹窗样式直接复用 ZUI 的 Prompt，和系统其他提示保持一致。
*/
Item {
    id: root

    // 排队中的请求；一个应用连续申请多项权限时不会互相覆盖
    property var queue: []
    property var current: null

    readonly property bool showing: current !== null

    // 权限名 → 展示文案（与设置中心保持一致）
    function permissionTitle(name) {
        switch (String(name || "")) {
        case "notifications": return Lang.t("permission_notifications")
        case "bluetooth": return Lang.t("permission_bluetooth")
        case "wifi": return Lang.t("permission_wifi")
        case "location": return Lang.t("permission_location")
        case "system": return Lang.t("permission_system")
        default: return String(name || "")
        }
    }

    function permissionDescription(name) {
        switch (String(name || "")) {
        case "notifications": return Lang.t("permission_notifications_desc")
        case "bluetooth": return Lang.t("permission_bluetooth_desc")
        case "wifi": return Lang.t("permission_wifi_desc")
        case "location": return Lang.t("permission_location_desc")
        case "system": return Lang.t("permission_system_desc")
        default: return ""
        }
    }

    function next() {
        if (current !== null || queue.length === 0)
            return
        current = queue[0]
        queue = queue.slice(1)
    }

    function reply(granted) {
        const item = current
        if (item === null)
            return
        current = null
        if (typeof Host !== "undefined" && Host)
            Host.permissionReply(item.appId, item.name, granted)
        next()
    }

    Connections {
        target: (typeof Host !== "undefined" && Host) ? Host : null

        function onPermissionRequested(appId, name, appName) {
            // 同一应用同一权限已在排队 / 正在显示时不重复弹
            if (root.current !== null
                    && root.current.appId === appId
                    && root.current.name === name)
                return
            for (var i = 0; i < root.queue.length; ++i) {
                if (root.queue[i].appId === appId && root.queue[i].name === name)
                    return
            }
            root.queue = root.queue.concat([{ appId: appId, name: name, appName: appName }])
            root.next()
        }
    }

    // 遮罩：压暗背景并挡住下层交互，权限决定不可跳过
    Rectangle {
        anchors.fill: parent
        visible: root.showing
        color: "#A0000000"

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onClicked: {}          // 吞掉点击，避免穿透到下层应用
        }
    }

    Prompt {
        objectName: "permissionPrompt"
        anchors.centerIn: parent
        width: Math.min(implicitWidth, parent.width - Tokens.spacingLg * 2)
        maxHeight: parent.height - Tokens.spacingLg * 2
        shown: root.showing
        icon: "info"
        title: root.showing
               ? Lang.t("permission_request_title",
                        root.current.appName, root.permissionTitle(root.current.name))
               : ""
        text: root.showing
              ? permissionDescription(root.current.name) + "<br>"
                + Lang.t("permission_request_text")
              : ""
        confirmText: Lang.t("permission_allow")
        jumpText: Lang.t("permission_deny")
        confirmObjectName: "permissionAllow"
        jumpObjectName: "permissionDeny"
        onConfirmed: root.reply(true)
        onJumped: root.reply(false)
    }
}
