pragma Singleton
import QtQuick

/*!
    Style —— 链式样式修饰符工厂（SwiftUI 风格）

    用法（配合 Surface）：
        Surface {
            mod: Style.padding(16).radius(14).background(Tokens.surface).shadow(true)
        }

    每个链式方法都返回"新的"修饰符对象，不修改原对象，可放心复用与缓存。
    支持的修饰符：
        padding / paddingH / paddingV   内边距
        background                      背景色
        radius                          圆角
        border(color, width)            描边
        shadow / opacity / size(w, h)   外阴影 / 不透明度 / 隐式尺寸
*/
QtObject {
    id: style

    function _new(ops) {
        return {
            ops: ops,
            padding: function (v) { return _new(ops.concat([{ n: "padding", a: [v] }])) },
            paddingH: function (v) { return _new(ops.concat([{ n: "paddingH", a: [v] }])) },
            paddingV: function (v) { return _new(ops.concat([{ n: "paddingV", a: [v] }])) },
            background: function (c) { return _new(ops.concat([{ n: "background", a: [c] }])) },
            radius: function (r) { return _new(ops.concat([{ n: "radius", a: [r] }])) },
            border: function (c, w) { return _new(ops.concat([{ n: "border", a: [c, w === undefined ? 1 : w] }])) },
            shadow: function (on) { return _new(ops.concat([{ n: "shadow", a: [on === undefined ? true : on] }])) },
            opacity: function (v) { return _new(ops.concat([{ n: "opacity", a: [v] }])) },
            size: function (w, h) { return _new(ops.concat([{ n: "size", a: [w, h] }])) }
        }
    }

    function padding(v) { return _new([{ n: "padding", a: [v] }]) }
    function paddingH(v) { return _new([{ n: "paddingH", a: [v] }]) }
    function paddingV(v) { return _new([{ n: "paddingV", a: [v] }]) }
    function background(c) { return _new([{ n: "background", a: [c] }]) }
    function radius(r) { return _new([{ n: "radius", a: [r] }]) }
    function border(c, w) { return _new([{ n: "border", a: [c, w === undefined ? 1 : w] }]) }
    function shadow(on) { return _new([{ n: "shadow", a: [on === undefined ? true : on] }]) }
    function opacity(v) { return _new([{ n: "opacity", a: [v] }]) }
    function size(w, h) { return _new([{ n: "size", a: [w, h] }]) }
}
