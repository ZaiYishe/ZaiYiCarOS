pragma Singleton
import QtQuick
import "PinyinDict.js" as Pinyin

/*!
    Keyboard —— 屏幕键盘状态（半屏软键盘）

    · 中 / 英 双语：中文模式支持全拼 + 候选词；英文模式直接出字。
    · 按键最终通过 Platform.sendKey → 合成器默认 seat，
      所以 Linux 原生应用和安卓窗口都能收到（安卓窗口本身也是 Wayland 客户端）。
    · 中文由本地词库合成后，以 Unicode 键（0x01000000 + 码点）逐字发出，
      不依赖任何系统输入法。
    · 唤出方式：控制中心 / Dock 手动开关；本系统自己的输入框聚焦时自动弹出。
*/
QtObject {
    id: kb

    property bool visible: false
    property string language: "zh"        // zh / en
    property bool shift: false
    property bool symbols: false          // 符号页

    // 中文输入缓冲（拼音串）与候选
    property string buffer: ""
    property var candidates: []

    // 当前聚焦的"本系统自己的"输入框桥接对象。
    // 它若有 insertText(t) / deleteBackward() / submit()，按键就直接送给它；
    // 否则按键走合成器 seat，送给当前的 Wayland 客户端（Linux 应用 / 安卓窗口）。
    property var textTarget: null

    readonly property bool composing: language === "zh" && buffer !== ""
    readonly property string displayBuffer: composing ? buffer : ""

    // ── 显隐 ─────────────────────────────────────────────
    function show() { visible = true }
    function hide() { visible = false; reset() }
    function toggle() { visible = !visible; if (!visible) reset() }

    function reset() {
        buffer = ""
        candidates = []
    }

    function setLanguage(language_) {
        language = language_
        reset()
    }

    function toggleLanguage() {
        setLanguage(language === "zh" ? "en" : "zh")
    }

    // 内置应用自己的输入框聚焦 / 失焦（唤起 / 收起键盘，并把按键路由给它）
    function attachTarget(target) {
        if (textTarget !== target && textTarget && textTarget.detached)
            textTarget.detached()
        textTarget = target
        show()
    }

    function detachTarget(target) {
        if (textTarget !== target)
            return
        textTarget = null
        hide()
    }

    // ── 按键注入 ─────────────────────────────────────────
    // 这里有个硬约束，必须说清楚：
    //   WaylandSeat.sendKeyEvent(qtKey, pressed) 是拿 Qt 键去查"扫描码"再发出去的，
    //   而中文这种 Unicode 字符在键盘映射表里根本没有对应扫描码
    //   （实测报 "Unable to get scan code for Qt::Key(...)"）。
    //   Qt 6.4 的合成器又把 text-input 协议的对象封在库内部、符号不导出，
    //   外部拿不到，也就没法用 IME 协议提交字符串。
    //   → 结论：ASCII（字母/数字/符号）能真正打进任何 Wayland 客户端；
    //     中文只能打进"我们自己应用"的输入框（那条路径不经过 Wayland）。
    //   这一点在 README 里也如实写明了，不假装它能打中文到第三方应用。
    readonly property int keyShift: 0x01000020
    readonly property int keyBackspace: 0x01000003
    readonly property int keyReturn: 0x01000004
    readonly property int keyTab: 0x01000001
    readonly property int keyEscape: 0x01000000

    // 可打印 ASCII（除字母）→ Qt 键值
    readonly property var asciiKeys: ({
        " ": 0x20, "!": 0x21, "\"": 0x22, "#": 0x23, "$": 0x24, "%": 0x25,
        "&": 0x26, "'": 0x27, "(": 0x28, ")": 0x29, "*": 0x2a, "+": 0x2b,
        ",": 0x2c, "-": 0x2d, ".": 0x2e, "/": 0x2f, ":": 0x3a, ";": 0x3b,
        "<": 0x3c, "=": 0x3d, ">": 0x3e, "?": 0x3f, "@": 0x40, "[": 0x5b,
        "\\": 0x5c, "]": 0x5d, "^": 0x5e, "_": 0x5f, "`": 0x60, "{": 0x7b,
        "|": 0x7c, "}": 0x7d, "~": 0x7e, "\t": 0x01000001
    })

    property bool _cjkNoticeShown: false

    function sendKeyCode(code) {
        Platform.sendKey(code, true)
        Platform.sendKey(code, false)
    }

    // 一个可打印 ASCII 字符 → 真实按键（大写靠 Shift 组合）
    function sendAscii(ch) {
        var code = ch.charCodeAt(0)
        var key = -1
        var needShift = false
        if (code >= 97 && code <= 122) {            // a-z
            key = code - 32
        } else if (code >= 65 && code <= 90) {      // A-Z → Shift + 对应小写键
            key = code
            needShift = true
        } else if (code >= 48 && code <= 57) {      // 0-9
            key = code
        } else if (asciiKeys[ch] !== undefined) {
            key = asciiKeys[ch]
        }
        if (key < 0)
            return false

        if (needShift)
            Platform.sendKey(keyShift, true)
        Platform.sendKey(key, true)
        Platform.sendKey(key, false)
        if (needShift)
            Platform.sendKey(keyShift, false)
        return true
    }

    function commitText(text) {
        // 1) 送给本系统自己的输入框（中文走的也是这条路，完整可用）
        if (textTarget && textTarget.insertText) {
            textTarget.insertText(text)
            return
        }
        // 2) 外部客户端：只能注入 ASCII 键
        var blocked = false
        for (var i = 0; i < text.length; ++i) {
            if (!sendAscii(text.charAt(i)))
                blocked = true
        }
        if (blocked && !_cjkNoticeShown) {
            _cjkNoticeShown = true
            Platform.showToast(Lang.t("kb_cjk_external"))
        }
    }

    // 输入一个可打印字符（字母 / 数字 / 符号）
    function typeChar(ch) {
        if (ch === undefined || ch === "")
            return
        if (language === "zh" && !symbols && /^[a-z]$/.test(ch)) {
            buffer += ch
            updateCandidates()
            return
        }
        if (language === "zh" && !symbols && /^[A-Z]$/.test(ch)) {
            // 大写字母：当成英文直接上屏（用户明显想输英文）
            commitText(ch)
            return
        }
        commitText(ch)
    }

    function updateCandidates() {
        candidates = Pinyin.candidates(buffer)
    }

    // 选第 index 个候选词
    function choose(index) {
        if (index < 0 || index >= candidates.length)
            return
        var item = candidates[index]
        commitText(item.word)
        buffer = item.rest || ""
        updateCandidates()
    }

    function backspace() {
        if (composing) {
            buffer = buffer.slice(0, -1)
            updateCandidates()
            return
        }
        if (textTarget && textTarget.deleteBackward) {
            textTarget.deleteBackward()
            return
        }
        sendKeyCode(keyBackspace)
    }

    function space() {
        if (composing) {
            choose(0)          // 空格 = 上屏第一个候选
            return
        }
        commitText(" ")
    }

    function enter() {
        if (composing) {
            choose(0)
            return
        }
        if (textTarget && textTarget.submit) {
            textTarget.submit()
            return
        }
        sendKeyCode(keyReturn)
    }

    // 把当前拼音串（没转成汉字时）直接以字母上屏
    function commitRaw() {
        if (buffer === "")
            return
        commitText(buffer)
        reset()
    }
}
