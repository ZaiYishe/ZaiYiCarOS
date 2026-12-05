import QtQuick
import ZUI
import ZCarPlay.Core

/*!
    SmartCapsule —— Dock 里那条"长胶囊"，按场景自动变形、变色

    mode 与配色（不同情况 / 不同任务 = 不同颜色）：

      boot           安卓子系统启动中  长春花蓝 ─ 渐变填充 + 辉光 + 百分比
      install        应用安装中        绿       ─ 渐变填充 + 辉光 + 百分比
      volume         空闲（系统音量）  极光青   ─ accent→accent2 渐变 + 辉光 + 百分比
      mediaApp       本机媒体播放中    暖琥珀   ─ 上圆=上一首 / 中圆=播放暂停 / 下圆=下一首
      mediaExternal  别的在放（一般播放）暖琥珀 ─ 只有中圆=播放暂停（去掉了上一首/下一首）

    媒体形态的两个"小圆"分别贴着胶囊上、下两端的圆角，中间那个圆是播放暂停；
    **在中间的圆上上下拖动 = 调音量**（会弹出百分比提示）。
    进度形态只有一条颜色填充，颜色随任务变，内部没有别的控件。

    所有数值都绑真实数据（Platform / Media），没有写死的假值。
*/
Item {
    id: root

    property string mode: "volume"
    // 横条导航栏（顶部 / 底部 / 竖屏）下胶囊横置：填充从左往右，媒体圆左右排布
    property bool horizontal: false

    // 辅助功能 / Agent 可读：当前胶囊处于什么形态
    Accessible.role: Accessible.ProgressBar
    Accessible.name: "capsule:" + root.mode

    implicitWidth: horizontal ? Tokens.dp(420) : Tokens.dp(56)
    implicitHeight: horizontal ? Tokens.dp(56) : Tokens.dp(420)

    readonly property bool mediaMode: mode === "mediaApp" || mode === "mediaExternal"
    readonly property bool progressMode: !mediaMode

    // 每种形态一个主色：一眼就能看出现在是什么任务
    readonly property color modeColor: {
        switch (mode) {
        case "boot":           return Tokens.accent2   // 系统启动：长春花蓝
        case "install":        return Tokens.success   // 安装：绿
        case "mediaApp":       return Tokens.warm      // 内置媒体：暖琥珀
        case "mediaExternal":  return Tokens.warm      // 一般播放：暖琥珀
        default:               return Tokens.accent    // 空闲音量：极光青
        }
    }

    // 音量读不到（没有宿主 / 没有音频后端）时如实显示"—"，不假装是 0%
    readonly property bool volumeUnknown: mode === "volume" && Platform.systemVolume < 0

    readonly property real value: {
        if (mode === "boot")
            return Platform.androidBootProgress
        if (mode === "install")
            return Platform.installProgress
        if (mode === "volume")
            return volumeUnknown ? 0 : Platform.systemVolume
        return 0
    }

    // 正在播放（媒体形态用来决定中间圆显示"播放"还是"暂停"）
    readonly property bool playing: mode === "mediaApp" ? Media.playing
                                  : (Platform.linuxMediaActive || Platform.androidMediaActive)

    // 拖动中间圆时用来显示的音量（媒体 App 用播放器音量，一般播放用系统音量）
    readonly property real dragVolume: mode === "mediaApp" ? Media.volume
                                      : (Platform.systemVolume >= 0 ? Platform.systemVolume : -1)

    property bool volumeHintVisible: false
    Timer {
        id: volumeHintTimer
        interval: 900
        onTriggered: root.volumeHintVisible = false
    }

    // ── 胶囊底 ───────────────────────────────────────────
    Rectangle {
        id: capsule
        anchors.fill: parent
        radius: width / 2
        color: Tokens.surfaceAlt
        gradient: capsuleGlass
        border.width: 1
        // 描边也用主色，未填充时也能分辨当前形态
        border.color: Qt.rgba(root.modeColor.r, root.modeColor.g, root.modeColor.b, 0.55)

        Gradient {
            id: capsuleGlass
            orientation: root.horizontal ? Gradient.Horizontal : Gradient.Vertical
            GradientStop { position: 0.0; color: Qt.lighter(Tokens.surfaceAlt, 1.3) }
            GradientStop { position: 1.0; color: Tokens.surfaceAlt }
        }

        // 底部贴近硬影（双层投影的近似；左右内缩 + 底边下探，避免贴边暗轮廓）
        Rectangle {
            anchors.fill: parent
            anchors.bottomMargin: -Tokens.dp(6)
            anchors.leftMargin: Tokens.dp(3)
            anchors.rightMargin: Tokens.dp(3)
            radius: parent.radius
            color: Tokens.shadowHard
            z: -1
        }

        // 顶部发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1.5
            anchors.horizontalCenter: parent.horizontalCenter
            width: parent.width * 0.55
            height: 1
            radius: 1
            color: Tokens.hairline
        }
    }

    // ── 进度形态：只有颜色填充 ───────────────────────────
    Rectangle {
        id: fill
        visible: root.progressMode
        x: 0
        y: root.horizontal ? 0 : parent.height - height
        width: root.horizontal ? parent.width * Math.max(0, Math.min(1, root.value)) : parent.width
        height: root.horizontal ? parent.height : parent.height * Math.max(0, Math.min(1, root.value))
        radius: Math.min(width, height) / 2
        color: root.modeColor
        gradient: fillGrad
        Behavior on width { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }
        Behavior on color { ColorAnimation { duration: Tokens.durationBase } }

        // 音量：极光青→长春花蓝渐变；其余形态：主色上亮下暗
        Gradient {
            id: fillGrad
            orientation: root.horizontal ? Gradient.Horizontal : Gradient.Vertical
            GradientStop { position: 0.0; color: Qt.lighter(root.modeColor, 1.25) }
            GradientStop { position: 1.0; color: root.mode === "volume" ? Tokens.accent2 : Qt.darker(root.modeColor, 1.12) }
        }

        // 主色辉光：填充外溢一圈柔光
        Rectangle {
            anchors.fill: parent
            anchors.margins: -2
            radius: parent.radius + 2
            color: Tokens.glow
            z: -1
        }

        // 液面发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1
            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.max(0, parent.width - parent.radius)
            height: 1
            radius: 1
            color: Tokens.hairline
        }
    }

    // 百分比（竖向贴底；横向居中，音量未知时显示"—"）
    Text {
        visible: root.progressMode
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: root.horizontal ? parent.verticalCenter : undefined
        anchors.bottom: root.horizontal ? undefined : parent.bottom
        anchors.bottomMargin: root.horizontal ? 0 : Tokens.dp(14)
        text: root.volumeUnknown ? "—"
                                 : Math.round(Math.max(0, Math.min(1, root.value)) * 100)
        color: (root.value > 0.12) ? "#FFFFFF" : Tokens.textPrimary
        font.family: Tokens.fontDisplay
        font.pixelSize: Tokens.dp(15)
        font.bold: true
        font.letterSpacing: Tokens.dp(0.5)
    }

    // 空闲态：点一下切换静音（真实操作）
    MouseArea {
        anchors.fill: parent
        enabled: root.mode === "volume"
        onClicked: Platform.volumeToggleMute()
    }

    // ── 媒体形态：上圆 / 中圆 / 下圆（横置时变成左圆 / 中圆 / 右圆）─────
    CapsuleCircle {
        id: prevCircle
        visible: root.mode === "mediaApp"
        anchors.verticalCenter: root.horizontal ? parent.verticalCenter : undefined
        anchors.horizontalCenter: root.horizontal ? undefined : parent.horizontalCenter
        anchors.left: root.horizontal ? parent.left : undefined
        anchors.leftMargin: Tokens.dp(8)
        anchors.top: root.horizontal ? undefined : parent.top
        anchors.topMargin: Tokens.dp(8)
        diameter: Tokens.dp(40)
        icon: "previous"
        tint: root.modeColor
        enabled: Media.hasPlaylist
        onTriggered: Media.previous()
    }

    CapsuleCircle {
        id: nextCircle
        visible: root.mode === "mediaApp"
        anchors.verticalCenter: root.horizontal ? parent.verticalCenter : undefined
        anchors.horizontalCenter: root.horizontal ? undefined : parent.horizontalCenter
        anchors.right: root.horizontal ? parent.right : undefined
        anchors.rightMargin: Tokens.dp(8)
        anchors.bottom: root.horizontal ? undefined : parent.bottom
        anchors.bottomMargin: Tokens.dp(8)
        diameter: Tokens.dp(40)
        icon: "next"
        tint: root.modeColor
        enabled: Media.hasPlaylist
        onTriggered: Media.next()
    }

    // 中间的圆：播放 / 暂停；上下拖动 = 调音量
    CapsuleCircle {
        id: playCircle
        visible: root.mediaMode
        anchors.centerIn: parent
        diameter: Tokens.dp(48)
        icon: root.playing ? "pause" : "play"
        tint: root.modeColor
        filled: true
        onTriggered: root.mode === "mediaApp" ? Media.toggle()
                                              : Platform.mediaCommand("playpause")
        onDragged: (dy, dx) => {
            var step = root.horizontal ? dx / Tokens.dp(220) : -dy / Tokens.dp(220)
            if (root.mode === "mediaApp")
                Media.volumeStep(step)
            else
                Platform.volumeStep(step > 0 ? 5 : -5)
            root.volumeHintVisible = true
            volumeHintTimer.restart()
        }
    }

    // 拖动音量时的百分比提示
    Rectangle {
        visible: root.volumeHintVisible
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.verticalCenter: parent.verticalCenter
        anchors.verticalCenterOffset: -Tokens.dp(56)
        width: Tokens.dp(52)
        height: Tokens.dp(30)
        radius: height / 2
        color: Tokens.surface
        border.width: 1
        border.color: root.modeColor
        z: 5
        opacity: root.volumeHintVisible ? 1 : 0
        Behavior on opacity { NumberAnimation { duration: Tokens.durationFast } }

        // 顶部发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1
            anchors.horizontalCenter: parent.horizontalCenter
            width: parent.width * 0.6
            height: 1
            radius: 1
            color: Tokens.hairline
        }

        Text {
            anchors.centerIn: parent
            text: root.dragVolume >= 0 ? Math.round(root.dragVolume * 100) + "%" : "—"
            color: Tokens.textPrimary
            font.family: Tokens.fontDisplay
            font.pixelSize: Tokens.dp(13)
            font.bold: true
        }
    }

    // ── 胶囊里的圆形按钮 ─────────────────────────────────
    component CapsuleCircle: Rectangle {
        id: circle

        property string icon: "play"
        property color tint: Tokens.accent
        property bool filled: false
        property int diameter: Tokens.dp(40)
        // 直接用 Item 自带的 enabled（不要再声明一遍，会重名）

        signal triggered()
        signal dragged(real dy, real dx)

        width: diameter
        height: diameter
        radius: diameter / 2
        color: circle.filled ? circle.tint : Tokens.surface
        gradient: circle.filled ? circleGrad : null
        border.width: circle.filled ? 0 : 1
        border.color: Qt.rgba(circle.tint.r, circle.tint.g, circle.tint.b, 0.7)
        opacity: circle.enabled ? 1.0 : 0.35
        scale: press.pressed ? 0.94 : 1.0
        Behavior on scale { NumberAnimation { duration: Tokens.durationFast } }

        Gradient {
            id: circleGrad
            GradientStop { position: 0.0; color: Qt.lighter(circle.tint, 1.22) }
            GradientStop { position: 1.0; color: Qt.darker(circle.tint, 1.14) }
        }

        // 实心圆外溢主色辉光
        Rectangle {
            visible: circle.filled && circle.enabled
            anchors.fill: parent
            anchors.margins: -2
            radius: parent.radius + 2
            color: Tokens.glow
            z: -1
        }

        // 顶部发丝高光
        Rectangle {
            anchors.top: parent.top
            anchors.topMargin: 1.5
            anchors.horizontalCenter: parent.horizontalCenter
            width: parent.width * 0.55
            height: 1
            radius: 1
            color: Tokens.hairline
        }

        Icon {
            anchors.centerIn: parent
            name: circle.icon
            size: Math.round(circle.diameter * 0.45)
            color: circle.filled ? "#FFFFFF" : circle.tint
        }

        MouseArea {
            id: press
            anchors.fill: parent
            property real lastX: 0
            property real lastY: 0
            property bool dragging: false

            onPressed: (mouse) => {
                lastX = mouse.x
                lastY = mouse.y
                dragging = false
            }
            onPositionChanged: (mouse) => {
                var dy = mouse.y - lastY
                var dx = mouse.x - lastX
                var delta = root.horizontal ? dx : dy
                if (Math.abs(delta) >= 3) {
                    dragging = true
                    circle.dragged(dy, dx)
                    lastX = mouse.x
                    lastY = mouse.y
                }
            }
            onClicked: {
                if (!dragging && circle.enabled)
                    circle.triggered()
                dragging = false
            }
        }
    }
}
