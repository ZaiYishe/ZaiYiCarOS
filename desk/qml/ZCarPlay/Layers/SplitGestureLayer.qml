import QtQuick
import ZUI
import ZCarPlay
import ZCarPlay.Core

/*!
    SplitGestureLayer —— 分屏手势层（盖在应用窗口之上，只接管自己那几条窄带）

    · 全屏时内容区末端一条窄带：横屏在右缘向左轻拉、竖屏在底边向上轻拉
      → 变成半屏 + 另一半的「半屏主页」
    · 分屏时中央分隔缝可拖：拖到一侧 → 那一侧的应用放大成全屏
    · 应用声明 half: false 时手势完全不响应（DesktopState.canEnterSplit）

    竖屏统一上下分屏（splitVertical），因此分割缝是横线、比例按 Y 计算；
    横屏仍是左右分屏，缝为竖线、比例按 X 计算。
*/
Item {
    id: root

    readonly property bool vertical: DisplayLayout.splitVertical

    // 内容区几何（位置/尺寸随导航栏方向变化）
    readonly property real contentX: DisplayLayout.contentX
    readonly property real contentY: DisplayLayout.contentY
    readonly property real contentW: Math.max(1, DisplayLayout.contentWidth)
    readonly property real contentH: Math.max(1, DisplayLayout.contentHeight)

    // 分割缝位置：竖屏是横线（按高度算），横屏是竖线（按宽度算）
    readonly property real dividerX: contentX + contentW * DesktopState.splitRatio
    readonly property real dividerY: contentY + contentH * DesktopState.splitRatio

    // 拖动分隔缝时允许的比例范围；越过这两个阈值就收起另一侧
    readonly property real minRatio: 0.2
    readonly property real maxRatio: 0.8
    readonly property real collapseFirstAt: 0.66     // 首槽占大头 → 首槽应用全屏
    readonly property real collapseSecondAt: 0.34    // 尾槽占大头 → 尾槽应用全屏

    // ── 末端窄带轻拉：全屏 → 半屏 ─────────────────────────
    MouseArea {
        id: edge
        // 横屏贴右缘，竖屏贴底边
        anchors.right: root.vertical ? undefined : parent.right
        anchors.left: root.vertical ? parent.left : undefined
        anchors.top: root.vertical ? undefined : parent.top
        anchors.bottom: parent.bottom
        width: root.vertical ? parent.width : Tokens.dp(26)
        height: root.vertical ? Tokens.dp(26) : parent.height
        visible: DesktopState.canEnterSplit
        enabled: visible
        preventStealing: true

        property real pressPos: 0
        property real pull: 0        // 朝内容区内部拉出的距离（正数）

        onPressed: (mouse) => {
            pressPos = root.vertical ? mouse.y : mouse.x
            pull = 0
        }
        onPositionChanged: (mouse) => {
            var pos = root.vertical ? mouse.y : mouse.x
            pull = Math.max(0, pressPos - pos)
        }
        onReleased: {
            if (pull > Tokens.dp(56))
                DesktopState.enterSplit()
            pull = 0
        }
        onCanceled: pull = 0
    }

    // 轻拉过程中的预览：尾槽的「半屏主页」从末端滑进来
    Rectangle {
        id: pullPreview
        readonly property real progress: Math.min(1, edge.pull / Tokens.dp(120))
        visible: edge.pressed && progress > 0.02
        opacity: progress
        width: root.vertical ? root.contentW : root.contentW * 0.5
        height: root.vertical ? root.contentH * 0.5 : root.contentH
        x: root.vertical ? root.contentX
                         : root.contentX + root.contentW * 0.5 + (1 - progress) * width
        y: root.vertical ? root.contentY + root.contentH * 0.5 + (1 - progress) * height
                         : root.contentY
        color: Tokens.material
        border.width: 1
        border.color: Tokens.hairline

        gradient: Gradient {
            orientation: root.vertical ? Gradient.Vertical : Gradient.Horizontal
            GradientStop { position: 0.0; color: Tokens.glassTop }
            GradientStop { position: 1.0; color: Tokens.glassBottom }
        }

        // 两栏示意：首槽 = 正在占用的应用，尾槽 = 待选的新应用
        Row {
            anchors.centerIn: parent
            spacing: Tokens.dp(10)

            Rectangle {
                width: root.vertical ? Tokens.dp(96) : Tokens.dp(52)
                height: root.vertical ? Tokens.dp(52) : Tokens.dp(96)
                radius: Tokens.radiusSm
                color: Tokens.surfaceAlt
                border.width: 1
                border.color: Tokens.border
            }
            Rectangle {
                width: root.vertical ? Tokens.dp(96) : Tokens.dp(52)
                height: root.vertical ? Tokens.dp(52) : Tokens.dp(96)
                radius: Tokens.radiusSm
                color: Tokens.accentSoft
                border.width: 1
                border.color: Tokens.accent
            }
        }
    }

    // ── 中央分隔缝 ────────────────────────────────────────
    // 只在分屏「占用工作区」时出现：按 Home 键回主屏后分屏布局仍保留着
    // （splitActive 还是 true），但工作区已经被遮住，缝不能再压在主页上，
    // 否则主页上会凭空多出一条可拖拽的分割缝。
    Item {
        id: divider
        objectName: "splitDivider"
        visible: DesktopState.splitActive && !DesktopState.workspaceHidden
        enabled: visible
        x: root.vertical ? root.contentX : root.dividerX - width / 2
        y: root.vertical ? root.dividerY - height / 2 : root.contentY
        width: root.vertical ? root.contentW : Tokens.dp(36)
        height: root.vertical ? Tokens.dp(36) : root.contentH

        property bool dragging: false

        // 可见的缝：一条细线 + 中间的握把
        Rectangle {
            anchors.centerIn: parent
            width: root.vertical ? parent.width : 1
            height: root.vertical ? 1 : parent.height
            color: divider.dragging ? Tokens.accent : Tokens.border
        }

        Rectangle {
            anchors.centerIn: parent
            width: root.vertical ? Tokens.dp(64) : Tokens.dp(8)
            height: root.vertical ? Tokens.dp(8) : Tokens.dp(64)
            radius: width / 2
            color: divider.dragging ? Tokens.accent : Tokens.surfaceAlt
            border.width: 1
            border.color: divider.dragging ? Tokens.accent : Tokens.border

            Behavior on color {
                ColorAnimation { duration: Tokens.durationFast }
            }
        }

        MouseArea {
            anchors.fill: parent
            preventStealing: true

            onPressed: {
                divider.dragging = true
                DesktopState.splitDragging = true
            }

            onPositionChanged: (mouse) => {
                if (!divider.dragging)
                    return
                if (root.vertical) {
                    const absY = divider.mapToItem(root, 0, mouse.y).y
                    let ratio = (absY - root.contentY) / root.contentH
                    ratio = Math.max(root.minRatio, Math.min(root.maxRatio, ratio))
                    DesktopState.splitRatio = ratio
                } else {
                    const absX = divider.mapToItem(root, mouse.x, 0).x
                    let ratio = (absX - root.contentX) / root.contentW
                    ratio = Math.max(root.minRatio, Math.min(root.maxRatio, ratio))
                    DesktopState.splitRatio = ratio
                }
            }

            onReleased: {
                if (!divider.dragging)
                    return
                divider.dragging = false
                DesktopState.splitDragging = false
                const ratio = DesktopState.splitRatio
                if (ratio >= root.collapseFirstAt)
                    DesktopState.collapseSplit("left")
                else if (ratio <= root.collapseSecondAt && DesktopState.splitRight !== null)
                    DesktopState.collapseSplit("right")
                // 其余情况保留用户拖到的比例：两侧本来就应该能拖成任意宽窄。
                // 松手弹回 50/50 的话，分隔缝就退化成"只能用来收起一侧"，
                // 另一半（尤其是安卓窗口）永远等不到尺寸变化。
            }
            onCanceled: {
                divider.dragging = false
                DesktopState.splitDragging = false
            }
        }
    }
}
