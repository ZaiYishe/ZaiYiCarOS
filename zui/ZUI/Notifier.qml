pragma Singleton
import QtQuick

/*!
    Notifier —— ZUI 应用向系统消息中心投递通知

    投递前由系统统一校验通知权限（manifest.json 的 permissions）。
    未声明 / 用户已关闭通知时直接丢弃，返回值 false。

        Notifier.post("dev.zcarplay.notes", {
            title: "已保存",
            body: "3 条笔记同步完成",
            icon: "check"            // 可选，内置图标名，默认 info
        })

    展示规则由用户在「设置 → 应用设置 → 权限」里决定：
      · 通知开关   —— 关闭后彻底不接收
      · 横幅显示   —— 是否在屏幕顶部弹出横幅
      · 重要程度   —— 低（仅消息中心）/ 中（默认）/ 高（醒目、停留更久）

    ★ appId 必须与 manifest.id 一致。
    ★ 独立预览（没有 Host）时返回 false，不会报错。
*/
QtObject {
    /*!
        投递一条通知。

        appId : manifest.id
        opts  : { title, body, icon }

        返回：true = 已交给系统；false = 无宿主 / 未授权 / 内容为空
    */
    function post(appId, opts) {
        if (!opts)
            return false
        try {
            if (typeof Host !== "undefined" && Host !== null) {
                return Host.pushAppNotification(
                    String(appId || ""),
                    String(opts.title || ""),
                    String(opts.body || ""),
                    String(opts.icon || "info"))
            }
        } catch (e) {}
        return false
    }

    //! 当前是否可以投递（语义化快捷方式，便于界面提前置灰）
    function canPost(appId) {
        return Permissions.has(appId, "notifications")
    }
}
