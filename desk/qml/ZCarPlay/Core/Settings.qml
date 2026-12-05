pragma Singleton
import QtQuick
import ZUI

/*!
    Settings —— 用户偏好（主题 / 背景 / 语言）

    值会通过 Platform → Host 持久化；没有宿主时只存在内存里。
    改动后统一走 apply()，把状态推给 Tokens（渲染）与 Lang（文案）。
*/
QtObject {
    id: settings

    property bool dark: true
    property string language: "zh"
    property string wallpaper: "aurora"

    // 主题色：氛围灯色条上的索引（0…127，见 Tokens.accentPalette）
    property int accentIndex: 60

    // 主题色自适应壁纸：开启后不再手动指定主题色，
    // 而是从当前壁纸推导（自定义图片取主导色，渐变预设取顶部色）。
    // 手动选色会自动关闭该模式；换壁纸时自动重算。
    property bool accentAuto: false

    // 是否已有任何用户设置痕迹（启动时一次性判定，只用于跳过首启向导，
    // 之后不再随设置变动重算，避免向导进行中把自己关掉）
    property bool hasAnySetting: false

    // 内置壁纸预设（顶部/底部渐变色，对齐「午夜座舱」皮肤）
    readonly property var wallpapers: [
        { id: "aurora",   key: "wallpaper_aurora",   top: "#0E2A2A", bottom: "#070A0E" },
        { id: "dusk",     key: "wallpaper_dusk",     top: "#1B2440", bottom: "#070A0E" },
        { id: "dawn",     key: "wallpaper_dawn",     top: "#33241A", bottom: "#0A0C10" },
        { id: "graphite", key: "wallpaper_graphite", top: "#1E262E", bottom: "#070A0E" }
    ]

    // 自定义壁纸图片（绝对路径，"" = 用渐变预设）。
    // 来源是文件管理器：SettingsApp 调 Files.pick("image", …) 选定后写入。
    property string wallpaperImage: ""

    // ── 系统运行相关 ─────────────────────────────────────
    property bool androidAutostart: true   // 桌面启动时顺带拉起安卓会话
    property bool androidRunTest: false    // 安卓到 90% 后跑一次「启动→自动退出」校验
    property int androidRunTestDelay: 5    // 90% 后等几秒再收尾（3/5/10）
    property bool voiceWake: false         // 语音唤醒检测（独立开关）
    property bool simTouch: false          // 模拟触控辅助功能（侧栏滑动/返回按键）
    property bool simTouchAlwaysOpen: false // 辅助触控方向菜单始终展开（不折叠）
    property real simTouchOpacity: 1.0      // 辅助触控方向键的「明显程度」（0.2…1）

    // ── 专注模式 ─────────────────────────────────────────
    // 开关在控制中心；判断方式在 设置 → 系统 里配置。
    // traditional：只放行「高」重要程度通知的横幅，其余只进消息中心；
    // smart：把「中 / 低」交给常驻的 0.8B 模型读内容判断是否值得打断。
    property bool focusMode: false
    property string focusLevel: "traditional"

    // ── AI 通知总结 ──────────────────────────────────────
    // manual：消息中心里点「AI 总结」才生成，卡片浮在最上方；
    // auto：每隔 aiSummaryInterval 秒自动刷新一次总结。
    property string aiSummaryMode: "manual"
    property int aiSummaryInterval: 1800

    // ── 安全防护 ─────────────────────────────────────────
    // 四档：low / medium / high / extreme（见 Security.levelDefs）。
    // 安全系统平时不可见，只有设置中心与首启向导会读写这个值。
    property string securityLevel: "medium"

    // 应用内导航方式："list" 列表菜单（Apple 设置式，默认）/ "tabs" 顶部标签栏
    property string navStyle: "list"

    // 强制所有应用可半屏：忽略应用自己声明的 half: false
    // （设置 → 显示与荧幕 → 分屏；开启前会先弹警告）
    property bool splitForceAll: false

    // ── 应用显示方向 ─────────────────────────────────────
    // 竖屏只允许上下分屏，导航栏仅「顶部 / 底部」；
    // 横屏为左右分屏，导航栏可「底部 / 左侧 / 右侧」。
    // 两套配置互相独立，由 DisplayLayout 按当前屏幕方向取用。
    property string dockPortrait: "bottom"
    property string dockLandscape: "left"
    // 主页键舵向：left（左舵）/ right（右舵），横竖屏共用
    property string steering: "left"

    // 首次开机设置向导是否已完成（完成前桌面被向导全屏覆盖）
    property bool setupDone: false

    // 开发者选项：下次开机仍进入首启向导（持久化；进系统时自动关闭）
    property bool devSetupOnce: false
    // 运行时标记：本次开机因该选项而强制进向导（不持久化）
    property bool forceSetup: false

    // 「提示」应用是否已经自动弹出过（只弹一次，之后从主屏网格 / 设置→关于进入）
    property bool tipsSeen: false

    property color wallpaperTop: "#0E2A2A"
    property color wallpaperBottom: "#070A0E"

    function _read(key, def) {
        try {
            if (Platform.hasHost) return Host.getString(key, def)
        } catch (e) {}
        return def
    }

    function _write(key, value) {
        try {
            if (Platform.hasHost) Host.setString(key, value)
        } catch (e) {}
    }

    function apply() {
        Tokens.dark = dark
        Tokens.accentIndex = accentIndex
        Lang.code = language
        for (var i = 0; i < wallpapers.length; ++i) {
            if (wallpapers[i].id === wallpaper) {
                wallpaperTop = wallpapers[i].top
                wallpaperBottom = wallpapers[i].bottom
                break
            }
        }
    }

    function setDark(value) {
        dark = value
        _write("dark", value ? "1" : "0")
        apply()
    }

    function setLanguage(value) {
        language = value
        _write("language", value)
        apply()
    }

    // 主题色（0…127）：改完立刻推给 Tokens，全局绑定自动换色。
    // commit=false 用于拖动过程中的实时预览，避免每帧都写一次持久化。
    // 手动选色 = 用户接管主题色，自动跟随壁纸的模式随之关闭。
    function setAccentIndex(value, commit) {
        var i = Math.max(0, Math.min(Tokens.accentCount - 1, Math.round(value)))
        if (accentAuto) {
            accentAuto = false
            _write("accentAuto", "0")
        }
        if (accentIndex !== i) {
            accentIndex = i
            Tokens.accentIndex = i
        }
        if (commit !== false)
            _write("accentIndex", String(i))
    }

    // ── 主题色自适应壁纸 ─────────────────────────────────
    // 自定义图片用 Host 的主导色提取；渐变预设直接取顶部色。
    // 两者都拿不到（黑白壁纸 / 提取失败）就保留当前主题色。
    function _applyAutoAccent() {
        if (!accentAuto)
            return
        var hex = ""
        if (wallpaperImage !== "" && Platform.hasHost)
            hex = Host.wallpaperDominantColor(wallpaperImage) || ""
        if (hex === "") {
            for (var i = 0; i < wallpapers.length; ++i) {
                if (wallpapers[i].id === wallpaper) {
                    hex = wallpapers[i].top
                    break
                }
            }
        }
        if (hex === "")
            return
        var idx = Tokens.nearestAccentIndex(hex)
        if (idx >= 0 && idx !== accentIndex) {
            accentIndex = idx
            Tokens.accentIndex = idx
        }
    }

    function setAccentAuto(value) {
        accentAuto = value
        _write("accentAuto", value ? "1" : "0")
        if (value)
            _applyAutoAccent()
    }

    function setWallpaper(value) {
        wallpaper = value
        _write("wallpaper", value)
        setWallpaperFile("")     // 选回渐变预设 = 放弃自定义图片
        apply()
    }

    //! 设置 / 清除自定义壁纸图片（path 传 "" = 清除，回到渐变预设）
    function setWallpaperFile(path) {
        wallpaperImage = path || ""
        _write("wallpaperImage", wallpaperImage)
        if (accentAuto)
            _applyAutoAccent()             // 壁纸变了，自动主题色跟着重算
    }

    function setAndroidAutostart(value) {
        androidAutostart = value
        _write("androidAutostart", value ? "1" : "0")
    }

    function setAndroidRunTest(value) {
        androidRunTest = value
        _write("androidRunTest", value ? "1" : "0")
    }

    function setAndroidRunTestDelay(seconds) {
        androidRunTestDelay = seconds
        _write("androidRunTestDelay", String(seconds))
    }

    // 语音唤醒：开关状态持久化，并立即启停检测进程
    function setVoiceWake(value) {
        voiceWake = value
        _write("voiceWake", value ? "1" : "0")
        Platform.setVoiceWakeEnabled(value)
    }

    // 模拟触控：开关状态持久化；展示与否由 TouchSim 根据 enabled/适配界面推导
    function setSimTouch(value) {
        simTouch = value
        _write("simTouch", value ? "1" : "0")
    }

    // 辅助触控「始终不折叠」：方向菜单常驻展开
    function setSimTouchAlwaysOpen(value) {
        simTouchAlwaysOpen = value
        _write("simTouchAlwaysOpen", value ? "1" : "0")
    }

    // 辅助触控「明显程度」：方向键 / 返回键的不透明度（0.2 很淡 … 1 最明显）
    // commit=false 用于拖动中的实时预览，松手时再落盘
    function setSimTouchOpacity(value, commit) {
        var v = Math.max(0.2, Math.min(1, value))
        simTouchOpacity = v
        if (commit !== false)
            _write("simTouchOpacity", v.toFixed(2))
    }

    // 专注模式开关（控制中心 / 设置共用同一个持久化值）
    function setFocusMode(value) {
        focusMode = value
        _write("focusMode", value ? "1" : "0")
    }

    // 专注模式判断方式："traditional" | "smart"
    function setFocusLevel(value) {
        var v = String(value) === "smart" ? "smart" : "traditional"
        focusLevel = v
        _write("focusLevel", v)
    }

    // AI 总结触发方式："manual" | "auto"
    function setAiSummaryMode(value) {
        var v = String(value) === "auto" ? "auto" : "manual"
        aiSummaryMode = v
        _write("aiSummaryMode", v)
    }

    // 自动总结间隔（秒），只允许 900（15min）/ 1800（30min）/ 3600（1h）三挡
    function setAiSummaryInterval(seconds) {
        var v = Number(seconds) === 900 ? 900 : (Number(seconds) === 3600 ? 3600 : 1800)
        aiSummaryInterval = v
        _write("aiSummaryInterval", String(v))
    }

    //! 应用内导航方式：list（列表菜单）/ tabs（顶部标签栏）
    function setNavStyle(value) {
        var v = String(value) === "tabs" ? "tabs" : "list"
        if (navStyle === v)
            return
        navStyle = v
        _write("navStyle", v)
    }

    //! 强制所有应用可半屏（忽略应用的 half: false 声明）
    function setSplitForceAll(value) {
        if (splitForceAll === value)
            return
        splitForceAll = value
        _write("splitForceAll", value ? "1" : "0")
    }

    //! 竖屏导航栏位置：top / bottom（其它值一律回落到 bottom）
    function setDockPortrait(value) {
        var v = String(value) === "top" ? "top" : "bottom"
        if (dockPortrait === v)
            return
        dockPortrait = v
        _write("dockPortrait", v)
    }

    //! 横屏导航栏位置：bottom / left / right（其它值一律回落到 left）
    function setDockLandscape(value) {
        var v = String(value)
        if (v !== "bottom" && v !== "right")
            v = "left"
        if (dockLandscape === v)
            return
        dockLandscape = v
        _write("dockLandscape", v)
    }

    //! 主页键舵向：left / right（其它值一律回落到 left）
    function setSteering(value) {
        var v = String(value) === "right" ? "right" : "left"
        if (steering === v)
            return
        steering = v
        _write("steering", v)
    }

    //! 安全防护级别本地镜像：low / medium / high / extreme
    //! 真正的等级以安全服务为准（经 Security.setLevel 下发并带 confirm），
    //! Host.setString("securityLevel") 已被安全白名单拒绝，这里不再持久化。
    function setSecurityLevel(value) {
        var v = String(value)
        if (v !== "low" && v !== "medium" && v !== "high" && v !== "extreme")
            v = "medium"
        if (securityLevel === v)
            return
        securityLevel = v
    }

    //! 首次开机向导完成后调用：之后开机不再出现向导；同时解除开发者选项的强制引导
    function setSetupDone(value) {
        setupDone = value
        forceSetup = false
        _write("setupDone", value ? "1" : "0")
    }

    //! 开发者选项：下次开机仍进入首启向导（系统启动时自动关闭）
    function setDevSetupOnce(value) {
        devSetupOnce = value
        _write("devSetupOnce", value ? "1" : "0")
    }

    //! 「提示」应用自动弹出后记录，之后不再自动弹
    function setTipsSeen(value) {
        tipsSeen = value
        _write("tipsSeen", value ? "1" : "0")
    }

    Component.onCompleted: {
        dark = _read("dark", "1") === "1"
        language = _read("language", "zh")
        wallpaper = _read("wallpaper", "aurora")
        wallpaperImage = _read("wallpaperImage", "")
        var accent = parseInt(_read("accentIndex", "60"))
        accentIndex = isNaN(accent) ? 60 : Math.max(0, Math.min(Tokens.accentCount - 1, accent))
        androidAutostart = _read("androidAutostart", "1") === "1"
        androidRunTest = _read("androidRunTest", "0") === "1"
        var delay = parseInt(_read("androidRunTestDelay", "5"))
        androidRunTestDelay = isNaN(delay) ? 5 : delay
        accentAuto = _read("accentAuto", "0") === "1"
        voiceWake = _read("voiceWake", "0") === "1"
        simTouch = _read("simTouch", "0") === "1"
        simTouchAlwaysOpen = _read("simTouchAlwaysOpen", "0") === "1"
        var op = parseFloat(_read("simTouchOpacity", "1"))
        simTouchOpacity = isNaN(op) ? 1 : Math.max(0.2, Math.min(1, op))
        focusMode = _read("focusMode", "0") === "1"
        focusLevel = _read("focusLevel", "traditional") === "smart" ? "smart" : "traditional"
        aiSummaryMode = _read("aiSummaryMode", "manual") === "auto" ? "auto" : "manual"
        var interval = parseInt(_read("aiSummaryInterval", "1800"))
        aiSummaryInterval = interval === 900 ? 900 : (interval === 3600 ? 3600 : 1800)
        navStyle = _read("navStyle", "list") === "tabs" ? "tabs" : "list"
        splitForceAll = _read("splitForceAll", "0") === "1"
        // 应用显示方向：历史配置可能带有当前方向不允许的位置，加载时归一化
        var portraitSide = _read("dockPortrait", "bottom")
        dockPortrait = portraitSide === "top" ? "top" : "bottom"
        var landscapeSide = _read("dockLandscape", "left")
        dockLandscape = (landscapeSide === "bottom" || landscapeSide === "right")
                        ? landscapeSide : "left"
        steering = _read("steering", "left") === "right" ? "right" : "left"
        // 等级以安全服务为准（Security.refresh 会把真实级别同步回来）。
        // 旧的 QSettings 值（可能被降级过）不再作为展示依据，避免误导。
        securityLevel = "medium"
        setupDone = _read("setupDone", "0") === "1"
        tipsSeen = _read("tipsSeen", "0") === "1"
        // 开发者选项（一次性引导）：上次关机时开关还开着 → 本次开机强制进向导，
        // 并立即把开关写回关闭（重启一次即自动关闭）。即使机器已有配置痕迹也能进。
        devSetupOnce = _read("devSetupOnce", "0") === "1"
        forceSetup = devSetupOnce
        if (devSetupOnce)
            _write("devSetupOnce", "0")
        // 图片可能已被用户从文件管理器删掉：如实校验，失效就回退渐变并清掉脏配置
        if (wallpaperImage !== "" && !Platform.fileExists(wallpaperImage))
            setWallpaperFile("")
        apply()
        if (accentAuto)
            _applyAutoAccent()
        // 有过任何设置痕迹（任一项偏离出厂默认 / 完成过向导 / 开过自适应）
        // 就不再进首启向导，只有全新机器才引导
        hasAnySetting = dark !== true
                || language !== "zh"
                || wallpaper !== "aurora"
                || wallpaperImage !== ""
                || accentIndex !== 60
                || accentAuto
                || setupDone
    }
}
