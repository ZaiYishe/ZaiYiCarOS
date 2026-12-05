pragma Singleton
import QtQuick

/*!
    AppSettings —— ZUI 应用设置的读写入口（与系统设置中心共用同一份值）

    应用在 manifest.json 的 settings 数组里声明配置项后，系统设置中心会自动
    渲染这些项；应用内用本单例读取 / 写入同一份值。

        // manifest.json: { "id": "dev.zcarplay.notes",
        //                  "settings": [{ "key": "fontSize", "type": "choice", ... }] }
        property int fontSize: AppSettings.get("dev.zcarplay.notes", "fontSize", 14)
        AppSettings.set("dev.zcarplay.notes", "fontSize", 18)

    ★ appId 必须与 manifest.id 一致。
    ★ 独立预览（没有 Host）时读回传入的默认值，写入不产生效果。
*/
QtObject {
    function get(appId, key, def) {
        try {
            if (typeof Host !== "undefined" && Host !== null)
                return Host.appSettingGet(appId, key, def)
        } catch (e) {}
        return def
    }

    function set(appId, key, value) {
        try {
            if (typeof Host !== "undefined" && Host !== null)
                Host.appSettingSet(appId, key, value)
        } catch (e) {}
    }
}
