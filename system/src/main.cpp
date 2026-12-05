#include "AgentBridge.h"
#include "Host.h"

#include <QDir>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonParseError>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QStringList>
#include <QTextStream>

// 必须与 qml/Main.qml 里的 WaylandCompositor.socketName 保持一致
static const char *kCompositorSocket = "wayland-zc";

/*!
    Zaiyi CarOS 桌面 —— 合成器宿主

    只做三件事：建 QGuiApplication、把两个 QML 导入路径挂上、加载 Shell 的 Main.qml。
    真正的合成器逻辑（WaylandCompositor / XdgShell / 各层）都在 qml/Main.qml 里，
    后续 D-Bus 服务、平台适配也在这个进程里加。
*/
static QString pathFromEnv(const char *name, const QString &fallback)
{
    const QByteArray value = qgetenv(name);
    return value.isEmpty() ? fallback : QString::fromLocal8Bit(value);
}

int main(int argc, char *argv[])
{
    // 子进程模式：抽安卓应用图标（拉 APK + aapt + 合成很慢，放到独立进程里做，
    // 这样桌面的 UI 线程一次都不会被卡住）。不需要 GUI，也就不用起 QGuiApplication。
    if (argc >= 2 && qstrcmp(argv[1], "--android-icon") == 0) {
        QCoreApplication helperApp(argc, argv);
        if (argc < 3)
            return 2;
        Host host(QString::fromLatin1(kCompositorSocket), nullptr, /*headless=*/true);
        const QString icon = host.resolveAndroidIcon(QString::fromLocal8Bit(argv[2]));
        return icon.isEmpty() ? 1 : 0;
    }

    // 打包 / 部署脚本用它取版本号（唯一权威来源见 CMakeLists 的 project(... VERSION ...)）
    if (argc >= 2 && (qstrcmp(argv[1], "--version") == 0 || qstrcmp(argv[1], "-v") == 0)) {
        QTextStream(stdout) << "Zaiyi CarOS " << ZC_VERSION << " · " << zcVendor() << Qt::endl;
        return 0;
    }

    // ── AI Agent 标准接口（CLI 客户端）───────────────────────────
    // 用法：
    //   zc-desktop --agent describe
    //   zc-desktop --agent elements [--depth N]
    //   zc-desktop --agent tree [--depth N]
    //   zc-desktop --agent intents
    //   zc-desktop --agent perform '{"action":"invoke","intent":"system.openApp","params":{"id":"settings"}}'
    //   zc-desktop --agent perform '{"action":"click","target":"appTile:settings"}'
    //   zc-desktop --agent source '{"app":"zui:dev.zcarplay.hello"}'
    //   zc-desktop --agent source '{"app":"zui:dev.zcarplay.hello","file":"main.qml"}'
    //
    // watch（页面变化订阅）是长连接推送，不走一次性 CLI：
    // 外部 Agent 直接连 $XDG_RUNTIME_DIR/zcarplay-agent.sock 发
    // {"command":"watch","params":{"enabled":true}} 后持续收 pageChanged 事件行。
    //
    // CLI 不自己解析页面：它把命令发给正在运行的桌面进程（本地套接字），
    // 由进程内的 AgentBridge 采集真实 QML 树后回传 JSON。
    if (argc >= 3 && qstrcmp(argv[1], "--agent") == 0) {
        QCoreApplication agentApp(argc, argv);
        const QString command = QString::fromLocal8Bit(argv[2]);

        QVariantMap params;
        for (int i = 3; i < argc; ++i) {
            const QByteArray arg(argv[i]);
            if (arg == "--depth" && i + 1 < argc) {
                params.insert(QStringLiteral("depth"),
                              QString::fromLocal8Bit(argv[++i]).toInt());
                continue;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(arg);
            if (doc.isObject()) {
                const QVariantMap parsed = doc.object().toVariantMap();
                for (auto it = parsed.constBegin(); it != parsed.constEnd(); ++it)
                    params.insert(it.key(), it.value());
            }
        }

        const QVariantMap response = AgentBridge::callRunning(command, params);
        QTextStream(stdout) << QString::fromUtf8(
            QJsonDocument(QJsonObject::fromVariantMap(response))
                .toJson(QJsonDocument::Indented));
        return response.value(QStringLiteral("ok")).toBool() ? 0 : 1;
    }

    QGuiApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("Zaiyi CarOS Desktop"));
    app.setOrganizationName(QStringLiteral("ZCarPlay"));

    // 用 Basic 风格，避免依赖具体平台的 Controls 主题
    QQuickStyle::setStyle(QStringLiteral("Basic"));

    // QML 的位置：优先用环境变量（dev-run.sh 和安装好的启动器都会设），
    // 否则按相对可执行文件的常见布局依次探测 —— 开发树和安装布局都能自己找到，
    // 这样即使直接跑 build/zc-desktop（不经过启动器）也不会“找不到 Main.qml”。
    const QDir appDir(QCoreApplication::applicationDirPath());
    const auto pickDir = [&appDir](const char *env, const QStringList &relCandidates,
                                   const QString &marker) {
        const QString fromEnv = pathFromEnv(env, QString());
        if (!fromEnv.isEmpty())
            return fromEnv;
        for (const QString &rel : relCandidates) {
            const QString dir = QDir::cleanPath(appDir.filePath(rel));
            if (QFileInfo::exists(dir + marker))
                return dir;
        }
        return QDir::cleanPath(appDir.filePath(relCandidates.value(0)));
    };

    // 本工程 QML（Main.qml）：源码树构建在 ../qml；安装布局（/opt/zcarplay）在 ../system/qml
    const QString selfQmlDir = pickDir("ZC_SELF_QML_DIR",
                                       {QStringLiteral("../qml"), QStringLiteral("../system/qml")},
                                       QStringLiteral("/Main.qml"));
    // 桌面 Shell 模块：源码树 ../../desk/qml；安装布局 ../desk/qml
    const QString deskQmlDir = pickDir("ZC_DESK_QML_DIR",
                                       {QStringLiteral("../../desk/qml"), QStringLiteral("../desk/qml")},
                                       QStringLiteral("/ZCarPlay/qmldir"));
    // ZUI 框架：源码树 ../../zui；安装布局 ../zui
    const QString zuiDir = pickDir("ZC_ZUI_DIR",
                                   {QStringLiteral("../../zui"), QStringLiteral("../zui")},
                                   QStringLiteral("/ZUI/qmldir"));

    QQmlApplicationEngine engine;

    // ── AI Agent 桥 ─────────────────────────────────────────
    // 必须在 engine.load() 之前注入 context property：
    // Main.qml 的 Component.onCompleted 会调用 Agent.attach(compositor, desk)，
    // 把"业务入口对象"和"元素采集起点"绑定进来。
    AgentBridge agentBridge(&engine);
    engine.rootContext()->setContextProperty(QStringLiteral("Agent"), &agentBridge);

    // 平台能力（系统负载 / 设置持久化 / U 盘扫描 / 安装）
    Host host(QString::fromLatin1(kCompositorSocket));
    engine.rootContext()->setContextProperty(QStringLiteral("Host"), &host);

    // 复用原型里的桌面 Shell 模块：ZCarPlay / ZCarPlay.Core / ZCarPlay.Layers ...
    engine.addImportPath(deskQmlDir);
    // ZUI 框架：ZUI / ZUI.Tokens / ZUI.Style ...
    engine.addImportPath(zuiDir);
    // 本工程的 QML
    engine.addImportPath(selfQmlDir);

    const QUrl url = QUrl::fromLocalFile(selfQmlDir + QStringLiteral("/Main.qml"));
    QObject::connect(
        &engine, &QQmlApplicationEngine::objectCreated, &app,
        [url](QObject *obj, const QUrl &objUrl) {
            if (!obj && url == objUrl)
                QCoreApplication::exit(-1);
        },
        Qt::QueuedConnection);

    engine.load(url);
    if (engine.rootObjects().isEmpty())
        return -1;

    // 兜底绑定（QML 没 attach 时至少保证根对象可用），然后开放本地协议。
    agentBridge.attach(engine.rootObjects().first());
    agentBridge.startServer();

    return app.exec();
}
