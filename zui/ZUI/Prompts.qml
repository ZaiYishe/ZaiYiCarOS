pragma Singleton
import QtQuick

/*!
    Prompts —— 全局提示面板的调用入口（配合 PromptLayer 使用）

        Prompts.show({
            icon: "info",                       // 内置图标名（或用 iconSource 给图片路径）
            title: "更新完成",
            text: "新版本 <b>0.4.0</b> 已安装。",  // 支持富文本
            confirmText: "确定",
            confirmKind: "primary",             // primary / danger
            jumpText: "去设置",                  // 不配则不显示「跳转」
            onConfirm: () => ...,
            onJump: () => ...,
            content: myComponent                // 可选：Component，塞图片 / 输入框等
        })

        Prompts.dismiss()
*/
QtObject {
    id: prompts

    property bool visible: false
    property string icon: ""
    property string iconSource: ""
    property color iconColor: Tokens.accent
    property string title: ""
    property string text: ""
    property string confirmText: "确定"
    property string confirmKind: "primary"
    property string jumpText: ""
    property bool dismissible: true
    property var content: null          // Component（扩展内容）

    property var confirmAction: null
    property var jumpAction: null

    function show(opts) {
        opts = opts || {}
        icon = opts.icon !== undefined ? opts.icon : ""
        iconSource = opts.iconSource !== undefined ? opts.iconSource : ""
        iconColor = opts.iconColor !== undefined ? opts.iconColor : Tokens.accent
        title = opts.title !== undefined ? opts.title : ""
        text = opts.text !== undefined ? opts.text : ""
        confirmText = opts.confirmText !== undefined ? opts.confirmText : "确定"
        confirmKind = opts.confirmKind !== undefined ? opts.confirmKind : "primary"
        jumpText = opts.jumpText !== undefined ? opts.jumpText : ""
        dismissible = opts.dismissible !== undefined ? opts.dismissible : true
        content = opts.content !== undefined ? opts.content : null
        confirmAction = opts.onConfirm !== undefined ? opts.onConfirm : null
        jumpAction = opts.onJump !== undefined ? opts.onJump : null
        visible = true
    }

    function dismiss() {
        visible = false
    }

    function confirm() {
        var fn = confirmAction
        dismiss()
        if (fn)
            fn()
    }

    function jump() {
        var fn = jumpAction
        dismiss()
        if (fn)
            fn()
    }
}
