#pragma once

#include <QByteArray>
#include <QHash>
#include <QJsonObject>
#include <QList>
#include <QNetworkAccessManager>
#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

class QNetworkReply;
class QProcess;
class QTimer;

/*!
    AiService —— 本机通用 AI 接口（ZUI 的 AI 单例就落在它上面）

    两个本地模型（llama.cpp / llama-server，OpenAI 兼容 HTTP 接口）：

        fast  Qwen3.5-0.8B : 所有短问答 / 意图解析 / 总结；按需拉起，空闲自动退出内存
        smart Qwen2.5-1.5B : 只有长文本才按需拉起；空闲一段时间没人用就自动退出内存

    模型选择全自动：短问题用 0.8B，长文本 / 长上下文自动切到 1.5B，
    调用方不需要关心模型文件、端口或加载时机。

    4GB 内存策略（不拷贝模型文件，靠"进程按需启停 + 页缓存可回收"）：
      · 模型空闲 → 进程退出，mmap 的模型文件页变成可回收页缓存；
      · MemAvailable 低于阈值时，对 gguf 做 posix_fadvise(DONTNEED)，
        把这些页立刻还给内核（再问时从系统盘 / TF 卡重新读，慢一点但不 OOM）；
      · 模型文件优先系统盘，找不到才去 /media、/run/media、/mnt 下的
        可移动盘（TF 卡只作冷存储，运行期不会往卡上写）。

    请求无状态发给推理引擎，上下文由本类维护：
      · 应用在 manifest.json 里写 `"ai": { "context": true }` 才保留历史；
        也可以单次调用 opts.context 显式覆盖。
      · 每条消息有权重：随时间指数衰减（半衰期 30 分钟），
        被使用一次权重 ×1.25（上限 4），于是"常用"的上下文留得久、"冷"的自动掉出。
      · 每个应用、全局都有条数与字符预算，超了先淘汰权重最低的消息，
        保证内存里不会无限堆积历史。

    QML 侧不要直接用这个类，用 ZUI 的 `AI` 单例。
*/
class AiService : public QObject
{
    Q_OBJECT

public:
    explicit AiService(QObject *parent = nullptr);
    ~AiService() override;

    // Host 在应用注册表变化时同步过来（用于解析 ai 声明、显示名、清卸载应用的上下文）
    void setApps(const QVariantList &apps);

    Q_INVOKABLE QString ask(const QString &appId, const QString &prompt,
                            const QVariantMap &opts = QVariantMap());
    Q_INVOKABLE void cancel(const QString &requestId);
    Q_INVOKABLE QVariantMap status() const;
    Q_INVOKABLE QVariantList contexts() const;
    Q_INVOKABLE QVariantMap contextInfo(const QString &appId) const;
    Q_INVOKABLE void clearContext(const QString &appId);
    Q_INVOKABLE void setModelActive(const QString &model, bool active);
    Q_INVOKABLE void setIdleSeconds(int seconds);
    Q_INVOKABLE int idleSeconds() const { return m_idleSeconds; }
    /*!
      手动释放模型文件的页缓存（只在模型进程已退出时有效）。

      返回估算释放的字节数。内存紧张的设备可以在"刚问完一轮"后调用，
      把 mmap 留下的文件页立刻还给内核；下次提问会重新从存储读入。
    */
    Q_INVOKABLE qint64 dropPageCache();

    /*!
      预热某个应用声明的前缀缓存（manifest.ai.system + ai.warmup）。

      应用启动时调用即可：系统会先发一条 `max_tokens = 1` 的轻量请求，把
      这段前缀写进推理引擎的 KV 缓存；随后应用真正发起 AI 请求时，前缀部分
      直接命中缓存，只计算新增的用户消息，从而降低首字延迟。
      同一时刻只保留一段预热缓存（推理引擎单 slot），后预热的会替换先前的。
    */
    Q_INVOKABLE void prewarm(const QString &appId);
    // 丢弃某个应用的预热标记（不重启模型；下一次 prewarm 会重新写入）
    Q_INVOKABLE void clearWarm(const QString &appId);
    // 预热状态：{ warmed, warming, model, tokens, chars, atMs, ageMs }
    Q_INVOKABLE QVariantMap warmInfo(const QString &appId) const;

signals:
    void chunk(const QString &requestId, const QString &delta);
    void done(const QString &requestId, const QString &text, const QVariantMap &meta);
    void failed(const QString &requestId, const QString &message);
    void stateChanged();
    void contextChanged(const QString &appId);
    // 预热开始 / 结束 / 失效时通知界面刷新
    void warmChanged(const QString &appId);

private:
    struct Message {
        QString role;
        QString content;
        qint64 ts = 0;        // 上次计算权重的时间（毫秒）
        double weight = 1.0;  // 时间戳对应的权重基线
    };

    struct Conversation {
        QList<Message> messages;
        qint64 lastUsedMs = 0;
        QString model;
        int calls = 0;
    };

    struct ModelSlot {
        QString key;
        QString label;
        QString alias;            // 发给推理引擎的 model 名
        QString file;
        int port = 0;
        bool resident = false;    // true: 用过就常驻；false: 空闲休眠
        int ctxSize = 4096;       // 上下文窗口
        int batch = 512;          // prompt 批大小
        int ubatch = 128;         // 微批大小
        int threads = 0;          // 0 = 自动（物理核数）
        int ngl = -1;             // GPU 卸载层数：-1 = 尚未探测，0 = 纯 CPU，>0 = 已探测到 GPU
        bool nglRetried = false;  // GPU 卸载失败后只回退一次，避免无限重启
        QProcess *proc = nullptr;
        QString state = "stopped"; // stopped / loading / ready / error
        QString error;
        qint64 startedMs = 0;
        qint64 lastUsedMs = 0;
        bool probing = false;
        QByteArray logTail;
    };

    struct Request {
        QString id;
        QString appId;
        QString model;
        QString prompt;
        QString system;
        bool useContext = false;
        double temperature = 0.7;
        int maxTokens = 512;
        QList<Message> history;   // 发送时的历史快照（不含本条用户消息）
        QList<Message> explicitMessages;  // opts.messages 显式给出的对话
        QNetworkReply *reply = nullptr;
        QByteArray buffer;
        int bufferPos = 0;        // 已解析位置，避免每行都 remove(0, n)
        QString text;
        QString error;
        qint64 startedMs = 0;
        bool warmOnly = false;    // true: 只为写 KV 缓存，不产生回复、不进上下文
    };

    struct WarmState {
        QString signature;        // 声明 + system 的快照，声明变化即视为未预热
        QString model;
        qint64 atMs = 0;
        int tokens = 0;           // 预估预热覆盖的 tokens
    };

    // 目录 / 文件
    QString modelsRoot() const;
    QString modelPath(const QString &key) const;
    QString serverBinary() const;

    // 模型生命周期
    ModelSlot *slotFor(const QString &key);
    const ModelSlot *slotFor(const QString &key) const;
    void ensureModel(const QString &key);
    void startModel(ModelSlot *slot);
    void stopModel(ModelSlot *slot);
    void setState(ModelSlot *slot, const QString &state, const QString &error = QString());
    void pollHealth(ModelSlot *slot);
    void flushQueue();
    void tryWarmNext();
    void warmFinished(const QString &appId, bool ok);

    // 请求
    QString chooseModel(const QString &requested, const QVariantMap &opts,
                        const QString &prompt) const;
    void dispatch(const QString &requestId);
    void sendRequest(Request *req);
    void finishRequest(const QString &requestId, bool ok, const QString &error,
                       bool cancelled = false);
    void abortAllForApp(const QString &appId);
    QJsonObject buildPayload(const Request *req) const;
    bool parseStream(Request *req);
    void parseWholeBody(Request *req);

    // 上下文
    QVariantMap declaredAi(const QString &appId) const;
    bool declaredContext(const QString &appId) const;
    QString appName(const QString &appId) const;
    QString warmKey(const QString &appId) const;
    QString warmSignature(const QString &appId) const;
    QString warmSystem(const QString &appId) const;
    int declaredContextTokens() const;
    static double effectiveWeight(const Message &msg, qint64 now);
    void materialize(Conversation &conv, qint64 now) const;
    void trimConversation(Conversation &conv, int protectTail = 2) const;
    void trimGlobal();
    void appendTurn(const QString &appId, const Request *req, const QString &reply);
    void pruneContexts();

    QHash<QString, QVariantMap> m_apps;      // settingsId -> 注册表条目
    QHash<QString, ModelSlot> m_models;
    QHash<QString, Request *> m_requests;
    QHash<QString, Conversation> m_conversations;
    QStringList m_queue;                     // 等待模型就绪的请求 id
    QHash<QString, WarmState> m_warm;        // settingsId -> 预热状态
    QStringList m_warmQueue;                 // 等待模型就绪的预热 appId
    QString m_warmingApp;                    // 正在预热的 settingsId（单 slot）
    QString m_warmingModel;                  // 正在预热使用的模型

    QNetworkAccessManager m_net;
    QTimer *m_tick = nullptr;
    int m_idleSeconds = 300;                 // 按需模型空闲休眠阈值（4GB 设备默认 5 分钟）
    int m_tickCount = 0;
    quint64 m_seq = 0;
    mutable QString m_modelsRootCache;
    // 可移动盘上的模型文件（系统盘没有时才用；TF 卡只作冷存储）
    mutable QHash<QString, QString> m_removableModels;   // 文件名 -> 绝对路径
    mutable qint64 m_removableScanMs = 0;                // 上次扫描 /proc/mounts 的时间
    QHash<QString, bool> m_gpuProbe;                     // 推理引擎路径 -> 是否有 GPU 后端
    qint64 m_pageCacheDropped = 0;                       // 累计释放的页缓存（估算字节）
    qint64 m_lastDropMs = 0;
};
