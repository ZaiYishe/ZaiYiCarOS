pragma Singleton
import QtQuick

/*!
    Tokens —— ZUI 设计令牌（「午夜座舱 Midnight Cockpit」皮肤）

    · 间距 / 圆角 / 字号 / 时长与明暗无关
    · 颜色随 dark 切换；dark 由上层（Settings）驱动
    · 换肤只改这一个文件

    设计方向：深夜石墨驾驶舱 —— 冷墨底色 + 极光青主色 + 暖琥珀点缀，
    玻璃质感面板靠半透明 material 色 + 顶部发丝高光 + 双层投影近似。

    注：Qt 6.4 没有 MultiEffect，做不了真实高斯模糊，
        "毛玻璃"用半透明 material 色 + 细描边近似。

    兼容性约定：原有属性名一律保留（所有既有绑定继续生效），
    新皮肤所需的额外色板 / 动效以「新增属性」方式提供。
*/
QtObject {
    id: tokens

    // ── 明暗开关（由 Settings 设置）──────────────────────
    property bool dark: true

    // ── 全局缩放（自适应分辨率）──────────────────────────
    // 由根窗口按真实窗口尺寸写入：设计基准 1194×834 对应 1.0。
    // 下面所有间距 / 圆角 / 字号都乘它，保证任何分辨率下比例一致。
    property real uiScale: 1.0

    // 设计像素 → 实际像素（QML 绑定会自动跟踪 uiScale 的变化）
    function dp(v) { return Math.round(v * uiScale) }

    // ── 间距 ─────────────────────────────────────────────
    readonly property int spacingXs: dp(4)
    readonly property int spacingSm: dp(8)
    readonly property int spacingMd: dp(16)
    readonly property int spacingLg: dp(24)
    readonly property int spacingXl: dp(32)

    // ── 圆角（更松弛的车机大屏比例）──────────────────────
    readonly property int radiusSm: dp(12)
    readonly property int radiusMd: dp(20)
    readonly property int radiusLg: dp(28)
    readonly property int radiusXl: dp(36)
    readonly property int radiusPill: 999

    // ── 字号 ─────────────────────────────────────────────
    readonly property int fontTitle: dp(30)
    readonly property int fontHeadline: dp(21)
    readonly property int fontBody: dp(16)
    readonly property int fontCaption: dp(13)
    readonly property int fontMicro: dp(11)

    // ── 字体族（缺失时 Qt 自动回退系统默认，跨平台安全）──
    readonly property string fontDisplay: "Segoe UI Variable Display, SF Pro Display, PingFang SC, Noto Sans CJK SC"
    readonly property string fontText: "Segoe UI Variable Text, SF Pro Text, PingFang SC, Noto Sans CJK SC"

    // ── 动效 ─────────────────────────────────────────────
    readonly property int durationFast: 140
    readonly property int durationBase: 260
    readonly property int durationSlow: 480

    // ── 主题色：128 色光谱（左 → 右 = 色相 0° → 360°）──────
    // 由「设置 → 外观」的氛围灯色条选择；索引 60 ≈ 极光青（默认）。
    property int accentIndex: 60
    readonly property int accentCount: 128
    readonly property int _accentIndex: Math.max(0, Math.min(accentCount - 1, accentIndex))

    function _hex2(v) {
        var s = Math.round(Math.max(0, Math.min(255, v))).toString(16)
        return s.length < 2 ? "0" + s : s
    }

    // 128 个色标（#RRGGBB 字符串：Canvas 的 fillStyle 与 color 属性都能直接吃）
    readonly property var accentPalette: {
        var out = []
        for (var i = 0; i < accentCount; ++i) {
            var c = Qt.hsva(i / accentCount, 0.72, 0.86, 1)
            out.push("#" + _hex2(c.r * 255) + _hex2(c.g * 255) + _hex2(c.b * 255))
        }
        return out
    }

    // 把任意颜色映射到色板上最接近的索引；无彩 / 近黑返回 -1（不适合做主题色）
    function nearestAccentIndex(c) {
        var col = Qt.color(c)
        var h = col.hsvHue, s = col.hsvSaturation, v = col.hsvValue
        if (h < 0 || s < 0.10 || v < 0.12) return -1
        var best = -1, bestD = 1e9
        for (var i = 0; i < accentCount; ++i) {
            var p = Qt.color(accentPalette[i])
            var d = Math.abs(p.hsvHue - h); d = Math.min(d, 1 - d)
            if (d < bestD) { bestD = d; best = i }
        }
        return best
    }

    // 当前主题色原色（浅色主题下再压暗，保证白底对比度）
    readonly property color accentBase: accentPalette[_accentIndex]

    // ── 颜色（随明暗切换）────────────────────────────────
    readonly property color background: dark ? "#070A0E" : "#F3F2EC"
    readonly property color surface: dark ? "#10161D" : "#FFFFFF"
    readonly property color surfaceAlt: dark ? "#1A232C" : "#E9E8E0"
    readonly property color material: dark ? "#14FFFFFF" : "#CCFFFFFF"
    readonly property color textPrimary: dark ? "#EAF1F6" : "#141A1F"
    readonly property color textSecondary: dark ? "#93A4B1" : "#5A6670"
    readonly property color textMuted: dark ? "#5C6B77" : "#98A2AB"
    readonly property color accent: dark ? accentBase : Qt.darker(accentBase, 1.35)
    readonly property color accentSoft: Qt.rgba(accent.r, accent.g, accent.b, dark ? 0.15 : 0.12)
    readonly property color border: dark ? "#22303C" : "#DEDCD2"
    readonly property color separator: dark ? "#1FFFFFFF" : "#14000000"
    readonly property color shadow: dark ? "#80000000" : "#22000000"
    readonly property color success: dark ? "#34D399" : "#16A34A"
    readonly property color warning: dark ? "#FBBF24" : "#D97706"
    readonly property color danger: dark ? "#F87171" : "#DC2626"

    // ── 新增：座舱氛围色板 ───────────────────────────────
    // 第二主色（沿主题色顺时针偏转约 37°，与主色做渐变）
    readonly property color accent2: Qt.hsva((_accentIndex / accentCount + 0.104) % 1,
                                            0.60, dark ? 0.95 : 0.78, 1)
    readonly property color accent2Soft: Qt.rgba(accent2.r, accent2.g, accent2.b, dark ? 0.15 : 0.13)
    // 暖琥珀（媒体 / 温度类点缀）
    readonly property color warm: dark ? "#FFB35C" : "#E08A2E"
    readonly property color warmSoft: dark ? "#26FFB35C" : "#1FE08A2E"
    // 主色渐变端点（按钮 / 胶囊 / 指示器）
    readonly property color accentGradTop: dark ? Qt.lighter(accent, 1.10) : Qt.lighter(accent, 1.16)
    readonly property color accentGradBottom: dark ? Qt.darker(accent, 1.18) : Qt.darker(accent, 1.02)
    // 玻璃面板：顶部发丝高光 + 双层投影
    readonly property color hairline: dark ? "#1FFFFFFF" : "#B3FFFFFF"
    readonly property color shadowSoft: dark ? "#59000000" : "#1A000000"
    readonly property color shadowHard: dark ? "#40000000" : "#0F000000"
    // 主色辉光（激活元素外发光）
    readonly property color glow: Qt.rgba(accent.r, accent.g, accent.b, dark ? 0.24 : 0.15)
    readonly property color glowSoft: Qt.rgba(accent.r, accent.g, accent.b, dark ? 0.13 : 0.09)
    // 玻璃渐变端点（Dock / 面板等半透明表面）
    readonly property color glassTop: dark ? "#22283442" : "#F2FFFFFF"
    readonly property color glassBottom: dark ? "#1A10161D" : "#D9F6F5F0"
}
