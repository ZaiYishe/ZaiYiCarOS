pragma Singleton
import QtQuick

/*!
    Intents —— 应用 Intent 注册表（对标 Apple Intelligence 的 App Intent）

    这是 ZUI 对外暴露的**唯一动作入口**：应用把"能做什么"声明成 Intent，
    系统 / AI Agent 通过统一协议发现并调用，不需要知道应用内部实现。

    ── 注册 ───────────────────────────────────────────────────
        Intents.register({
            id: "notes.create",                 // 全局唯一，建议 "<app>.<verb>"
            title: "新建笔记",                   // 给人和 Agent 看
            description: "创建一条空笔记并返回它的 id",
            parameters: {                       // JSON Schema 子集（可选）
                type: "object",
                properties: { title: { type: "string" } },
                required: []
            },
            perform: function (params) {         // 真正干活的地方
                return { ok: true, id: "note-1" }
            }
        })

    ── 调用 ───────────────────────────────────────────────────
        Intents.invoke("notes.create", { title: "周末计划" })
        // => { ok: true, intent: "notes.create", result: { ok: true, id: "note-1" } }

    ── 前向兼容约定 ───────────────────────────────────────────
    · 本文件只负责"注册 / 查找 / 调用"，不包含任何业务逻辑；
    · 新增能力 = 新增一次 register()，无需改动 Shell 或 AgentBridge；
    · perform 的返回值原样透传给 Agent，建议使用 { ok, ... } 结构；
    · 同一 id 重复注册视为"升级实现"，后来的覆盖先前的。

    ── 声明不完整时的降级操控 ─────────────────────────────────
    Intent 是首选路径，但**不是唯一路径**。应用没有（或只声明了一部分）
    Intent 时，Agent 仍可以：
      · source 命令读取应用包源码，先"读懂"页面结构；
      · watch 命令订阅页面变化 —— 每次换页 / 状态更新都会收到结构快照；
      · click / input / set 按 objectName 模拟真人操作，界面实时反馈。
    所以请给所有可交互元素设置稳定的 objectName —— 这是降级操控的基础。
*/
QtObject {
    id: registry

    //! 协议版本：Agent 侧据此判断字段兼容性
    readonly property string schemaVersion: "1.0"

    // 内部存储
    property var _entries: ({})     // id -> spec
    property var _order: []

    /*!
        注册（或覆盖）一个 Intent。

        必填：id、perform
        可选：title / description / parameters / appId

        返回：{ ok: true, id } 或 { ok: false, code, message }
    */
    function register(spec) {
        if (!spec || typeof spec.id !== "string" || spec.id === "")
            return { ok: false, code: "invalid-id", message: "Intent 必须提供非空 id" }
        if (typeof spec.perform !== "function")
            return { ok: false, code: "invalid-perform", message: "Intent 必须提供 perform(params)" }

        var entry = {
            id: spec.id,
            title: spec.title !== undefined ? spec.title : spec.id,
            description: spec.description !== undefined ? spec.description : "",
            parameters: spec.parameters !== undefined ? spec.parameters
                                                       : { type: "object", properties: {} },
            appId: spec.appId !== undefined ? spec.appId : "shell",
            perform: spec.perform
        }

        if (_entries[spec.id] === undefined)
            _order = _order.concat([spec.id])

        var next = {}
        for (var key in _entries)
            next[key] = _entries[key]
        next[spec.id] = entry
        _entries = next

        return { ok: true, id: spec.id }
    }

    //! 注销一个 Intent（应用退出 / 卸载时调用）
    function unregister(id) {
        if (_entries[id] === undefined)
            return { ok: false, code: "unknown-intent", message: "未注册: " + id }
        var next = {}
        for (var key in _entries)
            if (key !== id)
                next[key] = _entries[key]
        _entries = next
        _order = _order.filter(function (item) { return item !== id })
        return { ok: true, id: id }
    }

    //! 清空（测试 / 应用热重载时用）
    function clear() {
        _entries = ({})
        _order = []
    }

    //! 是否已注册
    function has(id) {
        return _entries[id] !== undefined
    }

    /*!
        列出全部 Intent 的**元数据**（不含 perform 函数，可直接 JSON 序列化）。
        每项：{ id, title, description, parameters, appId, available }
    */
    function list() {
        var out = []
        for (var i = 0; i < _order.length; ++i) {
            var entry = _entries[_order[i]]
            if (entry === undefined)
                continue
            out.push({
                id: entry.id,
                title: entry.title,
                description: entry.description,
                parameters: entry.parameters,
                appId: entry.appId,
                available: typeof entry.perform === "function"
            })
        }
        return out
    }

    /*!
        调用一个 Intent。

        params 会原样传给 perform；返回值统一包装：
            { ok: true,  intent, result }
            { ok: false, code: "unknown-intent" | "no-perform" | "intent-failed",
              intent, message }
    */
    function invoke(id, params) {
        var entry = _entries[id]
        if (entry === undefined)
            return { ok: false, code: "unknown-intent", intent: id,
                     message: "未注册的 Intent: " + id }
        if (typeof entry.perform !== "function")
            return { ok: false, code: "no-perform", intent: id }

        try {
            var result = entry.perform(params !== undefined ? params : {})
            return { ok: true, intent: id, result: result === undefined ? null : result }
        } catch (e) {
            return { ok: false, code: "intent-failed", intent: id, message: String(e) }
        }
    }
}
