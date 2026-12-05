import QtQuick
import ZUI
import ZCarPlay.Core

/*!
    BackgroundLayer —— 第 1 层：壁纸

    · 渐变预设：颜色由 Settings 的壁纸预设提供
    · 自定义图片：Settings.wallpaperImage（来自文件管理器）铺满裁切；
      解码失败时如实回退渐变，不留黑屏
    · 氛围光：两团极光青 / 长春花蓝的径向光晕（Canvas 一次绘制），
      外层只做 opacity / scale 动画，GPU 合成、不逐帧重绘，成本极低
*/
Item {
    id: root

    Rectangle {
        anchors.fill: parent
        visible: Settings.wallpaperImage === ""
        gradient: Gradient {
            GradientStop { position: 0.0; color: Settings.wallpaperTop }
            GradientStop { position: 1.0; color: Settings.wallpaperBottom }
        }
    }

    Image {
        anchors.fill: parent
        visible: Settings.wallpaperImage !== ""
        source: Settings.wallpaperImage !== "" ? "file://" + Settings.wallpaperImage : ""
        fillMode: Image.PreserveAspectCrop
        cache: false
        onStatusChanged: {
            // 图片坏了 / 被删：清掉设置，回退渐变
            if (status === Image.Error)
                Settings.setWallpaperFile("")
        }
    }

    // ── 氛围光团（仅渐变壁纸时出现，避免干扰自定义图）────
    Item {
        anchors.fill: parent
        visible: Settings.wallpaperImage === ""

        // 左上：极光青
        Item {
            id: blobA
            x: parent.width * 0.08
            y: parent.height * 0.06
            width: Math.min(parent.width, parent.height) * 0.9
            height: width
            opacity: 0.5

            Canvas {
                anchors.fill: parent
                property bool darkMode: Tokens.dark
                property color baseColor: Tokens.accent
                onDarkModeChanged: requestPaint()
                onBaseColorChanged: requestPaint()

                // #AARRGGBB（Qt 颜色字符串，Canvas 也认）
                function tone(c, a) {
                    function h(v) {
                        var s = Math.round(Math.max(0, Math.min(255, v))).toString(16)
                        return s.length < 2 ? "0" + s : s
                    }
                    return "#" + h(a * 255) + h(c.r * 255) + h(c.g * 255) + h(c.b * 255)
                }

                onPaint: {
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)
                    var g = ctx.createRadialGradient(width / 2, height / 2, 0,
                                                    width / 2, height / 2, width / 2)
                    g.addColorStop(0.0, tone(baseColor, darkMode ? 0.18 : 0.12))
                    g.addColorStop(0.5, tone(baseColor, darkMode ? 0.08 : 0.06))
                    g.addColorStop(1.0, "#00000000")
                    ctx.fillStyle = g
                    ctx.fillRect(0, 0, width, height)
                }
            }

            SequentialAnimation on opacity {
                loops: Animation.Infinite
                NumberAnimation { to: 0.5; duration: Tokens.durationSlow * 8; easing.type: Easing.InOutSine }
                NumberAnimation { to: 0.78; duration: Tokens.durationSlow * 8; easing.type: Easing.InOutSine }
            }
        }

        // 右下：长春花蓝
        Item {
            id: blobB
            x: parent.width * 0.52
            y: parent.height * 0.42
            width: Math.min(parent.width, parent.height) * 1.05
            height: width
            opacity: 0.4

            Canvas {
                anchors.fill: parent
                property bool darkMode: Tokens.dark
                property color baseColor: Tokens.accent2
                onDarkModeChanged: requestPaint()
                onBaseColorChanged: requestPaint()

                function tone(c, a) {
                    function h(v) {
                        var s = Math.round(Math.max(0, Math.min(255, v))).toString(16)
                        return s.length < 2 ? "0" + s : s
                    }
                    return "#" + h(a * 255) + h(c.r * 255) + h(c.g * 255) + h(c.b * 255)
                }

                onPaint: {
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)
                    var g = ctx.createRadialGradient(width / 2, height / 2, 0,
                                                    width / 2, height / 2, width / 2)
                    g.addColorStop(0.0, tone(baseColor, darkMode ? 0.16 : 0.10))
                    g.addColorStop(0.5, tone(baseColor, darkMode ? 0.07 : 0.05))
                    g.addColorStop(1.0, "#00000000")
                    ctx.fillStyle = g
                    ctx.fillRect(0, 0, width, height)
                }
            }

            SequentialAnimation on opacity {
                running: blobB.visible
                loops: Animation.Infinite
                NumberAnimation { to: 0.62; duration: Tokens.durationSlow * 10; easing.type: Easing.InOutSine }
                NumberAnimation { to: 0.34; duration: Tokens.durationSlow * 10; easing.type: Easing.InOutSine }
            }
        }
    }
}
