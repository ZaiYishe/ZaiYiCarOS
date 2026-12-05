# 09 · Intent 与 Agent 自动化（Intents / objectName / CLI）

> 上一节：[08 应用清单与打包](08-应用清单与打包.md) · 目录：[Develop.md](Develop.md)

ZUI 应用有两条被外部驱动的通道：

1. **Intent（首选）**：应用主动声明"我能做什么"，系统 / AI 直接调用，不碰界面；
2. **元素操控（兜底）**：Agent 读取真实界面树，按 `objectName` 模拟点击 / 输入 / 赋值。

两条都做好，应用才能被语音助手和 AI Agent 稳定使用。

---

## 1. Intent 是什么

Intent = 一个有名字、有参数、有实现的"能力"。

```qml
Intents.register({
    id: "notes.create",
    title: "新建笔记",
    description: "创建一条空笔记并返回它的 id",
    parameters: {
        type: "object",
        properties: { title: { type: "string" } },
        required: []
    },
    perform: function (params) {
        var note = store.create(params.title || "无标题")
        return { ok: true, id: note.id }
    }
})
```

注册之后：

```qml
Intents.invoke("notes.create", { title: "周末计划" })
// => { ok: true, intent: "notes.create", result: { ok: true, id: "note-1" } }
```

---

## 2. `Intents` API

| 方法 | 返回 | 说明 |
|---|---|---|
| `Intents.register(spec)` | `{ ok, id }` 或 `{ ok:false, code, message }` | 注册或覆盖 |
| `Intents.unregister(id)` | `{ ok, id }` | 注销 |
| `Intents.has(id)` | `bool` | 是否已注册 |
| `Intents.list()` | `array` | 元数据列表（可直接 JSON 序列化） |
| `Intents.invoke(id, params)` | `{ ok, intent, result }` / `{ ok:false, code, intent, message }` | 调用 |
| `Intents.clear()` | — | 清空（测试 / 热重载用） |
| `Intents.schemaVersion` | `"1.0"` | 协议版本（只读） |

`list()` 每项：`{ id, title, description, parameters, appId, available }`。

`invoke` 的错误码：

| code | 含义 |
|---|---|
| `unknown-intent` | 没注册过这个 id |
| `no-perform` | 注册了但 `perform` 不是函数 |
| `intent-failed` | `perform` 抛异常，`message` 是异常文本 |

### 2.1 `spec` 字段

| 字段 | 必填 | 默认 | 说明 |
|---|---|---|---|
| `id` | 是 | — | 全局唯一，建议 `<app>.<verb>` |
| `perform` | 是 | — | `function(params)`，返回值原样透传给调用方 |
| `title` | 否 | `id` | 给人看的名字 |
| `description` | 否 | `""` | 给 Agent 看的说明，写清楚"做了什么、返回什么" |
| `parameters` | 否 | `{type:"object", properties:{}}` | JSON Schema 子集 |
| `appId` | 否 | `"shell"` | 所属应用；应用内注册建议填自己的 id |

### 2.2 `perform` 的约定

```qml
perform: function (params) {
    // 1. 先校验参数，失败明确返回错误码
    if (!params || !params.path)
        return { ok: false, code: "bad-params", message: "缺少 path" }

    // 2. 做业务
    var ok = doSomething(params.path)

    // 3. 返回值保持可 JSON 序列化，别返回 QObject / 函数
    return ok ? { ok: true, path: params.path }
              : { ok: false, code: "failed", message: "原因" }
}
```

- **不要抛异常**：`invoke` 会包成 `intent-failed`，但错误信息对 Agent 不友好。
- **不要返回 QObject 实例**：JSON 序列化会丢字段，返回基本类型或普通对象。
- **耗时操作**：`perform` 是同步的。超过约 100ms 的操作建议立即返回
  `{ ok: true, started: true }`，结果通过 `Intents.list()` 里另一个查询 Intent 取回
  （参考 `files.search` 的"首次 started、同参数再查 done"模式）。

---

## 3. 在哪里注册

在入口根节点的 `Component.onCompleted` 里注册：

```qml
AppScaffold {
    id: app
    title: "记事本"

    property var myIntents: ["notes.create", "notes.search"]

    Component.onCompleted: {
        Intents.register({
            id: "notes.create",
            appId: "dev.zcarplay.notes",
            title: "新建笔记",
            perform: (p) => ({ ok: true, id: store.create(p && p.title) })
        })
        Intents.register({
            id: "notes.search",
            appId: "dev.zcarplay.notes",
            title: "搜索笔记",
            parameters: { type: "object", properties: { q: { type: "string" } } },
            perform: (p) => ({ ok: true, items: store.search(p.q) })
        })
    }

    Component.onDestruction: {
        for (var i = 0; i < myIntents.length; ++i)
            Intents.unregister(myIntents[i])
    }
}
```

### 3.1 应用没打开时也能被发现

`manifest.json` 里的 `intents` 是**元数据声明**：

```json
"intents": [
  {
    "id": "notes.create",
    "title": "新建笔记",
    "description": "创建一条空笔记并返回 id",
    "parameters": { "type": "object", "properties": { "title": { "type": "string" } } }
  },
  {
    "id": "notes.search",
    "title": "搜索笔记",
    "description": "按关键词搜索，返回笔记数组",
    "parameters": {
      "type": "object",
      "properties": { "q": { "type": "string" } },
      "required": ["q"]
    }
  }
]
```

系统可以通过 `system.listApps` 拿到已安装应用的声明，不需要先启动应用。
但**真正能被 `invoke` 调用，前提是应用已经运行并调用过 `Intents.register()`**。

设计建议：

- 声明里的 `id` 与代码里 `Intents.register()` 的 `id` 保持一致；
- `description` 写"做什么 + 需要什么参数 + 返回什么"；
- 高频能力（打开某个内容、新建、播放、搜索）优先做成 Intent，
  低频的编辑操作交给元素操控。

---

## 4. 系统内置 Intent

### 4.1 桌面 Shell（`desk/qml/main.qml`）

| Intent | 参数 | 说明 |
|---|---|---|
| `system.openApp` | `{ id }` | 按应用 id 打开 |
| `system.listApps` | — | 列出已安装应用 |
| `system.installPackage` | `{ path }` | 安装本地包（zip / deb / rpm / AppImage / tar.gz / apk） |
| `system.uninstallApp` | `{ id }` | 卸载 |
| `system.goHome` | — | 关闭当前应用回主屏第一页 |
| `system.closeApp` | — | 关闭当前应用 |
| `system.testWake` | — | 模拟语音唤醒（调试） |
| `files.list` | `{ dir }` | 列目录（有白名单限制） |
| `files.search` | `{ root, query }` | 首次返回 `started:true`，同参数再调返回 `done:true, items` |
| `files.open` | `{ path }` | 按后缀关联打开 |
| `files.saveTo` | `{ path }` | 复制进本地媒体库 |
| `files.delete` | `{ path }` | 删除文件（目录拒绝） |
| `files.pick` | `{ kind }` | 以选择模式打开文件管理器 |
| `files.setAssoc` | `{ ext, appId }` | 设置/清除后缀关联（`appId: ""` 清除） |

### 4.2 完整合成器额外提供

| Intent | 参数 | 说明 |
|---|---|---|
| `system.nextPage` | — | 主屏翻到下一页 |
| `system.prevPage` | — | 主屏翻到上一页 |

> 这两个只在 `system/qml/Main.qml`（完整车机）中注册，
> 原型 `desk/qml/main.qml` 里没有。

### 4.3 文件 API 的安全边界

`Files` 的浏览 / 搜索 / 复制 / 删除只作用于**用户内容目录白名单**
（下载、本地媒体库、安卓共享），主目录与 `/etc` 等系统目录一律不可访问，
由宿主强制校验。应用不要尝试绕过，也不要把关键数据放在白名单之外。

应用侧 API 见 `zui` 之外的门面单例：

```qml
import ZCarPlay.Core

Files.list(dir)                 // 同步，最多 2000 条
Files.search(root, query)       // 异步；结果在 Platform.searchResults + searchDone
Files.saveTo(path)              // 复制进媒体库
Files.open(item)                // 按后缀关联打开
Files.pick("image", function (item) { /* item 为 null = 取消 */ })
Files.urlOf(item)               // file:// 地址
```

`Files.pick` 的回调**只能引用单例**（`Settings` / `Files` / `Platform` 等），
不要捕获调用方组件 —— 打开文件面板会销毁调用方的组件实例。

### 4.4 接收"打开文件"参数

别的应用或文件管理器打开你的应用时，会通过
`DesktopState.runningArg` 传一个文件绝对路径：

```qml
import ZCarPlay.Core

AppScaffold {
    Component.onCompleted: {
        if (DesktopState.runningArg)
            loadFile(DesktopState.runningArg)
    }
}
```

---

## 5. 元素操控：`objectName` 是硬要求

当应用没声明 Intent，或需要操作只有界面、没有 API 的功能时，Agent 会：

1. `source` 读取应用包源码，理解页面结构；
2. `elements` / `tree` 拿到真实界面树；
3. `perform` + `click` / `input` / `set` 操作系统。

### 5.1 给可交互元素一个稳定名字

```qml
Button {
    objectName: "saveButton"       // 稳定、唯一、语义化
    title: "保存"
    onClicked: save()
}

TextField {
    objectName: "searchField"
}

Toggle {
    objectName: "wifiToggle"
}
```

命名建议：

- 小驼峰 + 用途：`saveButton`、`searchField`、`wifiToggle`；
- 列表项带上业务 key：`noteItem:42`、`tab:about`；
- **不要**用序号（`button1`、`button2`），页面一改就失效；
- 同一个页面内不要重名，Agent 取第一个匹配。

### 5.2 无障碍语义

```qml
Button {
    objectName: "deleteButton"
    title: "删除"
    Accessible.role: Accessible.Button
    Accessible.name: "删除当前笔记"
    Accessible.description: "不可撤销"
}
```

`Button` / `IconButton` / `Toggle` / `ListRow` / `Tabs` / `Segmented` 已内建
`Accessible.role` 与 `name`，自定义控件才需要手写。

### 5.3 Agent 看到的元素字段

`elements` 返回的每一项包含：

```
id（树内路径，如 root/0/2/1）    objectName      name（无障碍名 → objectName → text → title → 类型）
type（Button / Rectangle ...）    text            x / y / width / height / globalX / globalY
visible / enabled / opacity       interactive（有 clicked 信号或内部 MouseArea）
role（Accessible.role）           以及控件特有属性：title / value / checked / currentIndex / current / placeholderText / icon
```

`id` 是位置路径，页面一变就可能变；**`objectName` 才是跨版本稳定的选择器**。

---

## 6. 命令行调试

完整车机运行时（`zc-desktop`），可以在终端直接查看 Agent 视角：

```bash
zc-desktop --agent describe
zc-desktop --agent elements
zc-desktop --agent elements --depth 4
zc-desktop --agent tree
zc-desktop --agent intents
zc-desktop --agent perform '{"action":"invoke","intent":"system.openApp","params":{"id":"settings"}}'
zc-desktop --agent perform '{"action":"click","target":"appTile:settings"}'
zc-desktop --agent source '{"app":"zui:dev.zcarplay.notes"}'
zc-desktop --agent source '{"app":"zui:dev.zcarplay.notes","file":"main.qml"}'
```

| 命令 | 作用 |
|---|---|
| `describe` | 能力清单、动作示例、事件格式（schemaVersion 1.1） |
| `elements` | 拍平的元素列表（默认全深度） |
| `tree` | 树形结构（默认深度 12） |
| `intents` | 当前注册的全部 Intent 元数据 |
| `perform` | 执行 `invoke` / `click` / `input` / `set` |
| `source` | 只读应用包内文件；`app` 用 `zui:<manifest.id>` |

`watch`（页面变化订阅）是长连接推送，不走一次性 CLI：
外部 Agent 连接 `$XDG_RUNTIME_DIR/zcarplay-agent.sock` 后，**首帧必须先发送**
`AUTH <token>\n`（token 位于 `$XDG_RUNTIME_DIR/zcarplay/agent.token`，目录 0700 / 文件
0600；未通过鉴权的连接会被立即断开），之后再发送业务帧。例如

```text
AUTH 3f2c...
{"command":"watch","params":{"enabled":true,"intervalMs":400,"depth":-1}}
```

之后持续收到 `pageChanged` 事件（含 `seq` / `timestamp` / `elements` 快照）。

### 6.1 `perform` 请求格式

| 动作 | 请求 |
|---|---|
| invoke | `{"action":"invoke","intent":"notes.create","params":{"title":"x"}}` |
| click | `{"action":"click","target":"saveButton"}` |
| input | `{"action":"input","target":"searchField","value":"关键词"}` |
| set | `{"action":"set","target":"wifiToggle","property":"checked","value":true}` |

- `target` 可以是 `objectName`，也可以是 `elements[].id` 路径。
- `click` 注入真实鼠标事件（走正常事件派发链），界面会真实反馈。
- `input` 写 `text` 属性，适配 `TextInput` / `TextField`。
- `set` 写任意已声明属性；失败返回 `no-such-property` / `set-failed`。
- 找不到元素返回 `target-not-found`。

> 如果 QML 根对象没有实现 `agentPerform`，非元素类动作会返回 `not-implemented`。
> 内置桌面已经实现了 `agentPerform`（用于转发 invoke 等业务动作）。

---

## 7. 完整示例：一个可被 AI 驱动的记事本

```qml
import QtQuick
import QtQuick.Layouts
import ZUI

AppScaffold {
    id: app
    title: "记事本"

    property var notes: []
    property string query: ""

    function addNote(title) {
        var note = { id: "note-" + Date.now(), title: title || "无标题" }
        notes = notes.concat([note])
        return note
    }

    function search(keyword) {
        if (!keyword) return notes
        return notes.filter(function (n) {
            return n.title.toLowerCase().indexOf(keyword.toLowerCase()) >= 0
        })
    }

    Component.onCompleted: {
        Intents.register({
            id: "notes.create",
            appId: "dev.zcarplay.notes",
            title: "新建笔记",
            parameters: { type: "object", properties: { title: { type: "string" } } },
            perform: (p) => {
                var note = app.addNote(p && p.title)
                return { ok: true, id: note.id, title: note.title }
            }
        })
        Intents.register({
            id: "notes.search",
            appId: "dev.zcarplay.notes",
            title: "搜索笔记",
            parameters: {
                type: "object",
                properties: { q: { type: "string" } },
                required: ["q"]
            },
            perform: (p) => {
                if (!p || p.q === undefined)
                    return { ok: false, code: "bad-params", message: "缺少 q" }
                return { ok: true, query: p.q, items: app.search(p.q) }
            }
        })
    }

    Component.onDestruction: {
        Intents.unregister("notes.create")
        Intents.unregister("notes.search")
    }

    VStack {
        anchors.fill: parent
        anchors.margins: Tokens.spacingLg
        spacing: Tokens.spacingMd

        TextField {
            objectName: "searchField"
            Layout.fillWidth: true
            placeholderText: "搜索笔记"
            onTextChanged: app.query = text
        }

        Label {
            text: app.search(app.query).length + " 条结果"
            role: "caption"
            color: Tokens.textSecondary
        }

        Spacer {}

        Button {
            objectName: "newNoteButton"
            Layout.fillWidth: true
            title: "新建笔记"
            onClicked: app.addNote("")
        }
    }
}
```

---

## 8. 自检

- [ ] 每个主要功能都有对应 Intent，且 `description` 写清楚参数与返回
- [ ] Intent id 全局唯一，与 `manifest.intents[].id` 一致
- [ ] `perform` 返回可 JSON 序列化的普通对象
- [ ] 应用销毁时注销 Intent
- [ ] 所有可点击控件有稳定 `objectName`
- [ ] 用 `zc-desktop --agent intents` 能看到自己的能力
- [ ] 用 `zc-desktop --agent elements` 能按 `objectName` 找到关键控件

> 下一节：[10 设置、权限、通知与本机 AI](10-设置权限通知与本机AI.md)
