# ZUI 开发者快速起手

> 写给**从没接触过 QML** 的你。跟着做完，你会得到一个能在车机上安装运行、
> 能被 AI Agent 调用的 ZUI 应用，并知道下一步该查哪篇文档。

---

## 0. 读完这一篇，你能做到

- 在电脑上把 ZUI 示例跑起来（不需要车机）；
- 看懂一个 ZUI 页面的每一行；
- 自己加一个按钮、一个开关、一个提示；
- 打包成 `.zip` 装进车机；
- 知道要做某个功能时，去翻哪个板块。

时间不够时，先做第 1~5 节；第 6 节打包留到最后。

---

## 1. 30 秒认识 ZUI

ZUI 是 Zaiyi CarOS 的界面框架。你只写 QML（一种描述界面的语言），
ZUI 负责皮肤、动效、深浅色、分辨率适配、系统能力。

```
你的应用（.zip）
├── manifest.json     ← 应用身份证：id、名字、入口、权限
├── main.qml          ← 入口页面
└── 其它 .qml / 图片  ← 你的代码和资源
        │
        ▼
   ZUI（zui/ZUI/）    ← 组件 + 设计令牌 + 系统单例
        │
        ▼
   Zaiyi CarOS 车机      ← 窗口、安装、权限、AI、Agent
```

三个必须记住的名字：

| 名字 | 是什么 | 怎么用 |
|---|---|---|
| `Tokens` | 设计变量表（颜色/间距/圆角/字号/时长） | `color: Tokens.textPrimary` |
| `AppScaffold` | 页面骨架（顶栏 + 内容区） | 每个应用根节点 |
| `Prompts` | 系统提示面板 | `Prompts.show({ ... })` |

> 为什么不能直接写 `color: "white"`？因为车机有深浅色主题和不同分辨率，
> 写死颜色/像素在另一台车上就会花。规则：**尺寸套 `Tokens.dp()`，颜色取 `Tokens.xxx`。**

---

## 2. 准备环境

只需要两样：

1. **Qt 6.5 以上**（推荐 6.8.3），装好后在 `bin/` 里能找到 `qml` 和 `qmllint`；
2. 一个文本编辑器（VS Code 即可）。

检查：

```bash
qml --version
qmllint --version
```

如果命令不存在，把 Qt 的 `bin` 目录加进 PATH，或后面用绝对路径调用。

> 你**不需要**安装编译器、不需要写 C++、不需要启动整个车机系统。

---

## 3. 五分钟跑起来

### 3.1 复制示例

把 `zui/examples/hello/` 整个复制到工作目录，例如 `d:\ZaiyiCarOS\myapp\`：

```
myapp/
├── main.qml
└── manifest.json
```

### 3.2 新建预览入口

在 `main.qml` **同一目录**新建 `dev.qml`（只用于电脑预览，不要打包）：

```qml
import QtQuick
import ZUI

AppWindow {
    width: 1194
    height: 834
    source: "main.qml"
}
```

`AppWindow` 是一个无系统标题栏的圆角窗口，尺寸取设计基准 `1194×834`。

### 3.3 运行

关键是 `-I` 指向 **`zui/` 目录**（不是 `zui/ZUI/`），这样 Qt 才能找到 `ZUI` 模块。

**Windows PowerShell**

```powershell
cd "d:\ZaiyiCarOS\myapp"
& "C:\Qt\6.8.3\mingw_64\bin\qml.exe" -I "d:\ZaiyiCarOS\zui" dev.qml
```

**Linux**

```bash
cd myapp
~/Qt/6.8.3/gcc_64/bin/qml -I /path/to/repo/zui dev.qml
```

**macOS**

```bash
cd myapp
~/Qt/6.8.3/macos/bin/qml -I /path/to/repo/zui dev.qml
```

看到窗口和 "Hello, ZUI!!" 就成了。

### 3.4 报错了？

| 错误 | 原因 | 修法 |
|---|---|---|
| `module "ZUI" is not installed` | `-I` 指错 | 指到 `zui/`，里面应直接有 `ZUI/qmldir` |
| 窗口一片黑 | 页面没有可见内容 | 先按下面的最小示例试 |
| `qml` 不是命令 | Qt 没进 PATH | 用绝对路径 |
| 中文方块 | 缺中文字体 | Linux 装 `fonts-noto-cjk` |

更多见 [11 调试、文案与常见问题](11-调试文案与常见问题.md)。

---

## 4. 逐行读懂第一个应用

先看一个**最小可用**的页面（比示例更短）：

```qml
import QtQuick
import QtQuick.Layouts
import ZUI

AppScaffold {
    title: "我的第一个应用"

    Label {
        anchors.centerIn: parent
        text: "你好，ZUI"
        role: "title"
    }
}
```

逐行解释：

| 行 | 含义 |
|---|---|
| `import QtQuick` | 引入 QML 基础类型（`Item`、`Rectangle`、`Text`…） |
| `import QtQuick.Layouts` | 引入布局类型（`Layout.*`、`StackLayout`） |
| `import ZUI` | 引入 ZUI 的 20 个组件和 9 个单例 |
| `AppScaffold { ... }` | 创建一个页面骨架，根节点就是整页 |
| `title: "..."` | 给 `AppScaffold` 的标题属性赋值，显示在 64dp 顶栏 |
| `Label { ... }` | 子对象，自动成为 `AppScaffold` 的内容 |
| `anchors.centerIn: parent` | 相对父项居中 |
| `text: "你好，ZUI"` | 文本内容 |
| `role: "title"` | 用标题字号（30px、加粗、字距略宽） |

### 4.1 属性、绑定、信号

QML 只有三个概念要现在掌握：

**① 属性**：对象的状态。

```qml
Label {
    text: "未命名"
    color: Tokens.textSecondary
}
```

**② 绑定**：值会跟着别人变。

```qml
property int count: 0

Label {
    text: "点击次数：" + count    // count 一变，文字自动更新
}
```

**③ 信号**：事情发生了。

```qml
Button {
    title: "点我"
    onClicked: count++           // 点击信号 → 执行代码
}
```

组合起来就是一个能交互的页面：

```qml
AppScaffold {
    id: app
    title: "计数器"

    property int count: 0

    VStack {
        anchors.centerIn: parent
        spacing: Tokens.spacingLg

        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: app.count
            role: "title"
        }

        Button {
            title: "点我 +1"
            onClicked: app.count++
        }
    }
}
```

> `id: app` 给根节点起名，子项才能用 `app.count` 引用它。
> `id` 只在当前文件内有效。

### 4.2 官方示例里还有什么

打开 [zui/examples/hello/main.qml](../zui/examples/hello/main.qml)，
它多做了 4 件事（每一项都能单独删掉）：

| 功能 | 代码位置 | 对应文档 |
|---|---|---|
| 读系统设置（是否显示问候语、样式） | `Component.onCompleted` 里的 `AppSettings.get` | [10](10-设置权限通知与本机AI.md) |
| 注册一个可被 AI 调用的能力 `hello.greet` | `Intents.register` | [09](09-Intent与Agent.md) |
| 发送一条系统通知 | `Notifier.post` | [10](10-设置权限通知与本机AI.md) |
| 调用本机大模型并流式显示 | `AI.ask` + `Connections` | [10](10-设置权限通知与本机AI.md) |

---

## 5. 动手改三处

### 5.1 改标题和文字

```qml
AppScaffold {
    title: "路况播报"          // ← 改这里

    Label {
        anchors.centerIn: parent
        text: "前方 2 公里拥堵"   // ← 改这里
        role: "title"
    }
}
```

保存后 `qml` 会自动重载（Qt 6 支持热重载），窗口标题立刻变。

### 5.2 加一个卡片和按钮

```qml
AppScaffold {
    title: "路况播报"

    VStack {
        anchors.fill: parent
        anchors.margins: Tokens.spacingLg
        spacing: Tokens.spacingLg

        Surface {
            Layout.fillWidth: true
            mod: Style.padding(Tokens.spacingLg)
                      .radius(Tokens.radiusLg)
                      .background(Tokens.surface)
                      .shadow(true)

            VStack {
                Label { text: "前方 2 公里拥堵"; role: "headline" }
                Label {
                    Layout.fillWidth: true
                    text: "预计通行时间增加 6 分钟"
                    role: "caption"
                    color: Tokens.textSecondary
                }
            }
        }

        Spacer {}

        Button {
            Layout.fillWidth: true
            title: "重新规划路线"
            onClicked: Prompts.show({
                title: "已重新规划",
                text: "新路线避开拥堵路段。"
            })
        }
    }
}
```

这里出现了 4 个新东西：

| 写法 | 作用 | 文档 |
|---|---|---|
| `VStack` | 纵向排列，子项用 `Layout.*` 控制大小 | [03](03-布局与容器.md) |
| `Surface` + `mod: Style...` | 卡片：内边距 / 圆角 / 背景 / 阴影 | [02](02-设计令牌与主题.md) |
| `Spacer {}` | 弹性占位，把按钮推到底部 | [03](03-布局与容器.md) |
| `Prompts.show` | 系统提示面板 | [07](07-提示面板.md) |

### 5.3 加一个设置项

在 `manifest.json` 里声明：

```json
"settings": [
  {
    "key": "showTraffic",
    "title": "显示路况",
    "description": "关闭后首页只显示地图",
    "type": "toggle",
    "default": true
  }
]
```

在页面里读取：

```qml
property bool showTraffic: AppSettings.get("dev.zcarplay.hello", "showTraffic", true)

Component.onCompleted: {
    showTraffic = AppSettings.get("dev.zcarplay.hello", "showTraffic", true)
}
```

系统「设置 → 应用设置」里会自动出现这个开关。
注意命名空间用 `manifest.id`，不要带 `zui:`。

> 注意：`settings` 目前只渲染两种类型 —— `toggle`（开关）和 `choice`（分段选择）。
> 详见 [10](10-设置权限通知与本机AI.md#1-应用设置-appsettings)。

---

## 6. 打包安装到车机

### 6.1 目录结构

```
myapp/
├── manifest.json
├── icon.png
├── main.qml
└── pages/...
```

### 6.2 打包

进入 `myapp/` **内部**，把里面的内容压成 zip 的**根**：

```bash
cd myapp
zip -r ../myapp.zip .
```

Windows：选中 `myapp` 里的**所有内容** → 右键 → 压缩为 ZIP。
不要压缩 `myapp` 文件夹本身，否则 zip 里会多一层，系统找不到 `manifest.json`。

### 6.3 安装

把 `myapp.zip` 放到 U 盘的 `Carplay_App/` 目录，车机会自动扫描；
也可以直接在文件管理器里点开 zip 安装。

安装成功后：

- 解压到 `~/.local/share/zcarplay/apps/<zip 名>/`
- 应用列表出现你的应用
- 系统设置里出现你声明的设置项与权限

装不上时对照 [08 §3.1 安装失败提示](08-应用清单与打包.md#31-安装失败常见提示)。

### 6.4 发布前删掉 `dev.qml`

`dev.qml` 只用于电脑预览，不需要也不应该进 zip。

---

## 7. 学习地图

按需要查，不用一次读完：

| 我想……                         | 去看                                      |
| ---------------------------- | --------------------------------------- |
| 补 QML 语法、组件化、Loader、Repeater | [01 QML 零基础](01-QML零基础与ZUI心智模型.md)      |
| 用对颜色、间距、圆角、字号、动画时长           | [02 设计令牌与主题](02-设计令牌与主题.md)             |
| 排版、卡片、分栏、把按钮放到底部             | [03 布局与容器](03-布局与容器.md)                 |
| 做按钮、开关、列表项、进度、标签页            | [04 基础控件](04-基础控件.md)                   |
| 找图标、放图片、做应用图标                | [05 图标与图片](05-图标与图片.md)                 |
| 做顶栏、切页、返回                    | [06 应用外壳与页面切换](06-应用外壳与页面切换.md)         |
| 弹确认框、成功提示、输入表单               | [07 提示面板](07-提示面板.md)                   |
| 写清单、打包、安装失败排查                | [08 应用清单与打包](08-应用清单与打包.md)             |
| 让 AI / 语音助手能操作我的应用           | [09 Intent 与 Agent](09-Intent与Agent.md) |
| 做设置、权限、通知、接入本机大模型            | [10 设置权限通知与本机 AI](10-设置权限通知与本机AI.md)    |
| 调试、文案、性能、发布自检                | [11 调试、文案与常见问题](11-调试文案与常见问题.md)        |
| 给 ZUI 加组件、保持 API 风格统一          | [12 语言设计延续性](12-语言设计延续性.md)          |

---

## 8. 让 AI 能操作你的应用（可选但强烈建议）

两条路，先做第一条：

1. **Intent**：把你的功能注册成有名字的动作，AI 直接调用，不碰界面：

```qml
Component.onCompleted: {
    Intents.register({
        id: "traffic.refresh",
        title: "刷新路况",
        description: "重新拉取当前路况并返回摘要",
        perform: function () {
            refreshTraffic()
            return { ok: true, summary: currentSummary }
        }
    })
}
```

2. **元素操控**：给关键控件稳定 `objectName`，让 Agent 能点击 / 输入：

```qml
Button { objectName: "refreshButton"; title: "刷新" }
```

验证：

```bash
zc-desktop --agent intents
zc-desktop --agent elements --depth 6
```

细节见 [09](09-Intent与Agent.md)。

---

## 9. 新手最容易踩的 5 个坑

| 坑 | 后果 | 正确做法 |
|---|---|---|
| 在 `HStack`/`VStack` 子项里写 `anchors` | 布局无效、控制台告警 | 改用 `Layout.fillWidth` / `Layout.alignment`（`Pack` / `Place` 里的子项也不写 `anchors`） |
| `Label` 没给 `Layout.fillWidth` | 长文字不换行，撑破页面 | 需要换行的 Label 补上 |
| 只写 `Surface {}` 没有背景 | 什么都看不见 | 加 `mod: Style.background(...)` |
| 写死颜色/像素 | 换主题或换屏幕就花 | `Tokens.xxx` / `Tokens.dp()` |
| zip 多套了一层文件夹 | 安装提示缺 manifest | 清单必须在 zip 根目录 |

---

## 10. 五分钟自检

- [ ] 能跑起示例，并改出自己的一句话
- [ ] 页面根节点是 `AppScaffold`
- [ ] 没有裸写颜色与像素
- [ ] 至少有一个按钮有真实反馈
- [ ] `manifest.json` 是合法 JSON，`entry` 指向存在的文件
- [ ] zip 根目录有 `manifest.json`
- [ ] 主要功能注册了 Intent，关键控件有 `objectName`

---

## 11. 约定与版本

- 本文档对应源码：`zui/ZUI/`（20 个组件 + 9 个单例）
- 内置图标实际为 **32 个**（以 `Icon.qml` 的 `builtinNames` 为准）
- 动效时长：`durationFast 140ms` / `durationBase 260ms` / `durationSlow 480ms`
- 设计基准分辨率：`1194×834`（`Tokens.uiScale = 1`）
- 主题默认深色（`Tokens.dark = true`）

全部板块：

1. [QML 零基础与 ZUI 心智模型](01-QML零基础与ZUI心智模型.md)
2. [设计令牌与主题](02-设计令牌与主题.md)
3. [布局与容器](03-布局与容器.md)
4. [基础控件](04-基础控件.md)
5. [图标与图片](05-图标与图片.md)
6. [应用外壳与页面切换](06-应用外壳与页面切换.md)
7. [提示面板](07-提示面板.md)
8. [应用清单与打包](08-应用清单与打包.md)
9. [Intent 与 Agent](09-Intent与Agent.md)
10. [设置、权限、通知与本机 AI](10-设置权限通知与本机AI.md)
11. [调试、文案与常见问题](11-调试文案与常见问题.md)
12. [语言设计延续性（维护者）](12-语言设计延续性.md)
