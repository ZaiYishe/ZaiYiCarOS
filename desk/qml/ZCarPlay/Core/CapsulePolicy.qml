pragma Singleton
import QtQuick

/*!
    CapsulePolicy —— Dock 智能胶囊的显隐调度策略

    「渲染优先级 + 静默隐藏」的唯一裁决处，视图层只绑定 shown：

      shown = 悬停锁定(pinned) ∨ 交互冷却内(interactionFresh) ∨ 有任务队列(taskActive)

    · 任务队列（即"渲染优先级"）：胶囊形态优先级由 DockBar 承担
      （启动器 > 安装 > 媒体 App > 外部播放 > 音量），这里只裁决显 / 隐 ——
      任一任务活跃（媒体播放 / 安卓启动 / 安装中）胶囊保持常显；
      队列全空且静默无交互时自动隐藏（visible=false，零渲染成本）。
    · 竞态防护（三重）：
      1) epoch 代数计数 —— 冷却定时器触发时校验代数，过期事件直接丢弃；
      2) shown 是纯声明式绑定 —— 无命令式赋值，过渡动画中途反转由
         Behavior 自动重定向，不会出现状态撕裂；
      3) pinned 悬停锁 —— 指针仍在胶囊上时锁定显示，移出瞬间才重新计时，
         避免微抖动造成显隐闪烁。

    注意：Dock 任务栏本体常驻，不参与本策略。
*/
QtObject {
    id: policy

    readonly property bool shown: pinned || interactionFresh || taskActive

    /// 指针悬停在胶囊上（由视图层上报）
    property bool pinned: false

    /// 最近一次交互仍在冷却窗口内
    property bool interactionFresh: false

    /// 竞态防护代数：任何会改变可见性的动作都 +1
    property int epoch: 0
    /// 当前冷却计时对应的代数（触发时与 epoch 比对）
    property int pendingEpoch: 0

    /// 任务队列：胶囊的关联任务，任一活跃即常显
    readonly property bool taskActive:
        Media.active || Platform.externalMediaActive
        || Platform.androidBooting || Platform.installing

    /// 无任务且无交互时，静默多久后隐藏
    readonly property int idleHideMs: 2600

    readonly property Timer _idle: Timer {
        interval: policy.idleHideMs
        onTriggered: {
            // 过期触发（期间又有新交互，代数已变）—— 丢弃，防止旧定时器吞掉新状态
            if (policy.pendingEpoch !== policy.epoch)
                return
            policy.interactionFresh = false
        }
    }

    //! 主动唤起：悬停进入 / 音量变化等任何"用户在看着胶囊"的信号都调它
    function poke() {
        epoch++
        pendingEpoch = epoch
        interactionFresh = true
        _idle.restart()
    }

    //! 视图层上报悬停锁定（进入 true / 离开 false）
    function setPinned(v) {
        if (pinned === v)
            return
        pinned = v
        epoch++
        if (!v)
            poke()          // 移出后重新进入静默冷却
    }

    Component.onCompleted: poke()   // 首屏宽限：桌面起来先展示一轮再静默
}
