# 01 · QML 零基础与 ZUI 心智模型

> 上一节：[Develop.md 快速起手](Develop.md) · 下一节：[02 设计令牌与主题](02-设计令牌与主题.md)

如果你从没写过 QML，这一节只需要 20 分钟。读完你会知道：

- QML 文件长什么样、怎么描述界面；
- "属性绑定"和"信号"这两个核心概念；
- ZUI 是什么、它替你做了什么；
- 一个 ZUI 应用的最小结构和常见坑。

---

## 1. QML 是什么

QML 是一种**描述界面的声明式语言**：你写"界面应该是什么样"，
Qt 的引擎负责创建对象、渲染、处理事件。

它的文件后缀是 `.qml`，本质是一棵 JSON 风格的对象树：

```qml
import QtQuick
import ZUI

Rectangle {          // 根对象
    width: 320
    height: 200
    color: Tokens.surface

    Label {          // 子对象
        anchors.centerIn: parent
        text: "Hello"
    }
}
```

对应关系：

| QML 写法 | 含义 |
|---|---|
| `Rectangle { ... }` | 创建一个 `Rectangle` 类型对象 |
| `width: 320` | 给对象属性赋值 |
| `Rectangle { }` 写在里面 | 成为父对象的子对象 |
| `import QtQuick` | 引入类型模块 |

---

## 2. 五个核心概念

### 2.1 `id`：给对象起名字

```qml
Label {
    id: title
    text: "标题"
}

Button {
    onClicked: title.text = "已点击"
}
```

- `id` 只在当前 QML 文件内有效；
- 同一文件内必须唯一；
- 有了 `id` 才能被其它对象引用、才能调用它的方法和属性。

### 2.2 属性：对象的状态

```qml
Rectangle {
    width: 100
    height: 60

    // 自定义属性（QML 里 property 就是声明一个字段）
    property int count: 0
    property string name: "未命名"
    property bool busy: false
}
```

常见类型：`int`、`real`、`string`、`bool`、`color`、`url`、`var`（任意 JS 值）。

### 2.3 绑定：属性自动跟随（最重要）

```qml
Rectangle {
    id: card
    width: 200
    height: 100

    Rectangle {
        width: card.width / 2      // 绑定：card 变宽，它也变宽
        height: card.height
        color: Tokens.accent
    }
}
```

`width: card.width / 2` 不是"算一次就完"，而是一条**表达式绑定**：
`card.width` 变化时，子矩形自动重算。

绑定会在**你给这个属性赋值的那一刻断开**：

```qml
Component.onCompleted: {
    child.width = 50        // ✗ 绑定被覆盖，之后 card 变宽它不变
}
```

需要保留绑定时，改被依赖的属性，或者重新写绑定。

### 2.4 信号与处理函数：事件

对象状态变化会发出**信号**，你写 `on<信号名>` 处理：

```qml
Button {
    title: "保存"
    onClicked: save()          // 点击信号
}

Toggle {
    onToggled: (value) => muted = value
}
```

也可以自己定义：

```qml
Item {
    id: page
    signal openSettings()      // 声明

    Button {
        onClicked: page.openSettings()   // 发出
    }
}
```

```qml
Loader {
    source: "Page.qml"
    onLoaded: item.openSettings.connect(() => page = "settings")  // 接收
}
```

### 2.5 函数：写在对象里的 JS

```qml
Item {
    property int total: 0

    function add(n) {
        total += n
    }
}
```

QML 里的函数就是普通 JavaScript，可以用 `var` / `let` / `const`、
数组、对象、`Math`、`JSON`。**不能用 `async/await` / `Promise` 之外的异步语法
来做阻塞等待** —— 回调、信号、`Timer` 才是 QML 的异步方式。

---

## 3. 布局：先别急着用 `x` / `y`

QML 原生的定位方式有三种，ZUI 里推荐顺序是：

1. **`HStack` / `VStack`（Layout）** —— 首选，见 [03](03-布局与容器.md)；
2. **`anchors`** —— 用于非 Layout 容器内的相对定位；
3. **`x` / `y`** —— 只在做动画或绝对定位时用。

```qml
VStack {
    Label { Layout.fillWidth: true; text: "标题" }
    Button { Layout.fillWidth: true; title: "确定" }
}
```

**不要在 Layout 的子项里用 `anchors`**，Layout 会接管这些子项的位置和尺寸。

---

## 4. ZUI 是什么

ZUI 是 Zaiyi CarOS 的界面框架，解决"每个应用都自己画一套 UI"的问题：

| 层 | 内容 | 你要不要管 |
|---|---|---|
| 设计令牌 | 颜色、间距、圆角、字号、动效 | 用 `Tokens` 取值，不自己发明 |
| 组件 | `AppScaffold` `Button` `ListRow`… | 直接用，不重写 |
| 平台单例 | `Intents` `AppSettings` `Permissions` `Notifier` `AI` | 按需调用 |
| 运行环境 | 宿主 `Host`：窗口、权限、AI、安装 | 通过单例间接使用 |

### 4.1 20 个组件

| 分类 | 组件 | 文档 |
|---|---|---|
| 外壳 | `AppScaffold` `AppWindow` | [06](06-应用外壳与页面切换.md) |
| 布局 | `Surface` `HStack` `VStack` `Pack` `Place` `Spacer` `Divider` | [03](03-布局与容器.md) |
| 文本 | `Label` | [03](03-布局与容器.md) |
| 交互 | `Button` `IconButton` `Toggle` `ListRow` `ProgressBar` `Segmented` `Tabs` | [04](04-基础控件.md) |
| 图形 | `Icon` `Picture` | [05](05-图标与图片.md) |
| 提示 | `Prompt` | [07](07-提示面板.md) |

### 4.2 9 个单例

| 单例 | 作用 | 文档 |
|---|---|---|
| `Tokens` | 设计变量 | [02](02-设计令牌与主题.md) |
| `Style` | 链式样式修饰符 | [02](02-设计令牌与主题.md) |
| `Icons` | 图标资源路径解析 | [05](05-图标与图片.md) |
| `Prompts` | 系统提示面板 | [07](07-提示面板.md) |
| `Intents` | 能力注册与调用 | [09](09-Intent与Agent.md) |
| `AppSettings` | 应用设置读写 | [10](10-设置权限通知与本机AI.md) |
| `Permissions` | 权限查询 | [10](10-设置权限通知与本机AI.md) |
| `Notifier` | 系统通知 | [10](10-设置权限通知与本机AI.md) |
| `AI` | 本机大模型 | [10](10-设置权限通知与本机AI.md) |

> 组件是"能摆在界面上的东西"，单例是"全局唯一的服务对象"。
> 单例不需要创建，`import ZUI` 后直接按名字用。

### 4.3 一次 import 拿到全部

```qml
import QtQuick
import QtQuick.Layouts
import ZUI
```

不需要 `import ZUI 1.0`，也不要 `import ZUI.Tokens`。

---

## 5. 一个 QML 文件的生命周期

```qml
AppScaffold {
    Component.onCompleted: {
        // 对象树创建完成：注册 Intent、发起数据加载
    }

    Component.onDestruction: {
        // 对象被销毁：注销 Intent、取消请求
    }

    // 属性变化也能监听
    onWidthChanged: console.log("宽度变了", width)
}
```

- `Component.onCompleted` 是"页面已就绪"的时机；
- 子对象先完成、父对象后完成（**父级 `onCompleted` 里可以安全访问子对象**）；
- 切页时 `Loader` 会销毁旧页面，记得在 `onDestruction` 里收尾。

---

## 6. 组件化：把页面拆成文件

**方式 A：独立文件（推荐）**

```
myapp/
├── main.qml
├── components/
│   └── SettingCard.qml
└── pages/
    └── Settings.qml
```

```qml
// components/SettingCard.qml
import QtQuick
import QtQuick.Layouts
import ZUI

Surface {
    property string title: ""
    property string subtitle: ""

    Layout.fillWidth: true
    mod: Style.padding(Tokens.spacingLg)
              .radius(Tokens.radiusLg)
              .background(Tokens.surface)

    VStack {
        Label { text: title }
        Label { text: subtitle; role: "caption"; color: Tokens.textSecondary }
    }
}
```

```qml
// main.qml
import "components"

VStack {
    SettingCard { title: "关于"; subtitle: "版本 1.0.0" }
}
```

- 文件名就是类型名（首字母大写）；
- 文件里的**根对象属性会自动成为可设置的属性**；
- 用 `import "components"` 引入目录。

**方式 B：`Component`（同一文件内复用）**

```qml
Component {
    id: rowTemplate

    HStack {
        Label { text: modelData }
        Spacer {}
        Icon { name: "chevron"; size: Tokens.dp(14) }
    }
}

VStack {
    Repeater {
        model: ["音乐", "导航", "设置"]
        delegate: rowTemplate
    }
}
```

`Component` 是"模板"，本身不显示；`Loader` / `Repeater` / `delegate` 才会实例化它。

---

## 7. 常用动态结构

### 7.1 `Repeater`：重复生成

```qml
VStack {
    Repeater {
        model: [
            { key: "a", text: "第一项" },
            { key: "b", text: "第二项" }
        ]
        delegate: ListRow {
            required property var modelData
            Layout.fillWidth: true
            title: modelData.text
        }
    }
}
```

`required property` 是 Qt 6 的推荐写法，能避免作用域歧义。

### 7.2 `Loader`：按需加载

```qml
Loader {
    anchors.fill: parent
    active: page !== ""
    source: page === "settings" ? "pages/Settings.qml" : ""
}
```

- `source` 变化会销毁旧实例、加载新实例；
- `item` 是当前加载出来的对象（可能为 `null`）；
- `active: false` 可以临时卸载但保留配置。

### 7.3 `StackLayout`：多页保活

```qml
import QtQuick.Layouts

StackLayout {
    currentIndex: 0
    Item { /* 第一页 */ }
    Item { /* 第二页 */ }
}
```

所有子项都会保留实例，只显示当前索引对应的一页。

---

## 8. QML 与 ZUI 的 10 个坑

| # | 坑 | 说明 |
|---|---|---|
| 1 | 在 Layout 子项写 `anchors` | Layout 接管位置，anchors 无效或告警 |
| 2 | `Label` 不换行 | 忘了 `Layout.fillWidth: true` |
| 3 | 给绑定属性赋值 | 绑定被断开，后续不再自动更新 |
| 4 | 用 `==` 比较对象 | 用 `===`；对象比较看引用 |
| 5 | `undefined` 参与运算 | 得到 `NaN`，界面尺寸变 0 |
| 6 | 在 `onCompleted` 里访问未创建的 `Loader.item` | 先判断 `item !== null` |
| 7 | 混用裸像素与 `Tokens.dp()` | 不同分辨率下比例错乱 |
| 8 | 把 `Component` 当对象摆出来 | `Component` 不显示，要用 `Loader` / `delegate` |
| 9 | 直接改 `Tokens` 只读值 | 运行期报错，主题由系统控制 |
| 10 | 忘了 `import QtQuick.Layouts` | 用 `Layout.*` / `StackLayout` 会报"未知类型" |

---

## 9. 下一步

1. 打开 [zui/examples/hello/main.qml](../zui/examples/hello/main.qml)，逐行读一遍；
2. 按 [Develop.md](Develop.md) 跑起来、改点东西、再打包；
3. 要做具体功能时，直接翻对应的板块文档。

> 下一节：[02 设计令牌与主题](02-设计令牌与主题.md)
