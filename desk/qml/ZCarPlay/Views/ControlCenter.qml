import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    ControlCenter —— 控制中心（Dock 上按钮弹出的浮窗内容）

    · 实时系统负载（来自 Platform，真机上是 /proc 实测）
    · 明暗主题 / 语言切换
    · 专注模式开关（判断方式与 AI 总结在 设置 → 系统 中配置）
    · 安卓子系统状态与导航键
    · 直达应用商城

    内容比浮窗高时**可以上下滑动**（Flickable），不会再把底部按钮顶出浮窗。
*/
Item {
    id: root

    // 上下滑动翻阅：内容高度由列自己算，浮窗永远装得住
    Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: col.implicitHeight + Tokens.spacingLg * 2
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        VStack {
            id: col
            x: Tokens.spacingLg
            y: Tokens.spacingLg
            width: parent.width - Tokens.spacingLg * 2
            spacing: Tokens.spacingMd

        HStack {
            spacing: Tokens.spacingSm

            Label {
                text: Lang.t("control_center")
                role: "headline"
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
            }
            IconButton {
                icon: "close"
                buttonSize: Tokens.dp(36)
                iconSize: Tokens.dp(18)
                onClicked: DesktopState.dockPopupVisible = false
            }
        }

        HStack {
            spacing: Tokens.spacingMd

            StatTile {
                Layout.fillWidth: true
                icon: "cpu"
                label: Lang.t("cpu_short")
                value: Platform.cpuUsage
                valueText: Math.round(Platform.cpuUsage * 100) + "%"
            }
            StatTile {
                Layout.fillWidth: true
                icon: "memory"
                label: Lang.t("mem_short")
                value: Platform.memUsage
                valueText: Math.round(Platform.memUsage * 100) + "%"
            }
            StatTile {
                Layout.fillWidth: true
                icon: "thermometer"
                label: Lang.t("temp_short")
                value: Platform.temperatureC > 0 ? Math.min(1, Platform.temperatureC / 100) : 0
                valueText: Platform.temperatureC > 0
                           ? Math.round(Platform.temperatureC) + "°C"
                           : Lang.t("unknown")
            }
        }

        // ── 网络 ─────────────────────────────────────────
        // 连接状态 + 网卡/IP + 下载/上传流量折线缩略（最近 40 秒）
        Surface {
            Layout.fillWidth: true
            implicitHeight: netCol.implicitHeight + Tokens.spacingMd * 2
            mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusMd).background("#EB1A232C").border(Tokens.border, 1).shadow(true)

            VStack {
                id: netCol
                anchors.fill: parent
                spacing: Tokens.spacingSm

                HStack {
                    spacing: Tokens.spacingSm

                    Icon {
                        name: "globe"
                        size: Tokens.dp(18)
                        color: Platform.networkOnline ? Tokens.success : Tokens.textSecondary
                        Layout.alignment: Qt.AlignVCenter
                    }
                    Label {
                        text: Lang.t("network")
                        role: "body"
                        strong: true
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                    }
                    Label {
                        text: Platform.networkOnline ? Lang.t("net_connected")
                                                     : Lang.t("net_disconnected")
                        role: "caption"
                        color: Platform.networkOnline ? Tokens.success : Tokens.warning
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                Label {
                    text: Platform.networkOnline
                          ? Platform.networkInterface + "  ·  " + Platform.networkIp
                          : Lang.t("net_no_link")
                    role: "caption"
                    color: Tokens.textSecondary
                    wrapMode: Text.NoWrap
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }

                HStack {
                    spacing: Tokens.spacingMd

                    // 下载
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.dp(2)

                        HStack {
                            Label {
                                text: Lang.t("net_download")
                                role: "caption"
                                color: Tokens.textSecondary
                                Layout.fillWidth: true
                            }
                            Label {
                                text: Platform.netRateText(Platform.netRxBytesPerSec)
                                role: "caption"
                                strong: true
                            }
                        }
                        Sparkline {
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(34)
                            values: Platform.netRxHistory
                            lineColor: Tokens.success
                            capacity: Platform.netHistoryLength
                        }
                    }

                    // 上传
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.dp(2)

                        HStack {
                            Label {
                                text: Lang.t("net_upload")
                                role: "caption"
                                color: Tokens.textSecondary
                                Layout.fillWidth: true
                            }
                            Label {
                                text: Platform.netRateText(Platform.netTxBytesPerSec)
                                role: "caption"
                                strong: true
                            }
                        }
                        Sparkline {
                            Layout.fillWidth: true
                            implicitHeight: Tokens.dp(34)
                            values: Platform.netTxHistory
                            lineColor: Tokens.accent
                            capacity: Platform.netHistoryLength
                        }
                    }
                }
            }
        }

        Label {
            text: Lang.t("theme_mode")
            role: "caption"
            color: Tokens.textSecondary
        }
        Segmented {
            Layout.fillWidth: true
            implicitHeight: Tokens.dp(40)
            options: [
                { key: "light", text: Lang.t("light") },
                { key: "dark", text: Lang.t("dark") }
            ]
            current: Settings.dark ? "dark" : "light"
            onSelected: (key) => Settings.setDark(key === "dark")
        }

        Label {
            text: Lang.t("language")
            role: "caption"
            color: Tokens.textSecondary
        }
        Segmented {
            Layout.fillWidth: true
            implicitHeight: Tokens.dp(40)
            options: [
                { key: "zh", text: "中文" },
                { key: "en", text: "English" }
            ]
            current: Settings.language
            onSelected: (key) => Settings.setLanguage(key)
        }

        // ── 专注模式（判断方式、AI 总结在 设置 → 系统 里配置）──
        Surface {
            Layout.fillWidth: true
            implicitHeight: focusCol.implicitHeight + Tokens.spacingMd * 2
            mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusMd).background("#EB1A232C").border(Settings.focusMode ? Tokens.accent : Tokens.border, 1).shadow(true)

            VStack {
                id: focusCol
                anchors.fill: parent
                spacing: Tokens.spacingSm

                HStack {
                    spacing: Tokens.spacingSm

                    Icon {
                        name: "moon"
                        size: Tokens.dp(18)
                        color: Settings.focusMode ? Tokens.accent : Tokens.textSecondary
                        Layout.alignment: Qt.AlignVCenter
                    }
                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.dp(2)

                        Label {
                            text: Lang.t("focus_mode")
                            role: "body"
                            strong: true
                        }
                        Label {
                            text: Lang.t("focus_mode_desc")
                            role: "caption"
                            color: Tokens.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }
                    Toggle {
                        Layout.alignment: Qt.AlignVCenter
                        checked: Settings.focusMode
                        onToggled: (v) => Settings.setFocusMode(v)
                    }
                }

                Label {
                    visible: Settings.focusMode
                    text: Settings.focusLevel === "smart"
                          ? Lang.t("focus_level_smart") + " · " + Lang.t("focus_smart_desc")
                          : Lang.t("focus_level_traditional") + " · " + Lang.t("focus_traditional_desc")
                    role: "caption"
                    color: Settings.focusLevel === "smart" ? Tokens.accent : Tokens.textSecondary
                    wrapMode: Text.WordWrap
                    Layout.fillWidth: true
                }
            }
        }

        Label {
            text: Lang.t("focus_mode_cc_hint")
            role: "caption"
            color: Tokens.textSecondary
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }

        Label {
            text: Lang.t("wd_title")
            role: "caption"
            color: Tokens.textSecondary
        }

        Surface {
            id: wdCard
            Layout.fillWidth: true
            implicitHeight: wdCol.implicitHeight + Tokens.spacingMd * 2
            mod: Style.padding(Tokens.spacingMd).radius(Tokens.radiusMd).background("#EB1A232C").border(Tokens.border, 1).shadow(true)

            VStack {
                id: wdCol
                anchors.fill: parent
                spacing: Tokens.spacingSm

                HStack {
                    spacing: Tokens.spacingSm

                    Icon {
                        name: "store"
                        size: Tokens.dp(18)
                        color: Platform.waydroidReady ? Tokens.success : Tokens.textSecondary
                        Layout.alignment: Qt.AlignVCenter
                    }

                    VStack {
                        Layout.fillWidth: true
                        spacing: Tokens.dp(2)

                        Label {
                            text: Platform.androidBooting
                                  ? Lang.t("wd_booting") + "  "
                                    + Math.round(Platform.androidBootProgress * 100) + "%"
                                  : Platform.androidUsable ? Lang.t("wd_running")
                                  : Platform.waydroidState === "unsupported" ? Lang.t("wd_unsupported")
                                  : Platform.waydroidState === "notinstalled" ? Lang.t("wd_notinstalled")
                                  : Platform.waydroidReady ? Lang.t("wd_services_ready")
                                  : Lang.t("wd_stopped")
                            role: "body"
                            strong: true
                        }
                        Label {
                            visible: text !== ""
                            // 就绪/未就绪的分界就在这句话里：画面没出来不算能跑
                            text: Platform.androidBooting && Platform.androidPhaseDetail !== ""
                                  ? Platform.androidPhaseDetail
                                  : Platform.waydroidState === "unsupported" ? Lang.t("wd_hint_unsupported")
                                  : Platform.waydroidState === "notinstalled" ? Lang.t("wd_hint_notinstalled")
                                  : ""
                            role: "caption"
                            color: Platform.androidBooting ? Tokens.warning : Tokens.textSecondary
                            wrapMode: Text.WordWrap
                            Layout.fillWidth: true
                        }
                    }

                    Button {
                        visible: Platform.waydroidState !== "unsupported"
                                 && Platform.waydroidState !== "notinstalled"
                        Layout.alignment: Qt.AlignVCenter
                        kind: Platform.waydroidReady ? "secondary" : "primary"
                        title: Platform.waydroidReady ? Lang.t("wd_stop") : Lang.t("wd_start")
                        enabled: !Platform.waydroidBusy
                        onClicked: Platform.waydroidReady ? Platform.waydroidStop()
                                                           : Platform.waydroidStart()
                    }
                }

                // 安卓启动进度（真实值）：启动期间显示
                ProgressBar {
                    Layout.fillWidth: true
                    visible: Platform.androidBooting
                    value: Platform.androidBootProgress
                }

                // 多窗口模式下，安卓应用需要这组导航键才能返回 / 回主页
                HStack {
                    visible: Platform.waydroidReady
                    spacing: Tokens.spacingSm

                    Button {
                        title: Lang.t("wd_back")
                        kind: "secondary"
                        Layout.fillWidth: true
                        onClicked: Platform.waydroidKey("back")
                    }
                    Button {
                        title: Lang.t("wd_home")
                        kind: "secondary"
                        Layout.fillWidth: true
                        onClicked: Platform.waydroidKey("home")
                    }
                    Button {
                        title: Lang.t("wd_recents")
                        kind: "secondary"
                        Layout.fillWidth: true
                        onClicked: Platform.waydroidKey("recents")
                    }
                }
            }
        }

        // 屏幕键盘 / 媒体不再在这里重复放一遍 ——
        // 键盘已经是 Dock 上的常驻按钮，媒体也已经在内置应用里。
        HStack {
            spacing: Tokens.spacingSm

            Button {
                title: Lang.t("app_store")
                Layout.fillWidth: true
                onClicked: {
                    DesktopState.dockPopupVisible = false
                    DesktopState.openPanel("store", Lang.t("app_store"))
                }
            }
            Button {
                title: Lang.t("rescan")
                kind: "secondary"
                onClicked: Platform.scanUsb()
            }
        }
        }
    }
}
