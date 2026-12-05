import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Place —— 坐标排布（Tkinter place 风格）

        Place {                                 // 400 x 300 的区域
            Label  { place: "0.1 0.1" }          // 左上角 10% 处
            Button { place: "0.5 0.5 center" }   // 正中
            Surface { place: "0.1 0.6 0.8 0.3" } // 左 10%、上 60%、宽 80%、高 30%
            Button { place: "0.04 0.04 right" }  // 距右边 4%
        }

    · 坐标默认是相对坐标（0~1 = 容器宽高的百分比），容器伸缩时自动重算。
    · 一个子项最多 4 个数字，依次是 x、y、宽、高；写几个算几个。
    · 数字写法：
        0.25 / 25%   相对比例
        24 / 24dp    设计像素（绝对值）
    · 对齐关键字（写数字后面，顺序随意）：
        left（默认）/ right    x 从左量还是从右量
        top（默认）/ bottom    y 从上量还是从下量
        center                 以该点为中心（两个方向）
        fill                   铺满整个区域
    · 不写宽高 = 用控件自己的自然大小。
*/
Item {
    id: root

    readonly property bool zuiPlace: true

    default property list<Item> content

    property var _bound: []
    property bool _layouting: false

    onContentChanged: mount()
    onWidthChanged: layout()
    onHeightChanged: layout()
    Component.onCompleted: mount()

    // 布局接管：作为容器放在别的 Layout 里时默认横跨整行
    Layout.fillWidth: true

    function mount() {
        for (var i = 0; i < content.length; ++i) {
            var c = content[i]
            if (!c)
                continue
            if (c.parent !== root)
                c.parent = root
            bindChild(c)
        }
        layout()
    }

    // 坐标、自然大小变化都重算
    function bindChild(c) {
        if (c.place === undefined || _bound.indexOf(c) >= 0)
            return
        _bound.push(c)
        c.placeChanged.connect(layout)
        c.implicitWidthChanged.connect(layout)
        c.implicitHeightChanged.connect(layout)
    }

    function layout() {
        if (_layouting)
            return
        _layouting = true
        for (var i = 0; i < content.length; ++i)
            placeChild(content[i])
        _layouting = false
    }

    // 数字：0~1 比例；带 % 表示百分比；带 dp/px 或大于 1 表示设计像素
    function toPixels(token, total) {
        var s = String(token)
        var n = parseFloat(s)
        if (isNaN(n))
            return NaN
        if (s.indexOf("%") > 0)
            return n / 100 * total
        if (s.indexOf("dp") > 0 || s.indexOf("px") > 0)
            return Tokens.dp(n)
        return Math.abs(n) <= 1 ? n * total : Tokens.dp(n)
    }

    function placeChild(c) {
        if (!c)
            return

        var raw = (c.place === undefined || c.place === null) ? "" : String(c.place).toLowerCase()
        var tokens = raw.split(/[\s,]+/)
        var nums = []
        var anchorH = "left"
        var anchorV = "top"
        var fillAll = false

        for (var i = 0; i < tokens.length; ++i) {
            var t = tokens[i]
            if (t === "")
                continue
            if (t === "left" || t === "right") {
                anchorH = t
            } else if (t === "top" || t === "bottom") {
                anchorV = t
            } else if (t === "center") {
                anchorH = "center"
                anchorV = "center"
            } else if (t === "fill") {
                fillAll = true
            } else if (!isNaN(parseFloat(t))) {
                nums.push(t)
            }
        }

        if (fillAll)
            nums = ["0", "0", "1", "1"]
        else if (anchorH === "center" && anchorV === "center" && nums.length < 2)
            nums = ["0.5", "0.5"]

        var W = root.width
        var H = root.height
        var x = nums.length > 0 ? toPixels(nums[0], W) : 0
        var y = nums.length > 1 ? toPixels(nums[1], H) : 0
        var w = nums.length > 2 ? toPixels(nums[2], W) : NaN
        var h = nums.length > 3 ? toPixels(nums[3], H) : NaN

        c.width = isNaN(w) ? c.implicitWidth : w
        c.height = isNaN(h) ? c.implicitHeight : h

        if (anchorH === "right")
            c.x = W - x - c.width
        else if (anchorH === "center")
            c.x = x - c.width / 2
        else
            c.x = x

        if (anchorV === "bottom")
            c.y = H - y - c.height
        else if (anchorV === "center")
            c.y = y - c.height / 2
        else
            c.y = y
    }
}
