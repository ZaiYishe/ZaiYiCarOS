import QtQuick
import ZUI
import ZCarPlay

/*!
    PromptLayer —— 全局「提示」面板的承载层

    覆盖 Dock 右侧的内容区（和内置应用、客户端窗口同一块区域）。
    任何时候调用 Prompts.show({...})，面板就从下往上滑入；
    Prompts.dismiss() 滑出。

    · 半透明遮罩只盖内容区，不压 Dock；点空白处在可关闭时收起面板。
    · 复杂内容（图片 / 输入框）通过 Prompts.show({ content: 组件 }) 注入。
*/
Item {
    id: root

    // 遮罩：上浅下深的墨色渐变，压住背景又不闷
    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop { position: 0.0; color: Qt.rgba(0.01, 0.02, 0.03, 0.34) }
            GradientStop { position: 1.0; color: Qt.rgba(0.01, 0.02, 0.03, 0.62) }
        }
        opacity: Prompts.visible ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: Tokens.durationBase } }

        MouseArea {
            anchors.fill: parent
            onClicked: if (Prompts.dismissible) Prompts.dismiss()
        }
    }

    // 面板底缘的主色氛围光（装饰，不拦截事件）
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Tokens.dp(4)
        width: prompt.width + Tokens.spacingXl * 4
        height: Tokens.dp(110)
        radius: height / 2
        color: Tokens.glowSoft
        opacity: Prompts.visible ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: Tokens.durationBase } }
    }

    // 面板本体：底部居中，从下往上滑入
    Prompt {
        id: prompt
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Tokens.spacingXl

        width: Math.min(implicitWidth, root.width - Tokens.spacingXl * 2)
        maxHeight: root.height - Tokens.spacingXl * 2

        shown: Prompts.visible
        icon: Prompts.icon
        iconSource: Prompts.iconSource
        iconColor: Prompts.iconColor
        title: Prompts.title
        text: Prompts.text
        confirmText: Prompts.confirmText
        confirmKind: Prompts.confirmKind
        jumpText: Prompts.jumpText

        onConfirmed: Prompts.confirm()
        onJumped: Prompts.jump()

        Loader { sourceComponent: Prompts.content }
    }
}
