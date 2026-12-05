pragma Singleton
import QtQuick
import ZUI

/*!
    TouchSim —— 辅助触控（AssistiveTouch）

    方向键框选（Windows 方向键 / Tab 逻辑）：
      在「与屏幕有交集、带 clicked 信号」的目标里，按方向找最近邻，
      把焦点框移过去；OK 就点中它。焦点框 = 当前 OK 会命中的目标。

    「滑动 / 确认目标」三规则：
      1) 记忆优先：用户最近一次主动点选的组件（rememberAt 登记）；
      2) 默认权重：在应用窗口层（面板打开时）或主屏网格（桌面时）里找
         带 clicked 信号的可见组件，垂直中心越靠近屏幕中线越优先
         （平局取更小面积）；
      3) 盲滑：客户端应用前台无法内省内容，以客户端内容区为目标。

    场景根（desk）/ 应用窗口层 / 客户端内容区 / 主屏由 Main.qml 注册；
    滑动与点击注入都走 Platform（C++ QPA 通道，与真实触控同路）。
*/
QtObject {
    id: sim

    // ── 状态 ─────────────────────────────────────────────
    /// 用户开关（控制中心 / 设置持久化）
    readonly property bool enabled: Settings.simTouch
    /// 功能开启就常驻显示悬浮球。
    /// ★ 旧版要求「面板打开或客户端前台」才显示，主屏上等于没有，这就是
    ///   “辅助功能几乎不可用”的直接原因。
    readonly property bool active: enabled

    // 场景根 / 应用窗口层 / 客户端内容区 / 主屏 / 消息中心，由 Main.qml 注册
    property var deskRoot: null
    property var appRoot: null
    property var clientRoot: null
    property var homeRoot: null
    property var notifRoot: null

    /// 记忆目标及其在 desk 坐标系下的包围盒（宽 0 = 无记忆）
    property var memoryTarget: null
    property rect memoryBounds: Qt.rect(0, 0, 0, 0)

    /// 当前 OK 键会点中的目标（desk 坐标；宽 0 = 没有目标）
    property rect focusBounds: Qt.rect(0, 0, 0, 0)
    /// 注入期间为 true：辅助 UI 让开事件，避免点到自己身上
    property bool injecting: false

    /// 最近一次注入的落点（desk 坐标）与计数，UI 据此画确认波纹
    property point lastActionPoint: Qt.point(0, 0)
    property int actionCount: 0

    function registerRoots(desk, app, client, home, notif) {
        deskRoot = desk
        appRoot = app
        clientRoot = client
        homeRoot = home
        notifRoot = notif
        refreshFocus()
    }

    // ── 记忆选择：探针命中登记（desk 逻辑坐标）────────────
    //! 在 (x, y) 找最内层可交互组件并登记为记忆目标；命中返回 true
    function rememberAt(x, y) {
        if (!deskRoot)
            return false
        const best = { item: null, area: Infinity }
        const roots = _activeRoots()
        for (let i = 0; i < roots.length; ++i)
            _hitTest(roots[i], Qt.point(x, y), best)
        if (!best.item) {
            // 点在空白处 / 悬浮球上：保留原记忆，避免"选好目标再点悬浮球就丢"
            refreshFocus()
            return false
        }
        memoryTarget = best.item
        memoryBounds = best.item.mapToItem(deskRoot, 0, 0, best.item.width, best.item.height)
        focusBounds = memoryBounds
        return true
    }

    //! 清空记忆（滑动完成后 / 目标失效时）
    function forgetMemory() {
        memoryTarget = null
        memoryBounds = Qt.rect(0, 0, 0, 0)
    }

    //! 重新计算 OK 键的目标包围盒（UI 的焦点环跟着它走）
    function refreshFocus() {
        if (!active) {
            focusBounds = Qt.rect(0, 0, 0, 0)
            return
        }
        const t = _resolveTarget()
        // 盲滑（客户端应用前台）目标是整块内容区，画焦点环没有意义 → 不画
        focusBounds = (t && !t.blind) ? t.bounds : Qt.rect(0, 0, 0, 0)
    }

    // 客户端窗口是否真的在前台：容器里必须挂着窗口，
    // 否则开机时 clientRoot 只是「可见的空壳」，会把主屏的目标全抢走。
    function _clientForeground() {
        if (!clientRoot || !clientRoot.visible || DesktopState.clientsHidden
                || DesktopState.panelOpen || DesktopState.notifOpen)
            return false
        const kids = clientRoot.children
        for (let i = 0; i < kids.length; ++i) {
            const inner = kids[i].children
            if (inner && inner.length > 0)
                return true
        }
        return false
    }

    // ── 方向键框选：在可交互目标之间移动焦点框（Windows 方向键 / Tab 逻辑）──
    /// 收集当前层的可框选目标（desk 坐标包围盒，必须与屏幕有交集）
    function _collectTargets() {
        const out = []
        if (!deskRoot)
            return out
        const roots = _activeRoots()
        for (let i = 0; i < roots.length; ++i)
            _collectIn(roots[i], out, { n: 0 })
        return out
    }

    function _collectIn(item, out, guard) {
        if (!item || guard.n++ > 4000 || !item.visible)
            return
        if (_isClickable(item) && item.width > 0 && item.height > 0) {
            const b = item.mapToItem(deskRoot, 0, 0, item.width, item.height)
            if (b.x + b.width > 0 && b.x < deskRoot.width
                    && b.y + b.height > 0 && b.y < deskRoot.height)
                out.push({ item: item, bounds: b })
        }
        const kids = item.children
        for (let i = 0; i < kids.length; ++i)
            _collectIn(kids[i], out, guard)
    }

    /// 方向键：把焦点框移到该方向上最近的候选；有候选返回 true。
    /// 当前层没有可框选目标（客户端前台盲区）时返回 false，调用方退化成滑动注入。
    function moveFocus(dir) {
        if (!active)
            return false
        const list = _collectTargets()
        if (list.length === 0)
            return false

        // 起点：当前焦点框中心；还没有焦点就从屏幕中心开始
        const fb = focusBounds
        const cx0 = fb.width > 0 ? fb.x + fb.width / 2 : deskRoot.width / 2
        const cy0 = fb.width > 0 ? fb.y + fb.height / 2 : deskRoot.height / 2

        var best = null
        var bestScore = Infinity
        for (let i = 0; i < list.length; ++i) {
            const t = list[i]
            const cx = t.bounds.x + t.bounds.width / 2
            const cy = t.bounds.y + t.bounds.height / 2
            var primary = 0
            var perp = 0
            if (dir === "up")        { primary = cy0 - cy; perp = Math.abs(cx - cx0) }
            else if (dir === "down") { primary = cy - cy0; perp = Math.abs(cx - cx0) }
            else if (dir === "left") { primary = cx0 - cx; perp = Math.abs(cy - cy0) }
            else                     { primary = cx - cx0; perp = Math.abs(cy - cy0) }
            // 不在该方向上（含它自己）
            if (primary <= Tokens.dp(2))
                continue
            // 方向锥：横向偏移不能明显压过前进距离，避免斜着乱跳
            if (perp > primary * 1.8 + Math.max(t.bounds.width, t.bounds.height) * 0.5)
                continue
            const score = primary + perp * 0.6
            if (score < bestScore) {
                bestScore = score
                best = t
            }
        }
        if (!best)
            return true      // 该方向没有目标：原地不动，别误判成滑动
        memoryTarget = best.item
        memoryBounds = best.bounds
        focusBounds = best.bounds
        return true
    }

    // ── 滑动注入（dir: up / down / left / right，desk 逻辑坐标）──
    function swipe(dir) {
        const t = _resolveTarget()
        if (!t) {
            Platform.showToast(Lang.t("sim_touch_no_target"))
            return false
        }
        const r = t.bounds
        const dw = deskRoot ? deskRoot.width : 0
        const dh = deskRoot ? deskRoot.height : 0
        // 滑距：水平取内容区宽 55%、垂直取高 45%，钳制到真实触控常见幅度
        const distH = _clamp(dw * 0.55)
        const distV = _clamp(dh * 0.45)
        const cx = r.x + r.width / 2
        const cy = r.y + r.height / 2
        // left = 手指从右往左，up = 手指从下往上（与真实触控方向语义一致）
        var x1 = cx, y1 = cy, x2 = cx, y2 = cy
        if (dir === "left")       { x1 = cx + distH / 2; x2 = cx - distH / 2 }
        else if (dir === "right") { x1 = cx - distH / 2; x2 = cx + distH / 2 }
        else if (dir === "up")    { y1 = cy + distV / 2; y2 = cy - distV / 2 }
        else                      { y1 = cy - distV / 2; y2 = cy + distV / 2 }
        const a = _toWindow(x1, y1)
        const b = _toWindow(x2, y2)
        _beginInject()
        const ok = Platform.injectSwipe(a.x, a.y, b.x, b.y, 360)
        _endInjectSoon()
        _markAction(cx, cy)
        if (!ok)
            Platform.showToast(Lang.t("sim_touch_need_host"))
        // 滑动完成后回到默认权重选择
        forgetMemory()
        refreshFocus()
        return ok
    }

    // ── OK（确定键）：在当前焦点目标中心注入一次点击 ──
    function tap() {
        const t = _resolveTarget()
        if (!t) {
            Platform.showToast(Lang.t("sim_touch_no_target"))
            return false
        }
        const r = t.bounds
        const cx = r.x + r.width / 2
        const cy = r.y + r.height / 2
        const p = _toWindow(cx, cy)
        _beginInject()
        const ok = Platform.injectClick(p.x, p.y)
        _endInjectSoon()
        _markAction(cx, cy)
        if (!ok) {
            Platform.showToast(Lang.t("sim_touch_need_host"))
            return false
        }
        return true
    }

    // ── 返回：内置面板直接关；客户端前台走系统返回 / Esc ──
    function goBack() {
        forgetMemory()
        if (DesktopState.panelOpen) {
            DesktopState.closePanel()
            return
        }
        if (Platform.waydroidReady) {
            Platform.waydroidKey("back")
        } else {
            Platform.sendKey(Qt.Key_Escape, true)
            Platform.sendKey(Qt.Key_Escape, false)
        }
        refreshFocus()
    }

    // ── 内部：目标裁决（记忆 > 权重 > 盲滑）──────────────
    function _resolveTarget() {
        const roots = _activeRoots()
        // 1) 记忆目标（必须还在当前可见层里，换层即失效）
        //    包围盒实时重算：面板可滚动，缓存坐标会过期
        try {
            if (memoryTarget && memoryTarget.visible && memoryTarget.width > 0
                    && _ownsAny(memoryTarget, roots)) {
                memoryBounds = memoryTarget.mapToItem(deskRoot, 0, 0,
                                                      memoryTarget.width, memoryTarget.height)
                return { bounds: memoryBounds, blind: false }
            }
        } catch (e) { forgetMemory() }
        // 客户端应用盖在主屏上：无法内省内容，直接以内容区为盲目标
        if (_clientForeground())
            return { bounds: clientRoot.mapToItem(deskRoot, 0, 0,
                                                  clientRoot.width, clientRoot.height),
                     blind: true }
        // 2) 默认权重：垂直中心越靠近屏幕中线越优先
        const best = { item: null, w: Infinity, area: Infinity }
        if (deskRoot) {
            for (let i = 0; i < roots.length && !best.item; ++i)
                _scanWeighted(roots[i], best, { n: 0 })
        }
        if (best.item)
            return { bounds: best.item.mapToItem(deskRoot, 0, 0,
                                                 best.item.width, best.item.height),
                     blind: false }
        // 3) 盲滑：客户端前台无法内省内容，以内容区为目标
        if (!clientRoot || !deskRoot)
            return null
        return { bounds: clientRoot.mapToItem(deskRoot, 0, 0,
                                              clientRoot.width, clientRoot.height),
                 blind: true }
    }

    // 可交互候选：声明了 clicked 信号且未被禁用
    // ★ 用 typeof 判断，别用 `"clicked" in item`：QObject 包装对象的 in
    //   只查属性，信号不在其中，旧写法会一个候选都扫不到。
    function _isClickable(item) {
        return !!item && item.enabled !== false
                && typeof item.clicked === "function"
    }

    // 递归权重扫描：clicked 信号 = 可交互候选；visible 剪枝；保险丝防失控
    // ★ 中心点统一映射到 desk 坐标系再比较，否则 scaled 场景下权重全错。
    function _scanWeighted(item, best, guard) {
        if (!item || guard.n++ > 4000 || !item.visible)
            return
        if (_isClickable(item) && item.width > 0 && item.height > 0) {
            const c = item.mapToItem(deskRoot, item.width / 2, item.height / 2)
            if (c.x >= 0 && c.x <= deskRoot.width && c.y >= 0 && c.y <= deskRoot.height) {
                const w = Math.abs(c.y - deskRoot.height / 2)
                const area = item.width * item.height
                if (w < best.w - 0.5
                        || (Math.abs(w - best.w) <= 0.5 && area < best.area)) {
                    best.item = item
                    best.w = w
                    best.area = area
                }
            }
        }
        const kids = item.children
        for (let i = 0; i < kids.length; ++i)
            _scanWeighted(kids[i], best, guard)
    }

    // item 是否属于某一层（记忆目标换层后必须自动失效）
    function _belongsTo(item, layer) {
        if (!item || !layer)
            return false
        let p = item
        while (p) {
            if (p === layer)
                return true
            p = p.parent
        }
        return false
    }

    function _ownsAny(item, roots) {
        for (let i = 0; i < roots.length; ++i)
            if (_belongsTo(item, roots[i]))
                return true
        return false
    }

    // 当前可见、可操作的层（按优先级）：消息中心 > 应用面板 > 主屏
    function _activeRoots() {
        if (DesktopState.notifOpen)
            return notifRoot ? [notifRoot] : []
        if (DesktopState.panelOpen)
            return appRoot ? [appRoot] : []
        const list = []
        if (homeRoot)
            list.push(homeRoot)
        if (appRoot)
            list.push(appRoot)
        return list
    }

    // 递归命中测试：包含点的可交互组件里取面积最小（最内层）者
    function _hitTest(item, scenePt, best) {
        if (!item || !item.visible)
            return
        if (_isClickable(item) && item.width > 0 && item.height > 0) {
            const p = item.mapFromItem(deskRoot, scenePt.x, scenePt.y)
            if (p.x >= 0 && p.y >= 0 && p.x <= item.width && p.y <= item.height) {
                const area = item.width * item.height
                if (area < best.area) {
                    best.item = item
                    best.area = area
                }
            }
        }
        const kids = item.children
        for (let i = 0; i < kids.length; ++i)
            _hitTest(kids[i], scenePt, best)
    }

    // 滑距钳制（设计像素）
    function _clamp(v) {
        return Math.max(Tokens.dp(160), Math.min(Tokens.dp(560), v))
    }

    // desk 逻辑坐标 → 窗口像素坐标（QPA 注入所需）
    // ★ desk 在窗口里等比缩放并居中，必须做映射；
    //   mapToItem(null, …) 得到的就是窗口内容坐标。
    function _toWindow(x, y) {
        if (!deskRoot)
            return Qt.point(x, y)
        try { return deskRoot.mapToItem(null, x, y) }
        catch (e) { return Qt.point(x, y) }
    }

    function _markAction(x, y) {
        lastActionPoint = Qt.point(x, y)
        actionCount++
    }

    // 注入期间让辅助 UI 暂时不吃事件（避免点击/滑动落回自己身上）
    function _beginInject() {
        injecting = true
    }

    function _endInjectSoon() {
        _injectGuard.restart()
    }

    // 焦点环跟随当前目标：面板 / 页面切换后自动更新
    property Timer _focusTimer: Timer {
        interval: 600
        repeat: true
        running: sim.active
        onTriggered: sim.refreshFocus()
    }

    property Timer _injectGuard: Timer {
        interval: 260
        onTriggered: sim.injecting = false
    }
}
