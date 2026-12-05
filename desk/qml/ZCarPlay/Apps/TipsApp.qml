import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    TipsApp —— 内置「提示」应用（系统使用指南）

    对标 Windows「开始使用 / Get Started」与 macOS「提示」：
    分章引导卡片，讲清楚桌面怎么用。首次开机（OOBE 向导完成）自动弹出一次，
    之后随时可从主屏网格或「设置 → 关于」进入。

    文案量大且自成一体，中英文都内嵌在 chapters 数据里（Lang.code 取词），
    不进 Lang 全局字典 —— 改指南只动这一个文件。
*/
AppScaffold {
    id: root

    title: Lang.t("app_tips")
    showBack: root.menuMode && root.inSection
    onBack: root.inSection = false

    function t(o) { return o[Lang.code] || o.zh }

    // 导航方式："list" 列表菜单（所有章节集中一页，Apple 设置式）/ "tabs" 顶部标签栏
    readonly property bool menuMode: Settings.navStyle !== "tabs"
    // 列表菜单模式下是否已进入某一章
    property bool inSection: false
    // 菜单行图标底色（按章节顺序循环取用）
    readonly property var menuAccents: ["#0A84FF", "#34C759", "#FF9F0A", "#BF5AF2", "#30B0C7", "#FF375F"]

    // ── 章节数据（key 供 Tabs 用；cards 是每章的引导卡片）────────
    readonly property var chapters: [
        {
            key: "welcome", icon: "home",
            title: { zh: "欢迎来到 Zaiyi CarOS", en: "Welcome to Zaiyi CarOS" },
            sub: {
                zh: "桌面本身即为一套完整的系统。以下内容介绍主要功能与操作方式。",
                en: "The desktop of this unit is a complete system. The following sections cover its main features."
            },
            cards: [
                {
                    icon: "check", accent: "#34C759",
                    title: { zh: "已完成配置", en: "Setup complete" },
                    body: {
                        zh: "首次开机向导已完成语言、网络与外观配置，相关设置均可在「设置」中修改。",
                        en: "The first-boot wizard configured language, network and appearance. All of these can be changed in Settings."
                    }
                },
                {
                    icon: "media", accent: "#FF375F",
                    title: { zh: "桌面即系统", en: "The desktop is the system" },
                    body: {
                        zh: "桌面本身就是一个 Wayland 合成器：本机应用与安卓应用都作为窗口平铺在同一块内容区里，待遇完全一致。",
                        en: "The desktop is a Wayland compositor: native and Android apps appear as windows in the same content area, with identical treatment."
                    }
                },
                {
                    icon: "info", accent: "#FF9F0A",
                    title: { zh: "随时查看", en: "Available anytime" },
                    body: {
                        zh: "本指南可从主屏的「提示」图标打开，也可从「设置 → 关于 → 查看系统提示」进入。",
                        en: "This guide is available from the Tips icon on the home screen, or under Settings → About → View system tips."
                    }
                }
            ]
        },
        {
            key: "dock", icon: "home",
            title: { zh: "主屏与 Dock", en: "Home & Dock" },
            sub: {
                zh: "左侧竖条为 Dock，右侧为主屏应用网格，两者是所有功能的入口。",
                en: "The vertical bar on the left is the Dock; the grid on the right is the home screen."
            },
            cards: [
                {
                    icon: "home", accent: "#0A84FF",
                    title: { zh: "四个常驻按钮", en: "Four fixed buttons" },
                    body: {
                        zh: "从上到下：控制中心、状态长胶囊、屏幕键盘、主页。任何界面下它们都在。",
                        en: "Top to bottom: Control Center, the status capsule, the on-screen keyboard, and Home. Always available."
                    }
                },
                {
                    icon: "cpu", accent: "#8E8E93",
                    title: { zh: "状态长胶囊", en: "Status capsule" },
                    body: {
                        zh: "长胶囊实时显示系统状态：安卓启动进度、应用安装进度、正在播放的媒体与系统音量；不同状态对应不同的颜色与形态。",
                        en: "The capsule mirrors live state: Android boot progress, app installation, now-playing media, or system volume — each with its own color and shape."
                    }
                },
                {
                    icon: "store", accent: "#5E5CE6",
                    title: { zh: "应用网格自动排布", en: "Automatic grid layout" },
                    body: {
                        zh: "已安装的应用会自动出现在网格中，超出一页时自动分页，底部显示页码指示器。",
                        en: "Installed apps appear automatically, paginating as needed with a page indicator at the bottom."
                    }
                }
            ]
        },
        {
            key: "control", icon: "gear",
            title: { zh: "控制中心", en: "Control Center" },
            sub: {
                zh: "点击 Dock 最上方的按钮即可打开控制中心，常用开关集中于此处。",
                en: "Tap the top Dock button to open Control Center and its common switches."
            },
            cards: [
                {
                    icon: "sun", accent: "#FF9F0A",
                    title: { zh: "外观调节", en: "Appearance" },
                    body: {
                        zh: "深色 / 浅色切换、主题色与亮度均在此设置，修改后立即生效。",
                        en: "Dark or light mode, accent color and brightness — changes apply instantly."
                    }
                },
                {
                    icon: "volume", accent: "#0A84FF",
                    title: { zh: "音量与媒体", en: "Volume & media" },
                    body: {
                        zh: "系统音量统一管理 Linux 与安卓两端；正在播放的内容可直接切换上一曲 / 下一曲。",
                        en: "One volume controls both Linux and Android; now-playing media can be skipped right here."
                    }
                },
                {
                    icon: "globe", accent: "#34C759",
                    title: { zh: "网络状态", en: "Network status" },
                    body: {
                        zh: "显示当前连接与实时上下行速率，安卓侧网络同样由系统管理。",
                        en: "Shows the active connection with live throughput; Android traffic is covered too."
                    }
                }
            ]
        },
        {
            key: "install", icon: "usb",
            title: { zh: "安装应用", en: "Installing apps" },
            sub: {
                zh: "无需联网即可安装应用，使用 U 盘即可完成。",
                en: "Apps can be installed without a network, using only a USB drive."
            },
            cards: [
                {
                    icon: "usb", accent: "#0A84FF",
                    title: { zh: "U 盘安装", en: "Install from USB" },
                    body: {
                        zh: "将安装包放入 U 盘的 Carplay_App 文件夹后插入 U 盘，系统会自动检测并提示安装。",
                        en: "Put packages into the Carplay_App folder on a USB drive and plug it in; the system detects them and offers to install."
                    }
                },
                {
                    icon: "file", accent: "#8E8E93",
                    title: { zh: "支持的格式", en: "Supported formats" },
                    body: {
                        zh: "Linux 应用：.deb / .rpm / .AppImage / .tar.gz；安卓应用：.apk。",
                        en: "Linux apps: .deb / .rpm / .AppImage / .tar.gz. Android apps: .apk."
                    }
                },
                {
                    icon: "trash", accent: "#FF375F",
                    title: { zh: "管理已装应用", en: "Managing apps" },
                    body: {
                        zh: "可在「设置 → 应用」中卸载；卸载时将同时删除该应用的程序文件。",
                        en: "Uninstall from Settings → Apps; uninstalling also removes the app's files."
                    }
                }
            ]
        },
        {
            key: "android", icon: "play",
            title: { zh: "安卓应用", en: "Android apps" },
            sub: {
                zh: "安卓应用与内置应用均为桌面窗口，并非独立的另一个屏幕。",
                en: "Android apps are desktop windows just like built-in apps, not a separate screen."
            },
            cards: [
                {
                    icon: "refresh", accent: "#3DDC84",
                    title: { zh: "自动启动", en: "Auto start" },
                    body: {
                        zh: "默认随开机启动安卓会话；进度完成前打开应用会提示等待。可在设置中关闭自动启动。",
                        en: "The Android session starts with the desktop by default; opening apps early shows a wait hint. Auto start can be turned off in Settings."
                    }
                },
                {
                    icon: "home", accent: "#0A84FF",
                    title: { zh: "返回桌面不退出", en: "Home keeps it alive" },
                    body: {
                        zh: "按主页返回桌面后，安卓应用转入后台并保留 15 秒宽限期；期间再次打开可直接恢复，超时后退出。",
                        en: "Pressing Home sends the Android app to the background with a 15-second grace period — reopen within it for an instant resume."
                    }
                },
                {
                    icon: "media", accent: "#FF9F0A",
                    title: { zh: "声音统一管理", en: "Unified audio" },
                    body: {
                        zh: "安卓端播放的媒体会显示在长胶囊与控制中心中，音量调节同样生效。",
                        en: "Music played on Android shows up in the capsule and Control Center, and responds to volume controls."
                    }
                }
            ]
        },
        {
            key: "files", icon: "folder",
            title: { zh: "文件与媒体", en: "Files & media" },
            sub: {
                zh: "文件管理器用于管理本地内容，媒体库自动收集 U 盘中的音视频文件。",
                en: "The file manager handles local content; the media library collects USB audio and video automatically."
            },
            cards: [
                {
                    icon: "folder", accent: "#34C759",
                    title: { zh: "文件管理器", en: "File manager" },
                    body: {
                        zh: "浏览、搜索、复制、删除本地文件；支持按类型筛选和全文搜索。",
                        en: "Browse, search, copy and delete local files, with type filters and search built in."
                    }
                },
                {
                    icon: "search", accent: "#0A84FF",
                    title: { zh: "选择打开方式", en: "Open with…" },
                    body: {
                        zh: "为文件指定打开方式，关联关系会被记住。",
                        en: "Tap a file to choose which app opens it; the association is remembered."
                    }
                },
                {
                    icon: "music", accent: "#FF375F",
                    title: { zh: "U 盘媒体库", en: "USB media library" },
                    body: {
                        zh: "插入含音视频的 U 盘后，媒体应用会自动列出文件，可直接播放。",
                        en: "Plug in a USB drive with media and the Media app lists everything for instant playback."
                    }
                }
            ]
        },
        {
            key: "tips", icon: "info",
            title: { zh: "语音与其他功能", en: "Voice & other features" },
            sub: {
                zh: "其他常用功能与操作说明。",
                en: "Other commonly used features and how they work."
            },
            cards: [
                {
                    icon: "info", accent: "#0A84FF",
                    title: { zh: "语音唤醒", en: "Voice wake" },
                    body: {
                        zh: "在「设置 → 系统」开启语音唤醒后，说出唤醒词，屏幕底部会弹出反馈提示。",
                        en: "Enable voice wake under Settings → System; when the wake word is heard, a hint slides up from the bottom."
                    }
                },
                {
                    icon: "sun", accent: "#FF9F0A",
                    title: { zh: "自定义外观", en: "Custom appearance" },
                    body: {
                        zh: "提供 128 色主题色条与四款渐变壁纸，也可通过文件管理器选择图片作为壁纸。",
                        en: "A 128-color accent bar, four gradient wallpapers, or any image you pick in the file manager."
                    }
                },
                {
                    icon: "cpu", accent: "#8E8E93",
                    title: { zh: "适配不同分辨率", en: "Any screen size" },
                    body: {
                        zh: "窗口放大时内容整体等比缩放，分辨率锁定且不变形；真机全屏时行为一致。",
                        en: "Enlarging the window scales everything proportionally with the resolution locked — same on real hardware in fullscreen."
                    }
                }
            ]
        }
    ]

    Tabs {
        id: tabs
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        visible: !root.menuMode
        showIcon: true
        model: {
            var out = []
            for (var i = 0; i < root.chapters.length; ++i)
                out.push({ key: root.chapters[i].key, text: root.t(root.chapters[i].title), icon: root.chapters[i].icon })
            return out
        }
        current: root.currentKey
        onSelected: (key) => root.currentKey = key
    }

    // ── 列表菜单：所有章节集中在一页（Apple 设置式导航）──
    Flickable {
        id: menuFlick
        anchors.fill: parent
        visible: root.menuMode && !root.inSection
        clip: true
        contentWidth: width
        contentHeight: menuCol.implicitHeight + Tokens.spacingLg * 2
        boundsBehavior: Flickable.StopAtBounds

        VStack {
            id: menuCol
            x: Tokens.spacingLg
            y: Tokens.spacingLg
            width: menuFlick.width - Tokens.spacingLg * 2
            spacing: 0

            Repeater {
                model: root.chapters

                delegate: Column {
                    required property var modelData
                    required property int index
                    width: parent.width
                    spacing: 0

                    ListRow {
                        objectName: "tipsMenu:" + modelData.key
                        width: parent.width
                        icon: modelData.icon
                        iconBg: root.menuAccents[index % root.menuAccents.length]
                        title: root.t(modelData.title)
                        onClicked: {
                            root.currentKey = modelData.key
                            root.inSection = true
                        }
                    }

                    Divider {
                        visible: index < root.chapters.length - 1
                        width: parent.width
                    }
                }
            }
        }
    }

    // 当前章（Tabs 的 current 是 key，这里换算成索引）
    property string currentKey: root.chapters[0].key
    property int chapterIndex: {
        for (var i = 0; i < root.chapters.length; ++i)
            if (root.chapters[i].key === currentKey) return i
        return 0
    }

    // Flickable 内容
    Item {
        id: content
        visible: !root.menuMode || root.inSection
        anchors.top: root.menuMode ? parent.top : tabs.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom

        Flickable {
            id: flick
            anchors.fill: parent
            clip: true
            contentWidth: width
            contentHeight: pageCol.implicitHeight + Tokens.spacingLg * 2
            boundsBehavior: Flickable.StopAtBounds

            VStack {
                id: pageCol
                x: Tokens.spacingLg
                y: Tokens.spacingLg
                width: parent.width - Tokens.spacingLg * 2
                spacing: Tokens.spacingLg

                readonly property var chapter: root.chapters[root.chapterIndex]

                // 章节标题 + 导语
                VStack {
                    Layout.fillWidth: true
                    spacing: Tokens.spacingSm

                    Label {
                        text: root.t(pageCol.chapter.title)
                        role: "title"
                        color: Tokens.textPrimary
                        font.family: Tokens.fontDisplay
                    }
                    Label {
                        text: root.t(pageCol.chapter.sub)
                        role: "body"
                        color: Tokens.textSecondary
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                    }
                }

                // 引导卡片
                Repeater {
                    model: pageCol.chapter.cards

                    delegate: Rectangle {
                        id: card
                        required property var modelData
                        Layout.fillWidth: true
                        height: Math.max(Tokens.dp(96), cardRow.implicitHeight + Tokens.spacingLg * 2)
                        radius: Tokens.radiusMd
                        color: Tokens.surfaceAlt
                        border.width: 1
                        border.color: Tokens.border

                        // 顶部发丝高光
                        Rectangle {
                            anchors.top: parent.top
                            anchors.topMargin: 1
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: parent.width * 0.5
                            height: 1
                            radius: 1
                            color: Tokens.hairline
                        }

                        RowLayout {
                            id: cardRow
                            anchors.fill: parent
                            anchors.margins: Tokens.spacingLg
                            spacing: Tokens.spacingLg

                            // 圆角图标章
                            Rectangle {
                                Layout.alignment: Qt.AlignVCenter
                                width: Tokens.dp(44)
                                height: width
                                radius: Tokens.dp(14)
                                color: card.modelData.accent
                                opacity: 0.92

                                Icon {
                                    anchors.centerIn: parent
                                    name: card.modelData.icon
                                    size: Tokens.dp(22)
                                    color: "#FFFFFF"
                                }
                            }

                            VStack {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                spacing: Tokens.dp(4)

                                Label {
                                    text: root.t(card.modelData.title)
                                    role: "body"
                                    strong: true
                                    color: Tokens.textPrimary
                                    Layout.fillWidth: true
                                }
                                Label {
                                    text: root.t(card.modelData.body)
                                    role: "caption"
                                    color: Tokens.textSecondary
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }

                Spacer { height: Tokens.spacingSm }
            }
        }
    }
}
