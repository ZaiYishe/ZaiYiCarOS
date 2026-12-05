pragma Singleton
import QtQuick

/*!
    Permissions —— ZUI 应用权限的读取入口

    应用在 manifest.json 的 permissions 里声明权限，用户可以在
    「设置 → 应用设置」里随时启用 / 关闭并调整选项。这里读到的
    永远是**当前生效值**，不需要重启应用。

    标准权限目录：
    · notifications 通知中心（manifest 声明，缺省授权）
    · bluetooth     蓝牙信息（所有 ZUI 应用自动挂载，缺省拒绝）
    · wifi          无线网络信息（所有 ZUI 应用自动挂载，缺省拒绝）
    · location      粗略定位（所有 ZUI 应用自动挂载，缺省拒绝）
    · system        系统 / 控制中心状态（所有 ZUI 应用自动挂载，缺省拒绝）

        // manifest.json（设备权限可省略，系统会自动挂载）
        //   "permissions": ["notifications", "bluetooth", "wifi", "location", "system"]

        if (Permissions.has("dev.zcarplay.notes", "notifications"))
            Notifier.post("dev.zcarplay.notes", { title: "已保存" })

        if (Permissions.has("dev.zcarplay.notes", "wifi"))
            console.log(SystemInfo.wifi("dev.zcarplay.notes").ssid)

        const p = Permissions.get("dev.zcarplay.notes", "wifi")
        // p => { name, declared, granted, standard, sensitive, banner, importance }

        Connections {
            target: Permissions
            function onChanged(appId, name) {
                // 权限已实时变化：刷新界面状态
            }
        }

    ★ 首次申请：Permissions.request(appId, "bluetooth")，系统会弹确认框；
      用户选择后（无论允许还是拒绝）都记作"已申请过"，之后再调用 request()
      只返回 must-use-settings，不会重复弹窗，只能去「设置 → 应用设置」修改。
    ★ appId 必须与 manifest.id 一致。
    ★ 权限只控制"读取"，不提供任何系统控制能力。
    ★ 独立预览（没有 Host）时按"已声明且已授权"返回，方便直接看界面。
*/
QtObject {
    id: permissions

    //! 某项权限的当前状态变化（用户在设置中心改动后立即触发）
    signal changed(string appId, string name)

    //! 应用首次申请的弹窗已处理完（用户点了允许 / 不允许）
    signal decided(string appId, string name, bool granted)

    //! 系统内置的标准权限名
    readonly property var standardNames: [
        "notifications", "bluetooth", "wifi", "location", "system"
    ]

    readonly property var _host: {
        try {
            return (typeof Host !== "undefined" && Host !== null) ? Host : null
        } catch (e) {
            return null
        }
    }

    /*!
        查询权限状态。

        返回：{ name, declared, granted, standard, sensitive, banner, importance }
        · declared  : manifest 是否声明了这项权限（设备权限由系统自动挂载）
        · granted   : 当前是否授权
        · standard  : 是否为系统内置标准权限
        · sensitive : 是否为敏感权限（蓝牙 / 无线网络 / 定位）
        · banner    : 通知权限专用，是否允许横幅
        · importance: 通知权限专用，low / default / high
    */
    function get(appId, name) {
        const perm = String(name || "")
        if (_host) {
            try {
                return _host.permissionGet(String(appId || ""), perm)
            } catch (e) {}
        }
        // 独立预览：没有宿主就没有用户调控，按可用状态返回，避免界面全灰
        const standard = standardNames.indexOf(perm) >= 0
        return { name: perm, declared: true, granted: true,
                 standard: standard,
                 sensitive: perm === "bluetooth" || perm === "wifi" || perm === "location",
                 banner: true, importance: "default", asked: false }
    }

    /*!
        首次申请某项权限。

        返回：{ appId, name, status, declared, granted, requestId }
        · status = granted          已经授权，无需弹窗
        · status = pending          Shell 正在弹确认框，
                                    结果通过 decided(appId, name, granted) 通知
        · status = must-use-settings 已经申请过（允许或拒绝），不再弹窗，
                                    需要用户去「设置 → 应用设置」修改
        · status = not-declared     manifest 没有声明，不能申请
        · status = unavailable      独立预览没有宿主，按已授权处理
    */
    function request(appId, name) {
        const id = String(appId || "")
        const perm = String(name || "")
        if (_host) {
            try {
                return _host.permissionRequest(id, perm)
            } catch (e) {}
        }
        return { appId: id, name: perm, status: "unavailable",
                 declared: true, granted: true, requestId: 0 }
    }

    //! 是否还能弹窗申请（未授权、未申请过）
    function canRequest(appId, name) {
        const p = get(appId, name)
        return p.declared === true && p.granted !== true && p.asked !== true
    }

    //! 是否已声明并授权
    function has(appId, name) {
        return get(appId, name).granted === true
    }

    //! 是否为系统内置标准权限
    function isStandard(name) {
        return standardNames.indexOf(String(name || "")) >= 0
    }

    //! 通知权限的状态（语义化快捷方式）
    function notifications(appId) {
        return get(appId, "notifications")
    }

    //! 蓝牙信息权限
    function bluetooth(appId) {
        return get(appId, "bluetooth")
    }

    //! 无线网络信息权限
    function wifi(appId) {
        return get(appId, "wifi")
    }

    //! 粗略定位权限
    function location(appId) {
        return get(appId, "location")
    }

    //! 系统 / 控制中心状态权限
    function system(appId) {
        return get(appId, "system")
    }

    property Connections _hostConn: Connections {
        target: permissions._host
        function onPermissionChanged(appId, name) {
            permissions.changed(appId, name)
        }
        function onPermissionDecided(appId, name, granted) {
            permissions.decided(appId, name, granted)
        }
    }
}
