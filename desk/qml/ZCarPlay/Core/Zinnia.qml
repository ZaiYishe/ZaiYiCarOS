pragma Singleton
import QtQuick
import ZUI

/*!
    Zinnia —— 语音助手（本机 Agent）

    这里只做一件事：把一句话交给本机千问模型，并让它通过
    **已有的 Agent 工具链**（Intents + AgentBridge 元素结构）完成任务。

    · 模型固定走 fast 槽位（千问），不做视觉 / 截图；
    · 页面信息来自 AgentBridge 的元素树，动作来自 Intent；
    · 系统提示词会声明：Zinnia 的请求暂时由千问处理。

    用法：
        Zinnia.ask("把空调调到 24 度")
        // 结果通过 reply(text) / failed(message) 异步返回
        // 每次工具调用通过 toolCalled(id, result) 通知
*/
QtObject {
    id: zinnia

    //! 与 AiService::isZinniaApp() 对齐的 appId
    readonly property string appId: "system.zinnia"

    //! 最多几轮工具调用，防止小模型陷入循环
    readonly property int maxRounds: 3
    //! 工具清单的字符上限（fast 槽位上下文 4096，留出对话空间）
    readonly property int maxToolsChars: 2800

    property bool busy: false
    property int round: 0
    property string requestId: ""

    property string _buffer: ""
    property var _messages: []

    //! 最终回答（已去掉工具调用标记）
    signal reply(string text)
    //! 失败（模型不可用 / 推理失败）
    signal failed(string message)
    //! 执行了一次工具调用
    signal toolCalled(string id, var result)

    /*!
        让 Zinnia 处理一句话，返回 requestId。
        正在处理时会取消上一次请求。
    */
    function ask(text) {
        const prompt = String(text === undefined || text === null ? "" : text).trim()
        if (prompt === "")
            return ""
        if (busy) {
            const old = requestId
            requestId = ""
            if (old !== "")
                AI.cancel(old)
        }

        busy = true
        round = 0
        _flow += 1
        _buffer = ""
        _messages = [{ role: "user", content: prompt }]
        return _send()
    }

    //! 唤醒词命中时调用：把 fast 模型拉进内存（不产生对话请求）
    function prewarm() {
        AI.wake("fast")
    }

    function _send() {
        requestId = AI.chat(appId, _messages, {
            model: "fast",          // 固定 fast 槽位：Zinnia 只走千问这一条模型路径
            context: false,
            temperature: 0.4,
            maxTokens: 512,
            system: _systemPrompt()
        })
        return requestId
    }

    function _systemPrompt() {
        // 与 fixed_model/chat_template.jinja 的 tools 段保持一致，模型才会按原生格式调用
        return "当前你在替语音助手 Zinnia 处理一句话：回答简短、口语化，先给结论。"
             + "车机页面信息由 AgentBridge 的元素树提供（objectName / id 路径），"
             + "不是图片或截图，不要请求看图。\n\n"
             + "# Tools\n\nYou have access to the following functions:\n\n<tools>\n"
             + _toolsJson()
             + "\n</tools>\n\n"
             + "If you choose to call a function ONLY reply in the following format with NO suffix:\n\n"
             + "<tool_call>\n<function=example_function_name>\n<parameter=example_parameter_1>\n"
             + "value_1\n</parameter>\n</function>\n</tool_call>\n\n"
             + "<IMPORTANT>\nReminder:\n"
             + "- 只调用与用户请求直接相关的工具，一次只调用一个；\n"
             + "- 必须按上面的 XML 格式，且写全必填参数；\n"
             + "- 可以在工具调用前用一句自然语言说明，但不要在调用后补话；\n"
             + "- 没有合适的工具时直接回答，不要向用户提工具调用本身。\n"
             + "</IMPORTANT>"
    }

    // 把 Intents 注册表展开成模型认识的工具清单；超长时从尾部裁剪
    function _toolsJson() {
        const list = Intents.list()
        const tools = []
        for (let i = 0; i < list.length; ++i) {
            const item = list[i]
            if (!item || item.available === false || item.id === "zinnia.ask")
                continue
            tools.push({
                type: "function",
                function: {
                    name: String(item.id),
                    description: String(item.title || "")
                                 + (item.description ? "：" + String(item.description) : ""),
                    parameters: item.parameters || { type: "object", properties: {} }
                }
            })
        }
        let json = JSON.stringify(tools)
        while (tools.length > 1 && json.length > maxToolsChars) {
            tools.pop()
            json = JSON.stringify(tools)
        }
        return json
    }

    // 破坏性 / 高权限动作：必须先让用户看到真实参数并确认再执行。
    // 只读与导航类（files.list、媒体控制、打开应用…）保持自动执行，不影响体验。
    readonly property var confirmIntents: [
        "system.installPackage", "system.uninstallPackage", "system.uninstallApp",
        "files.delete", "files.saveTo"
    ]

    // 当前回合序号：ask() 自增，旧的确认回调据此作废，避免用户重新发问后
    // 上一轮残留的确认框还能触发操作。
    property int _flow: 0

    function _needsConfirm(name) {
        if (confirmIntents.indexOf(String(name)) >= 0)
            return true
        // 任何 security* 动作都涉及防护策略，一律先确认。
        return String(name).indexOf("security") === 0
    }

    // 确认框是富文本：不可信来源（文件名 / 歌曲标题 / 通知内容）可能拼出
    // 标签，展示前必须转义，确保用户看到的就是真实参数。
    function _escapeHtml(text) {
        return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;")
                           .replace(/>/g, "&gt;").replace(/"/g, "&quot;")
    }

    function _argsText(args) {
        try {
            return _escapeHtml(JSON.stringify(args || {}))
        } catch (e) {
            return _escapeHtml(String(args))
        }
    }

    function _runTool(name, args) {
        let result = null
        try {
            result = Intents.invoke(name, args)
        } catch (e) {
            result = { ok: false, code: "intent-failed", message: String(e) }
        }
        toolCalled(name, result)
        return "<tool_response>\n"
             + JSON.stringify({ tool: name, result: result })
             + "\n</tool_response>\n"
    }

    function _finish(text) {
        const full = String(text === undefined || text === null ? "" : text)
        const calls = _parseToolCalls(full)

        if (calls.length > 0 && round < maxRounds) {
            _runCalls(_flow, full, calls, 0, "")
            return
        }

        busy = false
        requestId = ""
        reply(_stripToolCalls(full))
    }

    // 依次执行工具调用；遇到需要确认的动作先暂停，等用户选择后继续：
    // 「允许」执行并把结果回灌给模型，「拒绝」把拒绝结果回灌，对话照常继续。
    function _runCalls(flow, full, calls, index, responses) {
        if (flow !== _flow)
            return
        let acc = responses
        for (let i = index; i < calls.length; ++i) {
            const call = calls[i]
            if (_needsConfirm(call.name)) {
                _confirmCall(flow, full, calls, i, acc, call)
                return
            }
            acc += _runTool(call.name, call.args)
        }
        _continueConversation(full, acc)
    }

    function _confirmCall(flow, full, calls, index, acc, call) {
        Prompts.show({
            icon: "shield-exclamation",
            iconColor: Tokens.danger,
            title: Lang.t("zinnia_confirm_title"),
            // 展示的是即将真实执行的参数，不是模型的描述文本。
            text: Lang.t("zinnia_confirm_body", _escapeHtml(call.name),
                         _argsText(call.args)),
            confirmText: Lang.t("zinnia_confirm_allow"),
            confirmKind: "danger",
            jumpText: Lang.t("zinnia_confirm_deny"),
            dismissible: false,             // 只能选「允许 / 拒绝」，避免流程悬挂
            onConfirm: () => {
                if (flow !== zinnia._flow)
                    return
                zinnia._runCalls(flow, full, calls, index + 1,
                                 acc + zinnia._runTool(call.name, call.args))
            },
            onJump: () => {
                if (flow !== zinnia._flow)
                    return
                const denied = { ok: false, code: "user-denied",
                                 message: Lang.t("zinnia_denied") }
                zinnia.toolCalled(call.name, denied)
                zinnia._runCalls(flow, full, calls, index + 1,
                                 acc + "<tool_response>\n"
                                 + JSON.stringify({ tool: call.name, result: denied })
                                 + "\n</tool_response>\n")
            }
        })
    }

    function _continueConversation(full, responses) {
        // 把工具结果按 Qwen 的多步工具格式回灌，再让模型总结
        _messages = _messages.concat([
            { role: "assistant", content: full },
            { role: "user", content: responses.trim() }
        ])
        round += 1
        _buffer = ""
        requestId = ""
        _send()
    }

    // Qwen3.5 的原生工具调用格式：
    // <tool_call><function=name><parameter=key>value</parameter></function></tool_call>
    function _parseToolCalls(text) {
        const out = []
        const block = /<tool_call>([\s\S]*?)<\/tool_call>/g
        let match
        while ((match = block.exec(text)) !== null) {
            const body = match[1]
            const fn = /<function=([^>\s]+)>([\s\S]*?)<\/function>/.exec(body)

            // 固定模板是 XML；兼容个别情况下模型给出的 JSON 形式
            if (!fn) {
                try {
                    const obj = JSON.parse(body.trim())
                    if (obj && obj.name)
                        out.push({ name: String(obj.name),
                                   args: obj.arguments || obj.parameters || {} })
                } catch (e) {}
                continue
            }

            const args = {}
            const param = /<parameter=([^>\s]+)>([\s\S]*?)<\/parameter>/g
            let pm
            while ((pm = param.exec(fn[2])) !== null) {
                const key = String(pm[1]).trim()
                const raw = String(pm[2]).trim()
                let value = raw
                if (raw.charAt(0) === "{" || raw.charAt(0) === "[") {
                    try { value = JSON.parse(raw) } catch (e) { value = raw }
                }
                args[key] = value
            }
            out.push({ name: String(fn[1]).trim(), args: args })
        }
        return out
    }

    function _stripToolCalls(text) {
        return String(text || "").replace(/<tool_call>[\s\S]*?<\/tool_call>/g, "").trim()
    }

    property Connections _aiConn: Connections {
        target: AI

        function onChunk(reqId, delta) {
            if (reqId === zinnia.requestId)
                zinnia._buffer += delta
        }
        function onDone(reqId, text, meta) {
            if (reqId !== zinnia.requestId)
                return
            zinnia._finish(text !== undefined && text !== null && text !== ""
                           ? text : zinnia._buffer)
        }
        function onFailed(reqId, message) {
            if (reqId !== zinnia.requestId)
                return
            zinnia.busy = false
            zinnia.requestId = ""
            zinnia.failed(String(message || "AI 请求失败"))
        }
    }

    // 作为 Agent 的入口：外部 Agent 可以经 Intents.invoke("zinnia.ask") 把话交给 Zinnia
    Component.onCompleted: {
        Intents.register({
            id: "zinnia.ask",
            title: "让 Zinnia 处理一句话",
            description: "把用户的话交给语音助手 Zinnia；当前由本机千问代答，"
                         + "并通过 Agent 工具链执行车机操作",
            parameters: {
                type: "object",
                properties: { text: { type: "string" } },
                required: ["text"]
            },
            appId: zinnia.appId,
            perform: function (params) {
                const text = params && params.text !== undefined ? String(params.text) : ""
                return { ok: true, requestId: zinnia.ask(text) }
            }
        })
    }
}
