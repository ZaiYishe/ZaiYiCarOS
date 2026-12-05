#include "AiService.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonValue>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QProcess>
#include <QProcessEnvironment>
#include <QRegularExpression>
#include <QSet>
#include <QSysInfo>
#include <QThread>
#include <QTimer>
#include <QUrl>
#include <QtMath>

#include <algorithm>
#include <cmath>

#ifdef Q_OS_LINUX
#include <fcntl.h>
#include <unistd.h>
#endif

namespace {

// 上下文权重：半衰期 30 分钟；被使用一次 ×1.25，封顶 4
constexpr qint64 kHalfLifeMs = 30 * 60 * 1000;
constexpr double kUseBoost = 1.25;
constexpr double kMaxMsgWeight = 4.0;
constexpr double kMinMsgWeight = 0.05;

// 预算：单应用 / 全局的条数与字符上限（超出淘汰权重最低的消息）
constexpr int kMaxMsgsPerApp = 40;
constexpr int kMaxCharsPerApp = 24000;
constexpr int kMaxMsgsGlobal = 120;
constexpr int kMaxCharsGlobal = 72000;

// 6 小时没人碰且总权重很低 → 整段上下文清掉
constexpr qint64 kContextIdleMs = 6 * 60 * 60 * 1000;
constexpr double kContextMinWeight = 0.5;

// 模型加载上限（CPU 上 1.5B 冷启动可能要几十秒）
constexpr qint64 kLoadTimeoutMs = 180 * 1000;

QString defaultSystemPrompt()
{
    return QStringLiteral("你是千问（Qwen），由阿里巴巴通义实验室研发，"
                          "现在是载异 CarOS 车载系统里的 AI 助手。回答要简洁、口语化，"
                          "适合在驾驶场景中听；不确定的内容要直说，不要编造。"
                          "被问到身份时就说自己是千问；不要自称其他模型名或版本号，"
                          "也不要提及或猜测自己的参数量、模型规模等训练细节。");
}

// 语音助手 Zinnia 的请求统一交给千问处理：无需视觉 / 截图，
// 页面信息与操作走本机已有的 Agent 工具链（Intent + AgentBridge 元素结构）。
QString zinniaSystemSuffix()
{
    return QStringLiteral("当前请求来自语音助手 Zinnia：Zinnia 的请求暂时由千问处理，"
                          "请直接以千问的身份回应。完成任务时使用本机 Agent 工具链"
                          "（Intent 调用、AgentBridge 的元素结构与点击 / 输入）；"
                          "不要请求、依赖或描述图片与截图。");
}

bool isZinniaApp(const QString &appId)
{
    const QString id = appId.trimmed().toLower();
    return id == QLatin1String("zinnia")
        || id == QLatin1String("system.zinnia")
        || id.endsWith(QLatin1String(".zinnia"));
}

// ── 内存 / 硬件探测（4GB 设备的按需排布依据）──────────────────

// 低于这个可用内存就认为"内存紧张"，开始回收模型页缓存（单位 MB）
constexpr qint64 kLowMemMb = 600;

// 当前可用内存（MB）；读不到返回 -1（非 Linux / 容器里没有 /proc）
qint64 availableMemoryMb()
{
#ifdef Q_OS_LINUX
    QFile file(QStringLiteral("/proc/meminfo"));
    if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        while (!file.atEnd()) {
            const QByteArray line = file.readLine();
            if (!line.startsWith("MemAvailable:"))
                continue;
            const QList<QByteArray> parts = line.simplified().split(' ');
            if (parts.size() >= 2)
                return parts.at(1).toLongLong() / 1024;
        }
    }
#endif
    return -1;
}

// 物理核数：/proc/cpuinfo 里按 (physical id, core id) 去重；超线程不算
int physicalCoreCount()
{
#ifdef Q_OS_LINUX
    QFile file(QStringLiteral("/proc/cpuinfo"));
    if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QSet<QString> cores;
        QString physicalId;
        QString coreId;
        const auto flush = [&cores, &physicalId, &coreId] {
            if (!coreId.isEmpty())
                cores.insert(physicalId + QLatin1Char('/') + coreId);
            physicalId.clear();
            coreId.clear();
        };
        while (!file.atEnd()) {
            const QString line = QString::fromLocal8Bit(file.readLine()).trimmed();
            if (line.isEmpty()) {
                flush();
                continue;
            }
            if (line.startsWith(QLatin1String("physical id")))
                physicalId = line.section(QLatin1Char(':'), 1).trimmed();
            else if (line.startsWith(QLatin1String("core id")))
                coreId = line.section(QLatin1Char(':'), 1).trimmed();
        }
        flush();
        if (!cores.isEmpty())
            return cores.size();
    }
#endif
    // 拿不到物理核信息时退回逻辑核数
    return qMax(1, QThread::idealThreadCount());
}

// 可移动盘挂载点：/media/<user>/<label>、/run/media/<user>/<label>、/mnt/<盘符>
QStringList removableMounts()
{
    QStringList mounts;
#ifdef Q_OS_LINUX
    QFile file(QStringLiteral("/proc/mounts"));
    if (file.open(QIODevice::ReadOnly | QIODevice::Text)) {
        static const QRegularExpression letterMount(QStringLiteral("^/mnt/[A-Za-z]$"));
        while (!file.atEnd()) {
            const QStringList fields =
                QString::fromLocal8Bit(file.readLine())
                    .split(QLatin1Char(' '), Qt::SkipEmptyParts);
            if (fields.size() < 2)
                continue;
            QString mp = fields.at(1);
            mp.replace(QStringLiteral("\\040"), QStringLiteral(" "));
            if (mp.startsWith(QStringLiteral("/media"))
                    || mp.startsWith(QStringLiteral("/run/media"))
                    || letterMount.match(mp).hasMatch())
                mounts << mp;
        }
    }
    mounts.sort();
    mounts.removeDuplicates();
#endif
    return mounts;
}

// 探测推理引擎是否带可用的 GPU 后端（Vulkan / CUDA / Metal / SYCL）。
// 没有 /dev/dri 时直接判否，避免多起一次子进程；有设备时问一次 --list-devices，
// 结果由调用方按二进制路径缓存。找不到 GPU 就老老实实纯 CPU，不影响功能。
bool gpuBackendAvailable(const QString &binary)
{
#ifdef Q_OS_LINUX
    if (!QFileInfo::exists(QStringLiteral("/dev/dri")))
        return false;
    QProcess probe;
    probe.start(binary, {QStringLiteral("--list-devices")});
    if (!probe.waitForFinished(2500))
        return false;
    const QString out = QString::fromLocal8Bit(probe.readAllStandardOutput())
                        + QString::fromLocal8Bit(probe.readAllStandardError());
    return out.contains(QLatin1String("Vulkan"), Qt::CaseInsensitive)
        || out.contains(QLatin1String("CUDA"), Qt::CaseInsensitive)
        || out.contains(QLatin1String("Metal"), Qt::CaseInsensitive)
        || out.contains(QLatin1String("SYCL"), Qt::CaseInsensitive);
#else
    Q_UNUSED(binary);
    return false;
#endif
}

// 把模型文件的页缓存还给内核。只在模型进程已退出后调用：
// 进程还映射着这些页时 DONTNEED 不会生效，也不会影响正在推理的数据。
// 返回估算释放的字节数（文件大小；实际可能略少，预读页已经释放过）。
qint64 dropFilePageCache(const QString &path)
{
#ifdef Q_OS_LINUX
    const QFileInfo info(path);
    if (!info.isFile())
        return 0;
    const QByteArray native = QFile::encodeName(info.absoluteFilePath());
    const int fd = ::open(native.constData(), O_RDONLY | O_CLOEXEC);
    if (fd < 0)
        return 0;
    const int rc = ::posix_fadvise(fd, 0, 0, POSIX_FADV_DONTNEED);
    ::close(fd);
    return rc == 0 ? info.size() : 0;
#else
    Q_UNUSED(path);
    return 0;
#endif
}

} // namespace

AiService::AiService(QObject *parent)
    : QObject(parent)
{
    // 短请求模型：Qwen3.5-0.8B（fixed_model 量化版）。
    // 4GB 设备上不常驻：开机预热一次，之后空闲 5 分钟自动退出内存，
    // 下次提问再拉起（加载期间 state=loading，界面已有"思考中"状态）。
    ModelSlot fast;
    fast.key = QStringLiteral("fast");
    fast.label = QStringLiteral("Qwen3.5-0.8B");
    fast.alias = QStringLiteral("qwen3.5-0.8b");
    fast.file = QStringLiteral("qwen3.5-0.8b-fixed-q4_k_m.gguf");
    fast.port = 8771;
    fast.resident = false;
    fast.ctxSize = 4096;
    fast.batch = 512;
    fast.ubatch = 128;
    m_models.insert(fast.key, fast);

    // 长文本按需模型：Qwen2.5-1.5B，只有长输入才自动拉起，空闲后退出内存
    ModelSlot smart;
    smart.key = QStringLiteral("smart");
    smart.label = QStringLiteral("Qwen2.5-1.5B");
    smart.alias = QStringLiteral("qwen2.5-1.5b");
    smart.file = QStringLiteral("qwen2.5-1.5b-instruct-q4_k_m.gguf");
    smart.port = 8772;
    smart.resident = false;
    smart.ctxSize = 8192;
    smart.batch = 1024;
    smart.ubatch = 256;
    m_models.insert(smart.key, smart);

    m_tick = new QTimer(this);
    m_tick->setInterval(500);
    connect(m_tick, &QTimer::timeout, this, [this] {
        const qint64 now = QDateTime::currentMSecsSinceEpoch();

        for (auto it = m_models.begin(); it != m_models.end(); ++it) {
            ModelSlot *slot = &it.value();
            if (slot->state == QLatin1String("loading")) {
                if (now - slot->startedMs > kLoadTimeoutMs) {
                    setState(slot, QStringLiteral("error"),
                             QStringLiteral("模型加载超时"));
                    stopModel(slot);
                    continue;
                }
                pollHealth(slot);
            } else if (slot->state == QLatin1String("ready") && !slot->resident
                       && slot->lastUsedMs > 0
                       && now - slot->lastUsedMs > qint64(m_idleSeconds) * 1000) {
                // 按需模型空闲休眠：退出内存，下次用到再拉起来
                stopModel(slot);
            }
        }

        ++m_tickCount;

        // 每 10 秒看一眼可用内存：紧张且模型都已退出时，把 gguf 页缓存还给内核。
        // 这是"TF 卡/硬盘当冷存储"的关键：文件还在，内存页不必一直占着。
        if (m_tickCount % 20 == 0) {
            const qint64 avail = availableMemoryMb();
            if (avail >= 0 && avail < kLowMemMb && now - m_lastDropMs > 60 * 1000) {
                bool anyRunning = false;
                for (auto it = m_models.constBegin(); it != m_models.constEnd(); ++it) {
                    const QString &state = it.value().state;
                    if (state == QLatin1String("ready")
                            || state == QLatin1String("loading")) {
                        anyRunning = true;
                        break;
                    }
                }
                if (!anyRunning) {
                    for (auto it = m_models.begin(); it != m_models.end(); ++it)
                        m_pageCacheDropped += dropFilePageCache(modelPath(it.key()));
                    m_lastDropMs = now;
                    emit stateChanged();
                }
            }
        }

        if (m_tickCount % 120 == 0)
            pruneContexts();
    });
    m_tick->start();

    // 开机预热一次：把首次加载藏到启动阶段，首次提问直接出字；
    // 之后按空闲策略退出内存，不再永久占着 800MB+。
    QTimer::singleShot(800, this, [this] {
        ensureModel(QStringLiteral("fast"));
    });
}

AiService::~AiService()
{
    m_tick->stop();
    for (auto it = m_requests.begin(); it != m_requests.end(); ++it) {
        Request *req = it.value();
        if (req->reply) {
            req->reply->disconnect(this);
            req->reply->abort();
        }
        delete req;
    }
    m_requests.clear();

    for (auto it = m_models.begin(); it != m_models.end(); ++it) {
        ModelSlot *slot = &it.value();
        if (slot->proc) {
            slot->proc->disconnect(this);
            slot->proc->terminate();
            if (!slot->proc->waitForFinished(2000))
                slot->proc->kill();
        }
    }
}

// ── 目录与文件 ───────────────────────────────────────────────

QString AiService::modelsRoot() const
{
    if (!m_modelsRootCache.isEmpty())
        return m_modelsRootCache;

    const auto env = [](const char *name) {
        return QString::fromLocal8Bit(qgetenv(name));
    };
    const QDir appDir(QCoreApplication::applicationDirPath());

    QStringList candidates;
    if (!env("ZC_MODELS_DIR").isEmpty())
        candidates << env("ZC_MODELS_DIR");
    if (!env("ZC_ROOT").isEmpty())
        candidates << env("ZC_ROOT") + QStringLiteral("/models");
    if (!env("ZC_ZUI_DIR").isEmpty())
        candidates << QDir::cleanPath(env("ZC_ZUI_DIR") + QStringLiteral("/../models"));
    candidates << QDir::currentPath() + QStringLiteral("/models")
               << appDir.filePath(QStringLiteral("models"))
               << QDir::cleanPath(appDir.filePath(QStringLiteral("../models")))
               << QDir::cleanPath(appDir.filePath(QStringLiteral("../../models")))
               << QStringLiteral("/opt/zcarplay/models");

    for (const QString &candidate : candidates) {
        const QString path = QDir::cleanPath(candidate);
        if (QFileInfo::exists(path + QStringLiteral("/llm/gguf"))
            || QFileInfo::exists(path + QStringLiteral("/llm/bin"))) {
            m_modelsRootCache = path;
            return path;
        }
    }
    m_modelsRootCache = candidates.isEmpty() ? QStringLiteral("/opt/zcarplay/models")
                                             : QDir::cleanPath(candidates.first());
    return m_modelsRootCache;
}

QString AiService::modelPath(const QString &key) const
{
    const ModelSlot *slot = slotFor(key);
    if (!slot)
        return QString();
    const QString primary = modelsRoot() + QStringLiteral("/llm/gguf/") + slot->file;
    if (QFileInfo(primary).isFile())
        return primary;

    // 系统盘没有这个模型 → 去可移动盘找（TF 卡只作冷存储，只读不写）。
    // 挂载点扫描最多 10 秒一次，避免 status() 轮询反复读 /proc/mounts。
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    if (now - m_removableScanMs > 10000) {
        m_removableScanMs = now;
        m_removableModels.clear();
        const QStringList mounts = removableMounts();
        for (auto it = m_models.constBegin(); it != m_models.constEnd(); ++it) {
            const QString &file = it.value().file;
            for (const QString &mount : mounts) {
                const QStringList bases{
                    mount + QStringLiteral("/models/llm/gguf/"),
                    mount + QStringLiteral("/ZCarPlay/models/llm/gguf/"),
                };
                bool found = false;
                for (const QString &base : bases) {
                    const QString candidate = base + file;
                    if (QFileInfo(candidate).isFile()) {
                        m_removableModels.insert(file, candidate);
                        found = true;
                        break;
                    }
                }
                if (found)
                    break;
            }
        }
    }
    return m_removableModels.value(slot->file, primary);
}

QString AiService::serverBinary() const
{
    // llama-server 是预编译产物：优先取按宿主架构分目录的版本
    // （bin/x86_64、bin/aarch64），旧的单层布局（bin/llama-server）兜底，
    // 历史镜像与新打包（make-image/make-vm 会把产物归位到 bin/<arch>/）都兼容。
    static const QString archDir = [] {
        return QSysInfo::currentCpuArchitecture() == QStringLiteral("arm64")
                   ? QStringLiteral("aarch64")
                   : QStringLiteral("x86_64");
    }();
    const QString byArch =
        modelsRoot() + QStringLiteral("/llm/bin/%1/llama-server").arg(archDir);
    if (QFileInfo::exists(byArch))
        return byArch;
    return modelsRoot() + QStringLiteral("/llm/bin/llama-server");
}

// ── 模型生命周期 ─────────────────────────────────────────────

AiService::ModelSlot *AiService::slotFor(const QString &key)
{
    auto it = m_models.find(key);
    return it == m_models.end() ? nullptr : &it.value();
}

const AiService::ModelSlot *AiService::slotFor(const QString &key) const
{
    auto it = m_models.constFind(key);
    return it == m_models.constEnd() ? nullptr : &it.value();
}

void AiService::setState(ModelSlot *slot, const QString &state, const QString &error)
{
    if (!slot)
        return;
    if (slot->state == state && slot->error == error)
        return;
    slot->state = state;
    slot->error = error;
    emit stateChanged();
}

void AiService::ensureModel(const QString &key)
{
    ModelSlot *slot = slotFor(key);
    if (!slot)
        return;
    if (slot->state == QLatin1String("ready") || slot->state == QLatin1String("loading"))
        return;
    if (slot->state == QLatin1String("unavailable"))
        return; // 文件缺失，重试也没用，等用户补文件

    const QString bin = serverBinary();
    const QString model = modelPath(key);
    if (!QFileInfo(model).isFile()) {
        setState(slot, QStringLiteral("unavailable"),
                 QStringLiteral("缺少模型文件：%1").arg(model));
        return;
    }
    if (!QFileInfo(bin).isExecutable()) {
        setState(slot, QStringLiteral("unavailable"),
                 QStringLiteral("缺少推理引擎：%1").arg(bin));
        return;
    }
    startModel(slot);
}

void AiService::startModel(ModelSlot *slot)
{
    if (!slot)
        return;
    if (slot->proc) {
        slot->proc->disconnect(this);
        slot->proc->deleteLater();
        slot->proc = nullptr;
    }
    slot->logTail.clear();
    slot->error.clear();
    slot->startedMs = QDateTime::currentMSecsSinceEpoch();
    slot->lastUsedMs = slot->startedMs;

    auto *proc = new QProcess(this);
    proc->setProcessChannelMode(QProcess::MergedChannels);

    // 只保留最后 4KB 日志，用于报错；其余读掉，避免管道堆积
    QObject::connect(proc, &QProcess::readyRead, this, [slot, proc] {
        const QByteArray data = proc->readAll();
        slot->logTail.append(data);
        if (slot->logTail.size() > 4096)
            slot->logTail = slot->logTail.right(4096);
    });
    QObject::connect(proc, &QProcess::errorOccurred, this,
                     [this, slot, proc](QProcess::ProcessError error) {
        if (error == QProcess::FailedToStart) {
            setState(slot, QStringLiteral("error"),
                     QStringLiteral("推理引擎启动失败：%1")
                         .arg(QString::fromLocal8Bit(proc->errorString().toUtf8())));
            slot->proc = nullptr;
            proc->deleteLater();
        }
    });
    QObject::connect(proc, &QProcess::finished, this,
                     [this, slot, proc](int code, QProcess::ExitStatus status) {
        if (slot->proc != proc)
            return; // 已被 errorOccurred / stopModel 处理过
        if (slot->state == QLatin1String("stopped")) {
            proc->deleteLater();
            if (slot->proc == proc)
                slot->proc = nullptr;
            // 进程退出后 mmap 的模型页不再被引用，这时 DONTNEED 才真正释放内存。
            // 延迟 1 秒等进程完全退出，再按"仍是 stopped"复查，避免误伤刚重启的模型。
            const QString key = slot->key;
            QTimer::singleShot(1000, this, [this, key] {
                ModelSlot *s = slotFor(key);
                if (!s)
                    return;
                if (s->state == QLatin1String("stopped")
                        || s->state == QLatin1String("unavailable")) {
                    m_pageCacheDropped += dropFilePageCache(modelPath(key));
                    m_lastDropMs = QDateTime::currentMSecsSinceEpoch();
                }
            });
            return;
        }
        // GPU 卸载失败（显存不足 / 后端不兼容）：退回纯 CPU 再试一次。
        // 只回退一次，避免在低配设备上无限重启。
        if (slot->ngl > 0 && !slot->nglRetried) {
            slot->nglRetried = true;
            slot->ngl = 0;
            slot->proc = nullptr;
            proc->deleteLater();
            const QString key = slot->key;
            QTimer::singleShot(0, this, [this, key] {
                ModelSlot *s = slotFor(key);
                if (s && s->state == QLatin1String("loading"))
                    startModel(s);
            });
            return;
        }
        QString tail = QString::fromUtf8(slot->logTail).trimmed();
        if (tail.size() > 240)
            tail = tail.right(240);
        setState(slot, QStringLiteral("error"),
                 QStringLiteral("推理引擎退出（%1%2）%3")
                     .arg(code)
                     .arg(status == QProcess::CrashExit ? QStringLiteral(", 崩溃")
                                                        : QString())
                     .arg(tail.isEmpty() ? QString() : QStringLiteral("：") + tail));
        slot->proc = nullptr;
        proc->deleteLater();
    });

    // 推理引擎参数：启动即预热（去掉 --no-warmup），首字更快；
    // 按槽位设置上下文 / 批大小，短请求模型用小窗口，长文本模型才开大窗口。
    // 线程数按物理核（超线程对纯计算基本没增益，反而抢界面线程的 CPU）。
    const int threads = slot->threads > 0
        ? slot->threads
        : qBound(2, physicalCoreCount(), 32);
    // 应用在 manifest.ai.contextTokens 里声明了预估长度时，按需放大窗口：
    // 预留给"前缀 + 对话历史"，避免长上下文应用被默认窗口截断。
    const int declaredCtx = declaredContextTokens();
    int ctxSize = slot->ctxSize;
    if (declaredCtx > 0) {
        const int need = declaredCtx + 512;
        ctxSize = slot->key == QLatin1String("fast")
                      ? qBound(slot->ctxSize, need, 8192)
                      : qBound(slot->ctxSize, need, 32768);
    }
    const QString bin = serverBinary();
    QStringList args{
        QStringLiteral("-m"), modelPath(slot->key),
        QStringLiteral("--host"), QStringLiteral("127.0.0.1"),
        QStringLiteral("--port"), QString::number(slot->port),
        QStringLiteral("-c"), QString::number(ctxSize),
        QStringLiteral("-b"), QString::number(slot->batch),
        QStringLiteral("-ub"), QString::number(slot->ubatch),
        QStringLiteral("-t"), QString::number(threads),
        QStringLiteral("-tb"), QString::number(threads),
        // 单会话车载场景：一个 slot 就够，省下多余 KV 缓存和调度开销
        QStringLiteral("--parallel"), QStringLiteral("1"),
        // 不加载内置 Web UI，启动更快、常驻内存更小（控制台只用 HTTP API）
        QStringLiteral("--no-webui"),
    };
    // GPU 卸载：首次启动探测一次（--list-devices），有 Vulkan/CUDA 等后端就
    // 把层尽量放进显存；探测不到或运行失败会回退纯 CPU（见 finished 回调）。
    // 保持 mmap 默认开启：模型页按需读取，退出后可被内核回收。
    if (slot->ngl < 0) {
        const auto cached = m_gpuProbe.constFind(bin);
        const bool hasGpu = cached != m_gpuProbe.constEnd()
            ? cached.value()
            : gpuBackendAvailable(bin);
        m_gpuProbe.insert(bin, hasGpu);
        slot->ngl = hasGpu ? 99 : 0;
    }
    if (slot->ngl > 0)
        args << QStringLiteral("-ngl") << QString::number(slot->ngl);

    // 新版推理引擎可能拆成主程序 + 同目录/子目录的运行库（CPU 变体、Vulkan 后端），
    // 用 LD_LIBRARY_PATH 兜底，即使打包时漏了 RPATH 也能起来。
    const QString binDir = QFileInfo(bin).absolutePath();
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    QStringList libDirs{binDir, binDir + QStringLiteral("/lib")};
    const QString inherited = env.value(QStringLiteral("LD_LIBRARY_PATH"));
    if (!inherited.isEmpty())
        libDirs << inherited;
    env.insert(QStringLiteral("LD_LIBRARY_PATH"), libDirs.join(QLatin1Char(':')));
    proc->setProcessEnvironment(env);

    slot->proc = proc;
    setState(slot, QStringLiteral("loading"),
             QStringLiteral("正在加载 %1 …").arg(slot->label));
    proc->start(bin, args);
}

void AiService::stopModel(ModelSlot *slot)
{
    if (!slot)
        return;
    // 模型退出后 KV 缓存随之销毁，之前记录的预热状态全部失效
    const QStringList warmKeys = m_warm.keys();
    for (const QString &key : warmKeys) {
        if (m_warm.value(key).model != slot->key)
            continue;
        m_warm.remove(key);
        emit warmChanged(key);
    }
    setState(slot, QStringLiteral("stopped"));
    if (slot->proc) {
        QProcess *proc = slot->proc;
        slot->proc = nullptr;
        proc->disconnect(this);
        QObject::connect(proc, &QProcess::finished, proc, &QObject::deleteLater);
        proc->terminate();
        QTimer::singleShot(4000, proc, [proc] {
            if (proc->state() != QProcess::NotRunning)
                proc->kill();
        });
    }
}

void AiService::pollHealth(ModelSlot *slot)
{
    if (!slot || slot->probing)
        return;
    slot->probing = true;
    const int port = slot->port;
    QNetworkRequest request(QUrl(QStringLiteral("http://127.0.0.1:%1/health").arg(port)));
    request.setTransferTimeout(1500);
    QNetworkReply *reply = m_net.get(request);
    const QString key = slot->key;
    connect(reply, &QNetworkReply::finished, this, [this, reply, key] {
        reply->deleteLater();
        ModelSlot *s = slotFor(key);
        if (!s) {
            return;
        }
        s->probing = false;
        if (s->state != QLatin1String("loading"))
            return;
        const int code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
        const QByteArray body = reply->readAll();
        const bool ok = reply->error() == QNetworkReply::NoError && code == 200
                        && body.contains("\"ok\"");
        if (!ok)
            return;
        s->lastUsedMs = QDateTime::currentMSecsSinceEpoch();
        setState(s, QStringLiteral("ready"));
        flushQueue();
    });
}

void AiService::flushQueue()
{
    const QStringList pending = m_queue;
    m_queue.clear();
    for (const QString &id : pending)
        dispatch(id);
    // 模型就绪后再补一次预热（预热请求不占用 m_queue）
    tryWarmNext();
}

void AiService::setModelActive(const QString &model, bool active)
{
    ModelSlot *slot = slotFor(model);
    if (!slot)
        return;
    if (active) {
        if (slot->state == QLatin1String("unavailable")
            || slot->state == QLatin1String("error"))
            slot->state = QStringLiteral("stopped"); // 让 ensureModel 重新检查文件 / 重启
        ensureModel(model);
    } else {
        stopModel(slot);
    }
}

void AiService::setIdleSeconds(int seconds)
{
    m_idleSeconds = qBound(30, seconds, 3600);
}

qint64 AiService::dropPageCache()
{
    qint64 freed = 0;
    for (auto it = m_models.begin(); it != m_models.end(); ++it) {
        ModelSlot &slot = it.value();
        // 模型进程还在跑时这些页被 mmap 引用，DONTNEED 不会释放，跳过
        if (slot.state == QLatin1String("ready")
                || slot.state == QLatin1String("loading"))
            continue;
        freed += dropFilePageCache(modelPath(slot.key));
    }
    m_pageCacheDropped += freed;
    m_lastDropMs = QDateTime::currentMSecsSinceEpoch();
    emit stateChanged();
    return freed;
}

// ── 应用声明与上下文 ─────────────────────────────────────────

void AiService::setApps(const QVariantList &apps)
{
    m_apps.clear();
    for (const QVariant &entry : apps) {
        const QVariantMap app = entry.toMap();
        const QString id = app.value(QStringLiteral("id")).toString();
        if (!id.isEmpty())
            m_apps.insert(id, app);
    }

    // 卸载掉的应用不再留上下文
    const QStringList keys = m_conversations.keys();
    for (const QString &key : keys) {
        if (key.startsWith(QLatin1String("zui:")) && !m_apps.contains(key)) {
            m_conversations.remove(key);
            emit contextChanged(key);
        }
    }

    // 应用被卸载 / 重装后，旧的预热声明也不再有效
    const QStringList warmKeys = m_warm.keys();
    for (const QString &key : warmKeys) {
        if (!m_apps.contains(QStringLiteral("zui:") + key)) {
            m_warm.remove(key);
            m_warmQueue.removeAll(key);
            emit warmChanged(key);
        }
    }
}

QString AiService::warmKey(const QString &appId) const
{
    QString key = appId.trimmed();
    if (key.startsWith(QLatin1String("zui:")))
        key = key.mid(4);
    return key;
}

QString AiService::warmSystem(const QString &appId) const
{
    const QVariantMap decl = declaredAi(appId);
    QString system = decl.value(QStringLiteral("system")).toString().trimmed();
    if (system.isEmpty())
        system = defaultSystemPrompt();
    const QString warmup = decl.value(QStringLiteral("warmup")).toString().trimmed();
    if (!warmup.isEmpty())
        system += QStringLiteral("\n\n") + warmup;
    return system;
}

QString AiService::warmSignature(const QString &appId) const
{
    const QVariantMap decl = declaredAi(appId);
    const QString model = decl.value(QStringLiteral("model")).toString();
    const int tokens = decl.value(QStringLiteral("contextTokens")).toInt();
    // 前缀文本 + 模型 + 预算任一变化都视为"未预热"
    return QStringLiteral("%1|%2|%3")
        .arg(model)
        .arg(tokens)
        .arg(QString::number(static_cast<qulonglong>(qHash(warmSystem(appId)))));
}

int AiService::declaredContextTokens() const
{
    int tokens = 0;
    for (auto it = m_apps.constBegin(); it != m_apps.constEnd(); ++it) {
        const QVariant ai = it.value().value(QStringLiteral("ai"));
        if (ai.typeId() != QMetaType::QVariantMap)
            continue;
        tokens = qMax(tokens, ai.toMap().value(QStringLiteral("contextTokens")).toInt());
    }
    return tokens;
}

QString AiService::appName(const QString &appId) const
{
    auto it = m_apps.constFind(appId);
    if (it != m_apps.constEnd())
        return it.value().value(QStringLiteral("name")).toString();
    const QString prefixed = QStringLiteral("zui:") + appId;
    it = m_apps.constFind(prefixed);
    if (it != m_apps.constEnd())
        return it.value().value(QStringLiteral("name")).toString();
    return appId;
}

QVariantMap AiService::declaredAi(const QString &appId) const
{
    auto lookup = [this](const QString &id) -> QVariantMap {
        auto it = m_apps.constFind(id);
        return it == m_apps.constEnd() ? QVariantMap() : it.value();
    };
    QVariantMap app = lookup(appId);
    if (app.isEmpty())
        app = lookup(QStringLiteral("zui:") + appId);
    if (app.isEmpty())
        return QVariantMap();

    const QVariant ai = app.value(QStringLiteral("ai"));
    if (ai.typeId() == QMetaType::Bool) // 允许简写 "ai": true
        return ai.toBool() ? QVariantMap{{QStringLiteral("context"), true}} : QVariantMap();
    return ai.toMap();
}

bool AiService::declaredContext(const QString &appId) const
{
    return declaredAi(appId).value(QStringLiteral("context")).toBool();
}

double AiService::effectiveWeight(const Message &msg, qint64 now)
{
    const qint64 age = qMax<qint64>(0, now - msg.ts);
    return msg.weight * std::pow(0.5, double(age) / double(kHalfLifeMs));
}

void AiService::materialize(Conversation &conv, qint64 now) const
{
    for (Message &msg : conv.messages) {
        msg.weight = qBound(0.0, effectiveWeight(msg, now), kMaxMsgWeight);
        msg.ts = now;
    }
}

void AiService::trimConversation(Conversation &conv, int protectTail) const
{
    const int tailFrom = qMax(0, conv.messages.size() - protectTail);

    // 先扔掉权重极低的老消息
    for (int i = conv.messages.size() - 1; i >= 0; --i) {
        if (i >= tailFrom)
            continue;
        if (conv.messages.at(i).weight < kMinMsgWeight)
            conv.messages.removeAt(i);
    }

    auto chars = [&conv] {
        int total = 0;
        for (const Message &msg : conv.messages)
            total += msg.content.size();
        return total;
    };

    while (conv.messages.size() > kMaxMsgsPerApp || chars() > kMaxCharsPerApp) {
        int victim = -1;
        double lowest = 1e9;
        for (int i = 0; i < conv.messages.size(); ++i) {
            if (i >= qMax(0, conv.messages.size() - protectTail))
                continue;
            if (conv.messages.at(i).weight < lowest) {
                lowest = conv.messages.at(i).weight;
                victim = i;
            }
        }
        if (victim < 0)
            break;
        conv.messages.removeAt(victim);
    }
}

void AiService::trimGlobal()
{
    auto totalMsgs = [this] {
        int n = 0;
        for (const Conversation &conv : m_conversations)
            n += conv.messages.size();
        return n;
    };
    auto totalChars = [this] {
        int n = 0;
        for (const Conversation &conv : m_conversations)
            for (const Message &msg : conv.messages)
                n += msg.content.size();
        return n;
    };

    while (totalMsgs() > kMaxMsgsGlobal || totalChars() > kMaxCharsGlobal) {
        QString victimApp;
        int victimIndex = -1;
        double lowest = 1e9;
        for (auto it = m_conversations.begin(); it != m_conversations.end(); ++it) {
            const Conversation &conv = it.value();
            for (int i = 0; i < conv.messages.size(); ++i) {
                // 每个应用的最近两条不动，避免把正在进行的对话拆掉
                if (i >= qMax(0, conv.messages.size() - 2))
                    continue;
                if (conv.messages.at(i).weight < lowest) {
                    lowest = conv.messages.at(i).weight;
                    victimApp = it.key();
                    victimIndex = i;
                }
            }
        }
        if (victimIndex < 0)
            break;
        m_conversations[victimApp].messages.removeAt(victimIndex);
    }
}

void AiService::appendTurn(const QString &appId, const Request *req, const QString &reply)
{
    if (appId.isEmpty() || !req)
        return;
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    Conversation &conv = m_conversations[appId];
    materialize(conv, now);

    // 调用频次加成：常用应用的上下文权重更高，冷门的随时间自然衰减
    for (Message &msg : conv.messages)
        msg.weight = qMin(kMaxMsgWeight, msg.weight * kUseBoost);

    if (!req->explicitMessages.isEmpty()) {
        QString lastUser;
        for (auto it = req->explicitMessages.crbegin(); it != req->explicitMessages.crend(); ++it) {
            if (it->role == QLatin1String("user")) {
                lastUser = it->content;
                break;
            }
        }
        if (lastUser.isEmpty())
            lastUser = req->prompt;
        Message user;
        user.role = QStringLiteral("user");
        user.content = lastUser;
        user.ts = now;
        user.weight = 1.0;
        conv.messages.append(user);
    } else {
        Message user;
        user.role = QStringLiteral("user");
        user.content = req->prompt;
        user.ts = now;
        user.weight = 1.0;
        conv.messages.append(user);
    }

    if (!reply.isEmpty()) {
        Message assistant;
        assistant.role = QStringLiteral("assistant");
        assistant.content = reply;
        assistant.ts = now;
        assistant.weight = 1.0;
        conv.messages.append(assistant);
    }

    conv.lastUsedMs = now;
    conv.model = req->model;
    ++conv.calls;

    trimConversation(conv);
    trimGlobal();
    emit contextChanged(appId);
}

void AiService::pruneContexts()
{
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    const QStringList keys = m_conversations.keys();
    for (const QString &key : keys) {
        Conversation &conv = m_conversations[key];
        if (conv.messages.isEmpty()) {
            m_conversations.remove(key);
            continue;
        }
        materialize(conv, now);

        // 逐条衰减淘汰（保留最近两条，避免一轮对话刚开始就被清光）
        for (int i = conv.messages.size() - 3; i >= 0; --i) {
            if (conv.messages.at(i).weight < kMinMsgWeight)
                conv.messages.removeAt(i);
        }

        double total = 0;
        for (const Message &msg : conv.messages)
            total += msg.weight;

        const bool idle = now - conv.lastUsedMs > kContextIdleMs;
        if (conv.messages.isEmpty() || (idle && total < kContextMinWeight)) {
            m_conversations.remove(key);
            emit contextChanged(key);
        } else {
            trimConversation(conv);
        }
    }
    trimGlobal();
}

void AiService::clearContext(const QString &appId)
{
    QStringList keys{appId};
    if (!appId.startsWith(QLatin1String("zui:")))
        keys << QStringLiteral("zui:") + appId;
    for (const QString &key : keys) {
        if (m_conversations.remove(key) > 0)
            emit contextChanged(key);
        abortAllForApp(key);
    }
}

// ── 前缀预热（KV 缓存）──────────────────────────────────────

void AiService::prewarm(const QString &appId)
{
    const QString key = warmKey(appId);
    if (key.isEmpty())
        return;

    const QVariantMap decl = declaredAi(appId);
    if (decl.isEmpty())
        return; // 未声明 AI 的应用不预热（默认前缀对所有应用相同，没有收益）

    // 声明没变且已经预热过，无需重复写缓存
    const WarmState old = m_warm.value(key);
    if (!old.signature.isEmpty() && old.signature == warmSignature(appId)
        && m_warmingApp != key) {
        return;
    }

    // 单 slot 引擎同一时刻只能保留一段前缀缓存，队列只保留最新应用
    m_warmQueue.clear();
    m_warmQueue.append(key);
    tryWarmNext();
}

void AiService::tryWarmNext()
{
    if (!m_warmingApp.isEmpty() || m_warmQueue.isEmpty())
        return;

    const QString key = m_warmQueue.takeFirst();
    const QVariantMap decl = declaredAi(key);
    if (decl.isEmpty())
        return;

    const QString model = chooseModel(decl.value(QStringLiteral("model")).toString(),
                                      QVariantMap(), QString());
    ModelSlot *slot = slotFor(model);
    if (!slot)
        return;

    if (slot->state == QLatin1String("error")
        || slot->state == QLatin1String("unavailable")) {
        return; // 模型不可用，预热没有意义
    }
    if (slot->state != QLatin1String("ready")) {
        ensureModel(model);
        m_warmQueue.prepend(key); // 模型加载完成后 flushQueue 会再调一次
        return;
    }

    auto *req = new Request;
    req->id = QStringLiteral("warm-%1").arg(++m_seq);
    req->appId = key;
    req->model = model;
    // system 只放声明里的 system；warmup 由 buildPayload 统一追加，
    // 保证和真实请求拼出的前缀完全一致，才能命中同一段 KV 缓存。
    req->system = decl.value(QStringLiteral("system")).toString();
    req->prompt = QStringLiteral("预热");
    req->useContext = false;
    req->temperature = 0.0;
    req->maxTokens = 1;
    req->warmOnly = true;
    req->startedMs = QDateTime::currentMSecsSinceEpoch();

    m_warmingApp = key;
    m_warmingModel = model;
    m_requests.insert(req->id, req);
    emit warmChanged(key);
    sendRequest(req);
}

void AiService::warmFinished(const QString &appId, bool ok)
{
    const QString key = warmKey(appId);
    if (m_warmingApp != key)
        return;
    const QString model = m_warmingModel;
    m_warmingApp.clear();
    m_warmingModel.clear();
    m_warmQueue.removeAll(key);

    if (ok) {
        WarmState state;
        state.signature = warmSignature(key);
        state.model = model;
        state.atMs = QDateTime::currentMSecsSinceEpoch();
        state.tokens = qMax(1, warmSystem(key).size() / 2); // 粗略估算

        // 引擎只有一段缓存：其它应用的预热标记同时失效
        const QStringList keys = m_warm.keys();
        for (const QString &other : keys) {
            if (other == key)
                continue;
            m_warm.remove(other);
            emit warmChanged(other);
        }
        m_warm.insert(key, state);
    }
    emit warmChanged(key);
    QTimer::singleShot(120, this, &AiService::tryWarmNext);
}

void AiService::clearWarm(const QString &appId)
{
    const QString key = warmKey(appId);
    const bool had = m_warm.remove(key) > 0;
    m_warmQueue.removeAll(key);

    if (m_warmingApp == key) {
        const QStringList ids = m_requests.keys();
        for (const QString &id : ids) {
            Request *req = m_requests.value(id);
            if (req && req->warmOnly && warmKey(req->appId) == key)
                finishRequest(id, false, QString(), true);
        }
    }
    if (had)
        emit warmChanged(key);
}

QVariantMap AiService::warmInfo(const QString &appId) const
{
    const QString key = warmKey(appId);
    const WarmState state = m_warm.value(key);
    const QString signature = warmSignature(appId);
    const bool valid = !state.signature.isEmpty() && state.signature == signature;
    const qint64 now = QDateTime::currentMSecsSinceEpoch();

    return QVariantMap{
        {QStringLiteral("appId"), key},
        {QStringLiteral("declared"),
         !declaredAi(appId).isEmpty()},
        {QStringLiteral("declaredTokens"),
         qMax(0, declaredAi(appId).value(QStringLiteral("contextTokens")).toInt())},
        {QStringLiteral("warming"), m_warmingApp == key},
        {QStringLiteral("warmed"), valid && m_warmingApp != key},
        {QStringLiteral("model"), state.model},
        {QStringLiteral("tokens"), state.tokens},
        {QStringLiteral("chars"), warmSystem(key).size()},
        {QStringLiteral("atMs"), state.atMs},
        {QStringLiteral("ageMs"), state.atMs > 0 ? now - state.atMs : 0},
    };
}

void AiService::abortAllForApp(const QString &appId)
{
    const QStringList ids = m_requests.keys();
    for (const QString &id : ids) {
        Request *req = m_requests.value(id);
        if (req && req->appId == appId)
            cancel(id);
    }
}

QVariantList AiService::contexts() const
{
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    QVariantList out;
    for (auto it = m_conversations.constBegin(); it != m_conversations.constEnd(); ++it) {
        const Conversation &conv = it.value();
        if (conv.messages.isEmpty())
            continue;
        double weight = 0;
        for (const Message &msg : conv.messages)
            weight += effectiveWeight(msg, now);
        QVariantMap item{
            {QStringLiteral("appId"), it.key()},
            {QStringLiteral("name"), appName(it.key())},
            {QStringLiteral("count"), conv.messages.size()},
            {QStringLiteral("weight"), weight},
            {QStringLiteral("calls"), conv.calls},
            {QStringLiteral("model"), conv.model},
            {QStringLiteral("updatedMs"), conv.lastUsedMs},
        };
        out.append(item);
    }
    std::sort(out.begin(), out.end(), [](const QVariant &a, const QVariant &b) {
        return a.toMap().value(QStringLiteral("updatedMs")).toLongLong()
               > b.toMap().value(QStringLiteral("updatedMs")).toLongLong();
    });
    return out;
}

QVariantMap AiService::contextInfo(const QString &appId) const
{
    const QString key = m_conversations.contains(appId)
                            ? appId
                            : (QStringLiteral("zui:") + appId);
    const Conversation conv = m_conversations.value(key);
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    double weight = 0;
    int contextChars = 0;
    for (const Message &msg : conv.messages) {
        weight += effectiveWeight(msg, now);
        contextChars += msg.content.size();
    }
    const QVariantMap warm = warmInfo(appId);

    return QVariantMap{
        {QStringLiteral("appId"), key},
        {QStringLiteral("name"), appName(key)},
        {QStringLiteral("declared"), declaredContext(appId) || declaredContext(key)},
        // 是否声明了本机 AI（含只声明 system / warmup、不要上下文的用法）
        {QStringLiteral("declaredAi"), !declaredAi(appId).isEmpty()},
        {QStringLiteral("declaredTokens"), warm.value(QStringLiteral("declaredTokens"))},
        {QStringLiteral("count"), conv.messages.size()},
        {QStringLiteral("contextChars"), contextChars},
        {QStringLiteral("weight"), weight},
        {QStringLiteral("calls"), conv.calls},
        {QStringLiteral("model"), conv.model},
        {QStringLiteral("updatedMs"), conv.lastUsedMs},
        {QStringLiteral("warmed"), warm.value(QStringLiteral("warmed"))},
        {QStringLiteral("warming"), warm.value(QStringLiteral("warming"))},
        {QStringLiteral("warmModel"), warm.value(QStringLiteral("model"))},
        {QStringLiteral("warmTokens"), warm.value(QStringLiteral("tokens"))},
        {QStringLiteral("warmAtMs"), warm.value(QStringLiteral("atMs"))},
        {QStringLiteral("warmAgeMs"), warm.value(QStringLiteral("ageMs"))},
    };
}

// ── 请求 ────────────────────────────────────────────────────

QString AiService::chooseModel(const QString &requested, const QVariantMap &opts,
                               const QString &prompt) const
{
    QString model = requested.trimmed().toLower();
    if (model.isEmpty())
        model = opts.value(QStringLiteral("model")).toString().trimmed().toLower();
    if (model != QLatin1String("fast") && model != QLatin1String("smart"))
        model = QStringLiteral("auto");

    if (model == QLatin1String("auto")) {
        int contextChars = 0;
        for (auto it = m_conversations.constBegin(); it != m_conversations.constEnd(); ++it) {
            for (const Message &msg : it.value().messages)
                contextChars += msg.content.size();
        }
        // 短请求交给常驻的 0.8B；只有长文本 / 长上下文才拉起 1.5B
        model = (prompt.size() > 1600 || contextChars > 10000) ? QStringLiteral("smart")
                                                              : QStringLiteral("fast");
    }

    if (model == QLatin1String("smart")) {
        const bool available = QFileInfo(modelPath(QStringLiteral("smart"))).isFile()
                               && QFileInfo(serverBinary()).isExecutable();
        if (!available)
            return QStringLiteral("fast");
    }
    return model;
}

QString AiService::ask(const QString &appId, const QString &prompt,
                       const QVariantMap &opts)
{
    auto *req = new Request;
    req->id = QStringLiteral("ai-%1").arg(++m_seq);
    req->appId = appId.trimmed();
    req->prompt = prompt;
    req->startedMs = QDateTime::currentMSecsSinceEpoch();
    req->system = opts.value(QStringLiteral("system")).toString();
    req->temperature = opts.contains(QStringLiteral("temperature"))
                           ? qBound(0.0, opts.value(QStringLiteral("temperature")).toDouble(), 2.0)
                           : 0.7;
    const QVariant maxTokens = opts.contains(QStringLiteral("maxTokens"))
                                   ? opts.value(QStringLiteral("maxTokens"))
                                   : opts.value(QStringLiteral("max_tokens"));
    if (maxTokens.isValid())
        req->maxTokens = qBound(16, maxTokens.toInt(), 2048);

    // 显式对话（chat 形式）：opts.messages = [{role, content}, ...]
    const QVariantList rawMessages = opts.value(QStringLiteral("messages")).toList();
    for (const QVariant &item : rawMessages) {
        const QVariantMap m = item.toMap();
        const QString role = m.value(QStringLiteral("role")).toString();
        const QString content = m.value(QStringLiteral("content")).toString();
        if (!role.isEmpty() && !content.isEmpty()) {
            Message msg;
            msg.role = role;
            msg.content = content;
            msg.ts = req->startedMs;
            msg.weight = 1.0;
            req->explicitMessages.append(msg);
        }
    }
    if (req->prompt.isEmpty() && !req->explicitMessages.isEmpty())
        req->prompt = req->explicitMessages.constLast().content;

    if (req->prompt.trimmed().isEmpty()) {
        const QString id = req->id;
        delete req;
        QTimer::singleShot(0, this, [this, id] {
            emit failed(id, QStringLiteral("问题不能为空"));
        });
        return id;
    }

    req->useContext = opts.contains(QStringLiteral("context"))
                          ? opts.value(QStringLiteral("context")).toBool()
                          : declaredContext(req->appId);

    // 未显式传参时，采用 manifest 里声明的 system / model
    const QVariantMap decl = declaredAi(req->appId);
    if (req->system.isEmpty())
        req->system = decl.value(QStringLiteral("system")).toString();
    const QString wanted = opts.value(QStringLiteral("model")).toString().isEmpty()
                               ? decl.value(QStringLiteral("model")).toString()
                               : opts.value(QStringLiteral("model")).toString();
    req->model = chooseModel(wanted, opts, req->prompt);

    const QString id = req->id;
    m_requests.insert(id, req);
    dispatch(id);
    return id;
}

void AiService::dispatch(const QString &requestId)
{
    Request *req = m_requests.value(requestId);
    if (!req)
        return;

    ModelSlot *slot = slotFor(req->model);
    if (!slot) {
        finishRequest(requestId, false, QStringLiteral("未知模型：%1").arg(req->model));
        return;
    }

    if (slot->state == QLatin1String("ready")) {
        sendRequest(req);
        return;
    }

    if (slot->state == QLatin1String("error")
        || slot->state == QLatin1String("unavailable")) {
        // 长文本模型不可用时降级到常驻的 0.8B
        if (req->model != QLatin1String("fast")) {
            req->model = QStringLiteral("fast");
            dispatch(requestId);
        } else {
            finishRequest(requestId, false,
                          slot->error.isEmpty() ? QStringLiteral("AI 模型不可用")
                                                : slot->error);
        }
        return;
    }

    ensureModel(req->model);
    if (!m_queue.contains(requestId))
        m_queue.append(requestId);
}

QJsonObject AiService::buildPayload(const Request *req) const
{
    QJsonArray messages;

    QString system = req->system.trimmed().isEmpty() ? defaultSystemPrompt()
                                                     : req->system;
    // Zinnia 的请求由千问代答：身份前缀必须存在，并明确声明代答关系。
    if (isZinniaApp(req->appId)) {
        const QString identity = defaultSystemPrompt();
        if (!system.trimmed().startsWith(identity))
            system = identity + QStringLiteral("\n\n") + system;
        system += QStringLiteral("\n\n") + zinniaSystemSuffix();
    }
    // 应用声明的静态前缀（manifest.ai.warmup）统一在这里追加：
    // 预热请求与真实请求拼出完全相同的前缀，才能命中 KV 缓存。
    const QString warmup = declaredAi(req->appId)
                               .value(QStringLiteral("warmup")).toString().trimmed();
    if (!warmup.isEmpty())
        system += QStringLiteral("\n\n") + warmup;
    messages.append(QJsonObject{{QStringLiteral("role"), QStringLiteral("system")},
                                {QStringLiteral("content"), system}});

    if (req->useContext) {
        for (const Message &msg : req->history) {
            if (msg.content.trimmed().isEmpty())
                continue;
            messages.append(QJsonObject{{QStringLiteral("role"), msg.role},
                                        {QStringLiteral("content"), msg.content}});
        }
    }

    if (!req->explicitMessages.isEmpty()) {
        for (const Message &msg : req->explicitMessages) {
            messages.append(QJsonObject{{QStringLiteral("role"), msg.role},
                                        {QStringLiteral("content"), msg.content}});
        }
    }
    if (!req->prompt.trimmed().isEmpty()) {
        const bool alreadyLast = !req->explicitMessages.isEmpty()
                                 && req->explicitMessages.constLast().content == req->prompt
                                 && req->explicitMessages.constLast().role == QLatin1String("user");
        if (!alreadyLast) {
            messages.append(QJsonObject{{QStringLiteral("role"), QStringLiteral("user")},
                                        {QStringLiteral("content"), req->prompt}});
        }
    }

    const ModelSlot *slot = slotFor(req->model);
    return QJsonObject{
        {QStringLiteral("model"), slot && !slot->alias.isEmpty() ? slot->alias : req->model},
        {QStringLiteral("messages"), messages},
        {QStringLiteral("stream"), true},
        {QStringLiteral("temperature"), req->temperature},
        {QStringLiteral("max_tokens"), req->maxTokens},
        {QStringLiteral("cache_prompt"), true},
        // Qwen3.5 默认会先输出思考过程；车载场景要的是直接答，关掉省时省 token
        {QStringLiteral("chat_template_kwargs"),
         QJsonObject{{QStringLiteral("enable_thinking"), false}}},
    };
}

void AiService::sendRequest(Request *req)
{
    if (!req)
        return;
    ModelSlot *slot = slotFor(req->model);
    if (!slot)
        return;

    // 取历史快照（后续对话不回溯修改这次请求）
    req->history.clear();
    if (req->useContext) {
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        Conversation conv = m_conversations.value(req->appId);
        for (const Message &msg : conv.messages) {
            Message copy = msg;
            copy.weight = effectiveWeight(msg, now);
            copy.ts = now;
            if (copy.weight < kMinMsgWeight)
                continue;
            req->history.append(copy);
        }
    }

    slot->lastUsedMs = QDateTime::currentMSecsSinceEpoch();

    QNetworkRequest request(
        QUrl(QStringLiteral("http://127.0.0.1:%1/v1/chat/completions").arg(slot->port)));
    request.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    request.setTransferTimeout(180000);

    QNetworkReply *reply = m_net.post(request,
                                      QJsonDocument(buildPayload(req)).toJson(QJsonDocument::Compact));
    req->reply = reply;
    const QString id = req->id;

    connect(reply, &QNetworkReply::readyRead, this, [this, id] {
        Request *r = m_requests.value(id);
        if (!r || !r->reply)
            return;
        if (parseStream(r)) {
            finishRequest(id, true, QString());
            return;
        }
        if (!r->error.isEmpty())
            finishRequest(id, false, r->error);
    });

    connect(reply, &QNetworkReply::finished, this, [this, id] {
        Request *r = m_requests.value(id);
        if (!r || !r->reply)
            return;
        QNetworkReply *rep = r->reply;
        const QByteArray rest = rep->readAll();
        if (!rest.isEmpty())
            r->buffer.append(rest);

        // 流式内容可能还有最后几行没解析（补一个换行把尾部冲出来）
        if (!r->buffer.isEmpty() && !r->buffer.endsWith('\n'))
            r->buffer.append('\n');
        if (parseStream(r)) {
            finishRequest(id, true, QString());
            return;
        }
        if (!r->error.isEmpty()) {
            finishRequest(id, false, r->error);
            return;
        }

        // 非流式 / 错误响应：整体按 JSON 再试一次
        if (r->text.isEmpty() && !r->buffer.mid(r->bufferPos).trimmed().isEmpty()) {
            parseWholeBody(r);
        }

        if (rep->error() != QNetworkReply::NoError && r->text.isEmpty()) {
            QString detail = QString::fromUtf8(r->buffer.mid(r->bufferPos).trimmed());
            if (detail.size() > 240)
                detail = detail.right(240);
            finishRequest(id, false,
                          QStringLiteral("%1%2").arg(rep->errorString(),
                                                     detail.isEmpty() ? QString()
                                                                      : QStringLiteral("：") + detail));
            return;
        }
        finishRequest(id, true, QString());
    });
}

bool AiService::parseStream(Request *req)
{
    if (!req || !req->reply)
        return false;
    req->buffer.append(req->reply->readAll());

    // 用递增游标解析，避免每读到一行就 remove(0, n) 造成 O(n²) 拷贝
    while (true) {
        const int newline = req->buffer.indexOf('\n', req->bufferPos);
        if (newline < 0)
            break;
        QByteArray line = req->buffer.mid(req->bufferPos, newline - req->bufferPos).trimmed();
        req->bufferPos = newline + 1;
        if (!line.startsWith("data:"))
            continue;
        const QByteArray data = line.mid(5).trimmed();
        if (data.isEmpty())
            continue;
        if (data == "[DONE]")
            return true;

        const QJsonDocument doc = QJsonDocument::fromJson(data);
        if (!doc.isObject())
            continue;
        const QJsonObject obj = doc.object();

        if (obj.contains(QStringLiteral("error"))) {
            const QJsonObject err = obj.value(QStringLiteral("error")).toObject();
            req->error = err.value(QStringLiteral("message")).toString(
                QString::fromUtf8(data));
            return false;
        }

        const QJsonArray choices = obj.value(QStringLiteral("choices")).toArray();
        if (choices.isEmpty())
            continue;
        const QJsonObject choice = choices.at(0).toObject();
        const QJsonObject delta = choice.value(QStringLiteral("delta")).toObject();
        QString piece = delta.value(QStringLiteral("content")).toString();
        if (piece.isEmpty())
            piece = choice.value(QStringLiteral("text")).toString();
        if (!piece.isEmpty()) {
            req->text += piece;
            if (!req->warmOnly)
                emit chunk(req->id, piece);
        }
    }

    // 已消费的前缀攒够一批再整体丢弃，保持 buffer 紧凑
    if (req->bufferPos > 8192) {
        req->buffer.remove(0, req->bufferPos);
        req->bufferPos = 0;
    }
    return false;
}

void AiService::parseWholeBody(Request *req)
{
    if (!req)
        return;
    const QJsonDocument doc = QJsonDocument::fromJson(req->buffer.mid(req->bufferPos).trimmed());
    if (!doc.isObject())
        return;
    const QJsonObject obj = doc.object();

    if (obj.contains(QStringLiteral("error"))) {
        const QVariant err = obj.value(QStringLiteral("error")).toVariant();
        if (err.typeId() == QMetaType::QVariantMap)
            req->error = err.toMap().value(QStringLiteral("message")).toString();
        else
            req->error = err.toString();
        return;
    }

    const QJsonArray choices = obj.value(QStringLiteral("choices")).toArray();
    if (choices.isEmpty())
        return;
    const QJsonObject message = choices.at(0).toObject()
                                   .value(QStringLiteral("message")).toObject();
    const QString content = message.value(QStringLiteral("content")).toString();
    if (!content.isEmpty()) {
        req->text = content;
        emit chunk(req->id, content);
    }
}

void AiService::finishRequest(const QString &requestId, bool ok, const QString &error,
                              bool cancelled)
{
    Request *req = m_requests.take(requestId);
    if (!req)
        return;
    m_queue.removeAll(requestId);

    if (req->reply) {
        req->reply->disconnect(this);
        if (req->reply->isRunning())
            req->reply->abort();
        req->reply->deleteLater();
        req->reply = nullptr;
    }

    const QString text = req->text;
    const QString appId = req->appId;
    const QString model = req->model;
    const bool useContext = req->useContext;
    const qint64 elapsed = QDateTime::currentMSecsSinceEpoch() - req->startedMs;

    // 预热请求：只写 KV 缓存，不产生回复，也不进入上下文
    if (req->warmOnly) {
        delete req;
        warmFinished(appId, ok);
        return;
    }

    if (ok) {
        if (useContext && !appId.isEmpty())
            appendTurn(appId, req, text);

        QVariantMap meta{
            {QStringLiteral("model"), model},
            {QStringLiteral("elapsedMs"), elapsed},
            {QStringLiteral("cancelled"), cancelled},
            {QStringLiteral("context"), useContext},
        };
        if (useContext) {
            meta.insert(QStringLiteral("contextCount"),
                        m_conversations.value(appId).messages.size());
        }
        delete req;
        emit done(requestId, text, meta);
        return;
    }

    if (cancelled) {
        QVariantMap meta{
            {QStringLiteral("model"), model},
            {QStringLiteral("elapsedMs"), elapsed},
            {QStringLiteral("cancelled"), true},
            {QStringLiteral("context"), useContext},
        };
        delete req;
        emit done(requestId, text, meta);
        return;
    }

    const QString message = error.isEmpty() ? QStringLiteral("AI 请求失败") : error;
    delete req;
    emit failed(requestId, message);
}

void AiService::cancel(const QString &requestId)
{
    Request *req = m_requests.value(requestId);
    if (!req)
        return;
    finishRequest(requestId, false, QString(), true);
}

// ── 状态 ────────────────────────────────────────────────────

QVariantMap AiService::status() const
{
    QVariantList models;
    bool anyReady = false;
    for (auto it = m_models.constBegin(); it != m_models.constEnd(); ++it) {
        const ModelSlot &slot = it.value();
        const QFileInfo modelFile(modelPath(slot.key));
        const bool ready = slot.state == QLatin1String("ready");
        anyReady = anyReady || ready;
        models.append(QVariantMap{
            {QStringLiteral("key"), slot.key},
            {QStringLiteral("label"), slot.label},
            {QStringLiteral("state"), slot.state},
            {QStringLiteral("error"), slot.error},
            {QStringLiteral("port"), slot.port},
            {QStringLiteral("resident"), slot.resident},
            {QStringLiteral("lastUsedMs"), slot.lastUsedMs},
            {QStringLiteral("file"), slot.file},
            {QStringLiteral("bytes"), modelFile.size()},
            {QStringLiteral("modelFound"), modelFile.isFile()},
            // GPU 卸载层数（0 = 纯 CPU），供"系统信息"类应用展示
            {QStringLiteral("ngl"), slot.ngl},
        });
    }
    return QVariantMap{
        {QStringLiteral("ready"), anyReady},
        {QStringLiteral("binaryFound"), QFileInfo(serverBinary()).isExecutable()},
        {QStringLiteral("root"), modelsRoot()},
        {QStringLiteral("idleSeconds"), m_idleSeconds},
        {QStringLiteral("pending"), m_queue.size()},
        // 内存排布信息：可用内存 / 回收阈值 / 已回收的模型页缓存（估算）
        {QStringLiteral("memAvailableMb"), availableMemoryMb()},
        {QStringLiteral("lowMemoryMb"), kLowMemMb},
        {QStringLiteral("pageCacheDroppedBytes"), m_pageCacheDropped},
        {QStringLiteral("models"), models},
    };
}
