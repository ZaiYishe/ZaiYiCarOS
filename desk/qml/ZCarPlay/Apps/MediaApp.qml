import QtQuick
import QtQuick.Layouts
import QtMultimedia
import ZUI
import ZCarPlay.Core

/*!
    MediaApp —— 系统级「媒体」应用

    · 播放 U 盘里的音频 / 视频（列表来自 C++ 侧异步扫描的真实文件，不是造出来的）
    · 播放器本体在 Media 单例里：关掉界面、按 Home 都不会中断播放，
      Dock 长胶囊也始终能控制它（上一首 / 播放暂停 / 下一首 / 拖音量）
    · 顶部的搜索框聚焦时会自动唤起半屏屏幕键盘（Keyboard）
*/
AppScaffold {
    id: root

    title: Lang.t("app_media")

    property string filter: ""

    // 播放源：usb（U 盘本地文件）/ bt（手机蓝牙音乐，A2DP 音频由系统播放）
    property string source: "usb"

    function btStatusText() {
        switch (Bluetooth.status) {
        case "playing": return Lang.t("bt_status_playing")
        case "paused": return Lang.t("bt_status_paused")
        case "stopped": return Lang.t("bt_status_stopped")
        default: return Lang.t("media_bt_idle")
        }
    }

    Component.onCompleted: {
        Platform.refreshUsbMedia()
        // Qt 6.4 的接线方向是 MediaPlayer.videoOutput = VideoOutput（VideoOutput 没有 source 属性）
        Media.player.videoOutput = videoOut
        // 没有 U 盘媒体、手机已连上车机时，默认进蓝牙音乐
        if (Platform.usbMedia.length === 0 && Bluetooth.audioConnected)
            root.source = "bt"
    }

    // 界面销毁时把输出摘掉，避免 MediaPlayer 持有一个已经销毁的 Item
    Component.onDestruction: Media.player.videoOutput = null

    // 过滤后的列表（搜索框只筛显示，不影响播放列表本身）
    readonly property var items: {
        var all = Platform.usbMedia ? Platform.usbMedia : []
        if (filter === "")
            return all
        var needle = filter.toLowerCase()
        var out = []
        for (var i = 0; i < all.length; ++i) {
            if (String(all[i].name).toLowerCase().indexOf(needle) >= 0)
                out.push(all[i])
        }
        return out
    }

    // 搜索框 → 屏幕键盘的桥接
    QtObject {
        id: searchBridge
        function insertText(text) {
            searchInput.insert(searchInput.cursorPosition, text)
        }
        function deleteBackward() {
            if (searchInput.cursorPosition > 0)
                searchInput.remove(searchInput.cursorPosition - 1, searchInput.cursorPosition)
        }
        function submit() { searchInput.focus = false }
        function detached() { searchInput.focus = false }
    }

    // ── 视频画面（有视频时铺满内容区；控件浮在上面）──────
    VideoOutput {
        id: videoOut
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectFit
        visible: Media.isVideo && Media.hasSource
    }

    // ── 顶部：播放源切换 ─────────────────────────────────
    RowLayout {
        id: sourceBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Tokens.spacingLg
        spacing: Tokens.spacingSm
        visible: !(Media.isVideo && Media.hasSource)

        Segmented {
            objectName: "mediaSource"
            Layout.preferredWidth: Tokens.dp(280)
            implicitHeight: Tokens.dp(40)
            options: [
                { key: "usb", text: Lang.t("media_source_usb") },
                { key: "bt", text: Lang.t("media_source_bt") }
            ]
            current: root.source
            onSelected: (key) => {
                if (root.source === key)
                    return
                // 切到蓝牙音乐时先停掉本地播放，避免两路声音叠在一起
                if (key === "bt" && Media.playing)
                    Media.player.pause()
                root.source = key
            }
        }

        Item { Layout.fillWidth: true }
    }

    // ── 顶部：U 盘状态 + 搜索 ────────────────────────────
    RowLayout {
        id: topBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: sourceBar.bottom
        anchors.leftMargin: Tokens.spacingLg
        anchors.rightMargin: Tokens.spacingLg
        anchors.topMargin: Tokens.spacingSm
        spacing: Tokens.spacingSm
        visible: !(Media.isVideo && Media.hasSource) && root.source === "usb"

        Icon {
            name: "usb"
            size: Tokens.dp(20)
            color: Tokens.textSecondary
            Layout.alignment: Qt.AlignVCenter
        }

        Label {
            Layout.alignment: Qt.AlignVCenter
            text: (Platform.usbMedia ? Platform.usbMedia.length : 0) > 0
                  ? Lang.t("media_found", Platform.usbMedia.length)
                  : Lang.t("media_none")
            role: "body"
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Tokens.dp(40)
            radius: Tokens.radiusSm
            color: Tokens.surfaceAlt
            border.width: searchInput.activeFocus ? 2 : 1
            border.color: searchInput.activeFocus ? Tokens.accent : Tokens.border

            Text {
                anchors.left: parent.left
                anchors.leftMargin: Tokens.spacingMd
                anchors.verticalCenter: parent.verticalCenter
                visible: searchInput.text === ""
                text: Lang.t("media_search")
                color: Tokens.textMuted
                font.family: Tokens.fontText
                font.pixelSize: Tokens.fontBody
            }

            TextInput {
                id: searchInput
                anchors.fill: parent
                anchors.leftMargin: Tokens.spacingMd
                anchors.rightMargin: Tokens.spacingMd
                verticalAlignment: TextInput.AlignVCenter
                color: Tokens.textPrimary
                font.family: Tokens.fontText
                font.pixelSize: Tokens.fontBody
                clip: true
                onTextChanged: root.filter = text
                onActiveFocusChanged: activeFocus ? Keyboard.attachTarget(searchBridge)
                                                  : Keyboard.detachTarget(searchBridge)
            }
        }

        IconButton {
            icon: "keyboard"
            buttonSize: Tokens.dp(40)
            iconSize: Tokens.dp(20)
            iconColor: Keyboard.visible ? Tokens.accent : Tokens.textPrimary
            onClicked: Keyboard.visible ? Keyboard.hide() : Keyboard.show()
        }

        IconButton {
            icon: "refresh"
            buttonSize: Tokens.dp(40)
            iconSize: Tokens.dp(18)
            onClicked: Platform.refreshUsbMedia()
        }
    }

    // ── 媒体列表 ─────────────────────────────────────────
    Flickable {
        id: listArea
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: topBar.bottom
        anchors.bottom: nowBar.top
        anchors.leftMargin: Tokens.spacingLg
        anchors.rightMargin: Tokens.spacingLg
        anchors.topMargin: Tokens.spacingSm
        contentWidth: width
        contentHeight: listColumn.implicitHeight
        clip: true
        visible: !(Media.isVideo && Media.hasSource) && root.source === "usb"

        VStack {
            id: listColumn
            width: parent.width
            spacing: Tokens.spacingXs

            Label {
                Layout.fillWidth: true
                visible: root.items.length === 0
                text: Lang.t("media_empty")
                role: "body"
                color: Tokens.textMuted
                horizontalAlignment: Text.AlignHCenter
            }

            Repeater {
                model: root.items

                delegate: Rectangle {
                    id: rowItem
                    required property var modelData

                    Layout.fillWidth: true
                    implicitHeight: Tokens.dp(56)
                    radius: Tokens.radiusSm
                    color: (Media.current && Media.current.path === modelData.path)
                           ? Tokens.accentSoft : "transparent"

                    Icon {
                        id: rowIcon
                        anchors.left: parent.left
                        anchors.leftMargin: Tokens.spacingMd
                        anchors.verticalCenter: parent.verticalCenter
                        name: modelData.kind === "video" ? "video" : "music"
                        size: Tokens.dp(20)
                        color: (Media.current && Media.current.path === modelData.path)
                               ? Tokens.warm : Tokens.textSecondary
                    }

                    Column {
                        anchors.left: rowIcon.right
                        anchors.leftMargin: Tokens.spacingMd
                        anchors.right: parent.right
                        anchors.rightMargin: Tokens.spacingMd
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Tokens.dp(2)

                        Text {
                            width: parent.width
                            text: modelData.name
                            color: Tokens.textPrimary
                            font.family: Tokens.fontText
                            font.pixelSize: Tokens.fontBody
                            elide: Text.ElideRight
                        }
                        Text {
                            width: parent.width
                            text: (modelData.kind === "video" ? Lang.t("media_video")
                                                              : Lang.t("media_audio"))
                                  + " · " + modelData.sizeText
                            color: Tokens.textMuted
                            font.family: Tokens.fontText
                            font.pixelSize: Tokens.fontCaption
                            elide: Text.ElideRight
                        }
                    }

                    // 装饰：当前曲目左侧琥珀指示条
                    Rectangle {
                        visible: Media.current && Media.current.path === modelData.path
                        anchors.left: parent.left
                        anchors.leftMargin: Tokens.spacingSm
                        anchors.verticalCenter: parent.verticalCenter
                        width: Tokens.dp(3)
                        height: Tokens.dp(22)
                        radius: width / 2
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Tokens.warm }
                            GradientStop { position: 1.0; color: Qt.darker(Tokens.warm, 1.3) }
                        }
                    }

                    // 装饰：行底发丝分隔线
                    Rectangle {
                        anchors.bottom: parent.bottom
                        anchors.left: parent.left
                        anchors.leftMargin: Tokens.spacingMd + Tokens.dp(40)
                        anchors.right: parent.right
                        anchors.rightMargin: Tokens.spacingMd
                        height: 1
                        color: Tokens.separator
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            // 本地播放优先：手机端还在放就先暂停，避免两路声音叠加
                            if (Bluetooth.playing)
                                Bluetooth.mediaCommand("pause")
                            Media.playItem(Platform.usbMedia, rowItem.modelData)
                        }
                    }
                }
            }
        }
    }

    // ── 蓝牙音乐（A2DP sink + AVRCP 遥控）────────────────
    Flickable {
        id: btPanel
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: sourceBar.bottom
        anchors.bottom: parent.bottom
        anchors.leftMargin: Tokens.spacingLg
        anchors.rightMargin: Tokens.spacingLg
        anchors.topMargin: Tokens.spacingSm
        anchors.bottomMargin: Tokens.spacingLg
        contentWidth: width
        contentHeight: btColumn.implicitHeight
        clip: true
        visible: root.source === "bt" && !(Media.isVideo && Media.hasSource)

        VStack {
            id: btColumn
            width: parent.width
            spacing: Tokens.spacingLg

            // 未连接设备：引导去设置页配对
            Rectangle {
                Layout.fillWidth: true
                visible: !Bluetooth.audioConnected
                implicitHeight: btEmpty.implicitHeight + Tokens.spacingLg * 2
                radius: Tokens.radiusLg
                color: Tokens.surface
                border.width: 1
                border.color: Tokens.border

                Column {
                    id: btEmpty
                    anchors.centerIn: parent
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingSm

                    Icon {
                        anchors.horizontalCenter: parent.horizontalCenter
                        name: "bluetooth"
                        size: Tokens.dp(34)
                        color: Tokens.textMuted
                    }
                    Label {
                        width: parent.width
                        text: Lang.t("media_bt_none")
                        role: "headline"
                        horizontalAlignment: Text.AlignHCenter
                    }
                    Label {
                        width: parent.width
                        text: Lang.t("media_bt_none_hint")
                        role: "caption"
                        color: Tokens.textMuted
                        horizontalAlignment: Text.AlignHCenter
                    }
                    Button {
                        objectName: "mediaBtOpenSettings"
                        anchors.horizontalCenter: parent.horizontalCenter
                        title: Lang.t("media_bt_open_settings")
                        onClicked: {
                            DesktopState.runningArg = "bluetooth"
                            DesktopState.openPanel("settings", Lang.t("app_settings"))
                        }
                    }
                }
            }

            // 已连接：设备 + 曲目 + 控制
            Rectangle {
                Layout.fillWidth: true
                visible: Bluetooth.audioConnected
                implicitHeight: btBody.implicitHeight + Tokens.spacingLg * 2
                radius: Tokens.radiusLg
                color: Tokens.surface
                border.width: 1
                border.color: Tokens.border

                Column {
                    id: btBody
                    anchors.centerIn: parent
                    width: parent.width - Tokens.spacingLg * 2
                    spacing: Tokens.spacingSm

                    // 设备
                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingSm

                        Rectangle {
                            implicitWidth: Tokens.dp(34)
                            implicitHeight: Tokens.dp(34)
                            radius: Tokens.dp(11)
                            color: Tokens.accent

                            Icon {
                                anchors.centerIn: parent
                                name: "bluetooth"
                                size: Tokens.dp(17)
                                color: "#FFFFFF"
                            }
                        }

                        Column {
                            Layout.fillWidth: true
                            spacing: Tokens.dp(2)

                            Text {
                                width: parent.width
                                text: Bluetooth.audioDevice
                                color: Tokens.textPrimary
                                font.family: Tokens.fontText
                                font.pixelSize: Tokens.fontBody
                                elide: Text.ElideRight
                            }
                            Text {
                                width: parent.width
                                text: root.btStatusText()
                                color: Bluetooth.playing ? Tokens.accent : Tokens.textMuted
                                font.family: Tokens.fontText
                                font.pixelSize: Tokens.fontCaption
                                elide: Text.ElideRight
                            }
                        }
                    }

                    Divider { width: parent.width }

                    // 曲目
                    Label {
                        width: parent.width
                        text: Bluetooth.title !== "" ? Bluetooth.title : Lang.t("media_bt_idle")
                        role: "headline"
                        elide: Text.ElideRight
                    }
                    Label {
                        width: parent.width
                        visible: Bluetooth.artist !== "" || Bluetooth.album !== ""
                        text: [Bluetooth.artist, Bluetooth.album].filter(function (s) {
                            return s !== ""
                        }).join(" · ")
                        role: "caption"
                        color: Tokens.textSecondary
                        elide: Text.ElideRight
                    }

                    // 进度（AVRCP 只读；拖动跳转不在 BlueZ MediaPlayer1 的基础接口里）
                    Item {
                        width: parent.width
                        implicitHeight: Tokens.dp(5)

                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width
                            height: Tokens.dp(5)
                            radius: height / 2
                            color: Tokens.surfaceAlt

                            Rectangle {
                                width: parent.width * (Bluetooth.duration > 0
                                                       ? Math.min(1, Bluetooth.position / Bluetooth.duration) : 0)
                                height: parent.height
                                radius: parent.radius
                                color: Tokens.accent
                            }
                        }
                    }
                    Label {
                        text: Media.formatTime(Bluetooth.position * 1000) + " / "
                              + Media.formatTime(Bluetooth.duration * 1000)
                        role: "caption"
                        strong: true
                        color: Tokens.textSecondary
                        font.family: Tokens.fontDisplay
                    }

                    // 控制
                    RowLayout {
                        width: parent.width
                        spacing: Tokens.spacingMd
                        Layout.alignment: Qt.AlignHCenter

                        Item { Layout.fillWidth: true }

                        IconButton {
                            icon: "previous"
                            buttonSize: Tokens.dp(44)
                            iconSize: Tokens.dp(20)
                            onClicked: Bluetooth.mediaCommand("previous")
                        }
                        IconButton {
                            objectName: "mediaBtToggle"
                            icon: Bluetooth.playing ? "pause" : "play"
                            filled: true
                            buttonSize: Tokens.dp(52)
                            iconSize: Tokens.dp(22)
                            onClicked: Bluetooth.toggle()
                        }
                        IconButton {
                            icon: "next"
                            buttonSize: Tokens.dp(44)
                            iconSize: Tokens.dp(20)
                            onClicked: Bluetooth.mediaCommand("next")
                        }

                        Item { Layout.fillWidth: true }
                    }

                    Label {
                        width: parent.width
                        text: Lang.t("media_bt_hint")
                        role: "caption"
                        color: Tokens.textMuted
                        horizontalAlignment: Text.AlignHCenter
                    }
                }
            }
        }
    }

    // ── 底部：正在播放 ───────────────────────────────────
    Surface {
        id: nowBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Tokens.spacingLg
        implicitHeight: Tokens.dp(96)
        visible: Media.hasSource && root.source === "usb"
        mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusLg)
             .background(Tokens.surface).border(Tokens.border, 1).shadow(true)

        RowLayout {
            anchors.fill: parent
            spacing: Tokens.spacingMd

            Icon {
                Layout.alignment: Qt.AlignVCenter
                name: Media.isVideo ? "video" : "music"
                size: Tokens.dp(24)
                color: Tokens.warm
            }

            VStack {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: Tokens.dp(2)

                Label {
                    Layout.fillWidth: true
                    text: Media.title !== "" ? Media.title : Lang.t("media_nothing")
                    role: "body"
                    strong: true
                    font.family: Tokens.fontDisplay
                    elide: Text.ElideRight
                }

                // 进度条（点一下可以跳转）
                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Tokens.dp(18)

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: Tokens.dp(5)
                        radius: height / 2
                        color: Tokens.surfaceAlt

                        Rectangle {
                            width: parent.width * (Media.duration > 0
                                                   ? Math.min(1, Media.position / Media.duration) : 0)
                            height: parent.height
                            radius: parent.radius
                            color: "transparent"
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: Qt.darker(Tokens.warm, 1.2) }
                                GradientStop { position: 1.0; color: Qt.lighter(Tokens.warm, 1.15) }
                            }

                            // 装饰：进度末端辉光点
                            Rectangle {
                                visible: parent.width > Tokens.dp(4)
                                anchors.right: parent.right
                                anchors.rightMargin: -Tokens.dp(2)
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.height + Tokens.dp(6)
                                height: width
                                radius: width / 2
                                color: Tokens.glowSoft
                            }
                            Rectangle {
                                visible: parent.width > Tokens.dp(4)
                                anchors.right: parent.right
                                anchors.rightMargin: Tokens.dp(1)
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.height + Tokens.dp(2)
                                height: width
                                radius: width / 2
                                color: Tokens.warm
                            }
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: (mouse) => {
                            if (Media.duration > 0)
                                Media.seek(mouse.x / width * Media.duration)
                        }
                    }
                }

                Label {
                    text: Media.formatTime(Media.position) + " / "
                          + Media.formatTime(Media.duration)
                    role: "caption"
                    strong: true
                    color: Tokens.warm
                    font.family: Tokens.fontDisplay
                    font.letterSpacing: Tokens.dp(0.5)
                }
            }

            IconButton {
                Layout.alignment: Qt.AlignVCenter
                icon: "previous"
                buttonSize: Tokens.dp(44)
                iconSize: Tokens.dp(20)
                onClicked: Media.previous()
            }
            IconButton {
                Layout.alignment: Qt.AlignVCenter
                icon: Media.playing ? "pause" : "play"
                iconColor: Tokens.warm
                filled: true
                buttonSize: Tokens.dp(52)
                iconSize: Tokens.dp(22)
                onClicked: Media.toggle()
            }
            IconButton {
                Layout.alignment: Qt.AlignVCenter
                icon: "next"
                buttonSize: Tokens.dp(44)
                iconSize: Tokens.dp(20)
                onClicked: Media.next()
            }
            IconButton {
                Layout.alignment: Qt.AlignVCenter
                icon: "close"
                buttonSize: Tokens.dp(40)
                iconSize: Tokens.dp(16)
                iconColor: Tokens.textSecondary
                onClicked: Media.stop()
            }
        }
    }
}
