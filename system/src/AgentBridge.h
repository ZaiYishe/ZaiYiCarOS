#pragma once

#include <QHash>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QVariantList>
#include <QVariantMap>

class QLocalServer;
class QLocalSocket;
class QQmlEngine;
class QQuickItem;
class QTimer;

/*!
    AgentBridge —— 面向系统级 AI Agent 的内省 / 动作桥

    ── 能力模型（两级，前向兼容）────────────────────────────────
    1. 能力获取（不变）：
       应用在 manifest.json 里声明 App Intent，Agent 在应用**未启动**时
       就能经 system.listApps 拿到能力清单；运行时注册的动作走
       intents / perform {"action":"invoke"}，业务实现始终在 QML。

    2. 降级操控（声明不完整时的兜底路径）：
       · source：读取应用包的源码（QML / JSON），让 Agent 先"读懂"页面；
       · watch ：订阅页面结构变化 —— 应用打开后，页面每次变化都推送
                 pageChanged 事件（元素结构清单，不是像素 / 截图）；
       · click / input / set：按 objectName 或 id 路径定位元素，
                 注入真实鼠标事件 / 写属性，像真人一样操控，界面实时反映。

    ── 设计边界（很重要，保证前向兼容）────────────────────────────
    本类只做三件事：

      1. 采集：把当前页面的 QML 可视对象树拍平成元素清单（elements）
               或保留层级结构（tree）；watch 的推送复用同一套采集。
      2. 转发：把业务语义（有哪些 Intent、执行某个动作）原样交给 QML 根对象：
               root.agentIntents() / root.agentPerform(request) / root.agentAppDir(appId)。
               本类**不持有任何业务逻辑**，新增 / 修改能力不需要改这里。
               例外：click / input / set 是"元素级通用操作"（不是业务动作），
               直接在本类实现 —— 应用不需要写任何代码就能被操控。
      3. 传输：在 $XDG_RUNTIME_DIR/zcarplay-agent.sock 上提供一行一条 JSON
               的本地协议，供 `zc-desktop --agent <command>` 或外部 Agent 进程调用。
               套接字仅当前用户可访问，且连接后首帧必须发送
               "AUTH <token>\n"（token 见 $XDG_RUNTIME_DIR/zcarplay/agent.token），
               未通过鉴权的连接会被立即断开。
               订阅了 watch 的连接还会收到服务端主动推送的事件行。

    ── 元素定位 ───────────────────────────────────────────────
    · objectName：应用显式设置时优先作为稳定选择器（推荐 Agent 使用）
    · id       ：基于树位置的稳定路径（root/0/2/1），同一帧内唯一
    · name     ：Accessible.name → objectName → text/title → 类型名
    · 其余字段  ：type / file / 几何 / visible / enabled / 文本与开关值等
*/
class AgentBridge : public QObject
{
    Q_OBJECT

    //! 本地协议端点（绝对路径）。空表示服务未启动。
    Q_PROPERTY(QString endpoint READ endpoint CONSTANT)

public:
    explicit AgentBridge(QQmlEngine *engine, QObject *parent = nullptr);
    ~AgentBridge() override;

    QString endpoint() const { return m_endpoint; }

    /*!
        绑定 QML 根对象与可视根节点。

        rootObject  ：承载 agentIntents() / agentPerform() / agentAppDir() 的 QML 对象
                      （合成器里就是 WaylandCompositor 根对象）
        visualRoot  ：元素采集的起点（合成器里就是包含所有层的 desk Item）
    */
    Q_INVOKABLE void attach(QObject *rootObject, QObject *visualRoot = nullptr);

    //! 启动本地套接字服务。返回是否成功；重复调用是幂等的。
    bool startServer();

    // ── 供 QML 直接调用（应用内自检 / 调试）──────────────────
    /*!
        当前页面的扁平元素清单。

        maxDepth < 0 表示不限深度；结果里每个元素都带 id / name / type /
        几何 / visible / enabled / interactive 等字段（详见 elementInfo）。
    */
    Q_INVOKABLE QVariantMap elements(int maxDepth = -1) const;

    /*!
        当前页面的层级组件树（结构同 elements，但每个节点带 children）。
    */
    Q_INVOKABLE QVariantMap tree(int maxDepth = -1) const;

    /*!
        执行一个动作请求。

            { "action": "invoke", "intent": "system.openApp",
              "params": { "id": "settings" } }
            → 原样转发给 QML 的 agentPerform()（业务动作由应用注册）

            { "action": "click", "target": "appTile:settings" }
            { "action": "input", "target": "searchField", "value": "文本" }
            { "action": "set",   "target": "toggle:mute",
              "property": "checked", "value": true }
            → 元素级模拟操作，本类直接实现（注入真实鼠标事件 / 写属性），
              target 支持 objectName 或 elements[].id 路径。
    */
    Q_INVOKABLE QVariantMap perform(const QVariantMap &request);

    //! 当前注册的 Intent 列表（由 QML 的 Intents 单例提供）
    Q_INVOKABLE QVariantMap intents();

    /*!
        订阅 / 退订页面结构变化推送。

        启用后，采集到的页面"结构 + 语义"签名一旦变化（切页、文本更新、
        开关状态改变……），就向所有订阅连接推送一行事件：

            { "event": "pageChanged", "seq": N, "timestamp": ms,
              "result": { ...同 elements 的快照... } }

        几何 / 透明度不进签名，避免动画期间刷屏；快照里仍带完整几何。
        intervalMs 下限 100ms（轮询去抖），depth 为快照采集深度。
    */
    Q_INVOKABLE QVariantMap watch(bool enabled, int intervalMs = 400, int depth = -1);

    /*!
        读取 ZUI 应用包的源码（降级操控第一步：先读懂页面）。

        · file 为空 → 列出包内全部文件（相对路径 + 大小）
        · file 非空 → 读取该文件内容（UTF-8）

        应用目录由 QML 根对象的 agentAppDir(appId) 解析（只有 ZUI 包可读源码）；
        读取前做 cleanPath + 前缀校验，禁止穿越出包目录；单文件上限 512KB。
    */
    Q_INVOKABLE QVariantMap source(const QString &appId, const QString &file = QString());

    //! 协议自描述：版本 / 能力 / 动作状态 / 事件 / 选择器约定
    Q_INVOKABLE QVariantMap describe() const;

    /*!
        CLI 客户端：向正在运行的桌面进程发一条命令并等待响应。

        返回结构：
            成功 { ok: true, command: "...", result: {...} }
            失败 { ok: false, code: "not-running" | "timeout" | "bad-response" }
    */
    static QVariantMap callRunning(const QString &command,
                                   const QVariantMap &params = {},
                                   int timeoutMs = 8000);

private:
    QVariantMap handle(const QString &command, const QVariantMap &params,
                       QLocalSocket *socket);
    QVariantMap elementInfo(QQuickItem *item, const QString &path, int depth,
                            int maxDepth, bool recursive, int *budget) const;
    // 调用 QML 根对象上的函数（0 或 1 个 QVariant 参数）；失败返回无效 QVariant。
    QVariant invokeRoot(const char *method, const QVariantList &args);
    QQuickItem *visualRootItem() const;
    static QString socketPath();
    // 一次性访问令牌文件：$XDG_RUNTIME_DIR/zcarplay/agent.token
    static QString tokenPath();

    // ── 元素级模拟操作（click / input / set）─────────────────
    QQuickItem *resolveTarget(const QString &target) const;
    QVariantMap doClick(QQuickItem *item) const;
    QVariantMap doInput(QQuickItem *item, const QVariant &value) const;
    QVariantMap doSet(QQuickItem *item, const QString &property, const QVariant &value) const;

    // ── 页面变化订阅 ────────────────────────────────────────
    void updateWatchTimer();
    void pollWatchers();
    static QByteArray signatureFor(const QVariantMap &snapshot);

    QQmlEngine *m_engine = nullptr;
    QPointer<QObject> m_root;
    QQuickItem *m_visualRoot = nullptr;   // 生命周期与 QML 根一致，不需要 QPointer

    QLocalServer *m_server = nullptr;
    QHash<QLocalSocket *, QByteArray> m_buffers;
    QString m_endpoint;

    // 本地协议鉴权：服务启动时生成一次性 token，客户端首帧必须 "AUTH <token>"。
    // 说明：token 文件在 0700 目录、0600 权限，同一 UID 的进程仍能读到，
    // 这是过渡方案；真正的隔离需要让 Agent 走独立 UID / 用户总线。
    QString m_token;
    QSet<QLocalSocket *> m_authedSockets;

    // watch 状态：全局一份参数，按连接记账；有订阅者才轮询
    QTimer *m_watchTimer = nullptr;
    QSet<QLocalSocket *> m_watchers;
    int m_watchIntervalMs = 400;
    int m_watchDepth = -1;
    QByteArray m_watchSignature;
    int m_watchSeq = 0;
};
