import QtQuick
import ZUI

/*!
    Sparkline —— 迷你折线图（控制中心网络卡片的流量缩略）

    · values：采样点数组（每秒一个，由 Platform 维护）
    · 纵轴按当前数组的峰值自适应，不同带宽下曲线都不会贴底
*/
Item {
    id: root

    property var values: []
    property color lineColor: Tokens.accent
    property real lineWidth: 2.0
    property int capacity: 40

    Canvas {
        id: canvas
        anchors.fill: parent

        // 绑定到外部数组：Platform 每秒会换一个新数组，触发重绘
        property var data: root.values

        onDataChanged: requestPaint()
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        onPaint: {
            var ctx = getContext("2d")
            ctx.clearRect(0, 0, width, height)

            var vals = data
            if (!vals || vals.length < 2)
                return

            var peak = 0
            for (var i = 0; i < vals.length; ++i)
                if (vals[i] > peak)
                    peak = vals[i]
            if (peak <= 0)
                peak = 1
            peak *= 1.2

            var stepX = width / Math.max(1, root.capacity - 1)
            var startX = width - (vals.length - 1) * stepX
            var padY = 2

            // 基线
            ctx.beginPath()
            ctx.moveTo(0, height - padY)
            ctx.lineTo(width, height - padY)
            ctx.strokeStyle = Qt.rgba(root.lineColor.r, root.lineColor.g,
                                      root.lineColor.b, 0.12)
            ctx.lineWidth = 1
            ctx.stroke()

            // 折线
            ctx.beginPath()
            var lastX = startX
            for (var j = 0; j < vals.length; ++j) {
                var x = startX + j * stepX
                var y = height - padY - Math.min(1, vals[j] / peak) * (height - padY * 2)
                if (j === 0)
                    ctx.moveTo(x, y)
                else
                    ctx.lineTo(x, y)
                lastX = x
            }
            ctx.lineJoin = "round"
            ctx.lineCap = "round"

            // 辉光衬底：宽而淡的同色线
            ctx.strokeStyle = Qt.rgba(root.lineColor.r, root.lineColor.g,
                                      root.lineColor.b, 0.22)
            ctx.lineWidth = root.lineWidth * 3
            ctx.stroke()

            // 主线
            ctx.strokeStyle = root.lineColor
            ctx.lineWidth = root.lineWidth
            ctx.stroke()

            // 面积渐变填充：沿折线闭合到底边，从线下淡色渐隐到透明
            ctx.lineTo(lastX, height - padY)
            ctx.lineTo(startX, height - padY)
            ctx.closePath()
            var areaGrad = ctx.createLinearGradient(0, 0, 0, height)
            areaGrad.addColorStop(0, Qt.rgba(root.lineColor.r, root.lineColor.g,
                                             root.lineColor.b, 0.30))
            areaGrad.addColorStop(1, Qt.rgba(root.lineColor.r, root.lineColor.g,
                                             root.lineColor.b, 0.0))
            ctx.fillStyle = areaGrad
            ctx.fill()
        }
    }
}
