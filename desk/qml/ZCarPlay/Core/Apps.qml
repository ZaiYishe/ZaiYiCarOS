pragma Singleton
import QtQuick

/*!
    Apps —— 应用注册表（只列"真实存在"的应用）

    · 内置：媒体、设置
    · 已安装：来自 Platform.installedApps（真的装过才会出现）
    · 不再有"占位空槽位"；页数按实际数量自动增长
*/
QtObject {
    id: apps

    readonly property var builtins: [
        {
            id: "tips",
            name: Lang.t("app_tips"),
            kind: "builtin",
            icon: "info",
            accent: "#FF9F0A",
            exec: "",
            // 「提示」是需要通读的长文档，分屏压到半屏体验很差：
            // 声明不允许半屏 —— 右缘手势不响应，也不会出现在半屏选择页里。
            half: false
        },
        {
            id: "media",
            name: Lang.t("app_media"),
            kind: "builtin",
            icon: "media",
            accent: "#FF375F",
            exec: ""
        },
        {
            id: "settings",
            name: Lang.t("app_settings"),
            kind: "builtin",
            icon: "gear",
            accent: "#8E8E93",
            exec: ""
        },
        {
            id: "files",
            name: Lang.t("app_files"),
            kind: "builtin",
            icon: "folder",
            accent: "#34C759",
            exec: ""
        }
    ]

    // 安卓系统自带应用里，我们只放一个「安卓设置」出来（其余系统应用不暴露）
    readonly property var androidSystemApps: [
        {
            id: "apk:com.android.settings",
            name: Lang.t("wd_settings"),
            kind: "apk",
            icon: "gear",
            accent: "#3DDC84",
            exec: "",
            package: "com.android.settings"
        }
    ]

    readonly property bool waydroidUsable: Platform.waydroidState !== "unsupported"
                                           && Platform.waydroidState !== "notinstalled"

    readonly property var installed: mergedInstalled()
    readonly property var all: builtins.concat(installed)

    // 合并三路：本机注册表 + 安卓第三方应用 + 安卓设置。
    // 按 package 去重，注册表里的名称与图标优先。
    function mergedInstalled() {
        var list = Platform.installedApps.slice()
        var seen = ({})
        for (var i = 0; i < list.length; ++i) {
            if (list[i].package)
                seen[list[i].package] = true
        }

        var android = Platform.waydroidAppsList
        for (var j = 0; j < android.length; ++j) {
            if (!seen[android[j].package]) {
                seen[android[j].package] = true
                list.push(android[j])
            }
        }

        if (waydroidUsable) {
            for (var k = 0; k < androidSystemApps.length; ++k) {
                if (!seen[androidSystemApps[k].package]) {
                    seen[androidSystemApps[k].package] = true
                    list.push(androidSystemApps[k])
                }
            }
        }
        return list
    }

    readonly property int columns: 4
    readonly property int rows: 2
    readonly property int pageSize: columns * rows
    readonly property int pageCount: Math.max(1, Math.ceil(all.length / pageSize))

    readonly property bool isEmpty: all.length === 0

    function appsOnPage(index) {
        return all.slice(index * pageSize, (index + 1) * pageSize)
    }

    function findById(id) {
        for (var i = 0; i < all.length; ++i)
            if (all[i].id === id)
                return all[i]
        return null
    }
}
