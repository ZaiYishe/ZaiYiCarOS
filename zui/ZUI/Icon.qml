import QtQuick
import QtQuick.Shapes
import ZUI

/*!
    Icon —— 图标（Heroicons 库 + 内置矢量 + 图库 SVG/PNG）

    按下面顺序解析，命中即用：

      1) source 直接给路径/URL（优先级最高），保留自身配色；
      2) Heroicons 库：Icons.heroicons 里的名字（或旧内置短名经 heroAlias 映射），
         从 zui/ZUI/assets/icons/heroicons/{outline,solid}/ 取官方 SVG 原样绘制，
         已烘焙白色适配深色 UI（color 不生效；solid: true 切换实底变体）。
      3) 内置矢量：Heroicons 没有的旧内置名（bluetooth usb keyboard
         thermometer memory media volumeUp volumeDown），用 QtQuick.Shapes
         手绘，跟随 color。
      4) 图库：其余名字从 zui/ZUI/assets/icons/ 按名取 .svg（缺则回退 .png）。
         丢文件即用，无需登记；保留自身配色，不受 color 影响。

        Icon { name: "cog-6-tooth"; size: 20 }                             // Heroicons
        Icon { name: "gear"; size: 20 }          // 旧短名 → 自动映射 cog-6-tooth
        Icon { name: "check"; solid: true }      // Heroicons 实底变体
        Icon { name: "car"; size: 28 }           // 图库
        Icon { source: "/tmp/ic.png"; size: 32 }

    内置名（Heroicons 缺名时的兜底，清单以 builtinNames 为准）：
        gear sun moon globe chevron close check home info usb back
        cpu memory thermometer store refresh trash search keyboard
        play pause next previous music video media volume volumeUp volumeDown
        folder file bluetooth

    注意：ShapePath 不是 Item，没有 visible，所以每个内置图标用一个 Shape 来开关。
*/
Item {
    id: root

    property string name: "gear"
    property string source: ""              // 直接给图片路径（优先于 name）
    property bool solid: false              // Heroicons 实底变体
    property color color: Tokens.textPrimary
    property int size: 20
    property real strokeWidth: 1.8
    property string pack: ""            // Pack 容器里的排布参数（见 Pack.qml）
    property string place: ""           // Place 容器里的坐标（见 Place.qml）

    readonly property var builtinNames: [
        "gear", "sun", "moon", "globe", "chevron", "close", "check", "home", "info", "usb", "back",
        "cpu", "memory", "thermometer", "store", "refresh", "trash", "search", "keyboard",
        "play", "pause", "next", "previous", "music", "video", "media", "volume", "volumeUp", "volumeDown",
        "folder", "file", "bluetooth"
    ]
    // Heroicons 库命中名（旧短名已经 Icons.heroAlias 自动映射）
    readonly property string heroName: source === "" && name !== "" ? Icons.heroFor(name) : ""
    readonly property bool useHero: heroName !== ""
    readonly property bool builtin: builtinNames.indexOf(name) >= 0 && !useHero
    // 用图库/外部文件来画（给了 source，或 name 不属于 Heroicons/内置）
    readonly property bool useGallery: source !== "" || (name !== "" && !useHero && !builtin)

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size

    readonly property real s: size / 24.0        // 以 24×24 为设计基准
    readonly property real sw: strokeWidth * s

    // ── Heroicons 库（官方 SVG 原样，已烘焙白色适配深色 UI）──
    Picture {
        anchors.fill: parent
        visible: root.useHero
        fillMode: Image.PreserveAspectFit
        source: root.useHero ? Icons.hero(root.name, root.solid) : ""
    }

    // ── 图库 / 外部文件（保留自身配色）────────────────────
    Picture {
        anchors.fill: parent
        visible: root.useGallery
        source: root.source
        name: (root.source === "" && root.useGallery) ? root.name : ""
        fillMode: Image.PreserveAspectFit
    }

    // ── 内置矢量图形 ──────────────────────────────────────
    Item {
        id: builtinLayer
        anchors.fill: parent
        visible: root.builtin && root.source === ""

    // ── 齿轮 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "gear"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            PathAngleArc {
                centerX: 12 * root.s; centerY: 12 * root.s
                radiusX: 3.6 * root.s; radiusY: 3.6 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            PathAngleArc {
                centerX: 12 * root.s; centerY: 12 * root.s
                radiusX: 7.4 * root.s; radiusY: 7.4 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
    }

    // ── 太阳（圆 + 光芒）──────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "sun"
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            PathAngleArc {
                centerX: 12 * root.s; centerY: 12 * root.s
                radiusX: 4.2 * root.s; radiusY: 4.2 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
    }
    Repeater {
        model: 8
        delegate: Shape {
            anchors.fill: parent
            antialiasing: true
            visible: root.name === "sun"
            ShapePath {
                strokeColor: root.color
                strokeWidth: root.sw
                fillColor: "transparent"
                capStyle: ShapePath.RoundCap
                startX: 12 * root.s + 7.4 * root.s * Math.cos(index * Math.PI / 4)
                startY: 12 * root.s + 7.4 * root.s * Math.sin(index * Math.PI / 4)
                PathLine {
                    x: 12 * root.s + 10.4 * root.s * Math.cos(index * Math.PI / 4)
                    y: 12 * root.s + 10.4 * root.s * Math.sin(index * Math.PI / 4)
                }
            }
        }
    }

    // ── 月亮 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "moon"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathAngleArc {
                centerX: 12 * root.s; centerY: 12 * root.s
                radiusX: 8 * root.s; radiusY: 8 * root.s
                startAngle: 55; sweepAngle: 300
            }
        }
    }

    // ── 地球（语言）───────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "globe"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            PathAngleArc {
                centerX: 12 * root.s; centerY: 12 * root.s
                radiusX: 8.5 * root.s; radiusY: 8.5 * root.s
                startAngle: 0; sweepAngle: 360
            }
            PathMove { x: 3.5 * root.s; y: 12 * root.s }
            PathLine { x: 20.5 * root.s; y: 12 * root.s }
            PathMove { x: 12 * root.s; y: 3.5 * root.s }
            PathArc {
                x: 12 * root.s; y: 20.5 * root.s
                radiusX: 5 * root.s; radiusY: 8.5 * root.s
                direction: PathArc.Clockwise
            }
        }
    }

    // ── 右箭头 ────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "chevron"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: 9.5 * root.s; startY: 5 * root.s
            PathLine { x: 16 * root.s; y: 12 * root.s }
            PathLine { x: 9.5 * root.s; y: 19 * root.s }
        }
    }

    // ── 返回箭头 ──────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "back"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: 17 * root.s; startY: 12 * root.s
            PathLine { x: 7 * root.s; y: 12 * root.s }
            PathMove { x: 12 * root.s; y: 6.5 * root.s }
            PathLine { x: 6.5 * root.s; y: 12 * root.s }
            PathLine { x: 12 * root.s; y: 17.5 * root.s }
        }
    }

    // ── 关闭 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "close"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 6.5 * root.s; startY: 6.5 * root.s
            PathLine { x: 17.5 * root.s; y: 17.5 * root.s }
            PathMove { x: 17.5 * root.s; y: 6.5 * root.s }
            PathLine { x: 6.5 * root.s; y: 17.5 * root.s }
        }
    }

    // ── 对勾 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "check"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: 5 * root.s; startY: 12.5 * root.s
            PathLine { x: 10 * root.s; y: 17.5 * root.s }
            PathLine { x: 19 * root.s; y: 6.5 * root.s }
        }
    }

    // ── 主页 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "home"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            startX: 3.5 * root.s; startY: 11 * root.s
            PathLine { x: 12 * root.s; y: 3.5 * root.s }
            PathLine { x: 20.5 * root.s; y: 11 * root.s }
            PathMove { x: 5.8 * root.s; y: 10.6 * root.s }
            PathLine { x: 5.8 * root.s; y: 20 * root.s }
            PathLine { x: 18.2 * root.s; y: 20 * root.s }
            PathLine { x: 18.2 * root.s; y: 10.6 * root.s }
        }
    }

    // ── 信息 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "info"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            PathAngleArc {
                centerX: 12 * root.s; centerY: 12 * root.s
                radiusX: 8.5 * root.s; radiusY: 8.5 * root.s
                startAngle: 0; sweepAngle: 360
            }
            PathMove { x: 12 * root.s; y: 11 * root.s }
            PathLine { x: 12 * root.s; y: 16.8 * root.s }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            PathAngleArc {
                centerX: 12 * root.s; centerY: 7.6 * root.s
                radiusX: 1.1 * root.s; radiusY: 1.1 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
    }

    // ── U 盘 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "usb"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 12 * root.s; startY: 20 * root.s
            PathLine { x: 12 * root.s; y: 5 * root.s }
            PathMove { x: 12 * root.s; y: 3.6 * root.s }
            PathLine { x: 9 * root.s; y: 6.6 * root.s }
            PathMove { x: 12 * root.s; y: 3.6 * root.s }
            PathLine { x: 15 * root.s; y: 6.6 * root.s }
            PathMove { x: 12 * root.s; y: 12 * root.s }
            PathLine { x: 7.5 * root.s; y: 15 * root.s }
            PathMove { x: 12 * root.s; y: 16.5 * root.s }
            PathLine { x: 16.5 * root.s; y: 19 * root.s }
        }
    }

    // ── CPU ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "cpu"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            startX: 6 * root.s; startY: 6 * root.s
            PathLine { x: 18 * root.s; y: 6 * root.s }
            PathLine { x: 18 * root.s; y: 18 * root.s }
            PathLine { x: 6 * root.s; y: 18 * root.s }
            PathLine { x: 6 * root.s; y: 6 * root.s }
            PathMove { x: 9.5 * root.s; y: 9.5 * root.s }
            PathLine { x: 14.5 * root.s; y: 9.5 * root.s }
            PathLine { x: 14.5 * root.s; y: 14.5 * root.s }
            PathLine { x: 9.5 * root.s; y: 14.5 * root.s }
            PathLine { x: 9.5 * root.s; y: 9.5 * root.s }
        }
    }

    // ── 内存 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "memory"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            startX: 3.5 * root.s; startY: 7 * root.s
            PathLine { x: 20.5 * root.s; y: 7 * root.s }
            PathLine { x: 20.5 * root.s; y: 17 * root.s }
            PathLine { x: 3.5 * root.s; y: 17 * root.s }
            PathLine { x: 3.5 * root.s; y: 7 * root.s }
            PathMove { x: 8 * root.s; y: 10.5 * root.s }
            PathLine { x: 8 * root.s; y: 13.5 * root.s }
            PathMove { x: 12 * root.s; y: 10.5 * root.s }
            PathLine { x: 12 * root.s; y: 13.5 * root.s }
            PathMove { x: 16 * root.s; y: 10.5 * root.s }
            PathLine { x: 16 * root.s; y: 13.5 * root.s }
        }
    }

    // ── 温度计 ────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "thermometer"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 12 * root.s; startY: 4.5 * root.s
            PathLine { x: 12 * root.s; y: 14 * root.s }
        }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            PathAngleArc {
                centerX: 12 * root.s; centerY: 17 * root.s
                radiusX: 3 * root.s; radiusY: 3 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
    }

    // ── 商店（购物袋）─────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "store"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            startX: 4.5 * root.s; startY: 8 * root.s
            PathLine { x: 19.5 * root.s; y: 8 * root.s }
            PathLine { x: 18.5 * root.s; y: 20 * root.s }
            PathLine { x: 5.5 * root.s; y: 20 * root.s }
            PathLine { x: 4.5 * root.s; y: 8 * root.s }
        }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathAngleArc {
                centerX: 12 * root.s; centerY: 8.2 * root.s
                radiusX: 3.4 * root.s; radiusY: 3.4 * root.s
                startAngle: 180; sweepAngle: 180
            }
        }
    }

    // ── 文件夹 ────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "folder"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            startX: 3 * root.s; startY: 19.5 * root.s
            PathLine { x: 3 * root.s; y: 7 * root.s }
            PathLine { x: 9 * root.s; y: 7 * root.s }
            PathLine { x: 10.8 * root.s; y: 9 * root.s }
            PathLine { x: 21 * root.s; y: 9 * root.s }
            PathLine { x: 21 * root.s; y: 19.5 * root.s }
            PathLine { x: 3 * root.s; y: 19.5 * root.s }
        }
    }

    // ── 文件（折角页）─────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "file"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            startX: 6 * root.s; startY: 21 * root.s
            PathLine { x: 6 * root.s; y: 3 * root.s }
            PathLine { x: 14 * root.s; y: 3 * root.s }
            PathLine { x: 18 * root.s; y: 7 * root.s }
            PathLine { x: 18 * root.s; y: 21 * root.s }
            PathLine { x: 6 * root.s; y: 21 * root.s }
        }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            startX: 14 * root.s; startY: 3 * root.s
            PathLine { x: 14 * root.s; y: 7 * root.s }
            PathLine { x: 18 * root.s; y: 7 * root.s }
        }
    }

    // ── 刷新 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "refresh"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            PathAngleArc {
                centerX: 12 * root.s; centerY: 12 * root.s
                radiusX: 7.5 * root.s; radiusY: 7.5 * root.s
                startAngle: 60; sweepAngle: 280
            }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 16.5 * root.s; startY: 3.2 * root.s
            PathLine { x: 20.8 * root.s; y: 6.4 * root.s }
            PathLine { x: 15.8 * root.s; y: 8.6 * root.s }
            PathLine { x: 16.5 * root.s; y: 3.2 * root.s }
        }
    }

    // ── 删除 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "trash"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            startX: 5.5 * root.s; startY: 7 * root.s
            PathLine { x: 18.5 * root.s; y: 7 * root.s }
            PathMove { x: 7 * root.s; y: 7 * root.s }
            PathLine { x: 8 * root.s; y: 20 * root.s }
            PathLine { x: 16 * root.s; y: 20 * root.s }
            PathLine { x: 17 * root.s; y: 7 * root.s }
            PathMove { x: 10 * root.s; y: 4.5 * root.s }
            PathLine { x: 14 * root.s; y: 4.5 * root.s }
        }
    }

    // ── 播放（实心三角）───────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "play"
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            joinStyle: ShapePath.RoundJoin
            startX: 8 * root.s; startY: 5 * root.s
            PathLine { x: 19 * root.s; y: 12 * root.s }
            PathLine { x: 8 * root.s; y: 19 * root.s }
            PathLine { x: 8 * root.s; y: 5 * root.s }
        }
    }

    // ── 暂停（两条实心竖条）──────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "pause"
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 8 * root.s; startY: 5 * root.s
            PathLine { x: 10.6 * root.s; y: 5 * root.s }
            PathLine { x: 10.6 * root.s; y: 19 * root.s }
            PathLine { x: 8 * root.s; y: 19 * root.s }
            PathLine { x: 8 * root.s; y: 5 * root.s }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 13.4 * root.s; startY: 5 * root.s
            PathLine { x: 16 * root.s; y: 5 * root.s }
            PathLine { x: 16 * root.s; y: 19 * root.s }
            PathLine { x: 13.4 * root.s; y: 19 * root.s }
            PathLine { x: 13.4 * root.s; y: 5 * root.s }
        }
    }

    // ── 下一首 ────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "next"
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 6.5 * root.s; startY: 6 * root.s
            PathLine { x: 15.5 * root.s; y: 12 * root.s }
            PathLine { x: 6.5 * root.s; y: 18 * root.s }
            PathLine { x: 6.5 * root.s; y: 6 * root.s }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 16.8 * root.s; startY: 6 * root.s
            PathLine { x: 18.6 * root.s; y: 6 * root.s }
            PathLine { x: 18.6 * root.s; y: 18 * root.s }
            PathLine { x: 16.8 * root.s; y: 18 * root.s }
            PathLine { x: 16.8 * root.s; y: 6 * root.s }
        }
    }

    // ── 上一首 ────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "previous"
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 17.5 * root.s; startY: 6 * root.s
            PathLine { x: 8.5 * root.s; y: 12 * root.s }
            PathLine { x: 17.5 * root.s; y: 18 * root.s }
            PathLine { x: 17.5 * root.s; y: 6 * root.s }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 5.4 * root.s; startY: 6 * root.s
            PathLine { x: 7.2 * root.s; y: 6 * root.s }
            PathLine { x: 7.2 * root.s; y: 18 * root.s }
            PathLine { x: 5.4 * root.s; y: 18 * root.s }
            PathLine { x: 5.4 * root.s; y: 6 * root.s }
        }
    }

    // ── 音符（音频）───────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "music"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 13.4 * root.s; startY: 17 * root.s
            PathLine { x: 13.4 * root.s; y: 6.5 * root.s }
            PathLine { x: 19.4 * root.s; y: 5 * root.s }
            PathLine { x: 19.4 * root.s; y: 15.5 * root.s }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            PathAngleArc {
                centerX: 11 * root.s; centerY: 17.2 * root.s
                radiusX: 2.4 * root.s; radiusY: 2.4 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            PathAngleArc {
                centerX: 17 * root.s; centerY: 15.7 * root.s
                radiusX: 2.4 * root.s; radiusY: 2.4 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
    }

    // ── 胶片（视频）───────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "video"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            startX: 3.5 * root.s; startY: 6 * root.s
            PathLine { x: 20.5 * root.s; y: 6 * root.s }
            PathLine { x: 20.5 * root.s; y: 18 * root.s }
            PathLine { x: 3.5 * root.s; y: 18 * root.s }
            PathLine { x: 3.5 * root.s; y: 6 * root.s }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 10 * root.s; startY: 9.4 * root.s
            PathLine { x: 15.6 * root.s; y: 12 * root.s }
            PathLine { x: 10 * root.s; y: 14.6 * root.s }
            PathLine { x: 10 * root.s; y: 9.4 * root.s }
        }
    }

    // ── 媒体（圆角方块 + 播放三角，作 App 图标）────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "media"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            startX: 5 * root.s; startY: 4 * root.s
            PathLine { x: 19 * root.s; y: 4 * root.s }
            PathLine { x: 20 * root.s; y: 6 * root.s }
            PathLine { x: 20 * root.s; y: 19 * root.s }
            PathLine { x: 18 * root.s; y: 20 * root.s }
            PathLine { x: 6 * root.s; y: 20 * root.s }
            PathLine { x: 4 * root.s; y: 18 * root.s }
            PathLine { x: 4 * root.s; y: 6 * root.s }
            PathLine { x: 5 * root.s; y: 4 * root.s }
        }
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 10 * root.s; startY: 8.5 * root.s
            PathLine { x: 16 * root.s; y: 12 * root.s }
            PathLine { x: 10 * root.s; y: 15.5 * root.s }
            PathLine { x: 10 * root.s; y: 8.5 * root.s }
        }
    }

    // ── 喇叭 / 音量 ───────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "volume" || root.name === "volumeUp"
                                     || root.name === "volumeDown"
        ShapePath {
            strokeColor: "transparent"
            fillColor: root.color
            startX: 4 * root.s; startY: 9.5 * root.s
            PathLine { x: 7.5 * root.s; y: 9.5 * root.s }
            PathLine { x: 11 * root.s; y: 5.5 * root.s }
            PathLine { x: 11 * root.s; y: 18.5 * root.s }
            PathLine { x: 7.5 * root.s; y: 14.5 * root.s }
            PathLine { x: 4 * root.s; y: 14.5 * root.s }
            PathLine { x: 4 * root.s; y: 9.5 * root.s }
        }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 14 * root.s; startY: 9 * root.s
            PathLine { x: 16.4 * root.s; y: 12 * root.s }
            PathLine { x: 14 * root.s; y: 15 * root.s }
        }
    }
    // 加号 / 减号（音量增、音量减）
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "volumeUp" || root.name === "volumeDown"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 14.5 * root.s; startY: 12 * root.s
            PathLine { x: 20 * root.s; y: 12 * root.s }
        }
    }
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "volumeUp"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 17.25 * root.s; startY: 9.25 * root.s
            PathLine { x: 17.25 * root.s; y: 14.75 * root.s }
        }
    }

    // ── 键盘 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "keyboard"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            joinStyle: ShapePath.RoundJoin
            startX: 3 * root.s; startY: 7 * root.s
            PathLine { x: 21 * root.s; y: 7 * root.s }
            PathLine { x: 21 * root.s; y: 17 * root.s }
            PathLine { x: 3 * root.s; y: 17 * root.s }
            PathLine { x: 3 * root.s; y: 7 * root.s }
        }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 6.5 * root.s; startY: 10 * root.s
            PathLine { x: 8.5 * root.s; y: 10 * root.s }
            PathMove { x: 11.5 * root.s; y: 10 * root.s }
            PathLine { x: 13.5 * root.s; y: 10 * root.s }
            PathMove { x: 16.5 * root.s; y: 10 * root.s }
            PathLine { x: 18.5 * root.s; y: 10 * root.s }
            PathMove { x: 6.5 * root.s; y: 14 * root.s }
            PathLine { x: 17.5 * root.s; y: 14 * root.s }
        }
    }

    // ── 搜索 ──────────────────────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "search"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            PathAngleArc {
                centerX: 10.5 * root.s; centerY: 10.5 * root.s
                radiusX: 6 * root.s; radiusY: 6 * root.s
                startAngle: 0; sweepAngle: 360
            }
        }
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            startX: 15 * root.s; startY: 15 * root.s
            PathLine { x: 20 * root.s; y: 20 * root.s }
        }
    }

    // ── 蓝牙（竖线 + 两个折角）────────────────────────────
    Shape {
        anchors.fill: parent
        antialiasing: true
        visible: root.name === "bluetooth"
        ShapePath {
            strokeColor: root.color
            strokeWidth: root.sw
            fillColor: "transparent"
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            startX: 12 * root.s; startY: 2.5 * root.s
            PathLine { x: 12 * root.s; y: 21.5 * root.s }
            PathMove { x: 7 * root.s; y: 7 * root.s }
            PathLine { x: 17 * root.s; y: 17 * root.s }
            PathLine { x: 12 * root.s; y: 21.5 * root.s }
            PathMove { x: 17 * root.s; y: 7 * root.s }
            PathLine { x: 7 * root.s; y: 17 * root.s }
        }
    }
    }
}
