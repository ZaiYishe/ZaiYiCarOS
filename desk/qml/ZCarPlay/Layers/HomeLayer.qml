import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core
import ZCarPlay.Views
import ZCarPlay.Controls

/*!
    HomeLayer —— 第 2 层：主屏（应用网格 + 页码指示器）

    · 只占 Dock 右侧区域（anchors 撑满，任意分辨率都不留黑边）
    · 只有一个应用时不出页码条
*/
Item {
    id: root

    // 主屏只在「工作区空闲」时存在：单应用窗口 / 分屏（包括半屏选择页）占用
    // 工作区时，主屏必须整体隐藏。
    // 否则会出现两个问题：应用窗口没盖住的窄条会透出主屏图标（玻璃面板后面
    // 尤其明显），而且被盖住的图标仍然能点到。
    // 按 Home 键时 workspaceHidden 为 true，主屏照常回来。
    readonly property bool idle: DesktopState.workspaceHidden
                                 || (!DesktopState.panelOpen && !DesktopState.splitActive)
    visible: idle
    enabled: idle

    // Dock 之外的内容区：网格与页码条都锚在这上面（位置/尺寸随导航栏方向变化）
    Item {
        id: content
        x: DisplayLayout.contentX
        y: DisplayLayout.contentY
        width: DisplayLayout.contentWidth
        height: DisplayLayout.contentHeight

        // 氛围层：右上角极光青辉光（纯装饰，不拦截事件）
        Rectangle {
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.topMargin: -Tokens.dp(200)
            anchors.rightMargin: -Tokens.dp(200)
            width: Tokens.dp(560)
            height: width
            radius: width / 2
            color: Tokens.glowSoft
        }

        // 左下角暖琥珀氛围光
        Rectangle {
            anchors.left: parent.left
            anchors.bottom: parent.bottom
            anchors.leftMargin: -Tokens.dp(160)
            anchors.bottomMargin: -Tokens.dp(160)
            width: Tokens.dp(420)
            height: width
            radius: width / 2
            color: Tokens.warmSoft
            opacity: 0.35
        }

        AppGridView {
            anchors.fill: parent
        }

        PageIndicatorBar {
            visible: Apps.pageCount > 1
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            anchors.bottomMargin: Theme.pageIndicatorBottom
            width: Theme.pageTrackWidth
            count: Apps.pageCount
            currentIndex: DesktopState.currentPage
        }
    }
}
