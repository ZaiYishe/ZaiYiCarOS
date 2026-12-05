import QtQuick
import QtQuick.Layouts
import ZUI

/*!
    Label —— 文本

    role 给出语义化字号，也可用 size / strong / color 单独覆盖：
        Label { text: "标题"; role: "title" }
        Label { text: "说明"; role: "caption"; color: Tokens.textSecondary }
        Label { text: "自定义"; size: 18; strong: true }

    支持富文本：textFormat 直接透传（Text 自带），
        Label { text: "已装 <b>3</b> 个应用"; textFormat: Text.RichText }
*/
Text {
    id: root

    property string role: "body"        // title / headline / body / caption
    property int size: 0                // > 0 时覆盖 role 的字号
    property bool strong: false
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    function roleSize(r) {
        switch (r) {
        case "title": return Tokens.fontTitle
        case "headline": return Tokens.fontHeadline
        case "caption": return Tokens.fontCaption
        default: return Tokens.fontBody
        }
    }

    color: Tokens.textPrimary
    font.family: root.role === "title" || root.role === "headline"
                 ? Tokens.fontDisplay : Tokens.fontText
    font.pixelSize: root.size > 0 ? root.size : root.roleSize(root.role)
    font.bold: root.strong || root.role === "title" || root.role === "headline"
    font.letterSpacing: root.role === "title" ? Tokens.dp(0.6) : 0
    wrapMode: Text.WordWrap

    // 布局接管：放在 VStack 里默认横向撑满（长文本自动换行），显式写 Layout.fillWidth 即可覆盖
    Layout.fillWidth: parent !== null && parent.zuiVertical === true
}
