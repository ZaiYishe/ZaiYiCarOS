import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    FilesApp —— 文件管理器（真实文件系统浏览器 + 本地媒体库）

    · 只浏览用户内容目录（下载 / 媒体库 / 安卓共享），层级进入、上级返回；
      主目录其它位置与系统目录由宿主白名单拦在外面，看不见也进不去
    · 搜索：异步 find，输入停顿 600ms 自动触发，不卡 UI
    · 行内显示完整文件名（含后缀）与「EXT · 大小 · 时间」副行
    · 打开：按 openwith.json 的后缀→应用关联路由（Files.open）；
      没有关联时进入「选择打开方式」浮层，选定后记住关联
    · 图片内置预览；音视频交给 Media；存到媒体库 = 异步分片复制
    · 选择器模式（DesktopState.picking）：只显示目标类型 + 目录，
      底部「取消 / 选择」栏，结果经 DesktopState.resolvePick 回传

    Agent 可操控性：所有可点元素都有稳定 objectName
    （filesUp / filesPlace:<key> / filesRow:<file> / filesSave:<file> /
      filesDelete:<file> / filesApp:<id> / filesPickConfirm /
      filesPickCancel / filesPreviewClose）。
*/
AppScaffold {
    id: root

    title: DesktopState.picking ? Lang.t("files_pick_hint") : Lang.t("app_files")

    // ── 浏览状态 ────────────────────────────────────────
    property string cwd: ""
    property int listRev: 0            // 目录内容变化时手动 +1，驱动 items 重算
    property var selected: null        // 选择器模式下当前选中的条目

    readonly property bool searchMode: searchInput.text !== ""

    Component.onCompleted: {
        // 初始目录只接受白名单内的路径；否则退回媒体库
        var init = DesktopState.filesInitialDir
        cwd = (init !== "" && Platform.isBrowsable(init)) ? init : Files.storageDir()
        DesktopState.filesInitialDir = ""
    }

    // ── 快捷位置 / 面包屑 ───────────────────────────────
    readonly property var placeList: Files.places()

    // cwd 归属的快捷位置（最长前缀匹配）
    readonly property var placeNow: {
        var best = placeList.length > 0 ? placeList[0] : null
        for (var i = 0; i < placeList.length; ++i)
            if (placeList[i].path !== "" && cwd.indexOf(placeList[i].path) === 0)
                best = placeList[i]
        return best
    }

    readonly property string crumb: {
        if (!placeNow)
            return cwd
        if (cwd === placeNow.path)
            return placeNow.name
        var rel = cwd.substring(placeNow.path.length)
        while (rel.charAt(0) === "/")
            rel = rel.substring(1)
        return placeNow.name + " › " + rel.split("/").join(" › ")
    }

    readonly property bool atPlaceRoot: placeNow !== null && cwd === placeNow.path

    // 当前列表：搜索模式取异步结果，否则列目录；
    // 选择器模式下保留目录（可以继续走）+ 只显示目标类型
    readonly property var items: {
        listRev
        var all = searchMode ? Platform.searchResults : Files.list(cwd)
        if (DesktopState.picking && DesktopState.pickKind !== "") {
            var out = []
            for (var i = 0; i < all.length; ++i)
                if (all[i].dir || all[i].kind === DesktopState.pickKind)
                    out.push(all[i])
            return out
        }
        return all
    }

    function enterDir(path) {
        searchInput.text = ""
        selected = null
        cwd = path
        listRev++
    }

    function goUp() {
        if (atPlaceRoot || !placeNow)
            return
        var idx = cwd.lastIndexOf("/")
        var parent = idx > 0 ? cwd.substring(0, idx) : "/"
        // 不越出当前快捷位置的根目录
        if (parent.length < placeNow.path.length || placeNow.path.indexOf(parent) !== 0)
            parent = placeNow.path
        enterDir(parent)
    }

    function saveItem(item) {
        // 返回 "" = 没有宿主或已有复制任务在跑
        if (Files.saveTo(item.path) === "")
            Platform.showToast(Lang.t("files_save_failed"))
        else
            Platform.showToast(Lang.t("files_saving"))
    }

    // 删除确认：onConfirm 只捕获 path 字符串，不捕获组件实例
    function askDelete(item) {
        var path = item.path
        Prompts.show({
            icon: "trash",
            title: Lang.t("files_delete_title"),
            text: Lang.t("files_delete_body", item.file),
            confirmText: Lang.t("files_delete"),
            confirmKind: "danger",
            onConfirm: function () {
                Platform.showToast(Files.remove(path)
                                   ? Lang.t("files_deleted") : Lang.t("files_delete_failed"))
            }
        })
    }

    // 「选择打开方式」浮层里选定应用：记住关联 → 清目标 → 重新走 Files.open
    function chooseApp(app) {
        var t = DesktopState.openWithTarget
        if (!t)
            return
        Files.setAssoc(t.ext, app.id)
        DesktopState.openWithTarget = null
        Files.open(t)
    }

    // ── 异步事件接线 ────────────────────────────────────
    Connections {
        target: Platform
        function onFsChangedAt(dir) {
            if (dir === root.cwd)
                root.listRev++
        }
        function onCopyDone(dst, ok, msg) {
            root.listRev++
            Platform.showToast(ok ? Lang.t("files_save_done") : Lang.t("files_save_failed"))
        }
    }

    Timer {
        id: searchDebounce
        interval: 600
        onTriggered: Files.search(root.cwd, searchInput.text)
    }

    // 搜索框 → 屏幕键盘的桥接（与 MediaApp 同款）
    QtObject {
        id: searchBridge
        function insertText(text) { searchInput.insert(searchInput.cursorPosition, text) }
        function deleteBackward() {
            if (searchInput.cursorPosition > 0)
                searchInput.remove(searchInput.cursorPosition - 1, searchInput.cursorPosition)
        }
        function submit() { searchInput.focus = false }
        function detached() { searchInput.focus = false }
    }

    // ── 顶栏：上级 / 面包屑 / 搜索 ──────────────────────
    RowLayout {
        id: topBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Tokens.spacingLg
        spacing: Tokens.spacingSm

        IconButton {
            objectName: "filesUp"
            icon: "chevron"
            rotation: -90
            buttonSize: Tokens.dp(40)
            iconSize: Tokens.dp(18)
            iconColor: root.atPlaceRoot ? Tokens.textMuted : Tokens.textPrimary
            enabled: !root.atPlaceRoot && !root.searchMode
            onClicked: root.goUp()
        }

        Text {
            Layout.fillWidth: true
            text: root.crumb
            color: Tokens.textPrimary
            font.family: Tokens.fontDisplay
            font.pixelSize: Tokens.fontBody
            elide: Text.ElideLeft
        }

        Rectangle {
            Layout.preferredWidth: Tokens.dp(240)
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
                text: Lang.t("files_search_hint")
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
                onTextChanged: searchDebounce.restart()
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
    }

    // ── 快捷位置 chips ──────────────────────────────────
    Row {
        id: placesRow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: topBar.bottom
        anchors.leftMargin: Tokens.spacingLg
        anchors.rightMargin: Tokens.spacingLg
        anchors.topMargin: Tokens.spacingXs
        spacing: Tokens.spacingSm

        Repeater {
            model: root.placeList

            delegate: Rectangle {
                required property var modelData
                objectName: "filesPlace:" + modelData.key
                implicitHeight: Tokens.dp(32)
                implicitWidth: placeLabel.implicitWidth + Tokens.dp(40)
                radius: Tokens.radiusPill
                color: root.placeNow && modelData.path === root.placeNow.path
                       && !root.searchMode ? Tokens.accentSoft : Tokens.surfaceAlt
                border.width: root.placeNow && modelData.path === root.placeNow.path
                              && !root.searchMode ? 1 : 0
                border.color: Tokens.accent

                // 装饰：当前目录药丸底部主色柔光
                Rectangle {
                    visible: root.placeNow && modelData.path === root.placeNow.path
                             && !root.searchMode
                    anchors.fill: parent
                    anchors.margins: -1
                    anchors.topMargin: Tokens.dp(4)
                    radius: parent.radius + 1
                    color: Tokens.glowSoft
                    z: -1
                }

                // 装饰：玻璃上缘发丝高光
                Rectangle {
                    anchors.top: parent.top
                    anchors.topMargin: 1
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Math.max(0, parent.width - parent.radius)
                    height: 1
                    radius: 1
                    color: Tokens.hairline
                }

                RowLayout {
                    anchors.centerIn: parent
                    spacing: Tokens.dp(6)

                    Icon {
                        Layout.alignment: Qt.AlignVCenter
                        name: modelData.icon
                        size: Tokens.dp(14)
                        color: root.placeNow && modelData.path === root.placeNow.path
                               && !root.searchMode ? Tokens.accent : Tokens.textSecondary
                    }
                    Text {
                        id: placeLabel
                        Layout.alignment: Qt.AlignVCenter
                        text: modelData.name
                        color: Tokens.textPrimary
                        font.family: Tokens.fontText
                        font.bold: root.placeNow && modelData.path === root.placeNow.path
                                   && !root.searchMode
                        font.pixelSize: Tokens.fontCaption
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: root.enterDir(modelData.path)
                }
            }
        }
    }

    // ── 文件列表 ────────────────────────────────────────
    Flickable {
        id: listArea
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: placesRow.bottom
        anchors.bottom: bottomArea.top
        anchors.leftMargin: Tokens.spacingLg
        anchors.rightMargin: Tokens.spacingLg
        anchors.topMargin: Tokens.spacingSm
        contentWidth: width
        contentHeight: listColumn.implicitHeight
        clip: true

        VStack {
            id: listColumn
            width: parent.width
            spacing: Tokens.spacingXs

            Label {
                Layout.fillWidth: true
                visible: root.searchMode || Platform.searching
                text: Platform.searching ? Lang.t("files_searching")
                                         : Lang.t("files_results", root.items.length)
                role: "caption"
                color: Tokens.textMuted
            }

            Label {
                Layout.fillWidth: true
                visible: root.items.length === 0 && !Platform.searching
                text: Lang.t("files_empty")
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
                    objectName: "filesRow:" + modelData.file
                    implicitHeight: Tokens.dp(56)
                    radius: Tokens.radiusSm
                    color: (DesktopState.picking && root.selected === modelData)
                           ? Tokens.accentSoft : "transparent"
                    // 装饰：未选中行的玻璃渐层
                    gradient: (DesktopState.picking && root.selected === modelData)
                              ? null : rowGlass

                    Gradient {
                        id: rowGlass
                        orientation: Gradient.Vertical
                        GradientStop { position: 0.0; color: Tokens.glassTop }
                        GradientStop { position: 1.0; color: "transparent" }
                    }

                    // 图标 / 图片缩略（sourceSize 限 88px，不解码原图全尺寸）
                    Item {
                        id: rowIcon
                        anchors.left: parent.left
                        anchors.leftMargin: Tokens.spacingMd
                        anchors.verticalCenter: parent.verticalCenter
                        width: Tokens.dp(40)
                        height: Tokens.dp(40)

                        Image {
                            anchors.fill: parent
                            visible: !modelData.dir && modelData.kind === "image"
                            source: Files.urlOf(modelData)
                            sourceSize: Qt.size(88, 88)
                            fillMode: Image.PreserveAspectCrop
                            clip: true
                        }
                        Icon {
                            anchors.centerIn: parent
                            visible: !(!modelData.dir && modelData.kind === "image")
                            name: modelData.dir ? "folder"
                                : modelData.kind === "audio" ? "music"
                                : modelData.kind === "video" ? "video" : "file"
                            size: Tokens.dp(22)
                            color: modelData.dir ? Tokens.accent : Tokens.textSecondary
                        }
                    }

                    // 装饰：选中行左侧主色指示条
                    Rectangle {
                        visible: DesktopState.picking && root.selected === modelData
                        anchors.left: parent.left
                        anchors.leftMargin: Tokens.spacingSm
                        anchors.verticalCenter: parent.verticalCenter
                        width: Tokens.dp(3)
                        height: Tokens.dp(22)
                        radius: width / 2
                        gradient: Gradient {
                            GradientStop { position: 0.0; color: Tokens.accentGradTop }
                            GradientStop { position: 1.0; color: Tokens.accentGradBottom }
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

                    Column {
                        anchors.left: rowIcon.right
                        anchors.leftMargin: Tokens.spacingMd
                        anchors.right: rowActions.left
                        anchors.rightMargin: Tokens.spacingMd
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Tokens.dp(2)

                        Text {
                            width: parent.width
                            text: modelData.file
                            color: Tokens.textPrimary
                            font.family: Tokens.fontText
                            font.pixelSize: Tokens.fontBody
                            elide: Text.ElideMiddle
                        }
                        Text {
                            width: parent.width
                            text: (modelData.dir ? "DIR"
                                                 : (modelData.ext !== "" ? modelData.ext.toUpperCase() : "FILE")
                                                   + " · " + modelData.sizeText)
                                  + " · " + modelData.mtimeText
                            color: Tokens.textMuted
                            font.family: Tokens.fontText
                            font.pixelSize: Tokens.fontCaption
                            elide: Text.ElideRight
                        }
                    }

                    // 行内动作：存到媒体库 / 删除（选择器模式下隐藏）
                    // ★ z 高于整行的 MouseArea：否则整行点击区会盖住图标按钮，
                    //   点「删除」实际触发的是"打开文件"。
                    Row {
                        id: rowActions
                        z: 1
                        anchors.right: parent.right
                        anchors.rightMargin: Tokens.spacingSm
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Tokens.dp(4)
                        visible: !DesktopState.picking && !modelData.dir

                        IconButton {
                            objectName: "filesSave:" + modelData.file
                            icon: "folder"
                            buttonSize: Tokens.dp(36)
                            iconSize: Tokens.dp(16)
                            onClicked: root.saveItem(modelData)
                        }
                        IconButton {
                            objectName: "filesDelete:" + modelData.file
                            icon: "trash"
                            buttonSize: Tokens.dp(36)
                            iconSize: Tokens.dp(16)
                            iconColor: Tokens.danger
                            onClicked: root.askDelete(modelData)
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: {
                            if (modelData.dir)
                                root.enterDir(modelData.path)
                            else if (DesktopState.picking)
                                root.selected = modelData
                            else
                                Files.open(modelData)
                        }
                    }
                }
            }
        }
    }

    // ── 底部：选择器操作栏 / 复制进度 ───────────────────
    Item {
        id: bottomArea
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: Tokens.spacingLg
        anchors.rightMargin: Tokens.spacingLg
        anchors.bottomMargin: Tokens.spacingMd
        height: DesktopState.picking ? Tokens.dp(52)
              : (Platform.copyPct >= 0 ? Tokens.dp(8) : 0)

        RowLayout {
            anchors.fill: parent
            visible: DesktopState.picking
            spacing: Tokens.spacingMd

            Button {
                objectName: "filesPickCancel"
                title: Lang.t("files_cancel")
                kind: "secondary"
                onClicked: DesktopState.cancelPick()
            }
            Item { Layout.fillWidth: true }
            Button {
                objectName: "filesPickConfirm"
                title: Lang.t("files_pick_confirm")
                enabled: root.selected !== null
                onClicked: DesktopState.resolvePick(root.selected)
            }
        }

        Rectangle {
            anchors.fill: parent
            visible: !DesktopState.picking && Platform.copyPct >= 0
            radius: Tokens.radiusPill
            color: Tokens.surfaceAlt

            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: parent.width * Math.max(0, Math.min(1, Platform.copyPct))
                radius: Tokens.radiusPill
                color: "transparent"
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Tokens.accentGradBottom }
                    GradientStop { position: 1.0; color: Tokens.accent2 }
                }

                // 装饰：进度末端辉光点
                Rectangle {
                    visible: parent.width > Tokens.dp(4)
                    anchors.right: parent.right
                    anchors.rightMargin: -Tokens.dp(2)
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.height + Tokens.dp(4)
                    height: width
                    radius: width / 2
                    color: Tokens.glowSoft
                }
            }
        }
    }

    // ── 「选择打开方式」浮层 ────────────────────────────
    Rectangle {
        id: openWithArea
        anchors.fill: parent
        visible: DesktopState.openWithTarget !== null
        color: "#CC000000"

        Column {
            anchors.centerIn: parent
            width: Tokens.dp(360)
            spacing: Tokens.spacingSm

            Label {
                width: parent.width
                text: Lang.t("files_open_with")
                role: "headline"
                strong: true
                horizontalAlignment: Text.AlignHCenter
            }

            Label {
                width: parent.width
                visible: Apps.all.length === 0
                text: Lang.t("files_no_assoc_apps")
                role: "body"
                color: Tokens.textMuted
                horizontalAlignment: Text.AlignHCenter
            }

            Repeater {
                model: Apps.all

                delegate: Rectangle {
                    required property var modelData
                    objectName: "filesApp:" + modelData.id
                    width: parent.width
                    height: Tokens.dp(48)
                    radius: Tokens.radiusSm
                    color: Tokens.surface
                    border.width: 1
                    border.color: Tokens.border

                    RowLayout {
                        anchors.left: parent.left
                        anchors.leftMargin: Tokens.spacingMd
                        anchors.right: parent.right
                        anchors.rightMargin: Tokens.spacingMd
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Tokens.spacingSm

                        Icon {
                            Layout.alignment: Qt.AlignVCenter
                            name: modelData.icon
                            size: Tokens.dp(18)
                            color: modelData.accent
                        }
                        Text {
                            Layout.alignment: Qt.AlignVCenter
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            text: modelData.name
                            color: Tokens.textPrimary
                            font.pixelSize: Tokens.fontBody
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.chooseApp(modelData)
                    }
                }
            }
        }
    }

    // ── 图片预览浮层 ────────────────────────────────────
    Rectangle {
        id: previewOverlay
        anchors.fill: parent
        visible: DesktopState.previewFile !== null
        color: "#E6000000"

        Image {
            anchors.fill: parent
            anchors.margins: Tokens.spacingLg
            source: DesktopState.previewFile !== null ? Files.urlOf(DesktopState.previewFile) : ""
            sourceSize: Qt.size(width, height)
            fillMode: Image.PreserveAspectFit
        }

        IconButton {
            objectName: "filesPreviewClose"
            anchors.top: parent.top
            anchors.right: parent.right
            anchors.margins: Tokens.spacingLg
            icon: "close"
            buttonSize: Tokens.dp(44)
            iconSize: Tokens.dp(20)
            onClicked: DesktopState.previewFile = null
        }
    }
}
