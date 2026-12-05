pragma Singleton
import QtQuick
import ZUI

/*!
    Theme —— 桌面「几何」令牌

    只放布局尺寸（参考稿换算：1194×834、Dock 131…）。
    颜色 / 间距 / 圆角 / 字号统一走 ZUI 的 Tokens，避免两套皮肤打架。

    自适应分辨率：
    · 全工程只有一个缩放系数 —— Tokens.uiScale，由根窗口按真实窗口尺寸写入；
    · 下面所有尺寸都过一遍 dp()，所以任何分辨率下比例都一致；
    · 内容区宽度不再由 designWidth 推导，而是交给各层 anchors 填满 Dock 右侧，
      超宽 / 超窄 / 矮屏都能自然铺满，不留黑边、不越界。
*/
QtObject {
    // ── 全局缩放（= Tokens.uiScale，由根窗口驱动）──────────
    readonly property real uiScale: Tokens.uiScale

    // 设计像素 → 实际像素
    function dp(v) { return Math.round(v * uiScale) }

    // ── 设计基准（恒定，只作参考与比例换算）───────────────
    readonly property int designWidth: 1194
    readonly property int designHeight: 834

    // ── 分区 ─────────────────────────────────────────────
    readonly property int dockWidth: dp(131)
    // 设计基准下的内容区宽度：只给确实需要"参考值"的地方用。
    // 布局请把控件 anchors 到 Dock 右侧（见 HomeLayer / AppWindowLayer）。
    readonly property int contentWidth: designWidth - dockWidth

    // ── Dock ─────────────────────────────────────────────
    readonly property int dockButtonSize: dp(64)
    readonly property int dockIconSize: dp(28)
    readonly property int dockEdgeMargin: dp(28)      // 上下按钮离边的距离
    readonly property int dockProgressGap: dp(88)     // 顶部按钮 → 进度条
    readonly property int dockBarHeight: dp(96)       // 顶部 / 底部导航栏厚度
    readonly property int progressWidth: dp(56)
    readonly property int progressHeight: dp(420)

    // ── 页码指示器 ───────────────────────────────────────
    readonly property int pageIndicatorBottom: dp(25)
    readonly property int pageTrackWidth: dp(208)
    readonly property int pageTrackHeight: dp(43)

    // ── Dock 浮窗（控制中心）──────────────────────────────
    readonly property real popupLeft: 103.5 * uiScale
    readonly property int  popupTop: dp(96)
    readonly property int  popupWidth: dp(620)
    readonly property int  popupHeight: dp(660)
    readonly property int  popupEdgeMargin: dp(16)    // 小窗口时离边的最小距离

    // ── 应用网格 ─────────────────────────────────────────
    readonly property int appTileSize: dp(104)
    readonly property int gridColumnSpacing: dp(72)
    readonly property int gridRowSpacing: dp(40)
    readonly property int gridVerticalOffset: dp(-16)

    // ── 提示条 ───────────────────────────────────────────
    readonly property int toastBottomMargin: dp(96)
    readonly property int toastHeight: dp(48)
}
