pragma Singleton
import QtQuick

/*!
    AI —— ZUI 的本机 AI 统一入口

    系统里自带两个本地模型（llama.cpp 推理引擎，OpenAI 兼容接口）：

        fast   Qwen3.5-0.8B  开机预热；空闲后退出内存，下次提问按需拉起，日常短问答 / 总结
        smart  Qwen2.5-1.5B  只在长文本 / 长上下文时自动拉起，空闲一段时间没人用会自动退出内存（休眠）

    应用只需要声明（manifest.json）：

        "ai": { "context": true, "model": "auto" }

    然后直接调用：

        const id = AI.ask("dev.zcarplay.hello", "帮我讲个笑话",
                          { context: true, maxTokens: 128 })

        Connections {
            target: AI
            function onChunk(requestId, delta) {
                if (requestId === myRequest) output.text += delta
            }
            function onDone(requestId, text, meta) {
                // meta => { model, elapsedMs, context, contextCount, cancelled }
            }
            function onFailed(requestId, message) {
                // 模型不可用 / 推理失败
            }
        }

    · context 缺省按 manifest 的 ai.context 声明；单次调用可以显式覆盖。
    · 不声明 context 的应用，请求完就丢掉历史，不占内存。
    · 声明了 context 的应用，历史按"时间 + 调用频次"算权重，
      冷下来的消息会被逐条淘汰，卸载应用时整段清除。
    · 没有宿主（纯 QML 预览）时异步回报失败，界面不会卡住。
*/
QtObject {
    id: ai

    //! 流式回复增量
    signal chunk(string requestId, string delta)
    //! 一次问答结束（文本完整，meta 带模型 / 耗时 / 上下文信息）
    signal done(string requestId, string text, var meta)
    //! 失败（引擎缺失、模型加载失败、请求错误…）
    signal failed(string requestId, string message)
    //! 服务 / 模型状态变化
    signal stateChanged()
    //! 某应用的上下文变化（写入、淘汰、清空）
    signal contextChanged(string appId)
    //! 某应用的前缀缓存预热开始 / 完成 / 失效
    signal warmChanged(string appId)

    readonly property var _host: {
        try {
            return (typeof Host !== "undefined" && Host !== null) ? Host : null
        } catch (e) {
            return null
        }
    }

    // 状态快照（由 Host 的信号 + 5 秒轮询维护，界面可直接绑定）
    property bool ready: false
    property bool binaryFound: false
    property string modelsRoot: ""
    property int idleSeconds: 300
    property int pending: 0
    property var models: []

    property int _seq: 0

    /*!
        发起一次问答，返回 requestId（形如 "ai-12"）。
        opts: { context, model: "auto"|"fast"|"smart", system,
                temperature, maxTokens, messages }
    */
    function ask(appId, prompt, opts) {
        const options = _copy(opts)
        const text = String(prompt === undefined || prompt === null ? "" : prompt)
        if (!_host) {
            const id = _localId()
            _failLater(id, "当前环境没有本机 AI 服务")
            return id
        }
        try {
            const id = _host.aiAsk(String(appId || ""), text, options)
            if (!id) {
                const fallbackId = _localId()
                _failLater(fallbackId, "AI 请求未启动")
                return fallbackId
            }
            return String(id)
        } catch (e) {
            const id = _localId()
            _failLater(id, String(e))
            return id
        }
    }

    /*!
        对话形式：messages = [{ role: "user"|"assistant"|"system", content }]
        历史不会自动拼接（除非 context 开启），最后一条 user 作为本次提问。
    */
    function chat(appId, messages, opts) {
        const options = _copy(opts)
        const list = Array.isArray(messages) ? messages : []
        options.messages = list
        let last = ""
        for (let i = list.length - 1; i >= 0; --i) {
            if (String(list[i].role || "") === "user") {
                last = String(list[i].content || "")
                break
            }
        }
        return ask(appId, last, options)
    }

    //! 取消一次请求（已生成的部分文本仍会通过 done 回来，meta.cancelled=true）
    function cancel(requestId) {
        if (!_host || !requestId)
            return
        try { _host.aiCancel(String(requestId)) } catch (e) {}
    }

    //! 服务状态：{ ready, binaryFound, root, idleSeconds, pending, models:[...] }
    function status() {
        if (_host) {
            try { return _host.aiStatus() } catch (e) {}
        }
        return { ready: false, binaryFound: false, root: "", idleSeconds: idleSeconds,
                 pending: 0, models: [] }
    }

    //! 各应用的上下文：[{ appId, name, count, weight, calls, model, updatedMs }]
    function contexts() {
        if (_host) {
            try { return _host.aiContexts() } catch (e) {}
        }
        return []
    }

    //! 单个应用的上下文：{ appId, name, declared, count, weight, calls, model }
    function contextInfo(appId) {
        if (_host) {
            try { return _host.aiContextInfo(String(appId || "")) } catch (e) {}
        }
        return { appId: String(appId || ""), name: String(appId || ""),
                 declared: false, count: 0, weight: 0, calls: 0, model: "" }
    }

    //! 应用是否显式声明了"需要上下文"
    function declaredContext(appId) {
        return contextInfo(appId).declared === true
    }

    //! 清空某应用的历史
    function clearContext(appId) {
        if (!_host)
            return
        try { _host.aiClearContext(String(appId || "")) } catch (e) {}
    }

    /*!
        预热应用声明的前缀缓存（manifest.ai.system + ai.warmup）。
        打开应用时调用即可，无需等待模型就绪；返回后状态通过 warmChanged 通知。
    */
    function prewarm(appId) {
        if (!_host)
            return
        try { _host.aiPrewarm(String(appId || "")) } catch (e) {}
    }

    //! 丢弃预热标记（模型不重启，下次 prewarm 重新写入）
    function clearWarm(appId) {
        if (!_host)
            return
        try { _host.aiClearWarm(String(appId || "")) } catch (e) {}
    }

    //! 预热状态：{ declared, declaredTokens, warming, warmed, model, tokens, chars, ageMs }
    function warmInfo(appId) {
        if (_host) {
            try { return _host.aiWarmInfo(String(appId || "")) } catch (e) {}
        }
        return { appId: String(appId || ""), declared: false, declaredTokens: 0,
                 warming: false, warmed: false, model: "", tokens: 0, chars: 0 }
    }

    //! 唤醒 / 休眠模型（model: "fast" | "smart"）；休眠 1.5B 就是把它请出内存
    function wake(model) {
        if (_host) {
            try { _host.aiSetModelActive(String(model || ""), true) } catch (e) {}
        }
    }

    function sleep(model) {
        if (_host) {
            try { _host.aiSetModelActive(String(model || ""), false) } catch (e) {}
        }
    }

    //! 空闲多久后让按需模型休眠（秒，30–3600）
    function setIdleSeconds(seconds) {
        const value = Math.max(30, Math.min(3600, Number(seconds || 300)))
        idleSeconds = value
        if (_host) {
            try { _host.aiSetIdleSeconds(value) } catch (e) {}
        }
    }

    //! 模型槽位快照：{ key, label, state, resident, port, bytes, error, modelFound }
    function modelInfo(key) {
        for (let i = 0; i < models.length; ++i) {
            if (String(models[i].key) === String(key))
                return models[i]
        }
        return null
    }

    //! 拉一次最新状态（设置页 / 调试用；Host 的状态信号也会自动刷新）
    function refreshStatus() {
        if (!_host) {
            ready = false
            binaryFound = false
            modelsRoot = ""
            pending = 0
            models = []
            return
        }
        try {
            const s = _host.aiStatus()
            ready = s.ready === true
            binaryFound = s.binaryFound === true
            modelsRoot = String(s.root || "")
            idleSeconds = Number(s.idleSeconds || 300)
            pending = Number(s.pending || 0)
            models = s.models || []
        } catch (e) {}
    }

    function _copy(opts) {
        const out = {}
        if (opts) {
            for (const key in opts)
                out[key] = opts[key]
        }
        return out
    }

    function _localId() {
        return "ai-local-" + (++ai._seq)
    }

    // 回调放到下一轮事件循环，保证调用方先拿到 requestId、先连好信号
    function _failLater(requestId, message) {
        Qt.callLater(function() { ai.failed(requestId, message) })
    }

    Component.onCompleted: refreshStatus()

    property Connections _hostConn: Connections {
        target: ai._host

        function onAiChunk(requestId, delta) {
            ai.chunk(requestId, delta)
        }
        function onAiDone(requestId, text, meta) {
            ai.pending = Math.max(0, ai.pending - 1)
            ai.done(requestId, text, meta)
        }
        function onAiFailed(requestId, message) {
            ai.pending = Math.max(0, ai.pending - 1)
            ai.failed(requestId, message)
        }
        function onAiStateChanged() {
            ai.refreshStatus()
            ai.stateChanged()
        }
        function onAiContextChanged(appId) {
            ai.contextChanged(appId)
        }
        function onAiWarmChanged(appId) {
            ai.warmChanged(appId)
        }
    }

    // 模型空闲计时 / 加载耗时的展示靠它保持新鲜
    property Timer _poll: Timer {
        interval: 5000
        repeat: true
        running: ai._host !== null
        onTriggered: ai.refreshStatus()
    }
}
