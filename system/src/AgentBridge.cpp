#include "AgentBridge.h"

#include <QCryptographicHash>
#include <QDateTime>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonParseError>
#include <QLocalServer>
#include <QLocalSocket>
#include <QMetaMethod>
#include <QMetaObject>
#include <QQuickItem>
#include <QQuickWindow>
#include <QQmlContext>
#include <QQmlEngine>
#include <QRegularExpression>
#include <QSet>
#include <QStandardPaths>
#include <QTextStream>
#include <QTimer>
#include <QUuid>
#include <QVariant>

// 输入注入通道（与 QTest 相同的 QPA 路径）：GuiPrivate 模块
#include <qpa/qwindowsysteminterface.h>

namespace {

// 元素采集的硬上限：即使页面异常膨胀也不能把桌面拖死
constexpr int kMaxNodes = 4000;

// source 读取的硬上限：单文件 512KB、清单 500 项，防止把 Agent 通道撑爆
constexpr qint64 kMaxSourceBytes = 512 * 1024;
constexpr int kMaxSourceFiles = 500;

/*!
    读取 QML 附加属性 Accessible.name / Accessible.role。

    Accessible 是附加属性对象，作为目标对象的 QObject 子对象存在，
    这里用类名判断而不是引 Qt Quick 私有头，避免多一条私有依赖。
*/
void readAccessible(const QObject *obj, QString *name, int *role)
{
    const auto children = obj->children();
    for (QObject *child : children) {
        if (!child->inherits("QQuickAccessibleAttached"))
            continue;
        const QVariant n = child->property("name");
        if (n.isValid() && !n.toString().isEmpty())
            *name = n.toString();
        const QVariant r = child->property("role");
        if (r.isValid())
            *role = r.toInt();
        return;
    }
}

/*!
    Agent 隐去机制（QML 侧声明 property bool agentHidden: true）。

    标记后的元素及整棵子树对 Agent 完全不可见：既不进入 elements / tree，
    也不能通过 objectName 或 id 路径被 click / input / set 等元素级 Intent
    命中。用于 AI 限制、系统安全等不允许被 AI 读取或改写的界面区域。
    沿视觉父链与 QObject 父链检查，所以父容器标记一次即可覆盖所有后代。
*/
bool isAgentHidden(const QObject *obj)
{
    for (const QObject *o = obj; o; ) {
        const QVariant hidden = o->property("agentHidden");
        if (hidden.isValid() && hidden.toBool())
            return true;
        // QQuickItem 的 QObject 父链不一定等于视觉父链，优先沿 parentItem() 上溯
        const auto *item = qobject_cast<const QQuickItem *>(o);
        QQuickItem *visualParent = item ? item->parentItem() : nullptr;
        o = visualParent ? static_cast<const QObject *>(visualParent) : o->parent();
    }
    return false;
}

// QML 复合类型在元对象里的类名形如 Button_QMLTYPE_123，去掉内部后缀；
// C++ 基础图元形如 QQuickRectangle，去掉 QQuick 前缀。
QString cleanTypeName(const QObject *obj)
{
    QString type = QString::fromLatin1(obj->metaObject()->className());
    static const QRegularExpression qmlSuffix(QStringLiteral("_QMLTYPE_\\d+$"));
    type.remove(qmlSuffix);
    if (type.startsWith(QLatin1String("QQuick")))
        type = type.mid(6);
    return type;
}

} // namespace

AgentBridge::AgentBridge(QQmlEngine *engine, QObject *parent)
    : QObject(parent)
    , m_engine(engine)
{
}

AgentBridge::~AgentBridge()
{
    if (m_server) {
        m_server->close();
        QLocalServer::removeServer(m_endpoint);
    }
    // 令牌只对本次服务进程有效，退出时一并清掉
    QFile::remove(tokenPath());
}

void AgentBridge::attach(QObject *rootObject, QObject *visualRoot)
{
    if (rootObject)
        m_root = rootObject;
    // 只覆盖非空的视觉根：main.cpp 在 engine.load() 之后补绑根对象时会传 nullptr，
    // 不能把 QML 侧已经绑定好的 desk Item 清掉。
    if (visualRoot)
        m_visualRoot = qobject_cast<QQuickItem *>(visualRoot);
    qInfo("[Agent] 已绑定根对象=%s 可视根=%s",
          m_root ? m_root->metaObject()->className() : "(null)",
          m_visualRoot ? m_visualRoot->metaObject()->className() : "(null)");
}

QString AgentBridge::socketPath()
{
    QString dir = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation);
    if (dir.isEmpty())
        dir = QDir::tempPath();
    return dir + QStringLiteral("/zcarplay-agent.sock");
}

QString AgentBridge::tokenPath()
{
    QString dir = qEnvironmentVariable("XDG_RUNTIME_DIR");
    if (dir.isEmpty())
        dir = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation);
    if (dir.isEmpty())
        dir = QDir::tempPath();
    return dir + QStringLiteral("/zcarplay/agent.token");
}

bool AgentBridge::startServer()
{
    if (m_server)
        return m_server->isListening();

    m_endpoint = socketPath();
    // 上次异常退出可能留下同名文件，先清掉再监听
    QLocalServer::removeServer(m_endpoint);

    m_server = new QLocalServer(this);
    m_server->setSocketOptions(QLocalServer::UserAccessOption);
    if (!m_server->listen(m_endpoint)) {
        qWarning("[Agent] 无法监听 %s: %s",
                 qPrintable(m_endpoint), qPrintable(m_server->errorString()));
        delete m_server;
        m_server = nullptr;
        m_endpoint.clear();
        return false;
    }

    // 套接字仅当前用户可读写（UserAccessOption 在 Linux 上已是 0600，这里显式再收紧）
    QFile::setPermissions(m_endpoint,
                          QFileDevice::ReadOwner | QFileDevice::WriteOwner);

    // 一次性访问令牌：0700 目录 + 0600 文件，客户端连接后首行必须 "AUTH <token>"。
    // 过渡方案说明：同 UID 的进程仍可读该文件；真正的隔离需要独立 UID / 用户总线。
    m_token = QUuid::createUuid().toString(QUuid::WithoutBraces)
              + QUuid::createUuid().toString(QUuid::WithoutBraces);
    const QString tokenFile = tokenPath();
    const QString tokenDir = QFileInfo(tokenFile).absolutePath();
    QDir().mkpath(tokenDir);
    if (!QFile::setPermissions(tokenDir, QFileDevice::ReadOwner
                               | QFileDevice::WriteOwner | QFileDevice::ExeOwner)) {
        qWarning("[Agent] 无法收紧令牌目录权限: %s", qPrintable(tokenDir));
    }
    QFile tf(tokenFile);
    if (tf.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        tf.write(m_token.toLatin1());
        tf.write("\n");
        tf.close();
        if (!QFile::setPermissions(tokenFile, QFileDevice::ReadOwner
                                   | QFileDevice::WriteOwner)) {
            qWarning("[Agent] 无法收紧令牌文件权限: %s", qPrintable(tokenFile));
        }
    } else {
        qWarning("[Agent] 无法写入访问令牌: %s", qPrintable(tokenFile));
    }

    qInfo("[Agent] 本地协议已就绪: %s", qPrintable(m_endpoint));

    connect(m_server, &QLocalServer::newConnection, this, [this]() {
        while (QLocalSocket *socket = m_server->nextPendingConnection()) {
            connect(socket, &QLocalSocket::readyRead, this, [this, socket]() {
                QByteArray &buffer = m_buffers[socket];
                buffer += socket->readAll();

                // 首帧必须完成鉴权（"AUTH <token>"），否则直接断开。
                // 首行之后的 JSON 帧格式保持不变。
                if (!m_authedSockets.contains(socket)) {
                    int authEnd;
                    while (!m_authedSockets.contains(socket)
                           && (authEnd = buffer.indexOf('\n')) >= 0) {
                        const QByteArray line = buffer.left(authEnd).trimmed();
                        buffer.remove(0, authEnd + 1);
                        if (line != QByteArrayLiteral("AUTH ") + m_token.toLatin1()) {
                            qWarning("[Agent] 拒绝未通过鉴权的本地连接");
                            m_buffers.remove(socket);
                            socket->disconnectFromServer();
                            socket->deleteLater();
                            return;
                        }
                        m_authedSockets.insert(socket);
                    }
                    if (!m_authedSockets.contains(socket))
                        return;             // 首帧还没收全，继续等
                }

                int newline;
                while ((newline = buffer.indexOf('\n')) >= 0) {
                    const QByteArray line = buffer.left(newline);
                    buffer.remove(0, newline + 1);
                    if (line.trimmed().isEmpty())
                        continue;

                    QVariantMap response;
                    QJsonParseError parseError;
                    const QJsonDocument doc = QJsonDocument::fromJson(line, &parseError);
                    if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
                        response.insert(QStringLiteral("ok"), false);
                        response.insert(QStringLiteral("code"), QStringLiteral("bad-json"));
                        response.insert(QStringLiteral("message"), parseError.errorString());
                    } else {
                        const QJsonObject request = doc.object();
                        response = handle(request.value(QStringLiteral("command")).toString(),
                                          request.value(QStringLiteral("params"))
                                              .toObject().toVariantMap(),
                                          socket);
                    }

                    socket->write(QJsonDocument(QJsonObject::fromVariantMap(response))
                                      .toJson(QJsonDocument::Compact) + '\n');
                    socket->flush();
                }
            });

            connect(socket, &QLocalSocket::disconnected, this, [this, socket]() {
                m_buffers.remove(socket);
                m_authedSockets.remove(socket);
                // 订阅者断开：从 watch 名单摘掉，最后一个走了就停轮询
                if (m_watchers.remove(socket))
                    updateWatchTimer();
                socket->deleteLater();
            });
        }
    });

    return true;
}

QQuickItem *AgentBridge::visualRootItem() const
{
    if (m_visualRoot)
        return m_visualRoot;
    // 兜底：根对象本身就是可视 Item 时直接用它
    return qobject_cast<QQuickItem *>(m_root.data());
}

QVariant AgentBridge::invokeRoot(const char *method, const QVariantList &args)
{
    if (!m_root)
        return QVariant();

    const QByteArray signature = args.isEmpty()
        ? QByteArray(method) + "()"
        : QByteArray(method) + "(QVariant)";
    if (m_root->metaObject()->indexOfMethod(signature.constData()) < 0)
        return QVariant();

    QVariant result;
    const bool ok = args.isEmpty()
        ? QMetaObject::invokeMethod(m_root, method, Q_RETURN_ARG(QVariant, result))
        : QMetaObject::invokeMethod(m_root, method, Q_RETURN_ARG(QVariant, result),
                                    Q_ARG(QVariant, args.first()));
    return ok ? result : QVariant();
}

QVariantMap AgentBridge::elementInfo(QQuickItem *item, const QString &path, int depth,
                                     int maxDepth, bool recursive, int *budget) const
{
    QVariantMap info;
    if (!item || *budget <= 0)
        return info;
    // 隐去元素：返回空 map，调用方会连同整棵子树一起跳过
    if (isAgentHidden(item))
        return info;
    if (maxDepth >= 0 && depth > maxDepth)
        return info;

    --(*budget);

    QString accessibleName;
    int accessibleRole = 0;
    readAccessible(item, &accessibleName, &accessibleRole);

    QString text;
    const int textIndex = item->metaObject()->indexOfProperty("text");
    if (textIndex >= 0)
        text = item->property("text").toString();

    const QString type = cleanTypeName(item);
    QString name = accessibleName;
    if (name.isEmpty())
        name = item->objectName();
    if (name.isEmpty())
        name = text;
    if (name.isEmpty()) {
        const int titleIndex = item->metaObject()->indexOfProperty("title");
        if (titleIndex >= 0)
            name = item->property("title").toString();
    }
    if (name.isEmpty())
        name = type;

    // 是否可交互：自身声明了 clicked 信号，或内部包含 MouseArea
    bool interactive = item->metaObject()->indexOfSignal("clicked()") >= 0;
    if (!interactive) {
        const auto kids = item->childItems();
        for (QQuickItem *kid : kids) {
            if (kid->inherits("QQuickMouseArea")) {
                interactive = true;
                break;
            }
        }
    }

    const QPointF scenePos = item->mapToScene(QPointF(0, 0));

    info.insert(QStringLiteral("id"), path);
    info.insert(QStringLiteral("name"), name);
    info.insert(QStringLiteral("type"), type);
    info.insert(QStringLiteral("objectName"), item->objectName());
    if (m_engine) {
        if (QQmlContext *context = QQmlEngine::contextForObject(item))
            info.insert(QStringLiteral("file"), context->baseUrl().toString());
    }
    info.insert(QStringLiteral("x"), item->x());
    info.insert(QStringLiteral("y"), item->y());
    info.insert(QStringLiteral("width"), item->width());
    info.insert(QStringLiteral("height"), item->height());
    info.insert(QStringLiteral("globalX"), scenePos.x());
    info.insert(QStringLiteral("globalY"), scenePos.y());
    info.insert(QStringLiteral("visible"), item->isVisible());
    info.insert(QStringLiteral("enabled"), item->isEnabled());
    info.insert(QStringLiteral("opacity"), item->opacity());
    info.insert(QStringLiteral("interactive"), interactive);
    info.insert(QStringLiteral("depth"), depth);
    if (accessibleRole != 0)
        info.insert(QStringLiteral("role"), accessibleRole);

    // 常见语义值：只有属性真实存在时才输出，避免把 undefined 也塞给 Agent
    const auto addProperty = [&info, item](const char *key, const char *property) {
        if (item->metaObject()->indexOfProperty(property) >= 0) {
            const QVariant value = item->property(property);
            if (value.isValid())
                info.insert(QString::fromLatin1(key), value);
        }
    };
    addProperty("title", "title");
    if (!text.isEmpty())
        info.insert(QStringLiteral("text"), text);
    addProperty("value", "value");
    addProperty("checked", "checked");
    addProperty("currentIndex", "currentIndex");
    addProperty("current", "current");
    addProperty("placeholderText", "placeholderText");
    addProperty("icon", "icon");

    if (recursive) {
        QVariantList children;
        const auto kids = item->childItems();
        for (int i = 0; i < kids.size(); ++i) {
            QVariantMap child = elementInfo(kids.at(i),
                                            path + QLatin1Char('/') + QString::number(i),
                                            depth + 1, maxDepth, true, budget);
            if (!child.isEmpty())
                children.append(child);
        }
        info.insert(QStringLiteral("children"), children);
    }

    return info;
}

QVariantMap AgentBridge::elements(int maxDepth) const
{
    QQuickItem *root = visualRootItem();
    QVariantMap out;
    if (!root) {
        out.insert(QStringLiteral("root"), QString());
        out.insert(QStringLiteral("count"), 0);
        out.insert(QStringLiteral("elements"), QVariantList());
        return out;
    }

    QVariantList flat;
    int budget = kMaxNodes;

    // 深度优先拍平；children 数组只在 tree 里出现。
    // 用局部结构体而不是 QVariantMap 存指针，避免依赖指针元类型的自动注册。
    struct Frame {
        QQuickItem *item;
        QString path;
        int depth;
    };
    QList<Frame> stack;
    stack.append({root, QStringLiteral("root"), 0});

    while (!stack.isEmpty() && budget > 0) {
        const Frame frame = stack.takeLast();
        if (!frame.item)
            continue;

        QVariantMap info = elementInfo(frame.item, frame.path, frame.depth,
                                       maxDepth, false, &budget);
        if (info.isEmpty())
            continue;
        flat.append(info);

        if (maxDepth >= 0 && frame.depth >= maxDepth)
            continue;
        const auto kids = frame.item->childItems();
        for (int i = kids.size() - 1; i >= 0; --i) {
            stack.append({kids.at(i),
                          frame.path + QLatin1Char('/') + QString::number(i),
                          frame.depth + 1});
        }
    }

    out.insert(QStringLiteral("root"), QStringLiteral("root"));
    out.insert(QStringLiteral("count"), flat.size());
    out.insert(QStringLiteral("truncated"), budget <= 0);
    out.insert(QStringLiteral("elements"), flat);
    return out;
}

QVariantMap AgentBridge::tree(int maxDepth) const
{
    QQuickItem *root = visualRootItem();
    QVariantMap out;
    if (!root) {
        out.insert(QStringLiteral("root"), QVariantMap());
        return out;
    }

    int budget = kMaxNodes;
    const int effectiveDepth = maxDepth < 0 ? 12 : maxDepth;
    QVariantMap node = elementInfo(root, QStringLiteral("root"), 0,
                                   effectiveDepth, true, &budget);
    out.insert(QStringLiteral("root"), node);
    out.insert(QStringLiteral("truncated"), budget <= 0);
    out.insert(QStringLiteral("maxDepth"), effectiveDepth);
    return out;
}

QVariantMap AgentBridge::intents()
{
    QVariantMap out;
    const QVariant result = invokeRoot("agentIntents", QVariantList());
    if (!result.isValid()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("unavailable"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("QML 根对象没有提供 agentIntents()"));
        out.insert(QStringLiteral("intents"), QVariantList());
        return out;
    }

    const QVariantList list = result.toList();
    out.insert(QStringLiteral("ok"), true);
    out.insert(QStringLiteral("count"), list.size());
    out.insert(QStringLiteral("intents"), list);
    return out;
}

QVariantMap AgentBridge::perform(const QVariantMap &request)
{
    const QString action = request.value(QStringLiteral("action")).toString();

    // 审计：所有动作（含 set / click / input / invoke）都留一条带时间戳的记录
    qInfo("[Agent][audit] %s action=%s target=%s property=%s",
          qPrintable(QDateTime::currentDateTime().toString(Qt::ISODate)),
          qPrintable(action),
          qPrintable(request.value(QStringLiteral("target")).toString()),
          qPrintable(request.value(QStringLiteral("property")).toString()));

    // 元素级模拟操作：通用能力，直接在本类实现（应用零改动即可被操控）
    if (action == QLatin1String("click") || action == QLatin1String("input")
            || action == QLatin1String("set")) {
        const QString target = request.value(QStringLiteral("target")).toString();
        QVariantMap out;
        out.insert(QStringLiteral("action"), action);
        out.insert(QStringLiteral("target"), target);
        if (target.isEmpty()) {
            out.insert(QStringLiteral("ok"), false);
            out.insert(QStringLiteral("code"), QStringLiteral("bad-request"));
            out.insert(QStringLiteral("message"),
                       QStringLiteral("缺少 target（objectName 或 elements[].id）"));
            return out;
        }
        QQuickItem *item = resolveTarget(target);
        if (!item) {
            out.insert(QStringLiteral("ok"), false);
            out.insert(QStringLiteral("code"), QStringLiteral("target-not-found"));
            out.insert(QStringLiteral("message"),
                       QStringLiteral("当前页面找不到元素：") + target);
            return out;
        }
        if (action == QLatin1String("click"))
            return doClick(item);
        if (action == QLatin1String("input"))
            return doInput(item, request.value(QStringLiteral("value")));
        return doSet(item, request.value(QStringLiteral("property")).toString(),
                     request.value(QStringLiteral("value")));
    }

    // 业务动作（invoke 等）：原样转发给 QML，本类不持有业务逻辑
    const QVariant result = invokeRoot("agentPerform", {QVariant(request)});
    if (result.isValid()) {
        QVariantMap out = result.toMap();
        if (out.isEmpty()) {
            out.insert(QStringLiteral("ok"), true);
        }
        return out;
    }

    // 根对象没有实现 agentPerform：统一走"已预留"响应。
    QVariantMap out;
    out.insert(QStringLiteral("ok"), false);
    out.insert(QStringLiteral("code"), QStringLiteral("not-implemented"));
    out.insert(QStringLiteral("action"), action);
    out.insert(QStringLiteral("message"),
               QStringLiteral("该能力已预留协议与架构；实现位置为 QML 根对象的 "
                              "agentPerform(request)，补齐时无需改动 AgentBridge。"));
    return out;
}

// ── 元素定位 ────────────────────────────────────────────────
// target 两种写法都支持：
//   · objectName（推荐，跨版本稳定）—— 深度优先找第一个同名元素
//   · id 路径（root/0/2/1，同一帧内唯一）—— 按 childItems 下标逐层走
QQuickItem *AgentBridge::resolveTarget(const QString &target) const
{
    QQuickItem *root = visualRootItem();
    if (!root)
        return nullptr;

    if (target == QLatin1String("root"))
        return isAgentHidden(root) ? nullptr : root;

    // id 路径：以 "root/" 开头
    if (target.startsWith(QLatin1String("root/"))) {
        QQuickItem *item = root;
        const QStringList parts = target.mid(5).split(QLatin1Char('/'));
        for (const QString &part : parts) {
            bool isNumber = false;
            const int index = part.toInt(&isNumber);
            if (!isNumber || !item)
                return nullptr;
            const auto kids = item->childItems();
            if (index < 0 || index >= kids.size())
                return nullptr;
            item = kids.at(index);
            // 隐去子树整体不可达，路径中任何一级命中即拒绝
            if (isAgentHidden(item))
                return nullptr;
        }
        return item;
    }

    // objectName：迭代式深度优先（避免递归栈在异常深树上爆掉）
    QList<QQuickItem *> stack;
    stack.append(root);
    while (!stack.isEmpty()) {
        QQuickItem *item = stack.takeLast();
        // 隐去子树整体跳过：既不返回命中，也不继续向下找
        if (isAgentHidden(item))
            continue;
        if (item->objectName() == target)
            return item;
        const auto kids = item->childItems();
        for (int i = kids.size() - 1; i >= 0; --i)
            stack.append(kids.at(i));
    }
    return nullptr;
}

// 元素快照（动作结果里带上，Agent 不用二次请求就能看到操作对象状态）
static QVariantMap actionElementInfo(QQuickItem *item)
{
    QVariantMap info;
    info.insert(QStringLiteral("objectName"), item->objectName());
    info.insert(QStringLiteral("type"), cleanTypeName(item));
    info.insert(QStringLiteral("visible"), item->isVisible());
    info.insert(QStringLiteral("enabled"), item->isEnabled());
    return info;
}

QVariantMap AgentBridge::doClick(QQuickItem *item) const
{
    QVariantMap out;
    out.insert(QStringLiteral("action"), QStringLiteral("click"));
    out.insert(QStringLiteral("target"), item->objectName());
    out.insert(QStringLiteral("element"), actionElementInfo(item));

    QQuickWindow *win = item->window();
    if (win && item->width() > 0 && item->height() > 0) {
        // 真实鼠标事件：通过 QPA 输入注入通道（QWindowSystemInterface，与
        // QTest::mouseClick 同一条路径）投递 press + release —— 事件带
        // spontaneous 标记、会更新指针设备状态，MouseArea / Button /
        // PointerHandler 全部按真人点击响应，界面实时反馈。
        // 注意：直接 QCoreApplication::postEvent 一个手工构造的 QMouseEvent
        // 不会走这条通道，Qt6 的 QQuickWindow 指针派发会忽略它。
        const QPointF center = item->mapToScene(QPointF(item->width() / 2.0,
                                                       item->height() / 2.0));
        const QPointF global = win->mapToGlobal(center.toPoint());
        const ulong ts = static_cast<ulong>(QDateTime::currentMSecsSinceEpoch());
        QWindowSystemInterface::handleMouseEvent(
            win, ts, center, global, Qt::LeftButton, Qt::LeftButton,
            QEvent::MouseButtonPress);
        QWindowSystemInterface::handleMouseEvent(
            win, ts, center, global, Qt::NoButton, Qt::LeftButton,
            QEvent::MouseButtonRelease);
        QWindowSystemInterface::flushWindowSystemEvents();
        out.insert(QStringLiteral("ok"), true);
        out.insert(QStringLiteral("method"), QStringLiteral("mouse-event"));
        out.insert(QStringLiteral("sceneX"), center.x());
        out.insert(QStringLiteral("sceneY"), center.y());
        out.insert(QStringLiteral("note"),
                   QStringLiteral("事件已排队进入正常派发链，状态变化以 watch 推送为准。"));
        return out;
    }

    // 零尺寸元素兜底：直接触发 clicked 信号（无参版本）
    const int idx = item->metaObject()->indexOfSignal("clicked()");
    if (idx >= 0) {
        const bool ok = item->metaObject()->method(idx).invoke(
            item, Qt::DirectConnection, QGenericReturnArgument());
        out.insert(QStringLiteral("ok"), ok);
        out.insert(QStringLiteral("method"), QStringLiteral("signal"));
        if (!ok)
            out.insert(QStringLiteral("code"), QStringLiteral("click-failed"));
        return out;
    }

    out.insert(QStringLiteral("ok"), false);
    out.insert(QStringLiteral("code"), QStringLiteral("not-clickable"));
    out.insert(QStringLiteral("message"),
               QStringLiteral("元素尺寸为 0 且没有无参 clicked() 信号，无法模拟点击。"));
    return out;
}

QVariantMap AgentBridge::doInput(QQuickItem *item, const QVariant &value) const
{
    QVariantMap out;
    out.insert(QStringLiteral("action"), QStringLiteral("input"));
    out.insert(QStringLiteral("target"), item->objectName());

    const int textIndex = item->metaObject()->indexOfProperty("text");
    if (textIndex < 0) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("no-text-property"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("元素没有 text 属性（不是文本输入框）。"));
        return out;
    }
    if (!item->setProperty("text", value.toString())) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("input-failed"));
        return out;
    }

    // 光标落到末尾，与真人输入后的观感一致（属性存在才写，不报错）
    if (item->metaObject()->indexOfProperty("cursorPosition") >= 0)
        item->setProperty("cursorPosition", value.toString().length());

    out.insert(QStringLiteral("ok"), true);
    out.insert(QStringLiteral("text"), item->property("text").toString());
    out.insert(QStringLiteral("element"), actionElementInfo(item));
    return out;
}

QVariantMap AgentBridge::doSet(QQuickItem *item, const QString &property,
                               const QVariant &value) const
{
    QVariantMap out;
    out.insert(QStringLiteral("action"), QStringLiteral("set"));
    out.insert(QStringLiteral("target"), item->objectName());
    out.insert(QStringLiteral("property"), property);

    if (property.isEmpty()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("bad-request"));
        out.insert(QStringLiteral("message"), QStringLiteral("set 需要 property 字段。"));
        return out;
    }
    if (item->metaObject()->indexOfProperty(property.toLatin1().constData()) < 0) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("no-such-property"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("元素没有属性：") + property);
        return out;
    }
    if (!item->setProperty(property.toLatin1().constData(), value)) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("set-failed"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("属性存在但写入失败（类型不匹配或只读）。"));
        return out;
    }

    out.insert(QStringLiteral("ok"), true);
    out.insert(QStringLiteral("value"), item->property(property.toLatin1().constData()));
    out.insert(QStringLiteral("element"), actionElementInfo(item));
    return out;
}

// ── 页面变化订阅 ────────────────────────────────────────────
QVariantMap AgentBridge::watch(bool enabled, int intervalMs, int depth)
{
    m_watchIntervalMs = qBound(100, intervalMs, 5000);
    m_watchDepth = depth;

    QVariantMap out;
    out.insert(QStringLiteral("enabled"), enabled);
    out.insert(QStringLiteral("intervalMs"), m_watchIntervalMs);
    out.insert(QStringLiteral("depth"), m_watchDepth);

    if (enabled) {
        // 基线快照：订阅者据此判断"从哪一帧开始"，签名对齐后只推真实变化
        const QVariantMap snapshot = elements(m_watchDepth);
        m_watchSignature = signatureFor(snapshot);
        out.insert(QStringLiteral("snapshot"), snapshot);
        out.insert(QStringLiteral("seq"), m_watchSeq);
    }
    return out;
}

void AgentBridge::updateWatchTimer()
{
    if (!m_watchTimer) {
        m_watchTimer = new QTimer(this);
        connect(m_watchTimer, &QTimer::timeout, this, &AgentBridge::pollWatchers);
    }
    if (!m_watchers.isEmpty()) {
        if (!m_watchTimer->isActive())
            m_watchTimer->start(m_watchIntervalMs);
    } else {
        m_watchTimer->stop();
    }
}

void AgentBridge::pollWatchers()
{
    if (m_watchers.isEmpty()) {
        updateWatchTimer();
        return;
    }

    const QVariantMap snapshot = elements(m_watchDepth);
    const QByteArray signature = signatureFor(snapshot);
    if (signature == m_watchSignature)
        return;   // 页面没变：不打扰订阅者

    m_watchSignature = signature;
    ++m_watchSeq;

    QVariantMap event;
    event.insert(QStringLiteral("event"), QStringLiteral("pageChanged"));
    event.insert(QStringLiteral("seq"), m_watchSeq);
    event.insert(QStringLiteral("timestamp"), QDateTime::currentMSecsSinceEpoch());
    event.insert(QStringLiteral("result"), snapshot);

    const QByteArray line =
        QJsonDocument(QJsonObject::fromVariantMap(event)).toJson(QJsonDocument::Compact)
        + '\n';
    for (QLocalSocket *socket : m_watchers) {
        socket->write(line);
        socket->flush();
    }
}

// 签名只含"结构 + 语义"字段（不含几何 / 透明度），动画过程不会刷屏；
// 切页、文本更新、开关状态变化都会改变签名。
QByteArray AgentBridge::signatureFor(const QVariantMap &snapshot)
{
    QByteArray raw;
    const QVariantList elementsList = snapshot.value(QStringLiteral("elements")).toList();
    raw.reserve(elementsList.size() * 64);
    for (const QVariant &v : elementsList) {
        const QVariantMap e = v.toMap();
        raw += e.value(QStringLiteral("id")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("type")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("objectName")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("name")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("text")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("value")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("checked")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("currentIndex")).toString().toUtf8();
        raw += '|';
        raw += e.value(QStringLiteral("visible")).toBool() ? '1' : '0';
        raw += e.value(QStringLiteral("enabled")).toBool() ? '1' : '0';
        raw += e.value(QStringLiteral("interactive")).toBool() ? '1' : '0';
        raw += '\n';
    }
    return QCryptographicHash::hash(raw, QCryptographicHash::Sha1);
}

// ── 应用源码读取 ────────────────────────────────────────────
QVariantMap AgentBridge::source(const QString &appId, const QString &file)
{
    QVariantMap out;
    out.insert(QStringLiteral("app"), appId);

    if (appId.isEmpty()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("bad-request"));
        out.insert(QStringLiteral("message"), QStringLiteral("缺少 app（注册表里的应用 id）"));
        return out;
    }

    // 应用目录交给 QML 解析：AgentBridge 不认识 Apps / 注册表（业务边界）
    const QVariant dirVar = invokeRoot("agentAppDir", {QVariant(appId)});
    if (!dirVar.isValid()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("unavailable"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("QML 根对象没有提供 agentAppDir()"));
        return out;
    }
    const QString root = QDir::cleanPath(dirVar.toString());
    if (root.isEmpty() || !QFileInfo(root).isDir()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("source-unavailable"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("应用不存在或不是 ZUI 包（只有 ZUI 包的源码可读）。"));
        return out;
    }

    if (file.isEmpty()) {
        // 清单模式：列出包内全部文件（相对路径 + 大小）
        QVariantList files;
        QDirIterator it(root, QDir::Files | QDir::NoDotAndDotDot,
                        QDirIterator::Subdirectories);
        bool truncated = false;
        while (it.hasNext()) {
            if (files.size() >= kMaxSourceFiles) {
                truncated = true;
                break;
            }
            const QString abs = it.next();
            QVariantMap entry;
            entry.insert(QStringLiteral("path"),
                         QDir(root).relativeFilePath(abs));
            entry.insert(QStringLiteral("size"), it.fileInfo().size());
            files.append(entry);
        }
        out.insert(QStringLiteral("ok"), true);
        out.insert(QStringLiteral("dir"), root);
        out.insert(QStringLiteral("count"), files.size());
        out.insert(QStringLiteral("truncated"), truncated);
        out.insert(QStringLiteral("files"), files);
        return out;
    }

    // 读取模式：cleanPath + 前缀校验，禁止穿越出包目录
    const QString abs = QDir::cleanPath(root + QLatin1Char('/') + file);
    if (!abs.startsWith(root + QLatin1Char('/'))) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("path-escape"));
        out.insert(QStringLiteral("message"), QStringLiteral("file 指向应用目录之外。"));
        return out;
    }
    const QFileInfo info(abs);
    if (!info.exists() || !info.isFile()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("file-not-found"));
        out.insert(QStringLiteral("message"), QStringLiteral("找不到文件：") + file);
        return out;
    }
    if (info.size() > kMaxSourceBytes) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("file-too-large"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("文件超过 %1 KB，不返回内容。").arg(kMaxSourceBytes / 1024));
        return out;
    }

    QFile f(abs);
    if (!f.open(QIODevice::ReadOnly)) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("read-failed"));
        out.insert(QStringLiteral("message"), f.errorString());
        return out;
    }

    out.insert(QStringLiteral("ok"), true);
    out.insert(QStringLiteral("path"), file);
    out.insert(QStringLiteral("size"), info.size());
    out.insert(QStringLiteral("content"),
                 QString::fromUtf8(f.readAll()));
    return out;
}

QVariantMap AgentBridge::describe() const
{
    QVariantMap out;
    out.insert(QStringLiteral("schemaVersion"), QStringLiteral("1.1"));
    out.insert(QStringLiteral("endpoint"), m_endpoint);
    out.insert(QStringLiteral("app"), QStringLiteral("Zaiyi CarOS"));

    QVariantList capabilities{
        QStringLiteral("elements"), QStringLiteral("tree"),
        QStringLiteral("intents"), QStringLiteral("perform"),
        QStringLiteral("watch"), QStringLiteral("source")
    };
    out.insert(QStringLiteral("capabilities"), capabilities);

    // 两级能力模型：
    //   1) 能力获取不变 —— manifest 声明的 Intent 在应用未启动时即可经
    //      system.listApps 获取；运行时动作经 intents / perform invoke 调用。
    //   2) 降级操控 —— 声明不完整时：source 读源码 → watch 订阅页面结构变化
    //      → click / input / set 像真人一样实时操控界面。
    QVariantMap actions;

    QVariantMap invoke;
    invoke.insert(QStringLiteral("status"), QStringLiteral("ready"));
    invoke.insert(QStringLiteral("request"), QVariantMap{
        {QStringLiteral("action"), QStringLiteral("invoke")},
        {QStringLiteral("intent"), QStringLiteral("system.openApp")},
        {QStringLiteral("params"), QVariantMap{{QStringLiteral("id"), QStringLiteral("settings")}}}});
    actions.insert(QStringLiteral("invoke"), invoke);

    const auto ready = [](const QVariantMap &request, const QString &note) {
        QVariantMap action;
        action.insert(QStringLiteral("status"), QStringLiteral("ready"));
        action.insert(QStringLiteral("request"), request);
        action.insert(QStringLiteral("note"), note);
        return action;
    };
    const QString targetSelector = QStringLiteral("elements[].objectName | elements[].id");
    actions.insert(QStringLiteral("click"), ready(
        QVariantMap{{QStringLiteral("action"), QStringLiteral("click")},
                    {QStringLiteral("target"), targetSelector}},
        QStringLiteral("向元素中心注入真实鼠标事件，走正常事件派发链，界面实时反馈。")));
    actions.insert(QStringLiteral("input"), ready(
        QVariantMap{{QStringLiteral("action"), QStringLiteral("input")},
                    {QStringLiteral("target"), targetSelector},
                    {QStringLiteral("value"), QStringLiteral("要输入的文本")}},
        QStringLiteral("写入元素的 text 属性（TextInput / TextField 等）。")));
    actions.insert(QStringLiteral("set"), ready(
        QVariantMap{{QStringLiteral("action"), QStringLiteral("set")},
                    {QStringLiteral("target"), targetSelector},
                    {QStringLiteral("property"), QStringLiteral("checked")},
                    {QStringLiteral("value"), true}},
        QStringLiteral("写入任意已声明属性；失败返回 no-such-property / set-failed。")));
    out.insert(QStringLiteral("actions"), actions);

    // 服务端推送事件（仅 watch 订阅连接会收到）
    out.insert(QStringLiteral("events"), QVariantMap{
        {QStringLiteral("pageChanged"), QVariantMap{
            {QStringLiteral("trigger"), QStringLiteral("订阅期间页面结构 / 语义签名变化")},
            {QStringLiteral("payload"), QVariantMap{
                {QStringLiteral("event"), QStringLiteral("pageChanged")},
                {QStringLiteral("seq"), QStringLiteral("自订阅以来的推送序号")},
                {QStringLiteral("timestamp"), QStringLiteral("epoch 毫秒")},
                {QStringLiteral("result"), QStringLiteral("elements 同构快照")}}},
            {QStringLiteral("watch"), QVariantMap{
                {QStringLiteral("command"), QStringLiteral("watch")},
                {QStringLiteral("params"), QVariantMap{
                    {QStringLiteral("enabled"), true},
                    {QStringLiteral("intervalMs"), 400},
                    {QStringLiteral("depth"), -1}}}}}}}});

    out.insert(QStringLiteral("selector"), QVariantMap{
        {QStringLiteral("preferred"), QStringLiteral("objectName")},
        {QStringLiteral("fallback"), QStringLiteral("elements[].id")},
        {QStringLiteral("note"), QStringLiteral("id 是树内位置路径，页面结构变化后可能改变；"
                                                "objectName 由应用显式设置，跨版本稳定。")}});

    out.insert(QStringLiteral("source"), QVariantMap{
        {QStringLiteral("command"), QStringLiteral("source")},
        {QStringLiteral("params"), QVariantMap{
            {QStringLiteral("app"), QStringLiteral("zui:<manifest id>")},
            {QStringLiteral("file"), QStringLiteral("留空=列清单；相对路径=读内容")}}},
        {QStringLiteral("note"), QStringLiteral("只读 ZUI 包目录内的文件，禁止路径穿越。")}});

    return out;
}

QVariantMap AgentBridge::handle(const QString &command, const QVariantMap &params,
                                QLocalSocket *socket)
{
    QVariantMap out;
    if (command == QLatin1String("describe")) {
        out.insert(QStringLiteral("ok"), true);
        out.insert(QStringLiteral("command"), command);
        out.insert(QStringLiteral("result"), describe());
        return out;
    }
    if (command == QLatin1String("elements")) {
        out.insert(QStringLiteral("ok"), true);
        out.insert(QStringLiteral("command"), command);
        out.insert(QStringLiteral("result"), elements(params.value(QStringLiteral("depth"), -1).toInt()));
        return out;
    }
    if (command == QLatin1String("tree")) {
        out.insert(QStringLiteral("ok"), true);
        out.insert(QStringLiteral("command"), command);
        out.insert(QStringLiteral("result"), tree(params.value(QStringLiteral("depth"), 12).toInt()));
        return out;
    }
    if (command == QLatin1String("intents")) {
        QVariantMap result = intents();
        out.insert(QStringLiteral("ok"), result.value(QStringLiteral("ok"), true));
        out.insert(QStringLiteral("command"), command);
        out.insert(QStringLiteral("result"), result);
        return out;
    }
    if (command == QLatin1String("perform")) {
        // 允许 {"params": {...请求...}} 或 {"params": {"request": {...}}}
        const QVariantMap request = params.contains(QStringLiteral("request"))
            ? params.value(QStringLiteral("request")).toMap() : params;
        QVariantMap result = perform(request);
        out.insert(QStringLiteral("ok"), result.value(QStringLiteral("ok"), false));
        out.insert(QStringLiteral("command"), command);
        out.insert(QStringLiteral("result"), result);
        return out;
    }
    if (command == QLatin1String("watch")) {
        const bool enabled = params.value(QStringLiteral("enabled"), true).toBool();
        QVariantMap result = watch(enabled,
                                   params.value(QStringLiteral("intervalMs"), 400).toInt(),
                                   params.value(QStringLiteral("depth"), -1).toInt());
        // 按连接记账：同一连接重复 watch 只更新参数，不重复订阅
        if (enabled)
            m_watchers.insert(socket);
        else
            m_watchers.remove(socket);
        updateWatchTimer();
        out.insert(QStringLiteral("ok"), true);
        out.insert(QStringLiteral("command"), command);
        out.insert(QStringLiteral("result"), result);
        return out;
    }
    if (command == QLatin1String("source")) {
        QVariantMap result = source(params.value(QStringLiteral("app")).toString(),
                                    params.value(QStringLiteral("file")).toString());
        out.insert(QStringLiteral("ok"), result.value(QStringLiteral("ok"), false));
        out.insert(QStringLiteral("command"), command);
        out.insert(QStringLiteral("result"), result);
        return out;
    }

    out.insert(QStringLiteral("ok"), false);
    out.insert(QStringLiteral("command"), command);
    out.insert(QStringLiteral("code"), QStringLiteral("unknown-command"));
    out.insert(QStringLiteral("message"),
               QStringLiteral("可用命令：describe / elements / tree / intents / perform "
                              "/ watch / source"));
    return out;
}

QVariantMap AgentBridge::callRunning(const QString &command, const QVariantMap &params,
                                     int timeoutMs)
{
    QVariantMap out;

    // 本地协议需要先过鉴权：读取桌面进程启动时生成的令牌
    QFile tokenFile(tokenPath());
    if (!tokenFile.open(QIODevice::ReadOnly | QIODevice::Text)) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("auth-unavailable"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("找不到 Agent 访问令牌（桌面进程未启动或未启用 Agent 服务）"));
        return out;
    }
    const QString token = QString::fromLatin1(tokenFile.readLine()).trimmed();
    if (token.isEmpty()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("auth-unavailable"));
        out.insert(QStringLiteral("message"), QStringLiteral("Agent 访问令牌为空"));
        return out;
    }

    QLocalSocket socket;
    socket.connectToServer(socketPath());
    if (!socket.waitForConnected(timeoutMs)) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("not-running"));
        out.insert(QStringLiteral("message"),
                   QStringLiteral("连不上 %1（桌面进程未启动或未启用 Agent 服务）")
                       .arg(socketPath()));
        return out;
    }

    // 首帧鉴权，后续帧仍是原来的单行 JSON
    socket.write(QByteArrayLiteral("AUTH ") + token.toLatin1() + '\n');
    socket.flush();

    const QJsonObject request{
        {QStringLiteral("command"), command},
        {QStringLiteral("params"), QJsonObject::fromVariantMap(params)}
    };
    socket.write(QJsonDocument(request).toJson(QJsonDocument::Compact) + '\n');
    socket.flush();

    QByteArray buffer;
    while (!buffer.contains('\n')) {
        const bool ready = socket.waitForReadyRead(timeoutMs);
        if (!ready && socket.bytesAvailable() <= 0) {
            out.insert(QStringLiteral("ok"), false);
            out.insert(QStringLiteral("code"), QStringLiteral("timeout"));
            out.insert(QStringLiteral("message"), QStringLiteral("等待桌面响应超时"));
            return out;
        }
        buffer += socket.readAll();
    }

    const int newline = buffer.indexOf('\n');
    const QByteArray line = buffer.left(newline);
    QJsonParseError parseError;
    const QJsonDocument doc = QJsonDocument::fromJson(line, &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
        out.insert(QStringLiteral("ok"), false);
        out.insert(QStringLiteral("code"), QStringLiteral("bad-response"));
        out.insert(QStringLiteral("message"), parseError.errorString());
        return out;
    }
    return doc.object().toVariantMap();
}
