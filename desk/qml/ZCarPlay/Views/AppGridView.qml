import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

/*!
    AppGridView —— 应用页容器

    · 页数完全由实际应用数量决定（Apps.pageCount），不预置空槽位
    · 一个应用都没有时显示空态，而不是留一堆假图标
    · 页码双向同步：滑动写回状态；外部改页带动画切换
*/
Item {
    id: root

    property alias currentIndex: view.currentIndex
    property alias count: view.count

    C.SwipeView {
        id: view
        anchors.fill: parent
        visible: !Apps.isEmpty

        onCurrentIndexChanged: DesktopState.currentPage = currentIndex

        Repeater {
            model: Apps.pageCount

            delegate: AppPage {
                required property int index
                pageIndex: index
                pageApps: Apps.appsOnPage(index)
                onAppClicked: (app) => DesktopState.openApp(app)
            }
        }
    }

    // 空态氛围辉光（纯装饰）
    Rectangle {
        visible: Apps.isEmpty
        anchors.centerIn: parent
        anchors.verticalCenterOffset: -Tokens.dp(16)
        width: Tokens.dp(260)
        height: Tokens.dp(120)
        radius: height / 2
        color: Tokens.glowSoft
        opacity: 0.6
        z: -1
    }

    // 空态
    VStack {
        visible: Apps.isEmpty
        anchors.centerIn: parent
        spacing: Tokens.spacingSm

        Label {
            text: Lang.t("no_apps_title")
            role: "headline"
            Layout.alignment: Qt.AlignHCenter
        }
        Label {
            text: Lang.t("no_apps_hint")
            role: "caption"
            color: Tokens.textSecondary
            Layout.alignment: Qt.AlignHCenter
        }
    }

    // 外部改页时带动画切换
    Connections {
        target: DesktopState
        function onCurrentPageChanged() {
            if (view.currentIndex !== DesktopState.currentPage
                    && DesktopState.currentPage >= 0
                    && DesktopState.currentPage < view.count)
                view.currentIndex = DesktopState.currentPage
        }
    }

    // 页数变少时把当前页收回来
    Connections {
        target: Apps
        function onPageCountChanged() {
            if (DesktopState.currentPage >= Apps.pageCount)
                DesktopState.currentPage = Apps.pageCount - 1
        }
    }
}
