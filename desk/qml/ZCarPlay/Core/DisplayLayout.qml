pragma Singleton
import QtQuick
import ZCarPlay

/*!
    DisplayLayout —— 应用显示方向与内容区几何的单一事实来源

    竖屏 / 横屏各有一套独立的导航栏配置：
      · 竖屏：仅允许「顶部 / 底部」（上下分屏，导航栏只占一条横带）
      · 横屏：允许「底部 / 左侧 / 右侧」（左右分屏，导航栏可占竖条或横带）
    主页键舵向（左舵 / 右舵）同时作用于两种方向。

    视口尺寸由根窗口写入（viewportWidth / viewportHeight）；
    本单例只做纯计算，不持有任何界面属性，便于单元测试覆盖所有组合。
*/
QtObject {
    id: layout

    // ── 视口（由根窗口写入）──────────────────────────────
    property real viewportWidth: 0
    property real viewportHeight: 0

    // ── 当前方向 ─────────────────────────────────────────
    readonly property bool portrait: viewportWidth > 0 && viewportHeight > 0
                                     ? viewportHeight > viewportWidth
                                     : false
    readonly property string orientation: portrait ? "portrait" : "landscape"

    // ── 当前方向生效的导航栏位置 ─────────────────────────
    readonly property string dockPosition: resolveDockPosition(portrait,
                                                               Settings.dockPortrait,
                                                               Settings.dockLandscape)
    readonly property bool dockHorizontal: isHorizontalDock(dockPosition)
    readonly property bool dockVertical: !dockHorizontal

    // 导航栏厚度：贴左/右时取宽度，贴上/下时取高度
    readonly property real dockThickness: dockHorizontal ? Theme.dockBarHeight : Theme.dockWidth

    // ── 内容区（应用窗口 / 主页 / 分屏）──────────────────
    readonly property real contentX: dockPosition === "left" ? Theme.dockWidth : 0
    readonly property real contentY: dockPosition === "top" ? Theme.dockBarHeight : 0
    readonly property real contentWidth: Math.max(0, viewportWidth
                                                  - (dockPosition === "left" || dockPosition === "right"
                                                     ? Theme.dockWidth : 0))
    readonly property real contentHeight: Math.max(0, viewportHeight
                                                   - (dockHorizontal ? Theme.dockBarHeight : 0))

    // 竖屏固定上下分屏；横屏固定左右分屏
    readonly property bool splitVertical: portrait

    // 主页键位置：左舵 / 右舵 与导航栏位置共同决定
    readonly property string homeSide: homeSideFor(dockPosition, Settings.steering)
    readonly property bool homeAtStart: homeSide === "left" || homeSide === "top"

    // ── 纯函数：配置归一化 ───────────────────────────────
    function normalizeDockPortrait(value) {
        return String(value) === "top" ? "top" : "bottom"
    }

    function normalizeDockLandscape(value) {
        var v = String(value)
        return (v === "right" || v === "bottom") ? v : "left"
    }

    function normalizeSteering(value) {
        return String(value) === "right" ? "right" : "left"
    }

    function resolveDockPosition(isPortrait, portraitSide, landscapeSide) {
        return isPortrait ? normalizeDockPortrait(portraitSide)
                          : normalizeDockLandscape(landscapeSide)
    }

    function isHorizontalDock(position) {
        return position === "top" || position === "bottom"
    }

    // ── 纯函数：主页键舵向 ───────────────────────────────
    // 横条导航栏（上/下）：左舵把主页键放左端、右舵放右端；
    // 竖条导航栏（左/右）：左舵沿用底部、右舵移到顶部。
    function homeSideFor(position, steering) {
        if (position === "left" || position === "right")
            return steering === "right" ? "top" : "bottom"
        return steering === "right" ? "right" : "left"
    }

    // ── 纯函数：几何 ─────────────────────────────────────
    function dockRectFor(width, height, position) {
        var w = Math.max(0, width)
        var h = Math.max(0, height)
        var t = isHorizontalDock(position) ? Theme.dockBarHeight : Theme.dockWidth
        if (position === "left")
            return { x: 0, y: 0, width: t, height: h }
        if (position === "right")
            return { x: Math.max(0, w - t), y: 0, width: t, height: h }
        if (position === "top")
            return { x: 0, y: 0, width: w, height: t }
        return { x: 0, y: Math.max(0, h - t), width: w, height: t }
    }

    function contentRectFor(width, height, position) {
        var dock = dockRectFor(width, height, position)
        var x = position === "left" ? dock.width : 0
        var y = position === "top" ? dock.height : 0
        var w = Math.max(0, width - (position === "left" || position === "right" ? dock.width : 0))
        var h = Math.max(0, height - (position === "top" || position === "bottom" ? dock.height : 0))
        return { x: x, y: y, width: w, height: h }
    }

    // 分屏槽位：vertical=true 时 A 在上 / B 在下；false 时 A 在左 / B 在右。
    // side：A 槽沿用既有命名 "left"，B 槽为 "right"。
    function splitRectFor(width, height, ratio, side, vertical) {
        var w = Math.max(0, width)
        var h = Math.max(0, height)
        var r = Math.max(0, Math.min(1, ratio))
        var first = side !== "right"
        if (vertical) {
            var aH = Math.round(h * r)
            return first ? { x: 0, y: 0, width: w, height: aH }
                         : { x: 0, y: aH, width: w, height: Math.max(0, h - aH) }
        }
        var aW = Math.round(w * r)
        return first ? { x: 0, y: 0, width: aW, height: h }
                     : { x: aW, y: 0, width: Math.max(0, w - aW), height: h }
    }
}
