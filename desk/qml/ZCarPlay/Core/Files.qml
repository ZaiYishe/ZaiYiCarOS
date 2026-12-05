pragma Singleton
import QtQuick

/*!
    Files —— 文件管理器 / 本地媒体库的应用侧 API（稳定门面）

    这是 ZUI 应用包与内置应用读写「本地文件」的**唯一入口**：
    底层是 Host(C++) 的 fs* / assoc* 接口，本单例只做透传与业务编排，
    接口只增不改，保证前向兼容（约定见 README「文件管理器与 Files API」）。

    ── 浏览 / 搜索 ────────────────────────────────────────────
        Files.list(dir)              // 目录条目 [{name,file,ext,dir,kind,size,sizeText,mtime,path,url}]
        Files.places()               // 快捷位置（下载/媒体库/安卓共享）
        Files.search(root, query)    // 异步；结果在 Platform.searchResults（searchDone 信号）

    ★ 安全边界：以上浏览/搜索/复制/删除只作用于「用户内容目录」白名单
      （下载、媒体库、安卓共享）。主目录本身与 /etc 等系统目录一律不可访问，
      宿主侧 Host 强制校验，不依赖界面自觉。

    ── 读取 / 存放 ────────────────────────────────────────────
        Files.saveTo(path)           // 复制进本地媒体库（异步分片），返回目标路径
        Files.copyTo(path, dstDir)   // 复制到任意目录
        Files.remove(path)           // 删除单个文件
        Files.urlOf(item)            // file:// 地址，Image / Audio 直接可用
        Files.storageDir()           // 媒体库目录（应用"存放东西"的约定位置）

    ── 打开（后缀 → 应用关联，openwith.json）──────────────────
        Files.open(item)             // 按后缀找关联应用；没有关联时进入"选择打开方式"
        Files.setAssoc(ext, appId)   // 记住 / 清除（appId 传 ""）一条关联

    ── 选择器（换壁纸之类的流程）──────────────────────────────
        Files.pick("image", function (item) { ... }, { returnPanel: "settings" })
        打开文件管理器让用户挑选内容；item 为 null 表示取消。
        ★ 回调只允许引用单例（Settings / Files 等），不得捕获调用方组件
          —— 打开 files 面板会销毁调用方的组件实例。
          完整约定见 DesktopState.startPick 的注释。

    ── 无宿主降级 ─────────────────────────────────────────────
    纯 QML 原型（run.py）没有 Host：list/saveTo/remove 如实返回空 / false，
    pick 仍可进选择模式但列表恒空 —— 退化但不假装能用。
*/
QtObject {
    id: files

    // ── 路径与位置 ──────────────────────────────────────────

    //! 用户主目录（仅作路径参考；文件管理器不把它当浏览根，见 places）
    function home() { return Platform.homeDir() }

    //! 本地媒体库目录（首次调用时创建）
    function storageDir() { return Platform.storageRoot() }

    //! 安卓 ↔ Linux 共享目录（安卓里的 /sdcard/）；没装安卓时返回主目录
    function androidSharedDir() { return Platform.androidSharedDir() }

    /*!
        快捷位置列表：[{key,name,icon,path}]，来自宿主白名单，只含真实存在的目录。
        顺序固定：下载 / 媒体库 / 安卓共享；没装安卓时不出现共享位置。
    */
    function places() {
        var roots = Platform.browseRoots()
        var list = []
        for (var i = 0; i < roots.length; ++i) {
            var key = roots[i].key
            list.push({
                key: key,
                name: key === "downloads" ? Lang.t("files_downloads")
                    : key === "android" ? Lang.t("files_android_shared")
                    : Lang.t("files_storage"),
                icon: key === "downloads" ? "store" : key === "android" ? "media" : "folder",
                path: roots[i].path
            })
        }
        return list
    }

    // ── 浏览 / 搜索 ─────────────────────────────────────────

    //! 列目录（同步，上限 2000 条；目录在前、名称排序）
    function list(dir) { return Platform.fsList(dir) }

    //! 异步按名称搜索；结果经 Platform.searchDone 信号回来（Platform.searchResults）
    function search(root, query) { Platform.fsSearch(root, query) }

    // ── 读取 / 存放 ─────────────────────────────────────────

    //! 复制单个文件进本地媒体库（异步分片，不卡 UI）；返回目标路径，失败返回 ""
    function saveTo(path) { return Platform.fsCopy(path, Platform.storageRoot()) }

    //! 复制到白名单内的指定目录（同名自动加序号）；返回目标路径，失败返回 ""
    function copyTo(path, dstDir) { return Platform.fsCopy(path, dstDir) }

    //! 删除单个文件（目录一律拒绝）
    function remove(path) { return Platform.fsDelete(path) }

    //! 条目的 file:// 地址（Image / Audio / MediaPlayer 直接用）
    function urlOf(item) { return item && item.url ? item.url : "" }

    //! 条目的绝对路径
    function pathOf(item) { return item && item.path ? item.path : "" }

    // ── 打开（后缀 → 应用关联）──────────────────────────────

    //! 查一条关联：小写后缀 → 应用 id（没有返回 ""）
    function assocFor(ext) {
        var map = Platform.assocAll()
        return map[ext] !== undefined ? map[ext] : ""
    }

    //! 写一条关联（appId 传 "" = 清除）
    function setAssoc(ext, appId) { return Platform.assocSet(ext, appId) }

    /*!
        打开一个文件条目：
        · 有后缀关联 → 按关联应用打开（media=预览/播放，zui=前台加载并传
          DesktopState.runningArg，apk=拉起安卓应用，本机=带文件参数启动进程）
        · 没有关联 → 进入「选择打开方式」模式，用户选定后记住关联再打开
    */
    function open(item) {
        if (!item || item.dir || !Platform.isBrowsable(item.path))
            return false
        var appId = assocFor(item.ext)
        if (appId === "") {
            pickApp(item)
            return true
        }
        return _openWith(appId, item)
    }

    //! 进入「选择打开方式」模式（FilesApp 列出已安装应用让用户选一次）
    function pickApp(item) {
        DesktopState.openWithTarget = item
        if (DesktopState.runningId !== "files")
            DesktopState.openPanel("files", Apps.findById("files").name)
    }

    function _openWith(appId, item) {
        const app = Apps.findById(appId)
        if (!app) {
            // 关联指向了已卸载的应用：清掉这条脏数据，改走"选择打开方式"
            Platform.assocSet(item.ext, "")
            pickApp(item)
            return false
        }

        if (app.id === "media") {
            if (item.kind === "image") {
                // 图片：文件管理器内置预览
                DesktopState.previewFile = item
                if (DesktopState.runningId !== "files")
                    DesktopState.openPanel("files", Apps.findById("files").name)
                return true
            }
            Media.playList([item], 0)
            DesktopState.openPanel("media", Apps.findById("media").name)
            return true
        }

        if (app.kind === "zui") {
            DesktopState.openApp(app)
            DesktopState.runningArg = item.path   // 包内 QML 经此读取目标文件
            return true
        }

        if (app.kind === "apk") {
            // 安卓应用无法直接接收 Linux 文件参数：拉起应用，
            // 文件放共享目录（/sdcard/）由安卓侧自己打开 —— v1 如实限制。
            DesktopState.openApp(app)
            return true
        }

        // 本机第三方应用：带文件参数启动
        if (!Platform.launchWithFile(app.exec, item.path))
            Platform.showToast(Lang.t("launch_failed") + ": " + app.name)
        return true
    }

    // ── 选择器 ──────────────────────────────────────────────

    /*!
        打开文件管理器让用户选择内容。

        kind:        image/audio/video/document/other，"" = 全部
        callback:    function(item) —— item 为选中的条目；取消时为 null
        opts:        { returnPanel: "settings" } —— 选完/取消后重新打开的面板（可选）

        ★ callback 只允许引用单例（Settings / Files 等），不得捕获调用方组件。
    */
    function pick(kind, callback, opts) {
        var back = opts && opts.returnPanel ? opts.returnPanel : ""
        DesktopState.startPick(kind || "", callback, back)
    }
}
