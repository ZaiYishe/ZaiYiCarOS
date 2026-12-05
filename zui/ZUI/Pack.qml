import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Pack —— 全自动排布（Tkinter pack 风格）

        Pack {                              // 默认竖排
            Label { text: "标题" }
            Button { title: "确定" }
            Button { title: "取消"; pack: "end" }   // 推到底部
        }

        Pack {
            direction: "horizontal"         // 横排
            Label { text: "左" }
            Button { title: "右"; pack: "end" }     // 推到最右
        }

    · 什么都不写：按书写顺序排列，交叉轴自动撑满。
    · 子项参数写在子项自己的 pack 里（空格分隔，不分先后）：
        end                  推到主轴末端（横排最右 / 竖排最底）
        expand               主轴方向伸展，吃掉剩余空间
        nofill               交叉轴不撑满（默认撑满）
        center（或 middle）  交叉轴居中（通常和 nofill 一起用）
        数字                 该项额外间距（设计像素）
    · 想用 QML 原生写法时，照常写 anchors / Layout.*，但不要放进 Pack：
      Pack 里的子项由 Pack 决定位置与大小。
*/
Item {
    id: root

    property string direction: "vertical"   // vertical / horizontal
    property int spacing: Tokens.spacingMd

    readonly property bool zuiPack: true
    readonly property bool zuiVertical: root.direction !== "horizontal"
    readonly property bool zuiHorizontal: !root.zuiVertical

    default property list<Item> content

    // 两套布局常驻，只显示当前方向那套；子项在 mount() 里搬进去
    // （属性里声明的对象不会自动挂到可视树，需在 onCompleted 里显式设 parent）
    property ColumnLayout _col: ColumnLayout {
        width: root.width
        height: root.height
        spacing: root.spacing
        visible: root.direction !== "horizontal"
    }

    property RowLayout _row: RowLayout {
        width: root.width
        height: root.height
        spacing: root.spacing
        visible: root.direction === "horizontal"
    }

    // pack: "end" 用到的自动弹簧
    property Component _springComp: Component {
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true
        }
    }
    property Item _spring: null

    property var _bound: []
    property bool _mounting: false

    onContentChanged: mount()
    onDirectionChanged: mount()
    Component.onCompleted: {
        _col.parent = root
        _row.parent = root
        mount()
    }

    // 布局接管：作为容器放在别的 Layout 里时默认横跨整行
    Layout.fillWidth: true

    // 方向变化时信号早于绑定刷新，这里直接读 direction 串，避免读到旧布局
    function isVertical() {
        return root.direction !== "horizontal"
    }

    function mount() {
        if (_mounting)
            return
        var layout = isVertical() ? _col : _row
        if (!layout)
            return
        _mounting = true

        // 先全部摘下再按书写顺序挂回，保证弹簧插在第一个 end 子项之前
        if (_spring)
            _spring.parent = null
        for (var i = 0; i < content.length; ++i) {
            if (content[i])
                content[i].parent = null
        }

        var placed = false
        for (var j = 0; j < content.length; ++j) {
            var c = content[j]
            if (!c)
                continue
            if (!placed && hasToken(c, "end")) {
                if (!_spring)
                    _spring = _springComp.createObject(layout)
                _spring.parent = layout
                placed = true
            }
            c.parent = layout
            bindPack(c)
            applyPack(c)
        }
        _mounting = false
    }

    function tokensOf(c) {
        var raw = (c.pack === undefined || c.pack === null) ? "" : String(c.pack)
        return raw.toLowerCase().split(/[\s,]+/)
    }

    function hasToken(c, t) {
        return tokensOf(c).indexOf(t) >= 0
    }

    // 子项运行时改 pack 也能生效
    function bindPack(c) {
        if (c.pack === undefined || _bound.indexOf(c) >= 0)
            return
        _bound.push(c)
        c.packChanged.connect(root.mount)
    }

    // 把 pack 字符串翻译成 Layout 附加属性
    function applyPack(c) {
        var tokens = tokensOf(c)
        function has(t) { return tokens.indexOf(t) >= 0 }

        var vertical = isVertical()
        var crossFill = !has("nofill")
        var mainFill = has("expand")
        var align = vertical ? Qt.AlignLeft : Qt.AlignTop
        if (has("center") || has("middle"))
            align = vertical ? Qt.AlignHCenter : Qt.AlignVCenter

        var gap = 0
        for (var i = 0; i < tokens.length; ++i) {
            var n = Number(tokens[i])
            if (tokens[i] !== "" && !isNaN(n)) {
                gap = n
                break
            }
        }

        var L = c.Layout
        if (vertical) {
            L.fillWidth = crossFill
            L.fillHeight = mainFill
            L.alignment = align
            L.topMargin = Tokens.dp(gap)
            L.leftMargin = 0
        } else {
            L.fillWidth = mainFill
            L.fillHeight = crossFill
            L.alignment = align
            L.leftMargin = Tokens.dp(gap)
            L.topMargin = 0
        }
    }
}
