#include "Host.h"

#include "AiService.h"
#include "BluetoothAgent.h"

#include <QCoreApplication>
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusInterface>
#include <QDBusMessage>
#include <QDBusObjectPath>
#include <QDBusPendingCallWatcher>
#include <QDBusReply>
#include <QDBusVariant>
#include <QAbstractSocket>
#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QImage>
#include <QImageReader>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonParseError>
#include <QLocale>
#include <QNetworkAddressEntry>
#include <QNetworkInterface>
#include <QPainter>
#include <QProcessEnvironment>
#include <QRegularExpression>
#include <QSettings>
#include <QStandardPaths>
#include <QStorageInfo>
#include <QSysInfo>
#include <QTextStream>
#include <QTimeZone>
#include <QUrl>
#include <QWindow>
#include <qpa/qwindowsysteminterface.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>

namespace {
// BlueZ 的 GetManagedObjects 回复是 a{oa{sa{sv}}}。QtDBus 的关联容器流式
// 读取支持逐层嵌套，直接读到 QMap<QString, QMap<QString, QVariantMap>>
// （路径 → 接口名 → 属性表），再转成 QVariantMap 方便按路径查找。
QVariantMap bluezManagedObjects(const QDBusMessage &reply)
{
    QVariantMap objects;
    if (reply.type() != QDBusMessage::ReplyMessage || reply.arguments().isEmpty())
        return objects;
    const QVariant arg = reply.arguments().constFirst();
    if (arg.userType() != qMetaTypeId<QDBusArgument>())
        return objects;

    QMap<QString, QMap<QString, QVariantMap>> raw;
    arg.value<QDBusArgument>() >> raw;
    for (auto it = raw.cbegin(); it != raw.cend(); ++it) {
        QVariantMap ifaces;
        for (auto jt = it.value().cbegin(); jt != it.value().cend(); ++jt)
            ifaces.insert(jt.key(), jt.value());
        objects.insert(it.key(), ifaces);
    }
    return objects;
}

// 'v' 里套 a{sv} 时（如 MediaPlayer1.Track），QtDBus 可能仍以 QDBusArgument 返回。
QVariantMap bluezMapValue(const QVariant &value)
{
    if (value.userType() == qMetaTypeId<QDBusArgument>()) {
        QVariantMap map;
        QDBusArgument arg = value.value<QDBusArgument>();
        arg >> map;
        return map;
    }
    return value.toMap();
}

QString kindForFile(const QString &fileName)
{
    const QString lower = fileName.toLower();
    if (lower.endsWith(QStringLiteral(".tar.gz")) || lower.endsWith(QStringLiteral(".tgz")))
        return QStringLiteral("targz");
    if (lower.endsWith(QStringLiteral(".deb")))
        return QStringLiteral("deb");
    if (lower.endsWith(QStringLiteral(".rpm")))
        return QStringLiteral("rpm");
    if (lower.endsWith(QStringLiteral(".appimage")))
        return QStringLiteral("appimage");
    // ZUI 应用包 = 一个普通的 .zip。规范见 README「ZUI 应用包」：
    //   manifest.json + 入口 QML + 可选图标 / 其它资源，整体 zip 成一个文件。
    // 和 APK 认 AndroidManifest.xml 一样，只有根目录带 manifest.json 的 zip
    // 才算应用（见 hasManifestAtZipRoot）；普通压缩包不会出现在安装列表里。
    // 安装后不启动外部进程，由 Shell 直接在 AppWindowLayer 里加载入口 QML。
    if (lower.endsWith(QStringLiteral(".zip")))
        return QStringLiteral("zui");
    if (lower.endsWith(QStringLiteral(".apk")))
        return QStringLiteral("apk");
    return QString();
}

QString formatSize(qint64 bytes)
{
    const double mb = double(bytes) / 1024.0 / 1024.0;
    if (mb >= 1024.0)
        return QString::number(mb / 1024.0, 'f', 2) + QStringLiteral(" GB");
    return QString::number(mb, 'f', 1) + QStringLiteral(" MB");
}

// 版本号按数字段比较（0.10.0 > 0.9.9），忽略 -beta 之类的后缀
bool versionIsNewer(const QString &candidate, const QString &current)
{
    const auto parse = [](const QString &value) {
        QStringList parts;
        const QStringList chunks = value.split(QLatin1Char('.'), Qt::SkipEmptyParts);
        for (const QString &chunk : chunks) {
            QString digits;
            for (const QChar c : chunk) {
                if (!c.isDigit())
                    break;
                digits.append(c);
            }
            parts << digits;
        }
        return parts;
    };
    const QStringList a = parse(candidate);
    const QStringList b = parse(current);
    const int count = qMax(a.size(), b.size());
    for (int i = 0; i < count; ++i) {
        const int av = i < a.size() ? a.at(i).toInt() : 0;
        const int bv = i < b.size() ? b.at(i).toInt() : 0;
        if (av != bv)
            return av > bv;
    }
    return false;
}

// ── ZUI 标准权限目录 ───────────────────────────────────────────
// notifications 仍由 manifest 主动声明；蓝牙 / 无线网络 / 定位 / 系统信息
// 是系统级设备能力，安装时自动挂到每个 ZUI 应用上，缺省一律不授权。
// 权限只控制"读取"，不提供任何系统控制能力。
struct ZuiPermissionDef {
    const char *name;
    bool defaultGranted;
    bool autoDeclare;
    bool sensitive;
};

const QList<ZuiPermissionDef> &zuiPermissionDefs()
{
    static const QList<ZuiPermissionDef> defs = {
        { "notifications", true,  false, false },
        { "bluetooth",     false, true,  true  },
        { "wifi",          false, true,  true  },
        { "location",      false, true,  true  },
        { "system",        false, true,  false },
    };
    return defs;
}

const ZuiPermissionDef *zuiPermissionDef(const QString &name)
{
    for (const ZuiPermissionDef &def : zuiPermissionDefs()) {
        if (name == QLatin1String(def.name))
            return &def;
    }
    return nullptr;
}

// zip 是不是一个 ZUI 应用包：根目录（条目名不带 '/'）有 manifest.json 才算。
// 手写解析「中央目录」，不 spawn unzip、不读文件内容，毫秒级完成：
//   末尾找 EOCD(PK\x05\x06) → 取条目数与中央目录偏移 → 逐条比对名字。
// 这样普通压缩包（照片备份、文档归档）不会混进商城的安装列表，
// 用户看到的每个 zip 条目都像 APK 一样"点开就能装、装完就能用"。
bool hasManifestAtZipRoot(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return false;
    const qint64 size = file.size();
    if (size < 22)
        return false;

    // EOCD 固定 22 字节，前面最多还有 65535 字节的注释 → 只回读尾部
    const qint64 tail = qMin<qint64>(size, 22 + 65535);
    if (!file.seek(size - tail))
        return false;
    const QByteArray buf = file.read(int(tail));

    int eocd = -1;
    for (int i = buf.size() - 22; i >= 0; --i) {
        if (quint8(buf.at(i)) == 'P' && quint8(buf.at(i + 1)) == 'K'
            && quint8(buf.at(i + 2)) == 5 && quint8(buf.at(i + 3)) == 6) {
            eocd = i;
            break;
        }
    }
    if (eocd < 0)
        return false;

    const auto le16 = [&buf, eocd](int off) -> uint {
        return quint8(buf.at(eocd + off)) | (uint(quint8(buf.at(eocd + off + 1))) << 8);
    };
    const uint count = le16(10);           // 中央目录条目数
    const uint cdOffset = le16(16);        // 中央目录起始偏移
    if (count == 0 || cdOffset == 0xFFFFFFFF)   // zip64 巨型包：应用包不会到，直接不认
        return false;

    if (!file.seek(cdOffset))
        return false;
    for (uint i = 0; i < count; ++i) {
        const QByteArray head = file.read(46);
        if (head.size() < 46 || quint8(head.at(0)) != 'P' || quint8(head.at(1)) != 'K'
            || quint8(head.at(2)) != 1 || quint8(head.at(3)) != 2)
            return false;                  // 结构不符：不是合法 zip
        const uint nameLen = quint8(head.at(28)) | (uint(quint8(head.at(29))) << 8);
        const uint extraLen = quint8(head.at(30)) | (uint(quint8(head.at(31))) << 8);
        const uint commentLen = quint8(head.at(32)) | (uint(quint8(head.at(33))) << 8);
        const QByteArray name = file.read(int(nameLen));
        if (name == QByteArrayLiteral("manifest.json"))
            return true;                   // 命中根目录的 manifest.json（条目名不带 '/'）
        file.seek(file.pos() + qint64(extraLen) + qint64(commentLen));
    }
    return false;
}

// 可移动盘挂载点的轻量签名：/proc/mounts 里只关心 /media、/run/media 与 /mnt/<盘符>。
// 插拔 U 盘会让它变化 → 触发媒体重扫，不用等 Carplay_App 内容也变。
QString mediaMountSignature()
{
    QStringList parts;
    QFile mounts(QStringLiteral("/proc/mounts"));
    if (mounts.open(QIODevice::ReadOnly | QIODevice::Text)) {
        static const QRegularExpression letterMount(QStringLiteral("^/mnt/[A-Za-z]$"));
        while (!mounts.atEnd()) {
            const QStringList fields =
                QString::fromLocal8Bit(mounts.readLine())
                    .split(QLatin1Char(' '), Qt::SkipEmptyParts);
            if (fields.size() < 2)
                continue;
            QString mp = fields.at(1);
            mp.replace(QStringLiteral("\\040"), QStringLiteral(" "));
            if (mp.startsWith(QStringLiteral("/media"))
                    || mp.startsWith(QStringLiteral("/run/media"))
                    || letterMount.match(mp).hasMatch())
                parts << mp;
        }
    }
    parts.sort();
    return parts.join(QLatin1Char('|'));
}

// 递归找 Carplay_App 目录（Qt 6.4 的 QDirIterator 没有 prune，自己控制深度）
void findCarplayDirs(const QString &dir, int depth, int maxDepth, QVariantList *out)
{
    const QFileInfoList entries =
        QDir(dir).entryInfoList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);

    for (const QFileInfo &entry : entries) {
        if (entry.fileName().compare(QStringLiteral("Carplay_App"), Qt::CaseInsensitive) == 0) {
            out->append(QDir::cleanPath(entry.absoluteFilePath()));
            continue;                       // 找到就不再往里递归
        }
        if (depth + 1 < maxDepth)
            findCarplayDirs(entry.absoluteFilePath(), depth + 1, maxDepth, out);
    }
}

// ── launchApp 的程序安全策略（C-03）──────────────────────────
// 解释器 / 提权 / 包管理 / 归档与文件操作类程序不允许作为启动目标：
// 它们可以借参数执行任意命令（例如 bash -c id），即使出现在白名单里也不放行。
const QSet<QString> &dangerousLaunchPrograms()
{
    static const QSet<QString> programs = {
        QStringLiteral("sh"), QStringLiteral("bash"), QStringLiteral("dash"),
        QStringLiteral("zsh"), QStringLiteral("fish"), QStringLiteral("ksh"),
        QStringLiteral("csh"), QStringLiteral("tcsh"),
        QStringLiteral("busybox"), QStringLiteral("env"), QStringLiteral("xargs"),
        QStringLiteral("sudo"), QStringLiteral("doas"), QStringLiteral("su"),
        QStringLiteral("pkexec"), QStringLiteral("systemd-run"),
        QStringLiteral("apt"), QStringLiteral("apt-get"), QStringLiteral("apt-cache"),
        QStringLiteral("apt-mark"), QStringLiteral("dpkg"), QStringLiteral("dpkg-deb"),
        QStringLiteral("alien"), QStringLiteral("rpm"), QStringLiteral("yum"),
        QStringLiteral("dnf"), QStringLiteral("pacman"), QStringLiteral("zypper"),
        QStringLiteral("tar"), QStringLiteral("unzip"), QStringLiteral("zip"),
        QStringLiteral("cp"), QStringLiteral("mv"), QStringLiteral("rm"),
        QStringLiteral("chmod"), QStringLiteral("chown"), QStringLiteral("dd"),
        QStringLiteral("nc"), QStringLiteral("ncat"), QStringLiteral("netcat"),
        QStringLiteral("socat"), QStringLiteral("perl"), QStringLiteral("ruby"),
        QStringLiteral("node"), QStringLiteral("nodejs"), QStringLiteral("deno"),
        QStringLiteral("bun"), QStringLiteral("lua"), QStringLiteral("php"),
        QStringLiteral("gdb"), QStringLiteral("strace"), QStringLiteral("ltrace"),
        QStringLiteral("systemctl")
    };
    return programs;
}

bool isDangerousLaunchProgram(const QString &program)
{
    const QString base = QFileInfo(program).fileName().toLower();
    if (base.isEmpty())
        return true;
    if (dangerousLaunchPrograms().contains(base))
        return true;
    // python3 / apt-get 这类带版本或后缀的变体
    if (base.startsWith(QLatin1String("python")) || base.startsWith(QLatin1String("apt")))
        return true;
    return false;
}

} // namespace

Host::Host(const QString &waylandSocketName, QObject *parent, bool headless)
    : QObject(parent)
    , m_waylandSocket(waylandSocketName)
{
    loadRegistry();

    // WSL 里 Windows 盘也挂在 /mnt 下，单看 /proc/mounts 分不出哪个是 U 盘，
    // 需要问 Windows 要 DriveType=2 的盘符；真机则按文件系统类型判断。
    {
        QFile versionFile(QStringLiteral("/proc/version"));
        if (versionFile.open(QIODevice::ReadOnly | QIODevice::Text))
            m_isWsl = QString::fromLatin1(versionFile.readAll())
                          .contains(QStringLiteral("microsoft"), Qt::CaseInsensitive);
    }

    if (headless)
        return;          // --android-icon 子进程模式：只搬文件，不起任何定时器

    connect(&m_statsTimer, &QTimer::timeout, this, &Host::pollStats);
    m_statsTimer.start(1000);
    pollStats();

    // 模拟触控：滑动手势的分步注入时钟
    connect(&m_swipeTimer, &QTimer::timeout, this, &Host::swipeStep);

    // 挂载点变化用 inotify 覆盖不全，直接定时轮询，简单可靠
    connect(&m_usbTimer, &QTimer::timeout, this, &Host::refreshUsb);
    m_usbTimer.start(3000);

    connect(&m_waydroidTimer, &QTimer::timeout, this, &Host::refreshWaydroidState);
    m_waydroidTimer.start(4000);
    refreshWaydroidState();

    // 安卓应用列表：异步扫描，绝不占用 UI 线程（同步扫会把界面冻住）
    connect(&m_androidScanTimer, &QTimer::timeout, this, &Host::kickAndroidScan);
    m_androidScanTimer.start(4000);

    // 安卓启动进度：只在开机期间频繁轮询（1s），开机完成后自动空转
    connect(&m_bootTimer, &QTimer::timeout, this, &Host::pollAndroidBoot);
    m_bootTimer.start(1000);
    pollAndroidBoot();

    // 首次开机安装：只有出厂镜像带安装脚本、且还没装过时才需要
    m_systemInstalled = !systemInstallNeeded();
    if (!m_systemInstalled)
        qInfo("[Host] 系统尚未安装，等待安装流程");

    // 系统音量：PipeWire / wpctl
    connect(&m_volumeTimer, &QTimer::timeout, this, &Host::pollSystemVolume);
    m_volumeTimer.start(2000);
    pollSystemVolume();

    // Linux 侧外部播放器（MPRIS）：D-Bus 查询，探测不到就静默
    connect(&m_linuxMediaTimer, &QTimer::timeout, this, &Host::pollLinuxMedia);
    m_linuxMediaTimer.start(2000);
    pollLinuxMedia();

    // 安卓侧媒体播放状态：探测很轻（一次 dumpsys），6 秒一次
    connect(&m_androidMediaTimer, &QTimer::timeout, this, &Host::pollAndroidMedia);
    m_androidMediaTimer.start(6000);

    // 蓝牙：BlueZ 的 GetManagedObjects 一次拿齐适配器/设备/AVRCP 播放器。
    // 2.5 秒轮询（异步，不阻塞 UI）；没有 BlueZ 时调用会快速失败，界面如实置不可用。
    m_btScanTimer.setSingleShot(true);
    m_btScanTimer.setInterval(45000);
    connect(&m_btScanTimer, &QTimer::timeout, this, [this]() { bluetoothSetDiscovering(false); });
    // 配对窗口超时自动关闭（具体时长在 setBluetoothPairing 里配置）
    m_btPairingTimer.setSingleShot(true);
    connect(&m_btPairingTimer, &QTimer::timeout, this, [this]() { setBluetoothPairing(false); });
    connect(&m_btTimer, &QTimer::timeout, this, &Host::pollBluetooth);
    m_btTimer.start(2500);
    QTimer::singleShot(1200, this, &Host::pollBluetooth);

    // 安卓应用退到后台的 15 秒宽限：超时仍未重新打开就彻底结束它，
    // 避免旧应用一直占着 Android 前台，切别的应用时串台。
    m_androidIdleTimer.setSingleShot(true);
    m_androidIdleTimer.setInterval(15000);
    connect(&m_androidIdleTimer, &QTimer::timeout, this, [this]() {
        const QString pkg = m_androidForegroundPkg;
        m_androidForegroundPkg.clear();
        if (!pkg.isEmpty())
            forceStopAndroidApp(pkg);
    });

    // 安卓启动收尾（90% + 延迟）：Dock 撤掉进度提示，可选跑一次运行测试
    m_androidSettleTimer.setSingleShot(true);
    connect(&m_androidSettleTimer, &QTimer::timeout, this, &Host::onAndroidBootSettled);

    // 本机 AI：两个 llama-server 槽位（0.8B 常驻 / 1.5B 长文本按需），
    // 应用上下文与权重淘汰都由 AiService 维护，Host 只做转发。
    m_ai = new AiService(this);
    m_ai->setApps(m_registry);
    connect(m_ai, &AiService::chunk, this, &Host::aiChunk);
    connect(m_ai, &AiService::done, this, &Host::aiDone);
    connect(m_ai, &AiService::failed, this, &Host::aiFailed);
    connect(m_ai, &AiService::stateChanged, this, &Host::aiStateChanged);
    connect(m_ai, &AiService::contextChanged, this, &Host::aiContextChanged);
    connect(m_ai, &AiService::warmChanged, this, &Host::aiWarmChanged);
    connect(this, &Host::registryChanged, this, [this] {
        if (m_ai)
            m_ai->setApps(m_registry);
    });

    // 语音唤醒：上次退出时是开启状态，就在后台恢复检测（没有依赖时如实置 unavailable）
    if (getString(QStringLiteral("voiceWake"), QStringLiteral("0")) == QLatin1String("1")) {
        QTimer::singleShot(0, this, &Host::startVoiceWake);
    }

    // U 盘音视频：启动时先扫一遍，之后随 usbChanged 触发
    QTimer::singleShot(1500, this, &Host::refreshUsbMedia);
}

// ─────────────────────────────────────────────────────────────
// 系统负载
// ─────────────────────────────────────────────────────────────
void Host::pollStats()
{
    QFile statFile(QStringLiteral("/proc/stat"));
    if (statFile.open(QIODevice::ReadOnly | QIODevice::Text)) {
        const QString line = QString::fromLatin1(statFile.readLine());
        const QStringList parts =
            line.split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
        if (parts.size() >= 8 && parts.first() == QStringLiteral("cpu")) {
            qint64 total = 0;
            for (int i = 1; i < parts.size(); ++i)
                total += parts.at(i).toLongLong();
            const qint64 idle = parts.at(4).toLongLong() + parts.at(5).toLongLong();

            if (!m_firstSample) {
                const qint64 deltaTotal = total - m_prevTotal;
                const qint64 deltaIdle = idle - m_prevIdle;
                if (deltaTotal > 0)
                    m_cpuUsage = qBound(0.0, 1.0 - double(deltaIdle) / double(deltaTotal), 1.0);
            }
            m_prevTotal = total;
            m_prevIdle = idle;
            m_firstSample = false;
        }
    }

    // /proc 文件的 size 恒为 0，QTextStream::atEnd() 会立刻返回 true，
    // 必须一次性读完再按行解析，否则内存统计永远停在 0。
    QFile memFile(QStringLiteral("/proc/meminfo"));
    if (memFile.open(QIODevice::ReadOnly | QIODevice::Text)) {
        const QStringList lines =
            QString::fromLatin1(memFile.readAll()).split(QLatin1Char('\n'));
        double total = 0.0;
        double available = 0.0;
        for (const QString &line : lines) {
            const QStringList parts =
                line.split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
            if (parts.size() >= 2 && parts.at(0) == QStringLiteral("MemTotal:"))
                total = parts.at(1).toDouble();
            else if (parts.size() >= 2 && parts.at(0) == QStringLiteral("MemAvailable:"))
                available = parts.at(1).toDouble();
        }
        if (total > 0.0) {
            m_memTotalMb = total / 1024.0;
            m_memUsedMb = (total - available) / 1024.0;
            m_memUsage = qBound(0.0, m_memUsedMb / m_memTotalMb, 1.0);
        }
    }

    // 没有热区就保持 -1（界面显示"未知"）
    double temperature = -1.0;
    for (int zone = 0; zone < 4; ++zone) {
        QFile tempFile(QStringLiteral("/sys/class/thermal/thermal_zone%1/temp").arg(zone));
        if (!tempFile.open(QIODevice::ReadOnly | QIODevice::Text))
            continue;
        bool ok = false;
        const double raw = QString::fromLatin1(tempFile.readLine()).trimmed().toDouble(&ok);
        if (ok && raw > 0.0) {
            temperature = raw > 1000.0 ? raw / 1000.0 : raw;
            break;
        }
    }
    m_temperatureC = temperature;

    pollNetwork();
    emit statsChanged();
}

// ─────────────────────────────────────────────────────────────
// 网络：默认路由网卡 + 实时吞吐
// ─────────────────────────────────────────────────────────────
void Host::pollNetwork()
{
    // 1) 默认路由所在网卡：/proc/net/route 里 Destination == 00000000 的那条
    QString iface;
    QFile routeFile(QStringLiteral("/proc/net/route"));
    if (routeFile.open(QIODevice::ReadOnly | QIODevice::Text)) {
        routeFile.readLine();                                   // 表头
        while (!routeFile.atEnd()) {
            const QString line = QString::fromLatin1(routeFile.readLine());
            const QStringList parts =
                line.split(QRegularExpression(QStringLiteral("\\s+")), Qt::SkipEmptyParts);
            if (parts.size() >= 2 && parts.at(1) == QStringLiteral("00000000")) {
                iface = parts.first();
                break;
            }
        }
    }

    bool online = false;
    QString ip;
    qint64 rxBytes = 0;
    qint64 txBytes = 0;

    if (!iface.isEmpty()) {
        QFile stateFile(QStringLiteral("/sys/class/net/%1/operstate").arg(iface));
        if (stateFile.open(QIODevice::ReadOnly | QIODevice::Text))
            online = QString::fromLatin1(stateFile.readAll()).trimmed() == QLatin1String("up");

        // 计数器是内核维护的累计字节数，两次采样相减就是这段时间的吞吐
        auto readCounter = [&iface](const QString &name) -> qint64 {
            QFile f(QStringLiteral("/sys/class/net/%1/statistics/%2").arg(iface, name));
            if (!f.open(QIODevice::ReadOnly | QIODevice::Text))
                return -1;
            bool ok = false;
            const qint64 v = QString::fromLatin1(f.readAll()).trimmed().toLongLong(&ok);
            return ok ? v : -1;
        };
        rxBytes = readCounter(QStringLiteral("rx_bytes"));
        txBytes = readCounter(QStringLiteral("tx_bytes"));

        const QNetworkInterface nic = QNetworkInterface::interfaceFromName(iface);
        for (const QNetworkAddressEntry &entry : nic.addressEntries()) {
            if (entry.ip().protocol() == QAbstractSocket::IPv4Protocol) {
                ip = entry.ip().toString();
                break;
            }
        }
    }

    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    // 换网卡（比如插上网线）时旧计数没有可比性，这一拍先归零
    if (iface != m_netPrevInterface) {
        m_netPrevRxBytes = -1;
        m_netPrevTxBytes = -1;
        m_netPrevMs = 0;
    }

    double rxRate = 0.0;
    double txRate = 0.0;
    if (m_netPrevMs > 0 && now > m_netPrevMs
            && rxBytes >= 0 && txBytes >= 0
            && m_netPrevRxBytes >= 0 && m_netPrevTxBytes >= 0) {
        const double secs = double(now - m_netPrevMs) / 1000.0;
        rxRate = qMax(0.0, double(rxBytes - m_netPrevRxBytes) / secs);
        txRate = qMax(0.0, double(txBytes - m_netPrevTxBytes) / secs);
    }

    m_networkOnline = online;
    m_networkInterface = online ? iface : QString();
    m_networkIp = ip;
    m_netRxBytesPerSec = rxRate;
    m_netTxBytesPerSec = txRate;
    m_netPrevInterface = iface;
    m_netPrevRxBytes = rxBytes;
    m_netPrevTxBytes = txBytes;
    m_netPrevMs = now;

    emit networkChanged();
}

// ─────────────────────────────────────────────────────────────
// 设置持久化
// ─────────────────────────────────────────────────────────────
QString Host::getString(const QString &key, const QString &def) const
{
        QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    return settings.value(key, def).toString();
}

void Host::setString(const QString &key, const QString &value)
{
    // 安全关键键不允许经通用设置通道写入：否则 QML / Agent 可以绕开
    // 安全服务直接改级别或篡改已安装应用列表。securityLevel 由安全服务
    // 的 setLevel 落盘，这里一律拒绝（宁可不静默成功）。
    const QString lower = key.trimmed().toLower();
    if (lower == QLatin1String("securitylevel")
            || lower.startsWith(QLatin1String("security"))
            || lower.startsWith(QLatin1String("av"))
            || lower.startsWith(QLatin1String("installedapps"))) {
        qWarning("[Host] 拒绝写入安全关键设置: %s", qPrintable(key));
        return;
    }
        QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    settings.setValue(key, value);
}

// ─────────────────────────────────────────────────────────────
// U 盘扫描：找 Carplay_App 目录
// ─────────────────────────────────────────────────────────────
QVariantList Host::carplayDirs() const
{
    // 只在"挂载点"这一层找，不做深层递归。
    // 之前递归到 3 层，会走进 /mnt/c、/mnt/d 这些巨大的 Windows 盘（drvfs），
    // 实测近 1 秒；而它是每 3 秒在 UI 线程跑一次 —— 又慢又没意义。
    // U 盘只会挂成 /mnt/<盘符> 或 /media/<用户>/<盘>。
    QList<QPair<QString, int>> roots;            // (根路径, 允许的层数)
    const QByteArray extra = qgetenv("ZC_USB_DIRS");
    if (!extra.isEmpty()) {
        const QStringList dirs = QString::fromLocal8Bit(extra).split(QLatin1Char(':'), Qt::SkipEmptyParts);
        for (const QString &dir : dirs)
            roots.append({dir, 2});
    }
    const QByteArray fake = qgetenv("ZC_FAKE_USB");
    if (!fake.isEmpty())
        roots.append({QString::fromLocal8Bit(fake), 2});
    if (roots.isEmpty()) {
        roots.append({QStringLiteral("/mnt"), 2});          // /mnt/<盘符>/Carplay_App
        roots.append({QStringLiteral("/media"), 3});        // /media/<用户>/<盘>/Carplay_App
        roots.append({QStringLiteral("/run/media"), 3});
    }

    QVariantList found;
    for (const QPair<QString, int> &root : roots) {
        QDir rootDir(root.first);
        if (!rootDir.exists())
            continue;

        if (rootDir.dirName().compare(QStringLiteral("Carplay_App"), Qt::CaseInsensitive) == 0) {
            found << QDir::cleanPath(root.first);
            continue;
        }
        findCarplayDirs(root.first, 0, root.second, &found);
    }
    return found;
}

void Host::collectPackages(const QString &dir, QVariantList *out) const
{
    QDirIterator it(dir, QDir::Files | QDir::NoDotAndDotDot, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString filePath = it.next();
        const QFileInfo info(filePath);
        const QString kind = kindForFile(info.fileName());
        if (kind.isEmpty())
            continue;
        // zip 只有根目录带 manifest.json 才算应用包（和 APK 认清单同理），
        // 普通压缩包直接跳过，商城列表里只出现"能装的应用"。
        if (kind == QLatin1String("zui") && !hasManifestAtZipRoot(filePath))
            continue;

        QVariantMap item;
        item.insert(QStringLiteral("name"), info.completeBaseName());
        item.insert(QStringLiteral("path"), info.absoluteFilePath());
        item.insert(QStringLiteral("kind"), kind);
        item.insert(QStringLiteral("sizeMb"), double(info.size()) / 1024.0 / 1024.0);
        item.insert(QStringLiteral("sizeText"), formatSize(info.size()));
        out->append(item);
    }
}

QVariantList Host::scanUsbPackages()
{
    QVariantList packages;
    const QVariantList dirs = carplayDirs();
    for (const QVariant &entry : dirs)
        collectPackages(entry.toString(), &packages);
    return packages;
}

void Host::refreshUsb()
{
    static QString lastSignature;

    const QVariantList packages = scanUsbPackages();
    QStringList keys;
    for (const QVariant &entry : packages)
        keys << entry.toMap().value(QStringLiteral("path")).toString();
    const QString signature = keys.join(QLatin1Char('\n'));

    if (signature != lastSignature) {
        lastSignature = signature;
        qInfo("[Host] USB Carplay_App 内容变化，发现安装包 %d 个", int(packages.size()));
        for (const QVariant &entry : packages)
            qInfo("[Host]   - %s", qPrintable(entry.toMap().value(QStringLiteral("path")).toString()));
        emit usbChanged();
        refreshUsbMedia();          // 盘内容变了，音视频列表也跟着更新
    }

    // 插拔 U 盘（不一定带 Carplay_App）也要重扫媒体，否则媒体页会一直空着
    static QString lastMountSig;
    const QString mountSig = mediaMountSignature();
    if (mountSig != lastMountSig) {
        lastMountSig = mountSig;
        qInfo("[Host] 可移动盘挂载变化，重新扫描媒体");
        refreshUsbMedia();
    }
}

// ─────────────────────────────────────────────────────────────
// 安装
// ─────────────────────────────────────────────────────────────
bool Host::needsRoot(const QString &program) const
{
    return program == QStringLiteral("apt-get") || program == QStringLiteral("alien");
}

// 需要 root 时，program 本身也要换成 sudo。
// 之前是"程序保持 apt-get、参数前面插 sudo -n"，实际执行成 `apt-get sudo -n install ...`，
// 等于所有 .deb/.rpm 安装都是坏的。
void Host::wrapPrivileged(QString *program, QStringList *args) const
{
    if (::geteuid() == 0)
        return;
    const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
    if (sudo.isEmpty())
        return;
    args->prepend(*program);
    args->prepend(QStringLiteral("-n"));
    *program = sudo;
}

void Host::beginInstall(const QString &path, const QString &kind)
{
    m_installSteps.clear();
    m_installFailed = false;
    m_progressStep = 0;

    const QString home = QDir::homePath();

    // 每个步骤都显式给出 (program, args)：文件名里的 '|'、空格等只是参数内容，
    // 不再参与"拼字符串再拆"的解析，彻底消除 argv 注入（C-04）。
    if (kind == QLatin1String("deb")) {
        m_installSteps.append({QStringLiteral("apt-get"),
                                  {QStringLiteral("install"), QStringLiteral("-y"), path}});
    } else if (kind == QLatin1String("rpm")) {
        if (QStandardPaths::findExecutable(QStringLiteral("alien")).isEmpty()) {
            finishInstall(false, QStringLiteral("缺少 alien，无法在 Debian 系安装 .rpm"));
            return;
        }
        m_installSteps.append({QStringLiteral("alien"),
                                  {QStringLiteral("--install"), QStringLiteral("--scripts"), path}});
    } else if (kind == QLatin1String("appimage")) {
        const QString binDir = home + QStringLiteral("/.local/bin");
        QDir().mkpath(binDir);
        m_installDest = binDir + QLatin1Char('/') + QFileInfo(path).fileName();
        m_installSteps.append({QStringLiteral("cp"), {path, m_installDest}});
        m_installSteps.append({QStringLiteral("chmod"),
                                  {QStringLiteral("+x"), m_installDest}});
    } else if (kind == QLatin1String("targz")) {
        QString name = QFileInfo(path).fileName();
        name.remove(QRegularExpression(QStringLiteral("\\.tar\\.gz$|\\.tgz$"), QRegularExpression::CaseInsensitiveOption));
        m_installDest = home + QStringLiteral("/.local/opt/") + name;
        QDir().mkpath(m_installDest);
        m_installSteps.append({QStringLiteral("tar"),
                                  {QStringLiteral("xf"), path, QStringLiteral("-C"),
                                   m_installDest}});
    } else if (kind == QLatin1String("zui")) {
        // ZUI 应用包（.zip）：解压到 ~/.local/share/zcarplay/apps/<包名>/，
        // 之后由 registerInstalledApp() 读 manifest.json 注册。
        // 不用 dpkg/apt：这是纯 QML 应用，没有系统级安装步骤，卸载就是删目录。
        if (!hasManifestAtZipRoot(path)) {
            finishInstall(false, QStringLiteral("这个 zip 不是应用包：根目录缺少 manifest.json"));
            return;
        }
        const QString appsRoot = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
                                 + QStringLiteral("/zcarplay/apps");
        QString name = QFileInfo(path).completeBaseName();
        // 目录名只留安全字符，避免 manifest 之前就引入路径穿越
        name.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9._-]")), QStringLiteral("-"));
        if (name.isEmpty())
            name = QStringLiteral("app");
        m_installDest = appsRoot + QLatin1Char('/') + name;
        QDir().mkpath(m_installDest);

        // 解包前先校验条目：拒绝绝对路径 / '..' / 反斜杠 / 符号链接 / 设备 /
        // FIFO / 重名条目。Python 的 zipfile 不会创建符号链接，因此优先用它解包；
        // 校验本身也依赖 python3，缺 python3 时安全失败关闭（不再退回 unzip）。
        const QString python = QStandardPaths::findExecutable(QStringLiteral("python3"));
        if (python.isEmpty()) {
            finishInstall(false, QStringLiteral("缺少 python3，无法校验应用包条目，已阻止安装"));
            return;
        }
        QString zipError;
        if (!validateZipEntries(path, &zipError)) {
            finishInstall(false, QStringLiteral("应用包校验失败：") + zipError);
            return;
        }
        m_installSteps.append({python, {QStringLiteral("-m"), QStringLiteral("zipfile"),
                                           QStringLiteral("-e"), path, m_installDest}});
    } else if (kind == QLatin1String("apk")) {
        if (QStandardPaths::findExecutable(QStringLiteral("waydroid")).isEmpty()) {
            finishInstall(false, QStringLiteral("未安装 Waydroid，APK 需要 Android 侧支持"));
            return;
        }
        installApk(path);          // 独立流程，不走下面的命令队列
        return;
    } else {
        finishInstall(false, QStringLiteral("不支持的安装包类型: ") + kind);
        return;
    }

    emit installProgress(path, 0.05, QStringLiteral("开始安装…"));
    runNextCommand();
}

void Host::runNextCommand()
{
    if (m_installSteps.isEmpty()) {
        // 注册失败（例如 zip 应用包里没有合法 manifest.json）也要如实报错，
        // 不能把"解压成功"当成"安装成功"。
        if (!registerInstalledApp()) {
            finishInstall(false, m_installError.isEmpty()
                                      ? QStringLiteral("注册应用失败")
                                      : m_installError);
            return;
        }
        finishInstall(true, QStringLiteral("安装完成"));
        return;
    }

    const InstallStep step = m_installSteps.takeFirst();
    QString program = step.program;
    const QStringList args = step.args;
    QStringList finalArgs = args;
    if (needsRoot(program))
        wrapPrivileged(&program, &finalArgs);

    QProcess *proc = new QProcess(this);
    m_proc = proc;
    proc->setProcessChannelMode(QProcess::MergedChannels);

    const QString installPath = m_installPath;

    connect(proc, &QProcess::readyReadStandardOutput, this, [this, proc, installPath]() {
        const QString chunk = QString::fromLocal8Bit(proc->readAllStandardOutput());
        const QStringList lines = chunk.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
        for (const QString &line : lines) {
            const QString trimmed = line.trimmed();
            if (trimmed.isEmpty())
                continue;
            m_progressStep = qMin(m_progressStep + 1, 18);
            emit installProgress(installPath, qMin(0.95, 0.05 + m_progressStep * 0.05), trimmed);
        }
    });

    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc](int code, QProcess::ExitStatus status) {
                proc->deleteLater();
                if (m_proc == proc)
                    m_proc = nullptr;
                if (m_installFailed)
                    return;                       // 已经报过错了
                if (status != QProcess::NormalExit || code != 0) {
                    m_installFailed = true;
                    m_installSteps.clear();
                    finishInstall(false, QStringLiteral("安装命令失败（退出码 %1）").arg(code));
                    return;
                }
                runNextCommand();
            });

    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        if (m_installFailed) {
            return;
        }
        m_installFailed = true;
        m_installSteps.clear();
        // ★ 必须把 m_proc 清掉并回收进程：
        //   进程起不来时 Qt **不会**再发 finished，不回收就等于"安装任务卡死"，
        //   之后再点安装永远提示"已有安装任务在进行"。
        const QString program = proc->program();
        if (m_proc == proc)
            m_proc = nullptr;
        proc->deleteLater();
        emit installProgress(m_installPath, 0.0, QStringLiteral("无法执行安装命令"));
        finishInstall(false, QStringLiteral("无法执行安装命令：%1").arg(program));
    });

    emit installProgress(installPath, qMin(0.2, 0.05 + m_progressStep * 0.05),
                         program + QLatin1Char(' ') + args.join(QLatin1Char(' ')));
    proc->start(program, finalArgs);
}

void Host::finishInstall(bool ok, const QString &message)
{
    m_installSteps.clear();
    qInfo("[Host] 安装%s: %s | %s", ok ? "完成" : "失败",
          qPrintable(m_installPath), qPrintable(message));
    emit installProgress(m_installPath, ok ? 1.0 : 0.0, message);
    emit installFinished(m_installPath, ok, message);
}

// ── ZUI 应用包（zip）条目校验（H-06）────────────────────────
// 用 python3 打开 zip 只读清单：拒绝含 '..'、绝对路径、反斜杠、符号链接、
// 设备 / FIFO 等特殊条目、重名条目。脚本与包路径全部走 argv，不拼 shell 字符串。
// 同步执行、5 秒超时；校验失败时不进行任何解包。
bool Host::validateZipEntries(const QString &zipPath, QString *error) const
{
    const QString python = QStandardPaths::findExecutable(QStringLiteral("python3"));
    if (python.isEmpty()) {
        if (error)
            *error = QStringLiteral("缺少 python3，无法校验应用包条目");
        return false;
    }

    static const char *kScript =
        "import sys, zipfile\n"
        "path = sys.argv[1]\n"
        "bad = []\n"
        "seen = set()\n"
        "try:\n"
        "    zf = zipfile.ZipFile(path)\n"
        "except Exception as exc:\n"
        "    print('不是有效的 zip: %s' % exc)\n"
        "    sys.exit(2)\n"
        "for info in zf.infolist():\n"
        "    name = info.filename\n"
        "    if not name or name in seen:\n"
        "        bad.append('重名或空条目: ' + name)\n"
        "        continue\n"
        "    seen.add(name)\n"
        "    if '\\\\' in name:\n"
        "        bad.append('反斜杠路径: ' + name)\n"
        "        continue\n"
        "    if name.startswith('/') or '\\x00' in name or '..' in name.split('/'):\n"
        "        bad.append('非法路径: ' + name)\n"
        "        continue\n"
        "    if len(name) > 1 and name[1] == ':':\n"
        "        bad.append('绝对路径: ' + name)\n"
        "        continue\n"
        "    mode = (info.external_attr >> 16) & 0xFFFF\n"
        "    ftype = mode & 0xF000\n"
        "    if ftype == 0xA000:\n"
        "        bad.append('符号链接: ' + name)\n"
        "    elif ftype not in (0, 0x4000, 0x8000):\n"
        "        bad.append('特殊文件: ' + name)\n"
        "if bad:\n"
        "    print('; '.join(bad[:5]))\n"
        "    sys.exit(3)\n"
        "sys.exit(0)\n";

    QProcess proc;
    proc.setProcessChannelMode(QProcess::SeparateChannels);
    proc.start(python, {QStringLiteral("-c"), QString::fromLatin1(kScript), zipPath});
    if (!proc.waitForStarted(3000)) {
        if (error)
            *error = QStringLiteral("无法启动 python3 校验进程");
        return false;
    }
    if (!proc.waitForFinished(5000)) {
        proc.kill();
        proc.waitForFinished(1000);
        if (error)
            *error = QStringLiteral("校验应用包超时");
        return false;
    }
    if (proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
        QString msg = QString::fromLocal8Bit(proc.readAllStandardOutput()).trimmed();
        if (msg.isEmpty())
            msg = QString::fromLocal8Bit(proc.readAllStandardError()).trimmed();
        if (msg.isEmpty())
            msg = QStringLiteral("条目校验未通过");
        if (error)
            *error = msg;
        return false;
    }
    return true;
}

// 独立安全服务：只在安装与设置中通过 JSON-RPC 唤醒，不常驻。
QVariantMap Host::securityApply(const QString &action, const QVariantMap &args)
{
    QVariantMap request = args;
    request.insert(QStringLiteral("action"), action);
    if (!request.contains(QStringLiteral("lang")))
        request.insert(QStringLiteral("lang"), getString(QStringLiteral("language"), QStringLiteral("zh")));

    QVariantMap failed;
    failed.insert(QStringLiteral("ok"), false);

    const QString lang = request.value(QStringLiteral("lang")).toString();
    const bool en = lang == QLatin1String("en");
    // 安装校验/扫描可能较慢，其余（状态、改级别、审计）都应快速返回：
    // 线程同步等待太久会把整台车机的触控一起卡住。
    const bool heavy = action == QLatin1String("checkInstall")
                       || action == QLatin1String("scan")
                       || action == QLatin1String("update")
                       || action == QLatin1String("avUpdate");
    const int timeoutMs = heavy ? 180000 : 8000;
    // 按错误码给出具体原因：只有真的起不来时才说「服务未连接」，
    // 超时 / 响应异常要说清楚，否则用户无法判断是服务挂了还是界面卡了。
    const auto failMessage = [&](const QString &lightZh, const QString &lightEn,
                                 const QString &heavyZh, const QString &heavyEn) {
        return heavy ? (en ? heavyEn : heavyZh)
                     : (en ? lightEn : lightZh);
    };

    // 环境变量只允许在开发环境（ZC_ALLOW_DEV_ENV=1）下覆盖安检执行体，
    // 否则任何人都能通过改环境变量把「安全服务」换成自己的脚本。
    QString script = qEnvironmentVariable("ZC_SECURITY_SCRIPT");
    if (!script.isEmpty()) {
        const QString allow = qEnvironmentVariable("ZC_ALLOW_DEV_ENV").trimmed().toLower();
        const bool devAllowed = allow == QLatin1String("1") || allow == QLatin1String("true")
                                || allow == QLatin1String("yes");
        if (!devAllowed) {
            qWarning("[Security] 忽略 ZC_SECURITY_SCRIPT（未设置 ZC_ALLOW_DEV_ENV=1）");
            script.clear();
        } else if (!QFileInfo::exists(script)) {
            qWarning("[Security] ZC_SECURITY_SCRIPT 指向的脚本不存在，回退到内置路径: %s",
                     qPrintable(script));
            script.clear();
        }
    }
    if (script.isEmpty()) {
        const QString appDir = QCoreApplication::applicationDirPath();
        QStringList candidates = {
            appDir + QStringLiteral("/../security/zcsecurity.py"),
            appDir + QStringLiteral("/security/zcsecurity.py"),
            QStringLiteral("/opt/zcarplay/system/security/zcsecurity.py"),
            QStringLiteral("/opt/zcarplay/security/zcsecurity.py"),
            QStringLiteral("/usr/lib/zcarplay/security/zcsecurity.py"),
        };
        // 开发模式（system/dev-run.sh）下可执行文件放在 ~/.cache 的构建目录，
        // 和源码树不在一起；此时按启动脚本导出的 QML 目录反推项目根，
        // 否则安全服务会被误判为「脚本缺失」，界面一直显示服务未连接。
        const QString selfQml = qEnvironmentVariable("ZC_SELF_QML_DIR");
        if (!selfQml.isEmpty())
            candidates << QDir::cleanPath(selfQml + QStringLiteral("/../security/zcsecurity.py"));
        const QString deskQml = qEnvironmentVariable("ZC_DESK_QML_DIR");
        if (!deskQml.isEmpty())
            candidates << QDir::cleanPath(deskQml
                                          + QStringLiteral("/../../system/security/zcsecurity.py"));
        const QString cwd = QDir::currentPath();
        candidates << cwd + QStringLiteral("/system/security/zcsecurity.py")
                   << cwd + QStringLiteral("/security/zcsecurity.py");
        for (const QString &candidate : candidates) {
            if (QFileInfo::exists(candidate)) {
                script = QFileInfo(candidate).absoluteFilePath();
                break;
            }
        }
    }
    if (script.isEmpty() || !QFileInfo::exists(script)) {
        failed.insert(QStringLiteral("code"), QStringLiteral("security-service-missing"));
        failed.insert(QStringLiteral("message"),
                      failMessage(QStringLiteral("安全服务缺失，已阻止本次操作"),
                                  QStringLiteral("Security service is missing; operation blocked"),
                                  QStringLiteral("安全服务缺失，已阻止本次操作"),
                                  QStringLiteral("Security service is missing; operation blocked")));
        qWarning("[Security] 找不到 zcsecurity.py");
        return failed;
    }

    QString python = QStandardPaths::findExecutable(QStringLiteral("python3"));
    if (python.isEmpty())
        python = QStandardPaths::findExecutable(QStringLiteral("python"));
    if (python.isEmpty()) {
        failed.insert(QStringLiteral("code"), QStringLiteral("security-python-missing"));
        failed.insert(QStringLiteral("message"),
                      failMessage(QStringLiteral("系统缺少 Python 运行时，安全服务无法启动"),
                                  QStringLiteral("Python runtime is missing; security service cannot start"),
                                  QStringLiteral("系统缺少 Python 运行时，安全服务无法启动"),
                                  QStringLiteral("Python runtime is missing; security service cannot start")));
        return failed;
    }

    QProcess proc;
    proc.setProcessChannelMode(QProcess::SeparateChannels);
    proc.start(python, {script, QStringLiteral("rpc")});
    if (!proc.waitForStarted(3000)) {
        failed.insert(QStringLiteral("code"), QStringLiteral("security-start-failed"));
        failed.insert(QStringLiteral("message"),
                      failMessage(QStringLiteral("安全服务无法启动（Python 进程启动失败）"),
                                  QStringLiteral("Security service could not start"),
                                  QStringLiteral("安全服务启动失败，已阻止本次操作"),
                                  QStringLiteral("Security service failed to start; operation blocked")));
        return failed;
    }
    proc.write(QJsonDocument::fromVariant(request).toJson(QJsonDocument::Compact));
    proc.closeWriteChannel();
    if (!proc.waitForFinished(timeoutMs)) {
        proc.kill();
        proc.waitForFinished(1000);
        failed.insert(QStringLiteral("code"), QStringLiteral("security-timeout"));
        failed.insert(QStringLiteral("message"),
                      failMessage(QStringLiteral("安全服务响应超时（%1 毫秒内未返回）").arg(timeoutMs),
                                  QStringLiteral("Security service timed out (%1 ms)").arg(timeoutMs),
                                  QStringLiteral("安全审查超时，已阻止本次操作"),
                                  QStringLiteral("Security check timed out; operation blocked")));
        return failed;
    }

    const QByteArray out = proc.readAllStandardOutput().trimmed();
    QJsonParseError parseError{};
    const QJsonDocument doc = QJsonDocument::fromJson(out, &parseError);
    if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
        qWarning("[Security] 无法解析安全服务响应: %s", parseError.errorString().toUtf8().constData());
        const QByteArray err = proc.readAllStandardError().trimmed();
        if (!err.isEmpty())
            qWarning("[Security] 安全服务 stderr: %s", err.constData());
        failed.insert(QStringLiteral("code"), QStringLiteral("security-bad-response"));
        failed.insert(QStringLiteral("message"),
                      failMessage(QStringLiteral("安全服务返回了无法识别的结果"),
                                  QStringLiteral("Security service returned an invalid response"),
                                  QStringLiteral("安全服务响应异常，已阻止本次操作"),
                                  QStringLiteral("Security service returned an invalid response; operation blocked")));
        return failed;
    }
    return doc.object().toVariantMap();
}

void Host::install(const QString &path, const QString &kind)
{
    if (m_proc) {
        emit installFinished(path, false, QStringLiteral("已有安装任务在进行"));
        return;
    }

    const QFileInfo info(path);
    if (!info.exists()) {
        emit installFinished(path, false, QStringLiteral("安装包不存在"));
        return;
    }

    m_installPath = path;
    m_installKind = kind;
    m_installDest.clear();
    m_installError.clear();
    m_installPkgName = info.completeBaseName();

    // 安装闸门：策略、签名、防病毒全部由独立安全服务判定。
    // 级别以安全服务的持久化配置为准（这里传的 level 只作兼容，服务端会忽略）。
    const QVariantMap security = securityApply(QStringLiteral("checkInstall"),
        {{QStringLiteral("path"), path},
         {QStringLiteral("kind"), kind},
         {QStringLiteral("level"), getString(QStringLiteral("securityLevel"), QStringLiteral("medium"))}});
    if (!security.value(QStringLiteral("ok"), false).toBool()) {
        QString reason = security.value(QStringLiteral("message")).toString();
        if (reason.isEmpty())
            reason = QStringLiteral("安全策略阻止了本次安装");
        qInfo("[Security] 阻止安装 %s (%s): %s", qPrintable(path), qPrintable(kind),
              qPrintable(security.value(QStringLiteral("code")).toString()));
        finishInstall(false, reason);
        return;
    }

    // .deb / .rpm 先读出包名，装完好去找它的 .desktop
    if (kind == QLatin1String("deb")) {
        QProcess dpkg;
        dpkg.start(QStringLiteral("dpkg-deb"), {QStringLiteral("-f"), path, QStringLiteral("Package")});
        if (dpkg.waitForFinished(5000)) {
            const QString name = QString::fromLocal8Bit(dpkg.readAllStandardOutput()).trimmed();
            if (!name.isEmpty())
                m_installPkgName = name;
        }
    } else if (kind == QLatin1String("rpm")) {
        QProcess rpm;
        rpm.start(QStringLiteral("rpm"),
                  {QStringLiteral("-qp"), QStringLiteral("--qf"), QStringLiteral("%{NAME}"), path});
        if (rpm.waitForFinished(5000)) {
            const QString name = QString::fromLocal8Bit(rpm.readAllStandardOutput()).trimmed();
            if (!name.isEmpty())
                m_installPkgName = name;
        }
    }

    beginInstall(path, kind);
}

void Host::installAuto(const QString &path)
{
    const QString kind = kindForFile(QFileInfo(path).fileName());
    if (kind.isEmpty()) {
        emit installFinished(path, false,
                             QStringLiteral("无法识别的安装包类型：") + QFileInfo(path).fileName());
        return;
    }
    install(path, kind);
}

// ─────────────────────────────────────────────────────────────
// 注册表
// ─────────────────────────────────────────────────────────────
QString Host::findDesktopFile(const QString &packageName) const
{
    QProcess list;
    list.start(QStringLiteral("dpkg"), {QStringLiteral("-L"), packageName});
    if (!list.waitForFinished(5000))
        return QString();

    const QStringList files =
        QString::fromLocal8Bit(list.readAllStandardOutput()).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    for (const QString &file : files) {
        if (file.endsWith(QStringLiteral(".desktop")) && file.contains(QStringLiteral("/applications/")))
            return file;
    }
    return QString();
}

QString Host::parseDesktopExec(const QString &desktopFile) const
{
    QFile file(desktopFile);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return QString();

    QTextStream in(&file);
    bool inEntry = false;
    while (!in.atEnd()) {
        const QString line = in.readLine();
        if (line.startsWith(QLatin1Char('['))) {
            inEntry = (line == QStringLiteral("[Desktop Entry]"));
            continue;
        }
        if (!inEntry || !line.startsWith(QStringLiteral("Exec=")))
            continue;

        QString command = line.mid(5).trimmed();
        command.remove(QRegularExpression(QStringLiteral("%[a-zA-Z]")));
        return command.trimmed();
    }
    return QString();
}

QString Host::parseDesktopName(const QString &desktopFile) const
{
    QFile file(desktopFile);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return QString();

    QTextStream in(&file);
    while (!in.atEnd()) {
        const QString line = in.readLine();
        if (line.startsWith(QStringLiteral("Name=")))
            return line.mid(5).trimmed();
        if (line.startsWith(QStringLiteral("Name[")))
            continue;                       // 有本地化名时仍以 Name= 为准（够用）
    }
    return QString();
}

QString Host::findExecutableIn(const QString &dir) const
{
    QDirIterator it(dir, QDir::Files | QDir::Executable, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString file = it.next();
        if (QFileInfo(file).isExecutable())
            return file;
    }
    return QString();
}

bool Host::registerInstalledApp()
{
    QVariantMap app;
    QString exec;
    QString display = QFileInfo(m_installPath).completeBaseName();

    // zip 应用包的 manifest 内容（名称 / 入口 / 图标 / 声明的 Intent）
    QVariantMap manifest;

    if (m_installKind == QLatin1String("deb") || m_installKind == QLatin1String("rpm")) {
        const QString desktop = findDesktopFile(m_installPkgName);
        if (!desktop.isEmpty()) {
            exec = parseDesktopExec(desktop);
            const QString name = parseDesktopName(desktop);
            if (!name.isEmpty())
                display = name;
        }
    } else if (m_installKind == QLatin1String("appimage")) {
        exec = m_installDest;
    } else if (m_installKind == QLatin1String("targz")) {
        exec = findExecutableIn(m_installDest);
    } else if (m_installKind == QLatin1String("zui")) {
        // ── ZUI 应用包注册 ────────────────────────────────
        // 包内必须有 manifest.json；入口 QML 必须落在包目录内（防路径穿越）。
        const QString root = QDir::cleanPath(m_installDest);
        QFile file(root + QStringLiteral("/manifest.json"));
        if (!file.open(QIODevice::ReadOnly | QIODevice::Text)) {
            m_installError = QStringLiteral("应用包缺少 manifest.json");
            return false;
        }
        QJsonParseError parseError;
        const QJsonDocument doc = QJsonDocument::fromJson(file.readAll(), &parseError);
        if (parseError.error != QJsonParseError::NoError || !doc.isObject()) {
            m_installError = QStringLiteral("manifest.json 不是合法 JSON：")
                             + parseError.errorString();
            return false;
        }
        manifest = doc.object().toVariantMap();

        QString entryRel = manifest.value(QStringLiteral("entry")).toString();
        if (entryRel.isEmpty())
            entryRel = QStringLiteral("main.qml");
        const QString entryAbs = QDir::cleanPath(root + QLatin1Char('/') + entryRel);
        if (!entryAbs.startsWith(root + QLatin1Char('/'))) {
            m_installError = QStringLiteral("manifest.json 的 entry 指向包目录之外");
            return false;
        }
        if (!QFileInfo::exists(entryAbs)) {
            m_installError = QStringLiteral("找不到入口 QML：") + entryRel;
            return false;
        }
        exec = entryAbs;

        const QString name = manifest.value(QStringLiteral("name")).toString();
        if (!name.isEmpty())
            display = name;
    } else if (m_installKind == QLatin1String("apk")) {
        // 从 APK 里读出包名 / 名称 / 图标（aapt + unzip，不需要 Android 运行时）
        QString package;
        QString label;
        QString icon;
        if (extractApkMeta(m_installPath, &package, &label, &icon)) {
            m_apkPackage = package;
            m_apkLabel = label;
            m_apkIcon = icon;
            if (!label.isEmpty())
                display = label;
            else
                display = prettifyPackage(package);
        }
    }

    const bool isApk = (m_installKind == QLatin1String("apk"));
    const bool isZui = (m_installKind == QLatin1String("zui"));

    // id：ZUI 用 manifest.id（重装 / 升级后保持稳定）；其它沿用 kind:源路径。
    QString appId = m_installKind + QLatin1Char(':') + m_installPath;
    if (isZui) {
        QString manifestId = manifest.value(QStringLiteral("id")).toString().trimmed();
        if (manifestId.isEmpty())
            manifestId = QFileInfo(m_installDest).fileName();
        appId = QStringLiteral("zui:") + manifestId;
    }

    app.insert(QStringLiteral("id"), appId);
    app.insert(QStringLiteral("name"), display);
    app.insert(QStringLiteral("kind"), m_installKind);
    app.insert(QStringLiteral("exec"), exec);
    app.insert(QStringLiteral("srcPath"), m_installPath);
    QString accent = isApk ? QStringLiteral("#3DDC84")
                           : manifest.value(QStringLiteral("accent")).toString();
    if (accent.isEmpty())
        accent = QStringLiteral("#3D6BFF");
    app.insert(QStringLiteral("accent"), accent);
    app.insert(QStringLiteral("icon"), QString());
    app.insert(QStringLiteral("package"), isApk ? m_apkPackage : QString());

    QString iconSource = isApk ? m_apkIcon : QString();
    if (isZui) {
        const QString root = QDir::cleanPath(m_installDest);
        QString iconRel = manifest.value(QStringLiteral("icon")).toString();
        if (iconRel.isEmpty() && QFileInfo::exists(root + QStringLiteral("/icon.png")))
            iconRel = QStringLiteral("icon.png");
        if (!iconRel.isEmpty()) {
            const QString iconAbs = QDir::cleanPath(root + QLatin1Char('/') + iconRel);
            if (iconAbs.startsWith(root + QLatin1Char('/')) && QFileInfo::exists(iconAbs))
                iconSource = iconAbs;
        }
    }
    app.insert(QStringLiteral("iconSource"), iconSource);

    // 分屏：是否允许只占半个屏，以及半屏时用什么布局。
    //   · 缺省允许（安卓应用也允许）；
    //   · manifest.json 里写 "half": false → 右缘轻拉无反应，且不出现在半屏选择页；
    //   · "halfLayout": "vertical" → 半屏时应用自己用竖版布局，缺省 "" 交给 Shell 自动排版。
    app.insert(QStringLiteral("half"),
               manifest.contains(QStringLiteral("half"))
                   ? manifest.value(QStringLiteral("half")).toBool() : true);
    QString halfLayout =
        manifest.value(QStringLiteral("halfLayout")).toString().trimmed().toLower();
    if (halfLayout != QLatin1String("vertical"))
        halfLayout.clear();
    app.insert(QStringLiteral("halfLayout"), halfLayout);

    // 卸载时要用到的信息：包管理器里的真实包名 / 自解压类应用的落盘位置
    const bool managed = (m_installKind == QLatin1String("deb") || m_installKind == QLatin1String("rpm"));
    app.insert(QStringLiteral("pkgName"), managed ? m_installPkgName : QString());
    app.insert(QStringLiteral("dest"), m_installDest);

    if (isZui) {
        // Shell 加载入口 QML 用的绝对路径（与 exec 同值，单独留一份语义更清楚）
        app.insert(QStringLiteral("entry"), exec);
        app.insert(QStringLiteral("version"),
                   manifest.value(QStringLiteral("version")).toString());
        app.insert(QStringLiteral("description"),
                   manifest.value(QStringLiteral("description")).toString());
        // 应用声明的 App Intent（JSON），供 Agent 在打开应用前就知道能做什么
        app.insert(QStringLiteral("intents"),
                   manifest.value(QStringLiteral("intents")).toList());
        // 应用声明的设置项（声明式接入系统设置中心，见 Develop.md）
        app.insert(QStringLiteral("settings"),
                   manifest.value(QStringLiteral("settings")).toList());
        // 应用声明的权限（声明式接入系统设置中心，见 Develop.md）
        // 同时兼容两种写法：
        //   "permissions": ["notifications"]
        //   "permissions": [{ "name": "notifications", "banner": true,
        //                     "importance": "default" }]
        QVariantList permissions;
        QSet<QString> seenPermissions;
        const QVariantList rawPermissions =
                manifest.value(QStringLiteral("permissions")).toList();
        for (const QVariant &raw : rawPermissions) {
            QVariantMap spec;
            if (raw.typeId() == QMetaType::QVariantMap)
                spec = raw.toMap();
            else
                spec.insert(QStringLiteral("name"), raw.toString());

            const QString name = spec.value(QStringLiteral("name")).toString().trimmed();
            if (name.isEmpty() || seenPermissions.contains(name))
                continue;
            seenPermissions.insert(name);

            QString importance = spec.value(QStringLiteral("importance"))
                                     .toString().trimmed().toLower();
            if (importance != QLatin1String("low")
                    && importance != QLatin1String("high"))
                importance = QStringLiteral("default");

            QVariantMap normalized;
            normalized.insert(QStringLiteral("name"), name);
            normalized.insert(QStringLiteral("title"),
                              spec.value(QStringLiteral("title")).toString());
            normalized.insert(QStringLiteral("description"),
                              spec.value(QStringLiteral("description")).toString());
            normalized.insert(QStringLiteral("banner"),
                              spec.contains(QStringLiteral("banner"))
                                  ? spec.value(QStringLiteral("banner")).toBool()
                                  : true);
            normalized.insert(QStringLiteral("importance"), importance);
            permissions.append(normalized);
        }
        // 系统级设备权限：每个 ZUI 应用都自动挂载，缺省不授权，
        // 由用户在「设置 → 应用设置」里按应用逐个开启。
        for (const ZuiPermissionDef &def : zuiPermissionDefs()) {
            const QString name = QString::fromLatin1(def.name);
            if (!def.autoDeclare || seenPermissions.contains(name))
                continue;
            seenPermissions.insert(name);
            QVariantMap normalized;
            normalized.insert(QStringLiteral("name"), name);
            normalized.insert(QStringLiteral("title"), QString());
            normalized.insert(QStringLiteral("description"), QString());
            normalized.insert(QStringLiteral("banner"), true);
            normalized.insert(QStringLiteral("importance"), QStringLiteral("default"));
            permissions.append(normalized);
        }
        app.insert(QStringLiteral("permissions"), permissions);
        // 本机 AI 声明：应用可以显式说明是否需要保留上下文、偏好哪个模型、
        // 预估需要多长的上下文，以及可选的静态前缀（预热缓存用）
        //   "ai": { "context": true, "model": "auto",
        //           "contextTokens": 2048, "warmup": "……" }
        // 也兼容简写 "ai": true（等价于 context=true）
        QVariantMap aiSpec;
        const QVariant rawAi = manifest.value(QStringLiteral("ai"));
        if (rawAi.typeId() == QMetaType::Bool) {
            aiSpec.insert(QStringLiteral("context"), rawAi.toBool());
            aiSpec.insert(QStringLiteral("model"), QStringLiteral("auto"));
        } else if (rawAi.typeId() == QMetaType::QVariantMap) {
            const QVariantMap declared = rawAi.toMap();
            QString model = declared.value(QStringLiteral("model"))
                                .toString().trimmed().toLower();
            if (model != QLatin1String("fast") && model != QLatin1String("smart"))
                model = QStringLiteral("auto");
            aiSpec.insert(QStringLiteral("context"),
                          declared.value(QStringLiteral("context")).toBool());
            aiSpec.insert(QStringLiteral("model"), model);
            aiSpec.insert(QStringLiteral("system"),
                          declared.value(QStringLiteral("system")).toString());
            // 预估上下文长度（tokens）：系统据此为模型预留窗口，并在应用启动时
            // 预热对应长度的前缀缓存。未声明按 0 处理（使用模型默认窗口）。
            int contextTokens = declared.value(QStringLiteral("contextTokens")).toInt();
            if (contextTokens <= 0)
                contextTokens = declared.value(QStringLiteral("context_length")).toInt();
            contextTokens = qBound(0, contextTokens, 32768);
            aiSpec.insert(QStringLiteral("contextTokens"), contextTokens);
            // 静态上下文前缀：会追加到 system 提示词之后，并在预热时原样发送，
            // 保证下一次真实请求能命中同一段 KV 缓存。上限 8000 字符防止误配。
            QString warmup = declared.value(QStringLiteral("warmup")).toString();
            if (warmup.isEmpty())
                warmup = declared.value(QStringLiteral("prefix")).toString();
            if (warmup.size() > 8000)
                warmup = warmup.left(8000);
            aiSpec.insert(QStringLiteral("warmup"), warmup);
        } else {
            aiSpec.insert(QStringLiteral("context"), false);
            aiSpec.insert(QStringLiteral("model"), QStringLiteral("auto"));
        }
        app.insert(QStringLiteral("ai"), aiSpec);
        // 设置 / 权限值的命名空间：用 manifest.id（不带 zui: 前缀），
        // 与应用内 AppSettings.get(manifestId, …) 保持一致
        app.insert(QStringLiteral("settingsId"), appId.mid(4));
    }

    // 同一来源重装、或 ZUI 包同 id 重装都要替换旧记录
    for (int i = 0; i < m_registry.size(); ++i) {
        const QVariantMap old = m_registry.at(i).toMap();
        if (old.value(QStringLiteral("srcPath")).toString() == m_installPath
                || old.value(QStringLiteral("id")).toString() == appId)
            m_registry.removeAt(i--);
    }
    m_registry.append(app);
    m_androidAppsDirty = true;      // 让安卓应用列表下次重新扫描
    m_iconRequested.remove(m_apkPackage);
    saveRegistry();
    emit registryChanged();
    return true;
}

void Host::loadRegistry()
{
    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    m_registry = settings.value(QStringLiteral("installedApps")).toList();

    // 老版本装过的 ZUI 应用没有设备权限记录：启动时补一次，保证每个应用
    // 在设置中心都能看到蓝牙 / 无线网络 / 定位 / 系统信息开关。
    bool changed = false;
    for (int i = 0; i < m_registry.size(); ++i) {
        QVariantMap app = m_registry.at(i).toMap();
        if (app.value(QStringLiteral("kind")).toString() != QLatin1String("zui"))
            continue;
        QVariantList permissions = app.value(QStringLiteral("permissions")).toList();
        QSet<QString> seen;
        for (const QVariant &raw : permissions) {
            seen.insert(raw.typeId() == QMetaType::QVariantMap
                                ? raw.toMap().value(QStringLiteral("name")).toString()
                                : raw.toString().trimmed());
        }

        bool appChanged = false;
        for (const ZuiPermissionDef &def : zuiPermissionDefs()) {
            const QString name = QString::fromLatin1(def.name);
            if (!def.autoDeclare || seen.contains(name))
                continue;
            QVariantMap spec;
            spec.insert(QStringLiteral("name"), name);
            spec.insert(QStringLiteral("title"), QString());
            spec.insert(QStringLiteral("description"), QString());
            spec.insert(QStringLiteral("banner"), true);
            spec.insert(QStringLiteral("importance"), QStringLiteral("default"));
            permissions.append(spec);
            seen.insert(name);
            appChanged = true;
        }
        if (appChanged) {
            app.insert(QStringLiteral("permissions"), permissions);
            m_registry[i] = app;
            changed = true;
        }
    }
    if (changed)
        saveRegistry();
}

void Host::saveRegistry()
{
        QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    settings.setValue(QStringLiteral("installedApps"), m_registry);
    // 注册表变了（安装 / 卸载 / 权限刷新），启动白名单下次重新构建，
    // 否则新装应用的可执行名不在旧缓存里，点图标会启动失败。
    m_launchWhitelistBuilt = false;
}

QVariantList Host::installedApps() const
{
    // 这里只做"读"，不做任何耗时动作（图标补全由后台扫描 + 独立子进程负责），
    // 因为它是被 QML 同步调用的，卡住就等于界面卡住。
    return m_registry;
}

// ─────────────────────────────────────────────────────────────
// 卸载
// ─────────────────────────────────────────────────────────────
void Host::removeFromRegistry(const QString &id)
{
    for (int i = 0; i < m_registry.size(); ++i) {
        if (m_registry.at(i).toMap().value(QStringLiteral("id")).toString() == id)
            m_registry.removeAt(i--);
    }
    saveRegistry();
    emit registryChanged();
}

void Host::removeIconCache(const QString &package)
{
    if (package.isEmpty())
        return;
    QFile::remove(iconsDir() + QLatin1Char('/') + package + QStringLiteral(".png"));
    m_iconRequested.remove(package);
}

// .desktop 里的 Exec 反查它属于哪个 deb 包（老记录没有存包名时用）
QString Host::debianPackageForExec(const QString &exec) const
{
    const QString path = exec.section(QLatin1Char(' '), 0, 0).trimmed();
    if (path.isEmpty())
        return QString();

    QProcess dpkg;
    dpkg.start(QStringLiteral("dpkg"), {QStringLiteral("-S"), path});
    if (!dpkg.waitForFinished(5000))
        return QString();
    // 形如 "microsoft-edge-stable: /usr/bin/microsoft-edge-stable"
    const QString out = QString::fromLocal8Bit(dpkg.readAllStandardOutput()).trimmed();
    const int colon = out.indexOf(QLatin1Char(':'));
    return colon > 0 ? out.left(colon).trimmed() : QString();
}

// AppImage / tar.gz 这类没有包管理器，得知道当初落到哪儿了
QString Host::destForApp(const QVariantMap &app) const
{
    const QString stored = app.value(QStringLiteral("dest")).toString();
    if (!stored.isEmpty())
        return stored;

    const QString exec = app.value(QStringLiteral("exec")).toString();
    if (app.value(QStringLiteral("kind")).toString() == QLatin1String("appimage"))
        return exec;

    // 老记录：从 ~/.local/opt/<name>/... 反推目录
    const QString marker = QStringLiteral("/.local/opt/");
    const int at = exec.indexOf(marker);
    if (at < 0)
        return QString();
    const int rest = exec.indexOf(QLatin1Char('/'), at + marker.length());
    return rest < 0 ? exec : exec.left(rest);
}

void Host::uninstallApp(const QString &id)
{
    QVariantMap target;
    bool found = false;
    for (const QVariant &entry : m_registry) {
        const QVariantMap map = entry.toMap();
        if (map.value(QStringLiteral("id")).toString() == id) {
            target = map;
            found = true;
            break;
        }
    }
    if (!found) {
        emit uninstallFinished(id, false, QStringLiteral("找不到这个应用（可能已经被卸载）"));
        return;
    }

    const QString kind = target.value(QStringLiteral("kind")).toString();
    const QString package = target.value(QStringLiteral("package")).toString();

    QString program;
    QStringList args;

    if (kind == QLatin1String("apk")) {
        if (package.isEmpty()) {
            emit uninstallFinished(id, false, QStringLiteral("这条记录缺少包名"));
            return;
        }
        if (waydroidBinary().isEmpty()) {
            emit uninstallFinished(id, false, QStringLiteral("Waydroid 不可用，无法卸载安卓应用"));
            return;
        }
        program = waydroidBinary();
        args = {QStringLiteral("shell"), QStringLiteral("--"), QStringLiteral("pm"),
                QStringLiteral("uninstall"), package};
        wrapPrivileged(&program, &args);
    } else if (kind == QLatin1String("deb") || kind == QLatin1String("rpm")) {
        QString name = target.value(QStringLiteral("pkgName")).toString();
        if (name.isEmpty())
            name = debianPackageForExec(target.value(QStringLiteral("exec")).toString());
        if (name.isEmpty()) {
            emit uninstallFinished(id, false, QStringLiteral("无法确定对应的软件包名"));
            return;
        }
        // 包名来自 dpkg-deb / .desktop 反查，属于外部输入；只允许 Debian
        // 包名安全字符（且首字符不是 '-'），否则拒绝执行 apt-get。
        name = name.trimmed();
        static const QRegularExpression pkgNameRe(
            QStringLiteral("^[A-Za-z0-9][A-Za-z0-9+._-]*$"));
        if (!pkgNameRe.match(name).hasMatch()) {
            emit uninstallFinished(id, false,
                                   QStringLiteral("软件包名不合法，已拒绝卸载：%1").arg(name));
            return;
        }
        program = QStringLiteral("apt-get");
        args = {QStringLiteral("remove"), QStringLiteral("-y"), name};
        wrapPrivileged(&program, &args);
    } else {
        // AppImage / tar.gz：没有包管理器，直接删文件
        const QString dest = destForApp(target);
        if (dest.isEmpty()) {
            emit uninstallFinished(id, false, QStringLiteral("找不到安装位置"));
            return;
        }
        const QFileInfo info(dest);
        bool ok = true;
        if (info.isDir())
            ok = QDir(dest).removeRecursively();
        else if (info.exists())
            ok = QFile::remove(dest);

        if (!ok) {
            emit uninstallFinished(id, false, QStringLiteral("删除失败：%1").arg(dest));
            return;
        }
        removeIconCache(package);
        purgeAppStorage(target);
        removeFromRegistry(id);
        emit uninstallFinished(id, true, QStringLiteral("已卸载"));
        return;
    }

    QProcess *proc = new QProcess(this);
    proc->setProcessChannelMode(QProcess::MergedChannels);
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc, id, package, kind, target](int code, QProcess::ExitStatus status) {
                const QString output = QString::fromLocal8Bit(proc->readAllStandardOutput()).trimmed();
                proc->deleteLater();

                bool ok = (status == QProcess::NormalExit && code == 0);
                // 安卓侧 pm 的退出码经常是 0，真正结果在输出里
                if (ok && output.contains(QStringLiteral("Failure"), Qt::CaseInsensitive))
                    ok = false;

                if (!ok) {
                    QString reason = output.section(QLatin1Char('\n'), -1).trimmed();
                    if (reason.isEmpty())
                        reason = QStringLiteral("卸载命令失败（退出码 %1）").arg(code);
                    emit uninstallFinished(id, false, reason);
                    return;
                }
                removeIconCache(package);
                if (kind == QLatin1String("deb") || kind == QLatin1String("rpm"))
                    purgeAppStorage(target);
                m_androidAppsDirty = true;
                removeFromRegistry(id);
                emit uninstallFinished(id, true, QStringLiteral("已卸载"));
            });
    connect(proc, &QProcess::errorOccurred, this, [this, id, proc](QProcess::ProcessError) {
        proc->disconnect(this);          // 崩进程时 error 与 finished 都会来，别报两次
        emit uninstallFinished(id, false,
                               QStringLiteral("无法执行卸载命令：%1").arg(proc->program()));
        proc->deleteLater();
    });

    proc->start(program, args);
}

// ── 应用存储管理 ───────────────────────────────────────────────
// 目录约定：
//   数据  ~/.local/share/zcarplay/appdata/<settingsId>
//   缓存  ~/.cache/zcarplay/appdata/<settingsId>
// 只有这两处归系统托管，应用本体（安装目录）在卸载时才释放。
namespace {

QString storageKeyForApp(const QVariantMap &app)
{
    QString key = app.value(QStringLiteral("settingsId")).toString().trimmed();
    if (key.isEmpty()) {
        QString id = app.value(QStringLiteral("id")).toString();
        const int colon = id.indexOf(QLatin1Char(':'));
        key = colon >= 0 ? id.mid(colon + 1) : id;
    }
    // 防止 manifest 里的 id 带路径分隔符穿越到 appdata 目录之外
    static const QRegularExpression unsafe(QStringLiteral("[^A-Za-z0-9._-]"));
    key.replace(unsafe, QStringLiteral("-"));
    return key;
}

// 注册表里按 id / settingsId 找应用（ZUI 应用传自己的 manifest.id 也能找到）
QVariantMap findRegisteredApp(const QVariantList &registry, const QString &appId)
{
    const QString wanted = appId.trimmed();
    if (wanted.isEmpty())
        return QVariantMap();
    for (const QVariant &entry : registry) {
        const QVariantMap app = entry.toMap();
        if (app.value(QStringLiteral("id")).toString() == wanted
            || app.value(QStringLiteral("settingsId")).toString() == wanted
            || app.value(QStringLiteral("id")).toString() == QStringLiteral("zui:") + wanted)
            return app;
    }
    return QVariantMap();
}

QString appDataDirFor(const QVariantMap &app)
{
    const QString key = storageKeyForApp(app);
    if (key.isEmpty())
        return QString();
    return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
           + QStringLiteral("/zcarplay/appdata/") + key;
}

QString appCacheDirFor(const QVariantMap &app)
{
    const QString key = storageKeyForApp(app);
    if (key.isEmpty())
        return QString();
    const QString root = QStandardPaths::writableLocation(QStandardPaths::GenericCacheLocation);
    if (root.isEmpty()) {
        return QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
               + QStringLiteral("/zcarplay/cache/appdata/") + key;
    }
    return root + QStringLiteral("/zcarplay/appdata/") + key;
}

qint64 storagePathBytes(const QString &path)
{
    const QFileInfo info(path);
    if (!info.exists())
        return 0;
    if (info.isFile())
        return info.size();
    if (!info.isDir())
        return 0;

    qint64 total = 0;
    int scanned = 0;
    QDirIterator it(path, QDir::Files | QDir::Hidden | QDir::System,
                    QDirIterator::Subdirectories);
    while (it.hasNext()) {
        it.next();
        total += it.fileInfo().size();
        if (++scanned >= 50000) // 防止超大数据目录把 UI 卡住
            break;
    }
    return total;
}

bool removeStoragePath(const QString &path)
{
    const QFileInfo info(path);
    if (info.isSymLink() || info.isFile())
        return QFile::remove(path);
    if (info.isDir())
        return QDir(path).removeRecursively();
    return true;
}

QString storageSizeText(qint64 bytes)
{
    if (bytes < 1024)
        return QStringLiteral("%1 B").arg(bytes);
    const double kb = bytes / 1024.0;
    if (kb < 1024.0)
        return QStringLiteral("%1 KB").arg(kb, 0, 'f', 1);
    const double mb = kb / 1024.0;
    if (mb < 1024.0)
        return QStringLiteral("%1 MB").arg(mb, 0, 'f', 1);
    return QStringLiteral("%1 GB").arg(mb / 1024.0, 0, 'f', 1);
}

} // namespace

QVariantMap Host::appStorageInfoFor(const QVariantMap &app) const
{
    QVariantMap out;
    const QString id = app.value(QStringLiteral("id")).toString();
    const QString kind = app.value(QStringLiteral("kind")).toString();
    const QString key = storageKeyForApp(app);

    out.insert(QStringLiteral("id"), id);
    out.insert(QStringLiteral("found"), true);
    out.insert(QStringLiteral("name"), app.value(QStringLiteral("name")).toString());
    out.insert(QStringLiteral("kind"), kind);
    out.insert(QStringLiteral("settingsId"), key);

    // 应用本体：只有系统知道安装位置时才计算；deb/rpm/apk 由包管理器 / 安卓持有
    qint64 bodyBytes = -1;
    if (kind == QLatin1String("zui") || kind == QLatin1String("appimage")
        || kind == QLatin1String("targz")) {
        const QString dest = destForApp(app);
        if (!dest.isEmpty())
            bodyBytes = storagePathBytes(dest);
    }

    qint64 dataBytes = -1;
    qint64 cacheBytes = -1;
    bool canData = false;
    bool canCache = false;
    if (kind == QLatin1String("zui")) {
        dataBytes = storagePathBytes(appDataDirFor(app));
        cacheBytes = storagePathBytes(appCacheDirFor(app));
        canData = true;
        canCache = true;
    } else if (kind == QLatin1String("apk")) {
        // 数据在安卓沙盒里，宿主机看不到体积，但可以用 pm clear 清理
        canData = true;
    }

    const QVariantMap ai = m_ai ? m_ai->contextInfo(key) : QVariantMap();
    const int aiMessages = ai.value(QStringLiteral("count")).toInt();
    const bool aiWarmed = ai.value(QStringLiteral("warmed")).toBool();
    const bool aiWarming = ai.value(QStringLiteral("warming")).toBool();

    out.insert(QStringLiteral("bodyBytes"), bodyBytes);
    out.insert(QStringLiteral("dataBytes"), dataBytes);
    out.insert(QStringLiteral("cacheBytes"), cacheBytes);
    out.insert(QStringLiteral("totalBytes"),
               (bodyBytes > 0 ? bodyBytes : 0) + (dataBytes > 0 ? dataBytes : 0)
                   + (cacheBytes > 0 ? cacheBytes : 0));
    out.insert(QStringLiteral("dataPath"), appDataDirFor(app));
    out.insert(QStringLiteral("cachePath"), appCacheDirFor(app));
    out.insert(QStringLiteral("canClearData"), canData);
    out.insert(QStringLiteral("canClearCache"), canCache);
    out.insert(QStringLiteral("aiDeclared"),
               !ai.isEmpty() && ai.value(QStringLiteral("declaredAi")).toBool());
    out.insert(QStringLiteral("aiDeclaredTokens"),
               ai.value(QStringLiteral("declaredTokens")).toInt());
    out.insert(QStringLiteral("aiMessages"), aiMessages);
    out.insert(QStringLiteral("aiContextChars"), ai.value(QStringLiteral("contextChars")).toInt());
    out.insert(QStringLiteral("aiWarmed"), aiWarmed);
    out.insert(QStringLiteral("aiWarming"), aiWarming);
    out.insert(QStringLiteral("aiWarmTokens"), ai.value(QStringLiteral("warmTokens")).toInt());
    out.insert(QStringLiteral("aiWarmModel"), ai.value(QStringLiteral("warmModel")).toString());
    out.insert(QStringLiteral("canClearAi"),
               (!ai.isEmpty() && ai.value(QStringLiteral("declaredAi")).toBool())
                   || aiMessages > 0 || aiWarmed || aiWarming);
    return out;
}

QVariantMap Host::appStorageInfo(const QString &id) const
{
    for (const QVariant &entry : m_registry) {
        const QVariantMap app = entry.toMap();
        if (app.value(QStringLiteral("id")).toString() == id)
            return appStorageInfoFor(app);
    }
    QVariantMap out;
    out.insert(QStringLiteral("id"), id);
    out.insert(QStringLiteral("found"), false);
    return out;
}

bool Host::clearAppStorage(const QString &id, const QString &scope)
{
    QVariantMap target;
    bool found = false;
    for (const QVariant &entry : m_registry) {
        const QVariantMap app = entry.toMap();
        if (app.value(QStringLiteral("id")).toString() == id) {
            target = app;
            found = true;
            break;
        }
    }
    if (!found) {
        emit appStorageChanged(id, scope, false, QStringLiteral("找不到这个应用"));
        return false;
    }

    const QString kind = target.value(QStringLiteral("kind")).toString();
    const QString key = storageKeyForApp(target);
    const QString what = scope.trimmed().toLower();
    const bool all = what == QLatin1String("all");

    // AI 上下文 / 预热缓存：数据和全部清理都会一并丢弃
    if (all || what == QLatin1String("data") || what == QLatin1String("ai")) {
        if (m_ai) {
            m_ai->clearContext(key);
            m_ai->clearWarm(key);
        }
    }

    qint64 freed = 0;

    if (all || what == QLatin1String("cache")) {
        if (kind == QLatin1String("zui")) {
            const QString cacheDir = appCacheDirFor(target);
            freed += storagePathBytes(cacheDir);
            if (!removeStoragePath(cacheDir)) {
                emit appStorageChanged(id, scope, false,
                                       QStringLiteral("缓存目录删除失败：%1").arg(cacheDir));
                return false;
            }
        } else if (!all) {
            emit appStorageChanged(id, scope, false,
                                   QStringLiteral("该应用的缓存不由系统托管"));
            return false;
        }
    }

    if (all || what == QLatin1String("data")) {
        if (kind == QLatin1String("zui")) {
            const QString dataDir = appDataDirFor(target);
            freed += storagePathBytes(dataDir);
            if (!removeStoragePath(dataDir)) {
                emit appStorageChanged(id, scope, false,
                                       QStringLiteral("数据目录删除失败：%1").arg(dataDir));
                return false;
            }
            // 设置值也属于应用数据；权限保持用户此前的授权决定
            QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
            settings.remove(QStringLiteral("appsettings/") + key);
            settings.sync();
        } else if (kind == QLatin1String("apk")) {
            const QString package = target.value(QStringLiteral("package")).toString();
            if (package.isEmpty() || waydroidBinary().isEmpty()) {
                emit appStorageChanged(id, scope, false,
                                       QStringLiteral("安卓应用不可用，无法清理数据"));
                return false;
            }
            QString program = waydroidBinary();
            QStringList args{QStringLiteral("shell"), QStringLiteral("--"),
                             QStringLiteral("pm"), QStringLiteral("clear"), package};
            wrapPrivileged(&program, &args);

            QProcess *proc = new QProcess(this);
            proc->setProcessChannelMode(QProcess::MergedChannels);
            connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
                    [this, proc, id, scope](int code, QProcess::ExitStatus status) {
                        const QString output =
                            QString::fromLocal8Bit(proc->readAllStandardOutput()).trimmed();
                        proc->deleteLater();
                        bool ok = status == QProcess::NormalExit && code == 0;
                        if (ok && output.contains(QStringLiteral("Failure"), Qt::CaseInsensitive))
                            ok = false;
                        emit appStorageChanged(
                            id, scope, ok,
                            ok ? QStringLiteral("已清除安卓应用数据")
                               : QStringLiteral("清理失败：%1")
                                     .arg(output.isEmpty() ? QStringLiteral("退出码 %1").arg(code)
                                                           : output));
                    });
            connect(proc, &QProcess::errorOccurred, this, [this, id, scope, proc](QProcess::ProcessError) {
                proc->disconnect(this);
                emit appStorageChanged(id, scope, false,
                                       QStringLiteral("无法执行清理命令：%1").arg(proc->program()));
                proc->deleteLater();
            });
            proc->start(program, args);
            return true;
        } else if (!all) {
            emit appStorageChanged(id, scope, false,
                                   QStringLiteral("该应用的数据目录不由系统托管"));
            return false;
        }
    }

    if (!all && what != QLatin1String("data") && what != QLatin1String("cache")
        && what != QLatin1String("ai")) {
        emit appStorageChanged(id, scope, false, QStringLiteral("未知的清理范围"));
        return false;
    }

    const QString message = freed > 0
        ? QStringLiteral("已释放 %1").arg(storageSizeText(freed))
        : QStringLiteral("已清除");
    emit appStorageChanged(id, scope, true, message);
    return true;
}

// 卸载收尾：应用自己的数据 / 缓存 / 设置值 / AI 上下文都不该残留
void Host::purgeAppStorage(const QVariantMap &app)
{
    const QString key = storageKeyForApp(app);
    if (key.isEmpty())
        return;
    removeStoragePath(appDataDirFor(app));
    removeStoragePath(appCacheDirFor(app));
    if (m_ai) {
        m_ai->clearContext(key);
        m_ai->clearWarm(key);
    }
    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    settings.remove(QStringLiteral("appsettings/") + key);
    settings.sync();
}

QString Host::appDataDir(const QString &appId) const
{
    const QVariantMap app = findRegisteredApp(m_registry, appId);
    const QString dir = appDataDirFor(app);
    if (!dir.isEmpty() && !QDir().mkpath(dir))
        return QString();
    return dir;
}

QString Host::appCacheDir(const QString &appId) const
{
    const QVariantMap app = findRegisteredApp(m_registry, appId);
    const QString dir = appCacheDirFor(app);
    if (!dir.isEmpty() && !QDir().mkpath(dir))
        return QString();
    return dir;
}

bool Host::launchProcess(const QString &program, const QStringList &args)
{
    QProcess process;
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    // 只允许连到我们自己的合成器：清掉 DISPLAY（否则 Chromium/GTK 会走 WSLg 的 X11，
    // 窗口就跑到车机窗口外面去了），并显式指定各自的后端。
    env.remove(QStringLiteral("DISPLAY"));
    if (!m_waylandSocket.isEmpty())
        env.insert(QStringLiteral("WAYLAND_DISPLAY"), m_waylandSocket);
    env.insert(QStringLiteral("XDG_SESSION_TYPE"), QStringLiteral("wayland"));
    env.insert(QStringLiteral("QT_QPA_PLATFORM"), QStringLiteral("wayland"));
    env.insert(QStringLiteral("GDK_BACKEND"), QStringLiteral("wayland"));

    // ★ 必须用**非静态**的 startDetached()：静态重载会忽略 setProcessEnvironment，
    //   直接继承父进程环境 —— 那样 WAYLAND_DISPLAY/DISPLAY 的修改全部失效，
    //   应用会连到 WSLg 而不是我们的合成器（Waydroid 起会话时也踩过同一个坑）。
    process.setProgram(program);
    process.setArguments(args);
    process.setProcessEnvironment(env);

    const QString argsText = args.join(QLatin1Char(' '));
    qInfo("[Host] 启动应用: %s %s (WAYLAND_DISPLAY=%s)",
          qPrintable(program), qPrintable(argsText), qPrintable(m_waylandSocket));
    const bool ok = process.startDetached();
    if (!ok)
        qWarning("[Host] 启动失败: %s", qPrintable(program));
    return ok;
}

// 从 .desktop / 注册表的 Exec 中取程序（去掉字段码与引号前的第一个词）
QString Host::launchProgramOf(const QString &exec) const
{
    const QStringList parts = exec.split(QRegularExpression(QStringLiteral("\\s+")),
                                         Qt::SkipEmptyParts);
    if (parts.isEmpty())
        return QString();
    QString program = parts.first();
    if (program.size() >= 2 && program.startsWith(QLatin1Char('"'))
            && program.endsWith(QLatin1Char('"'))) {
        program = program.mid(1, program.size() - 2);
    }
    return program;
}

// 惰性构建允许启动的程序集合：注册表 / 已安装应用 + 系统桌面项。
// 结果缓存到 m_launchWhitelist，桌面项只扫一次。
void Host::buildLaunchWhitelist()
{
    m_launchWhitelist.clear();

    // 1) 注册表里的应用（含用户安装的 .deb / AppImage / tar.gz / ZUI）
    for (const QVariant &entry : m_registry) {
        const QString program =
            launchProgramOf(entry.toMap().value(QStringLiteral("exec")).toString());
        if (!program.isEmpty() && !isDangerousLaunchProgram(program))
            m_launchWhitelist.insert(program);
    }

    // 2) 系统桌面项
    QStringList dirs;
    const QString userApps =
        QStandardPaths::writableLocation(QStandardPaths::ApplicationsLocation);
    if (!userApps.isEmpty())
        dirs << userApps;
    dirs << QStringLiteral("/usr/share/applications")
         << QStringLiteral("/usr/local/share/applications");

    int budget = 800;                        // 防止异常目录拖慢首次启动
    for (const QString &dir : dirs) {
        QDirIterator it(dir, {QStringLiteral("*.desktop")}, QDir::Files,
                        QDirIterator::Subdirectories);
        while (it.hasNext() && budget-- > 0) {
            const QString program = launchProgramOf(parseDesktopExec(it.next()));
            if (!program.isEmpty() && !isDangerousLaunchProgram(program))
                m_launchWhitelist.insert(program);
        }
    }

    m_launchWhitelistBuilt = true;
}

// launchApp / launchWithFile 共用的启动目标校验（C-03）：
// 控制字符 → 危险程序（解释器 / 提权 / 包管理类）→ 白名单 → 绝对路径可执行文件。
bool Host::resolveLaunchCommand(const QString &exec, QString &program, QStringList &args)
{
    program.clear();
    args.clear();

    const QString trimmed = exec.trimmed();
    if (trimmed.isEmpty())
        return false;

    // NUL / 换行 / 其它控制字符会让 QProcess 截断或拆行，直接拒绝。
    for (const QChar ch : trimmed) {
        if (ch.unicode() < 0x20 || ch.unicode() == 0x7f) {
            qWarning("[Host] 拒绝启动（含控制字符）: %s", qPrintable(trimmed));
            return false;
        }
    }

    QStringList parts = trimmed.split(QRegularExpression(QStringLiteral("\\s+")),
                                      Qt::SkipEmptyParts);
    if (parts.isEmpty())
        return false;
    QString prog = parts.takeFirst();
    if (prog.size() >= 2 && prog.startsWith(QLatin1Char('"'))
            && prog.endsWith(QLatin1Char('"'))) {
        prog = prog.mid(1, prog.size() - 2);
    }

    if (!m_launchWhitelistBuilt)
        buildLaunchWhitelist();

    // 危险类程序先否决（bash / python3 / sudo ...），再看白名单。
    const bool dangerous = isDangerousLaunchProgram(prog);
    bool allowed = !dangerous && m_launchWhitelist.contains(prog);
    if (!allowed && !dangerous) {
        // 绝对路径且真实存在的可执行文件放行（AppImage、用户安装的二进制等）
        const QFileInfo info(prog);
        allowed = info.isAbsolute() && info.exists() && info.isFile()
                  && info.isExecutable();
    }
    if (!allowed) {
        qWarning("[Host] 拒绝启动未授权的程序: %s", qPrintable(exec));
        return false;
    }

    program = prog;
    args = parts;
    return true;
}

bool Host::launchApp(const QString &exec)
{
    QString program;
    QStringList args;
    if (!resolveLaunchCommand(exec, program, args))
        return false;
    return launchProcess(program, args);
}

// ─────────────────────────────────────────────────────────────
// Android 侧（Waydroid）
//
// Waydroid = LXC 里的 Android。它需要内核的 binder 支持：
//   · 本机（WSL）默认内核没开 binder → 状态 unsupported
//   · 真机 Ubuntu 只需 modprobe binder_linux（发行版自带该模块）
// 会话必须以我们的 WAYLAND_DISPLAY 启动，这样 Android 应用才会
// 以 Wayland 窗口的形式落进桌面的 clientLayer。
// ─────────────────────────────────────────────────────────────
QString Host::waydroidBinary() const
{
    return QStandardPaths::findExecutable(QStringLiteral("waydroid"));
}

QString Host::xdgRuntimeDir() const
{
    const QByteArray xdg = qgetenv("XDG_RUNTIME_DIR");
    if (!xdg.isEmpty())
        return QString::fromLocal8Bit(xdg);
    return QStringLiteral("/run/user/%1").arg(::getuid());
}

bool Host::binderSupported() const
{
    QFile file(QStringLiteral("/proc/filesystems"));
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return false;
    return QString::fromLatin1(file.readAll()).contains(QStringLiteral("binder"));
}

QProcessEnvironment Host::waydroidEnv() const
{
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("XDG_RUNTIME_DIR"), xdgRuntimeDir());
    env.insert(QStringLiteral("WAYLAND_DISPLAY"), m_waylandSocket);
    // 安卓容器与桌面共用同一个音频服务：pulse 套接字就在运行时目录下。
    // 不传这个变量，容器里的音频会落到一个不存在的会话上（表现为安卓静音）。
    const QString pulse = xdgRuntimeDir() + QStringLiteral("/pulse/native");
    if (QFile::exists(pulse))
        env.insert(QStringLiteral("PULSE_SERVER"), QStringLiteral("unix:") + pulse);
    return env;
}

// 跑一条 `waydroid shell -- <cmd>` 并取回 stdout。
// 非 root 时必须用 `sudo -n env VAR=...`，因为 sudo 默认会清掉会话环境变量，
// 否则 waydroid 找不到会话（表现为"什么也没输出"）。
QString Host::waydroidShellOutput(const QStringList &command, int timeoutMs) const
{
    QString program = waydroidBinary();
    if (program.isEmpty())
        return QString();

    QStringList args = QStringList{QStringLiteral("shell"), QStringLiteral("--")} + command;

    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return QString();
        args = QStringList{QStringLiteral("-n"), QStringLiteral("env"),
                           QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                           QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                           program} + args;
        program = sudo;
    }

    QProcess proc;
    proc.setProcessEnvironment(waydroidEnv());
    proc.start(program, args);
    if (!proc.waitForFinished(timeoutMs))
        return QString();
    return QString::fromLocal8Bit(proc.readAllStandardOutput()).trimmed();
}

// 容器是否被冻结。安卓息屏后 PowerManager 会通过 IHardware::suspend 让 waydroid
// 主动 `lxc-freeze` 容器省电，之后所有安卓调用都石沉大海（"点了没反应"）。
// cgroup 这个标志是内核的权威值，读它不需要 root、也不起子进程。
bool Host::containerFrozen() const
{
    QFile file(QStringLiteral("/sys/fs/cgroup/lxc.payload.waydroid/cgroup.freeze"));
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return false;
    return file.readAll().trimmed() == QByteArrayLiteral("1");
}

// 解冻容器（只在确实冻住时才动手，避免每次都白起一个 python 进程）
bool Host::unfreezeContainer()
{
    if (!containerFrozen())
        return true;

    const QString binary = waydroidBinary();
    if (binary.isEmpty())
        return false;

    QString program = binary;
    QStringList args{QStringLiteral("container"), QStringLiteral("unfreeze")};
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return false;
        args = QStringList{QStringLiteral("-n"), QStringLiteral("env"),
                           QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                           QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                           binary} + args;
        program = sudo;
    }

    QProcess proc;
    proc.setProcessEnvironment(waydroidEnv());
    proc.start(program, args);
    if (!proc.waitForFinished(15000))
        return false;
    const bool ok = proc.exitCode() == 0;
    if (ok)
        qInfo("[Host] 安卓容器已解冻");
    return ok;
}

// 安卓默认 60 秒息屏；车机没有"省电"的必要，把息屏时间拉到最大，
// 免得用户看导航时安卓自己睡过去、把容器冻上。
// 这个值存在安卓的 settings 数据库里，改一次就一直有效。
//
// 注意：这里改成异步派发。之前是两个同步 `waydroid shell` 调用（各 15 秒超时），
// 最坏情况会把 UI 线程冻住 30 秒 —— 安装进度条、动画全都被卡死。
void Host::applyAndroidPowerSettings()
{
    runDetachedOrSudo({QStringLiteral("shell"), QStringLiteral("--"),
                       QStringLiteral("settings"), QStringLiteral("put"),
                       QStringLiteral("system"), QStringLiteral("screen_off_timeout"),
                       QStringLiteral("2147483647")});
}

// 统一的"跑一条 waydroid 子命令、不要结果"的辅助：
// 环境变量用 `env` 显式传（sudo 会清掉会话环境），非 root 时外面再套 sudo -n。
void Host::runDetachedOrSudo(const QStringList &waydroidArgs, int)
{
    const QString binary = waydroidBinary();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (binary.isEmpty() || envBin.isEmpty())
        return;

    QStringList full{QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                     QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                     binary};
    full += waydroidArgs;

    QString program = envBin;
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return;
        program = sudo;
        full = QStringList{QStringLiteral("-n"), envBin} + full;
    }
    QProcess::startDetached(program, full);
}

// 以**当前用户**身份跑 waydroid 客户端子命令，**不加 sudo**。
// app launch / session start 这类命令要通过用户会话总线找 id.waydro.Session，
// 一旦套上 sudo，DBUS_SESSION_BUS_ADDRESS 就没了，命令会静默失败
// （表现正是"点了安卓应用没反应 / 会话起不来"）。
void Host::runWaydroidAsUser(const QStringList &waydroidArgs)
{
    const QString binary = waydroidBinary();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (binary.isEmpty() || envBin.isEmpty())
        return;

    QStringList full{QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                     QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                     binary};
    full += waydroidArgs;
    QProcess::startDetached(envBin, full);
}

// 分屏：把安卓的显示尺寸改成半屏（或恢复原生）。
// 只动 DisplayInfo，不碰分辨率 / density —— 安卓会把它当成"屏幕变成了这个尺寸"，
// Activity 走正常的配置变更重新布局。异步执行：这条命令要进容器起 shell，
// 同步跑会把 UI 线程冻住。
// 改完再回读一次 `wm size` 确认 override 真的生效：改不动就报 0，
// 让 QML 退回"整块画面等比缩放"，绝不按一个没生效的尺寸去拉伸画面。
void Host::waydroidSetDisplaySize(int width, int height)
{
    const QString binary = waydroidBinary();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (binary.isEmpty() || envBin.isEmpty()) {
        emit androidDisplayResized(0, 0);
        return;
    }

    const bool reset = width <= 0 || height <= 0;
    const QString size = reset ? QStringLiteral("reset")
                               : QStringLiteral("%1x%2").arg(width).arg(height);
    // 一条 sh -c 里先设置再回读：省一次容器交互，stdout 里直接带上结果
    const QString script = reset ? QStringLiteral("wm size reset; wm size")
                                 : QStringLiteral("wm size %1; wm size").arg(size);

    QStringList full{QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                     QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                     binary, QStringLiteral("shell"), QStringLiteral("--"),
                     QStringLiteral("sh"), QStringLiteral("-c"), script};
    QString program = envBin;
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty()) {
            emit androidDisplayResized(0, 0);
            return;
        }
        program = sudo;
        full = QStringList{QStringLiteral("-n"), envBin} + full;
    }

    auto *proc = new QProcess(this);
    proc->setProcessEnvironment(waydroidEnv());
    connect(proc, &QProcess::finished, this,
            [this, proc, reset, width, height](int code, QProcess::ExitStatus) {
        const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput());
        proc->deleteLater();
        // reset：输出里不该再有 Override size；设置：必须正好是我们要的尺寸。
        // 目标尺寸等于 Physical size 时 Android 不写 Override 行（等于"没有覆盖"），
        // 这种情形同样算成功 —— 否则整块内容区正好等于原生尺寸时会误报失败。
        const QString overrideSize = QStringLiteral("Override size: %1x%2").arg(width).arg(height);
        const QString physicalSize = QStringLiteral("Physical size: %1x%2").arg(width).arg(height);
        const bool ok = code == 0
                        && (reset ? !out.contains(QStringLiteral("Override size"))
                                  : (out.contains(overrideSize)
                                     || (!out.contains(QStringLiteral("Override size"))
                                         && out.contains(physicalSize))));
        if (!reset && ok)
            qInfo("[Host] 安卓显示尺寸 -> %dx%d", width, height);
        else if (reset && ok)
            qInfo("[Host] 安卓显示尺寸已恢复");
        else
            qWarning("[Host] 安卓显示尺寸设置失败（%dx%d）", width, height);
        emit androidDisplayResized(ok && !reset ? width : 0,
                                   ok && !reset ? height : 0);
    });
    proc->start(program, full);
}


// 安装 APK。
// 不用 `waydroid app install`：它不检查 pm 的失败，永远返回 0（典型的"假成功"）。
// 这里手动两段：先推进容器的 /data/local/tmp，再 pm install 并解析输出，
// 这样失败原因（比如 ABI 不匹配）能如实报到界面上。
//
// 全程异步：之前 push/install 各 waitForFinished(300000) 会把 UI 冻住到安装结束，
// 界面上既看不到进度、也没法操作。现在改成信号回调，进度条能如实动。
void Host::installApk(const QString &apkPath)
{
    const QString remote = QStringLiteral("/data/local/tmp/zcarplay-install.apk");

    const QString binary = waydroidBinary();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (binary.isEmpty() || envBin.isEmpty()) {
        finishInstall(false, QStringLiteral("Waydroid 不可用"));
        return;
    }

    // 组装 sudo/env 前缀（规则同 runDetachedOrSudo，但这里要拿进程输出）
    const auto wrap = [this, binary, envBin](const QStringList &waydroidArgs,
                                             QString *program, QStringList *args) {
        QStringList full{QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                         QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                         binary};
        full += waydroidArgs;
        *program = envBin;
        *args = full;
        if (::geteuid() != 0) {
            const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
            if (sudo.isEmpty()) {
                program->clear();
                return;
            }
            *program = sudo;
            *args = QStringList{QStringLiteral("-n"), envBin} + full;
        }
    };

    emit installProgress(apkPath, 0.25, QStringLiteral("推送到安卓…"));

    QString pushProgram;
    QStringList pushArgs;
    wrap({QStringLiteral("shell"), QStringLiteral("--"), QStringLiteral("sh"),
          QStringLiteral("-c"), QStringLiteral("cat > ") + remote},
         &pushProgram, &pushArgs);
    if (pushProgram.isEmpty()) {
        finishInstall(false, QStringLiteral("找不到 sudo"));
        return;
    }

    QProcess *push = new QProcess(this);
    push->setProcessEnvironment(waydroidEnv());
    push->setStandardInputFile(apkPath);
    push->setProcessChannelMode(QProcess::MergedChannels);
    connect(push, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, push, apkPath, remote, wrap](int code, QProcess::ExitStatus status) {
                const QString pushOut = QString::fromLocal8Bit(push->readAllStandardOutput()).trimmed();
                push->deleteLater();
                if (status != QProcess::NormalExit || code != 0) {
                    finishInstall(false, QStringLiteral("推送 APK 到安卓失败")
                                        + (pushOut.isEmpty() ? QString()
                                                             : QStringLiteral("：") + pushOut));
                    return;
                }

                emit installProgress(apkPath, 0.65, QStringLiteral("安卓正在安装…"));

                QString installProgram;
                QStringList installArgs;
                wrap({QStringLiteral("shell"), QStringLiteral("--"), QStringLiteral("pm"),
                      QStringLiteral("install"), QStringLiteral("-r"), remote},
                     &installProgram, &installArgs);

                QProcess *inst = new QProcess(this);
                inst->setProcessEnvironment(waydroidEnv());
                inst->setProcessChannelMode(QProcess::MergedChannels);
                connect(inst, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
                        [this, inst, remote](int, QProcess::ExitStatus) {
                            const QString result =
                                QString::fromLocal8Bit(inst->readAllStandardOutput()).trimmed();
                            inst->deleteLater();
                            runDetachedOrSudo({QStringLiteral("shell"), QStringLiteral("--"),
                                               QStringLiteral("rm"), QStringLiteral("-f"), remote});

                            if (result.contains(QStringLiteral("Success"))) {
                                finishInstall(true, QStringLiteral("安装完成"));
                                return;
                            }
                            QString reason = result;
                            if (reason.isEmpty())
                                reason = QStringLiteral("安装失败（安卓未返回任何信息）");
                            else if (reason.contains(QStringLiteral("NO_MATCHING_ABIS")))
                                reason = QSysInfo::currentCpuArchitecture()
                                                     == QStringLiteral("arm64")
                                             ? QStringLiteral("该 APK 只有 x86 原生库，当前 arm64 安卓镜像装不了")
                                             : QStringLiteral("该 APK 只有 ARM 原生库，当前 x86_64 安卓镜像没有 ARM 翻译层，装不了");
                            else if (reason.contains(QStringLiteral("INSTALL_FAILED_VERIFICATION")))
                                reason = QStringLiteral("签名校验未通过");
                            else if (reason.contains(QStringLiteral("ALREADY_EXISTS")))
                                reason = QStringLiteral("应用已存在");
                            finishInstall(false, reason);
                        });
                connect(inst, &QProcess::errorOccurred, this, [this, inst](QProcess::ProcessError) {
                    inst->disconnect(this);      // 崩进程时 error 与 finished 都会来，别报两次
                    inst->deleteLater();
                    finishInstall(false, QStringLiteral("无法执行安卓安装命令"));
                });
                inst->start(installProgram, installArgs);
            });
    connect(push, &QProcess::errorOccurred, this, [this, push](QProcess::ProcessError) {
        push->disconnect(this);          // 崩进程时 error 与 finished 都会来，别报两次
        push->deleteLater();
        finishInstall(false, QStringLiteral("无法执行 APK 推送命令"));
    });
    push->start(pushProgram, pushArgs);
}

bool Host::isValidPng(const QString &path) const
{
    if (path.isEmpty())
        return false;
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return false;
    return file.read(8).startsWith(QByteArray("\x89PNG\r\n\x1a\n", 8));
}

// 给已安装的安卓应用补图标。
// 容器的 /data 并不在宿主机上（是 overlay 内部），所以只能把 APK 从容器里 cat 出来再解析。
QString Host::resolveAndroidIcon(const QString &package) const
{
    const QString cached = iconsDir() + QLatin1Char('/') + package + QStringLiteral(".png");
    if (isValidPng(cached))
        return cached;

    const QString listed = waydroidShellOutput({QStringLiteral("pm"), QStringLiteral("path"), package});
    if (listed.isEmpty()) {
        qInfo("[Host] pm path %s 无输出", qPrintable(package));
        return QString();
    }

    // 形如：package:/data/app/~~xxx/base.apk
    const QString remote = listed.section(QLatin1Char(':'), 1).trimmed();
    if (remote.isEmpty())
        return QString();

    QString program = waydroidBinary();
    QStringList args = {QStringLiteral("shell"), QStringLiteral("--"),
                        QStringLiteral("cat"), remote};
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return QString();
        args = QStringList{QStringLiteral("-n"), QStringLiteral("env"),
                           QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                           QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                           program} + args;
        program = sudo;
    }

    const QString temp = stagingDir() + QStringLiteral("/icon-%1.apk").arg(package);
    QProcess pull;
    pull.setProcessEnvironment(waydroidEnv());
    pull.setStandardOutputFile(temp);
    pull.start(program, args);
    if (!pull.waitForFinished(180000) || !QFileInfo::exists(temp) || QFileInfo(temp).size() <= 0) {
        QFile::remove(temp);
        return QString();
    }

    QString extractedPackage;
    QString label;
    QString icon;
    const bool ok = extractApkMeta(temp, &extractedPackage, &label, &icon);
    QFile::remove(temp);

    // extractApkMeta 按 APK 内的包名写文件，这里统一成传入的包名
    if (ok && !icon.isEmpty() && extractedPackage != package) {
        const QString renamed = iconsDir() + QLatin1Char('/') + package + QStringLiteral(".png");
        QFile::remove(renamed);
        QFile::rename(icon, renamed);
        icon = renamed;
    }
    return icon;
}

// 临时文件放在应用自己的缓存目录里。
// 之前用 /tmp 踩过坑：手工以 root 跑过之后文件属主变成 root，
// 应用以普通用户跑时连覆盖都做不到，QProcess 直接启不来、静默失败。
QString Host::stagingDir() const
{
    const QString dir = QDir::homePath() + QStringLiteral("/.cache/zcarplay");
    QDir().mkpath(dir);
    return dir;
}

QString Host::iconsDir() const
{
    const QString dir = QDir::homePath() + QStringLiteral("/.local/share/zcarplay/icons");
    QDir().mkpath(dir);
    return dir;
}

void Host::applyWaydroidState(const QString &state)
{
    // 防抖：单次探测失败很常见（安卓正在启动、容器忙），
    // 直接翻成 stopped 会让界面上的安卓应用"时隐时现"。连续两次才认账。
    if (state == QLatin1String("stopped") && m_waydroidState == QLatin1String("running")) {
        if (++m_waydroidStopStreak < 2)
            return;                                     // 维持原状
    } else {
        m_waydroidStopStreak = 0;
    }

    if (state != m_waydroidState) {
        m_waydroidState = state;
        m_androidAppsDirty = true;
        qInfo("[Host] Waydroid 状态: %s", qPrintable(state));
        emit waydroidStateChanged();
    }

    // 状态一变就把启动进度对齐
    if (state == QLatin1String("running")) {
        if (m_bootStartedMs == 0)
            m_bootStartedMs = QDateTime::currentMSecsSinceEpoch();
    } else if (state == QLatin1String("stopped")) {
        m_bootCompleted = false;
        m_pmAnswered = false;
        m_pmAnsweredMs = 0;
        m_surfacesWithContent.clear();     // 会话没了，旧表面也不算数
        m_androidNetworkTuned = false;
    }
    if (state != QLatin1String("running"))
        resetAndroidBootSettle();          // 下次启动重新计 90% / 延迟
    refreshAndroidPhase();
}

// 异步查 waydroid status：绝不在 UI 线程 waitForFinished（之前 4 秒一次会冻界面）
void Host::refreshWaydroidState()
{
    if (!binderSupported()) {
        applyWaydroidState(QStringLiteral("unsupported"));
        return;
    }
    if (waydroidBinary().isEmpty()) {
        applyWaydroidState(QStringLiteral("notinstalled"));
        return;
    }
    if (m_statusProc)
        return;                                         // 上一轮还没回来，别堆进程

    QProcess *proc = new QProcess(this);
    m_statusProc = proc;
    proc->setProcessEnvironment(waydroidEnv());
    proc->setProcessChannelMode(QProcess::MergedChannels);

    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc](int code, QProcess::ExitStatus status) {
                if (m_statusProc == proc)
                    m_statusProc = nullptr;
                const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput());
                proc->deleteLater();

                if (status != QProcess::NormalExit || code != 0) {
                    applyWaydroidState(QStringLiteral("stopped"));
                    return;
                }
                // 只看 Session 那一行：Container: RUNNING 不代表会话可用
                const QRegularExpression sessionRe(QStringLiteral("Session:\\s*(\\w+)"));
                const QRegularExpressionMatch match = sessionRe.match(out);
                const QString sessionState = match.hasMatch() ? match.captured(1) : QString();
                applyWaydroidState(sessionState == QLatin1String("RUNNING")
                                       ? QStringLiteral("running") : QStringLiteral("stopped"));
            });
    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        if (m_statusProc == proc)
            m_statusProc = nullptr;
        proc->deleteLater();
        applyWaydroidState(QStringLiteral("stopped"));
    });

    proc->start(waydroidBinary(), {QStringLiteral("status")});
}

// ─────────────────────────────────────────────────────────────
// 安卓启动进度 / 就绪判定
//
// ★ 判据是"应用能真的跑起来"，不是"pm 能应答"。
//   实测过：sys.boot_completed=1、pm 能应答、Bilibili 在安卓里已经是
//   topResumedActivity —— 但桌面这边一个安卓窗口都没有，画面一个像素都没出来。
//   所以进度只在**画面真的到桌面**之后才到 100%：
//     1) sys.boot_completed == 1      → 系统服务起来了
//     2) pm 能应答                     → 应用层可用
//     3) 客户端表面 hasContent == true → 画面真的出来了（applySurfaceContent）
//   任一条不满足就停在前一档，并如实写清楚卡在哪一步。
// ─────────────────────────────────────────────────────────────
void Host::setAndroidPhase(const QString &phase, double progress, const QString &detail)
{
    const double clamped = qBound(0.0, progress, 1.0);
    if (phase == m_androidPhase && detail == m_androidPhaseDetail
            && qFuzzyCompare(1.0 + clamped, 1.0 + m_androidBootProgress))
        return;
    m_androidPhase = phase;
    m_androidBootProgress = clamped;
    m_androidPhaseDetail = detail;
    qInfo("[Host] 安卓阶段: %s %.0f%% %s", qPrintable(phase), clamped * 100,
          qPrintable(detail));
    emit androidBootProgressChanged();

    // 90% = 应用层已就绪、只等画面。从这里开始按配置延迟做收尾：
    // Dock 撤掉进度；开了「安卓运行测试」就拉起测试应用再自动退出。
    if (clamped >= 0.9)
        scheduleAndroidBootSettle();
}

void Host::scheduleAndroidBootSettle()
{
    if (m_androidSettleScheduled || m_androidSettleDone)
        return;
    m_androidSettleScheduled = true;

    bool ok = false;
    int delay = getString(QStringLiteral("androidRunTestDelay"), QStringLiteral("5"))
                    .toInt(&ok);
    if (!ok)
        delay = 5;
    delay = qBound(0, delay, 60);
    qInfo("[Host] 安卓加载已到 90%%，%d 秒后收尾（运行测试=%s）",
          delay, qPrintable(getString(QStringLiteral("androidRunTest"), QStringLiteral("0"))));
    m_androidSettleTimer.start(delay * 1000);
}

void Host::onAndroidBootSettled()
{
    m_androidSettleScheduled = false;
    m_androidSettleDone = true;

    // 1) 无论测试开不开，Dock 都不再显示启动进度（否则会永远停在 90%）
    if (!m_androidBootPromptMuted) {
        m_androidBootPromptMuted = true;
        emit androidBootPromptMutedChanged();
    }

    // 2) 运行测试：启动「安卓设置」验证应用能真跑起来，几秒后自动退出
    if (getString(QStringLiteral("androidRunTest"), QStringLiteral("0")) != QLatin1String("1"))
        return;
    if (!m_androidForegroundPkg.isEmpty())
        return;             // 用户已经在用某个安卓应用，不打扰

    const QString testPkg = QStringLiteral("com.android.settings");
    qInfo("[Host] 安卓运行测试：启动 %s", qPrintable(testPkg));
    waydroidLaunch(testPkg);
    QTimer::singleShot(6000, this, [this, testPkg]() {
        if (m_androidForegroundPkg != testPkg)
            return;         // 期间用户切走了，别再动
        m_androidForegroundPkg.clear();
        m_androidIdleTimer.stop();
        qInfo("[Host] 安卓运行测试：自动退出 %s", qPrintable(testPkg));
        forceStopAndroidApp(testPkg);
    });
}

void Host::resetAndroidBootSettle()
{
    m_androidSettleTimer.stop();
    m_androidSettleScheduled = false;
    m_androidSettleDone = false;
    if (m_androidBootPromptMuted) {
        m_androidBootPromptMuted = false;
        emit androidBootPromptMutedChanged();
    }
}

// ─────────────────────────────────────────────────────────────
// 系统安装（首次开机把只读系统层落盘）
//
// 与安装脚本之间只有一种协议，逐行打印在 stdout：
//     PHASE <阶段键> <百分比 0~100> <给人看的说明>
//     ERR <错误原因>            （脚本随后以非 0 退出）
// 本类只做三件事：拉起脚本、把这几行翻译成 Q_PROPERTY、装完退出让 systemd 重启。
// ─────────────────────────────────────────────────────────────
namespace {
QString systemInstallMarker()
{
    const QByteArray env = qgetenv("ZC_INSTALL_MARKER");
    return env.isEmpty() ? QStringLiteral("/var/lib/zcarplay/installed")
                         : QString::fromLocal8Bit(env);
}
} // namespace

QString Host::systemInstallScript() const
{
    // 开发/测试可以用 ZC_INSTALL_SCRIPT 指到任意脚本
    const QByteArray env = qgetenv("ZC_INSTALL_SCRIPT");
    if (!env.isEmpty()) {
        const QString path = QString::fromLocal8Bit(env);
        return QFileInfo::exists(path) ? path : QString();
    }
    // 正式镜像：安装脚本跟着系统的 qml 一起放在 /opt/zcarplay/system/install
    const QString dir = QCoreApplication::applicationDirPath();
    const QStringList candidates{
        dir + QStringLiteral("/../install/install-system.sh"),
        dir + QStringLiteral("/install/install-system.sh"),
    };
    for (const QString &path : candidates) {
        const QFileInfo info(path);
        if (info.isFile())
            return info.absoluteFilePath();
    }
    return QString();
}

bool Host::systemInstallNeeded() const
{
    if (systemInstallScript().isEmpty())
        return false;                  // 从源码直接跑：不进安装流程
    return !QFileInfo::exists(systemInstallMarker());
}

void Host::startSystemInstall()
{
    if (m_systemInstalling || m_systemInstalled)
        return;

    const QString script = systemInstallScript();
    if (script.isEmpty()) {
        m_systemInstalled = true;
        emit systemInstallChanged();
        return;
    }

    m_systemInstalling = true;
    m_systemInstallError.clear();
    m_systemInstallPercent = 0.0;
    m_systemInstallStartedMs = QDateTime::currentMSecsSinceEpoch();
    setSystemInstallProgress(0.0, QStringLiteral("precheck"),
                             QStringLiteral("正在准备安装环境"));

    m_sysInstallProc = new QProcess(this);
    m_sysInstallProc->setProcessChannelMode(QProcess::MergedChannels);
    m_sysInstallProc->setWorkingDirectory(QFileInfo(script).absolutePath());
    connect(m_sysInstallProc, &QProcess::readyReadStandardOutput,
            this, &Host::onSystemInstallOutput);
    connect(m_sysInstallProc, &QProcess::finished,
            this, &Host::onSystemInstallFinished);
    connect(m_sysInstallProc, &QProcess::errorOccurred, this,
            [this](QProcess::ProcessError error) {
                if (error != QProcess::FailedToStart)
                    return;            // 失败细节走 finished 那一支
                m_systemInstalling = false;
                m_systemInstallError = QStringLiteral("无法启动安装程序");
                emit systemInstallChanged();
            });
    m_sysInstallProc->start(QStringLiteral("bash"), {script});
    qInfo("[Host] 开始系统安装：%s", qPrintable(script));
}

void Host::onSystemInstallOutput()
{
    if (!m_sysInstallProc)
        return;
    m_sysInstallBuffer += m_sysInstallProc->readAllStandardOutput();

    int newline = -1;
    while ((newline = m_sysInstallBuffer.indexOf('\n')) >= 0) {
        const QString line = QString::fromUtf8(m_sysInstallBuffer.left(newline)).trimmed();
        m_sysInstallBuffer.remove(0, newline + 1);
        if (line.isEmpty())
            continue;

        if (line.startsWith(QLatin1String("PHASE "))) {
            // PHASE <键> <百分比> <说明>
            const QString rest = line.mid(6);
            const int firstSpace = rest.indexOf(QLatin1Char(' '));
            if (firstSpace <= 0)
                continue;
            const QString phase = rest.left(firstSpace);
            const QString tail = rest.mid(firstSpace + 1);
            const int secondSpace = tail.indexOf(QLatin1Char(' '));
            const int percent = (secondSpace < 0 ? tail : tail.left(secondSpace)).toInt();
            const QString detail = secondSpace < 0 ? QString() : tail.mid(secondSpace + 1);
            setSystemInstallProgress(percent / 100.0, phase, detail);
        } else if (line.startsWith(QLatin1String("ERR "))) {
            m_systemInstallError = line.mid(4);
            emit systemInstallChanged();
        } else {
            qInfo("[install] %s", qPrintable(line));
        }
    }
}

void Host::setSystemInstallProgress(double percent, const QString &phase,
                                    const QString &detail)
{
    // 进度只许前进：脚本按阶段上报，界面上的数字不能往回跳
    const double clamped = qBound(0.0, percent, 1.0);
    if (clamped > m_systemInstallPercent)
        m_systemInstallPercent = clamped;
    m_systemInstallPhase = phase;
    if (!detail.isEmpty())
        m_systemInstallDetail = detail;
    qInfo("[install] %s %.0f%% %s", qPrintable(phase), m_systemInstallPercent * 100,
          qPrintable(m_systemInstallDetail));
    emit systemInstallChanged();
}

void Host::onSystemInstallFinished(int exitCode, QProcess::ExitStatus status)
{
    onSystemInstallOutput();           // 收掉最后没有换行的那一行

    if (m_sysInstallProc) {
        m_sysInstallProc->deleteLater();
        m_sysInstallProc = nullptr;
    }

    if (status != QProcess::NormalExit || exitCode != 0) {
        m_systemInstalling = false;
        if (m_systemInstallError.isEmpty())
            m_systemInstallError = QStringLiteral("安装程序异常退出（%1）").arg(exitCode);
        emit systemInstallChanged();
        qWarning("[Host] 系统安装失败：%s", qPrintable(m_systemInstallError));
        return;
    }

    m_systemInstallError.clear();
    setSystemInstallProgress(1.0, QStringLiteral("done"), QStringLiteral("安装完成"));

    // 装得快时补到 3 秒，装得慢（真镜像解压）时也至少留 1.5 秒，
    // 让「100% · 安装完成」这一步被看见，而不是一闪就进桌面。
    const qint64 elapsed = QDateTime::currentMSecsSinceEpoch() - m_systemInstallStartedMs;
    const qint64 remain = 3000 - elapsed;
    const qint64 hold = remain > 1500 ? remain : 1500;
    QTimer::singleShot(int(hold), this, []() {
        qInfo("[Host] 系统安装完成，重启桌面进程进入系统");
        QCoreApplication::quit();
    });
}

// ═══════════════════════════════════════════════════════════════
// 系统更新（保留用户数据的增量更新）
// ═══════════════════════════════════════════════════════════════

QString Host::systemUpdateScript() const
{
    const QByteArray env = qgetenv("ZC_UPDATE_SCRIPT");
    if (!env.isEmpty()) {
        const QString path = QString::fromLocal8Bit(env);
        return QFileInfo::exists(path) ? path : QString();
    }
    const QString dir = QCoreApplication::applicationDirPath();
    const QStringList candidates{
        // 安装布局：/opt/zcarplay/build → /opt/zcarplay/system/install
        dir + QStringLiteral("/../system/install/update-system.sh"),
        // 源码树内直接跑 build/ 时
        dir + QStringLiteral("/../install/update-system.sh"),
        dir + QStringLiteral("/install/update-system.sh"),
    };
    for (const QString &path : candidates) {
        if (QFileInfo::exists(path))
            return QFileInfo(path).absoluteFilePath();
    }
    return QString();
}

// 扫描 U 盘 Carplay_App 与本地更新目录里的 *.zcupd
QVariantList Host::scanSystemUpdates()
{
    QVariantList out;
    QStringList roots;
    const QVariantList dirs = carplayDirs();
    for (const QVariant &entry : dirs)
        roots << entry.toString();
    roots << QStringLiteral("/var/lib/zcarplay/updates");

    QStringList seen;
    for (const QString &root : roots) {
        QDir dir(root);
        if (!dir.exists())
            continue;
        const QFileInfoList files = dir.entryInfoList(
            QStringList{QStringLiteral("*.zcupd"), QStringLiteral("*.zcup")},
            QDir::Files | QDir::Readable, QDir::Name);
        for (const QFileInfo &info : files) {
            const QString path = info.absoluteFilePath();
            if (seen.contains(path))
                continue;
            seen << path;
            QVariantMap item;
            item.insert(QStringLiteral("name"), info.fileName());
            item.insert(QStringLiteral("path"), path);
            item.insert(QStringLiteral("sizeBytes"), info.size());
            item.insert(QStringLiteral("sizeText"), formatSize(info.size()));
            out.append(item);
        }
    }
    return out;
}

void Host::clearSystemUpdate()
{
    if (m_systemUpdateChecking || m_systemUpdating)
        return;
    m_systemUpdateError.clear();
    m_systemUpdateCandidate.clear();
    m_systemUpdatePath.clear();
    m_systemUpdatePercent = 0.0;
    m_systemUpdatePhase = QStringLiteral("idle");
    m_systemUpdateDetail.clear();
    emit systemUpdateChanged();
}

void Host::checkSystemUpdate(const QString &path)
{
    if (m_systemUpdating || m_systemUpdateChecking)
        return;

    m_systemUpdateError.clear();
    m_systemUpdateCandidate.clear();
    m_systemUpdatePercent = 0.0;
    m_systemUpdatePhase = QStringLiteral("checking");
    m_systemUpdateDetail = QStringLiteral("正在读取更新包…");
    m_systemUpdatePath = path;

    const QString script = systemUpdateScript();
    if (script.isEmpty()) {
        m_systemUpdateError = QStringLiteral("找不到系统更新程序（update-system.sh）");
    } else if (path.trimmed().isEmpty()) {
        m_systemUpdateError = QStringLiteral("没有选择更新包");
    }
    if (!m_systemUpdateError.isEmpty()) {
        m_systemUpdateCandidate.insert(QStringLiteral("ok"), false);
        m_systemUpdateCandidate.insert(QStringLiteral("path"), path);
        m_systemUpdateCandidate.insert(QStringLiteral("error"), m_systemUpdateError);
        m_systemUpdatePhase = QStringLiteral("error");
        m_systemUpdateDetail = m_systemUpdateError;
        emit systemUpdateChanged();
        return;
    }

    m_systemUpdateChecking = true;
    m_updateCheckBuffer.clear();
    emit systemUpdateChanged();

    m_updateCheckProc = new QProcess(this);
    m_updateCheckProc->setProgram(QStringLiteral("bash"));
    m_updateCheckProc->setArguments({script, QStringLiteral("--check"), path});
    m_updateCheckProc->setWorkingDirectory(QFileInfo(script).absolutePath());
    m_updateCheckProc->setProcessChannelMode(QProcess::MergedChannels);
    connect(m_updateCheckProc, &QProcess::readyRead, this, &Host::onUpdateCheckOutput);
    connect(m_updateCheckProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &Host::onUpdateCheckFinished);
    connect(m_updateCheckProc, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        if (m_updateCheckProc) {
            m_updateCheckProc->deleteLater();
            m_updateCheckProc = nullptr;
        }
        m_systemUpdateChecking = false;
        m_systemUpdateError = QStringLiteral("无法启动系统更新程序");
        m_systemUpdateCandidate.insert(QStringLiteral("ok"), false);
        m_systemUpdateCandidate.insert(QStringLiteral("path"), m_systemUpdatePath);
        m_systemUpdateCandidate.insert(QStringLiteral("error"), m_systemUpdateError);
        m_systemUpdatePhase = QStringLiteral("error");
        m_systemUpdateDetail = m_systemUpdateError;
        emit systemUpdateChanged();
    });
    m_updateCheckProc->start();
    qInfo("[Host] 检查系统更新包：%s", qPrintable(path));
}

void Host::onUpdateCheckOutput()
{
    if (!m_updateCheckProc)
        return;
    m_updateCheckBuffer.append(m_updateCheckProc->readAll());

    while (true) {
        const int nl = m_updateCheckBuffer.indexOf('\n');
        if (nl < 0)
            break;
        const QByteArray raw = m_updateCheckBuffer.left(nl);
        m_updateCheckBuffer.remove(0, nl + 1);
        const QByteArray line = raw.trimmed();
        if (line.isEmpty())
            continue;

        if (line.startsWith("META ")) {
            const QByteArray payload = line.mid(5);
            const int sp = payload.indexOf(' ');
            const QString key = QString::fromUtf8(sp < 0 ? payload : payload.left(sp));
            const QString value = QString::fromUtf8(sp < 0 ? QByteArray() : payload.mid(sp + 1));
            if (key == QLatin1String("version"))
                m_systemUpdateCandidate.insert(QStringLiteral("version"), value);
            else if (key == QLatin1String("arch"))
                m_systemUpdateCandidate.insert(QStringLiteral("arch"), value);
            else if (key == QLatin1String("product"))
                m_systemUpdateCandidate.insert(QStringLiteral("product"), value);
            else if (key == QLatin1String("builtAt"))
                m_systemUpdateCandidate.insert(QStringLiteral("builtAt"), value);
            else if (key == QLatin1String("notes"))
                m_systemUpdateCandidate.insert(QStringLiteral("notes"), value);
            else if (key == QLatin1String("payloadBytes"))
                m_systemUpdateCandidate.insert(QStringLiteral("payloadBytes"), value.toLongLong());
            else if (key == QLatin1String("sizeBytes"))
                m_systemUpdateCandidate.insert(QStringLiteral("sizeBytes"), value.toLongLong());
            else if (key == QLatin1String("compatible"))
                m_systemUpdateCandidate.insert(QStringLiteral("compatible"), value == QLatin1String("1"));
            else if (key == QLatin1String("currentVersion"))
                m_systemUpdateCandidate.insert(QStringLiteral("currentVersion"), value);
        } else if (line.startsWith("ERR ")) {
            m_systemUpdateError = QString::fromUtf8(line.mid(4));
        } else {
            qInfo("[Host] 更新检查：%s", line.constData());
        }
    }
}

void Host::onUpdateCheckFinished(int exitCode, QProcess::ExitStatus status)
{
    onUpdateCheckOutput();     // 收掉最后没有换行的那一行

    if (m_updateCheckProc) {
        m_updateCheckProc->deleteLater();
        m_updateCheckProc = nullptr;
    }
    m_systemUpdateChecking = false;

    if (status != QProcess::NormalExit || exitCode != 0) {
        if (m_systemUpdateError.isEmpty())
            m_systemUpdateError = QStringLiteral("更新包检查失败");
        m_systemUpdateCandidate.insert(QStringLiteral("ok"), false);
        m_systemUpdateCandidate.insert(QStringLiteral("path"), m_systemUpdatePath);
        m_systemUpdateCandidate.insert(QStringLiteral("error"), m_systemUpdateError);
        m_systemUpdatePhase = QStringLiteral("error");
        m_systemUpdateDetail = m_systemUpdateError;
        emit systemUpdateChanged();
        qWarning("[Host] 系统更新包检查失败：%s", qPrintable(m_systemUpdateError));
        return;
    }

    const qint64 bytes = m_systemUpdateCandidate.value(QStringLiteral("sizeBytes")).toLongLong();
    const QString candidateVersion = m_systemUpdateCandidate.value(QStringLiteral("version")).toString();
    m_systemUpdateCandidate.insert(QStringLiteral("ok"), true);
    m_systemUpdateCandidate.insert(QStringLiteral("path"), m_systemUpdatePath);
    m_systemUpdateCandidate.insert(QStringLiteral("name"), QFileInfo(m_systemUpdatePath).fileName());
    m_systemUpdateCandidate.insert(QStringLiteral("sizeText"), formatSize(bytes));
    m_systemUpdateCandidate.insert(QStringLiteral("currentVersion"), version());
    m_systemUpdateCandidate.insert(QStringLiteral("newer"), versionIsNewer(candidateVersion, version()));
    m_systemUpdatePhase = QStringLiteral("ready");
    m_systemUpdateDetail = QStringLiteral("更新包可用：%1").arg(candidateVersion);
    emit systemUpdateChanged();
    qInfo("[Host] 更新包检查通过：版本 %s / %s", qPrintable(candidateVersion),
          qPrintable(m_systemUpdateCandidate.value(QStringLiteral("arch")).toString()));
}

void Host::applySystemUpdate(const QString &path)
{
    if (m_systemUpdating || m_systemUpdateChecking)
        return;

    m_systemUpdateError.clear();
    m_systemUpdatePercent = 0.0;
    m_systemUpdatePhase = QStringLiteral("precheck");
    m_systemUpdateDetail = QStringLiteral("准备安装更新…");
    m_systemUpdatePath = path;

    const QString script = systemUpdateScript();
    if (script.isEmpty())
        m_systemUpdateError = QStringLiteral("找不到系统更新程序（update-system.sh）");
    else if (path.trimmed().isEmpty())
        m_systemUpdateError = QStringLiteral("没有选择更新包");
    if (!m_systemUpdateError.isEmpty()) {
        m_systemUpdatePhase = QStringLiteral("error");
        m_systemUpdateDetail = m_systemUpdateError;
        emit systemUpdateChanged();
        return;
    }

    m_systemUpdating = true;
    m_updateBuffer.clear();
    emit systemUpdateChanged();

    m_updateProc = new QProcess(this);
    m_updateProc->setProgram(QStringLiteral("bash"));
    m_updateProc->setArguments({script, path});
    m_updateProc->setWorkingDirectory(QFileInfo(script).absolutePath());
    m_updateProc->setProcessChannelMode(QProcess::MergedChannels);
    connect(m_updateProc, &QProcess::readyRead, this, &Host::onUpdateOutput);
    connect(m_updateProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &Host::onUpdateFinished);
    connect(m_updateProc, &QProcess::errorOccurred, this, [this](QProcess::ProcessError error) {
        if (error != QProcess::FailedToStart)
            return;
        if (m_updateProc) {
            m_updateProc->deleteLater();
            m_updateProc = nullptr;
        }
        m_systemUpdating = false;
        m_systemUpdateError = QStringLiteral("无法启动系统更新程序");
        m_systemUpdatePhase = QStringLiteral("error");
        m_systemUpdateDetail = m_systemUpdateError;
        emit systemUpdateChanged();
    });
    m_updateProc->start();
    qInfo("[Host] 开始安装系统更新：%s", qPrintable(path));
}

void Host::onUpdateOutput()
{
    if (!m_updateProc)
        return;
    m_updateBuffer.append(m_updateProc->readAll());

    while (true) {
        const int nl = m_updateBuffer.indexOf('\n');
        if (nl < 0)
            break;
        const QByteArray raw = m_updateBuffer.left(nl);
        m_updateBuffer.remove(0, nl + 1);
        const QByteArray line = raw.trimmed();
        if (line.isEmpty())
            continue;

        if (line.startsWith("PHASE ")) {
            const QList<QByteArray> parts = line.mid(6).split(' ');
            if (parts.size() >= 2) {
                m_systemUpdatePhase = QString::fromUtf8(parts.at(0));
                m_systemUpdatePercent = qBound(0.0, parts.at(1).toDouble() / 100.0, 1.0);
                if (parts.size() >= 3) {
                    QByteArray detail = parts.at(2);
                    for (int i = 3; i < parts.size(); ++i)
                        detail += ' ' + parts.at(i);
                    m_systemUpdateDetail = QString::fromUtf8(detail);
                }
            }
        } else if (line.startsWith("ERR ")) {
            m_systemUpdateError = QString::fromUtf8(line.mid(4));
        } else {
            qInfo("[Host] 系统更新：%s", line.constData());
        }
    }
    emit systemUpdateChanged();
}

void Host::onUpdateFinished(int exitCode, QProcess::ExitStatus status)
{
    onUpdateOutput();          // 收掉最后没有换行的那一行

    if (m_updateProc) {
        m_updateProc->deleteLater();
        m_updateProc = nullptr;
    }

    if (status != QProcess::NormalExit || exitCode != 0) {
        m_systemUpdating = false;
        if (m_systemUpdateError.isEmpty())
            m_systemUpdateError = QStringLiteral("更新程序异常退出（%1）").arg(exitCode);
        m_systemUpdatePhase = QStringLiteral("error");
        m_systemUpdateDetail = m_systemUpdateError;
        emit systemUpdateChanged();
        qWarning("[Host] 系统更新失败：%s", qPrintable(m_systemUpdateError));
        return;
    }

    m_systemUpdateError.clear();
    m_systemUpdatePercent = 1.0;
    m_systemUpdatePhase = QStringLiteral("done");
    m_systemUpdateDetail = QStringLiteral("更新完成，正在重启桌面…");
    emit systemUpdateChanged();

    QTimer::singleShot(2000, this, []() {
        qInfo("[Host] 系统更新完成，重启桌面进程");
        QCoreApplication::quit();
    });
}

// 唯一的就绪判定入口：改任何一个条件都重新算一遍
void Host::refreshAndroidPhase()
{
    if (m_waydroidState == QLatin1String("unsupported")
            || m_waydroidState == QLatin1String("notinstalled")) {
        setAndroidPhase(m_waydroidState, 0.0);
        return;
    }
    if (m_waydroidState != QLatin1String("running")) {
        setAndroidPhase(m_sessionOwned ? QStringLiteral("starting") : QStringLiteral("idle"),
                        m_sessionOwned ? 0.05 : 0.0);
        return;
    }

    // 3) 画面真的出来了 → 才叫就绪，才允许说"应用能跑"
    if (!m_surfacesWithContent.isEmpty()) {
        setAndroidPhase(QStringLiteral("running"), 1.0);
        return;
    }

    // 2) pm 应答了，但画面还没到桌面 —— 这时**不算就绪**
    if (m_pmAnswered) {
        const qint64 waited = m_pmAnsweredMs > 0
                ? QDateTime::currentMSecsSinceEpoch() - m_pmAnsweredMs : 0;
        setAndroidPhase(QStringLiteral("display"), 0.9,
                        waited > 30000
                        ? QStringLiteral("安卓界面已就绪，但画面还没送到桌面（合成器无法合成它的缓冲？）")
                        : QStringLiteral("等待安卓画面…"));
        return;
    }

    // 1) 开机完成，等服务应答
    if (m_bootCompleted) {
        setAndroidPhase(QStringLiteral("ready"), 0.85,
                        QStringLiteral("系统服务已起，等待应用层…"));
        return;
    }

    // 0) 开机中：时间只用于平滑爬升，封顶 0.75，绝不谎报完成
    if (m_bootStartedMs > 0) {
        const qint64 elapsed = QDateTime::currentMSecsSinceEpoch() - m_bootStartedMs;
        const double ramp = qMin(1.0, double(elapsed) / 60000.0);   // 60 秒爬满
        setAndroidPhase(QStringLiteral("booting"), 0.12 + 0.63 * ramp);
    } else {
        setAndroidPhase(QStringLiteral("booting"), 0.12);
    }
}

// 合成器里的表面"有没有真的画出东西" → 安卓能不能显示应用的硬证据
void Host::notifySurfaceContent(const QString &appId, bool hasContent)
{
    const QString key = appId.isEmpty() ? QStringLiteral("<无 appId>") : appId;
    if (hasContent) {
        if (!m_surfacesWithContent.contains(key))
            qInfo("[Host] 客户端表面出现画面: %s", qPrintable(key));
        m_surfacesWithContent.insert(key);
    } else {
        if (m_surfacesWithContent.contains(key))
            qInfo("[Host] 客户端表面画面消失: %s", qPrintable(key));
        m_surfacesWithContent.remove(key);
    }
    refreshAndroidPhase();
}

// ─────────────────────────────────────────────────────────────
// 安卓 ⇄ Linux 网络互通
//
// 宿主机侧 Waydroid 会建 waydroid0 网桥并做 NAT（waydroid-net.sh），但安卓
// 容器里的默认路由 / 策略规则不一定会齐：
//   · 没有 `default via 192.168.240.1` → 安卓只能访问同网段，出不了公网；
//   · 没有主表回退规则 → 未打网络标记的进程（shell、部分系统服务）直接
//     报 "Network is unreachable"，Linux 侧也连不进来。
// 安卓启动完成后补上这两条，Linux 与安卓即可双向互通：
//   Linux → 安卓 192.168.240.112，安卓 → Linux 192.168.240.1。
// ─────────────────────────────────────────────────────────────
QString Host::androidGateway() const
{
    const QNetworkInterface nic =
        QNetworkInterface::interfaceFromName(QStringLiteral("waydroid0"));
    for (const QNetworkAddressEntry &entry : nic.addressEntries()) {
        if (entry.ip().protocol() == QAbstractSocket::IPv4Protocol)
            return entry.ip().toString();
    }
    return QStringLiteral("192.168.240.1");
}

void Host::ensureAndroidNetwork()
{
    if (m_androidNetworkTuned || m_netFixProc)
        return;
    if (m_waydroidState != QLatin1String("running"))
        return;
    if (!m_bootCompleted && !m_pmAnswered)
        return;                     // 安卓还没起来，ip 命令跑不了
    if (containerFrozen())
        return;                     // 冻结状态下命令会石沉大海，等解冻

    const QString binary = waydroidBinary();
    if (binary.isEmpty())
        return;

    m_androidNetworkTuned = true;

    // 用独立的数字路由表（31500），不依赖 netd 给网卡起的表名：
    //   · 规则优先级 31500 低于安卓给带 fwmark 流量准备的 29998/31000，
    //     高于末尾 32000 的 unreachable —— 安卓自己的表能解析时优先走它，
    //     解析不了（WSL2 这类内核常见）就落到这里，不会直接 unreachable；
    //   · 数字表名不依赖 /etc/iproute2/rt_tables，toybox/iproute2 都能识别。
    const QString script =
        QStringLiteral("ip rule show | grep -q 'lookup 31500' || "
                       "ip rule add pref 31500 lookup 31500; ")
        + QStringLiteral("ip route replace default via %1 dev eth0 table 31500")
              .arg(androidGateway());

    QString program = binary;
    QStringList args = {QStringLiteral("shell"), QStringLiteral("--"),
                        QStringLiteral("sh"), QStringLiteral("-c"), script};
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty()) {
            m_androidNetworkTuned = false;
            return;
        }
        args = QStringList{QStringLiteral("-n"), QStringLiteral("env"),
                           QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                           QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                           binary} + args;
        program = sudo;
    }

    QProcess *proc = new QProcess(this);
    m_netFixProc = proc;
    proc->setProcessEnvironment(waydroidEnv());
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc](int code, QProcess::ExitStatus status) {
                if (m_netFixProc == proc)
                    m_netFixProc = nullptr;
                const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput()).trimmed();
                proc->deleteLater();
                if (status == QProcess::NormalExit && code == 0) {
                    qInfo("[Host] 安卓网络已打通（默认路由 → %s）", qPrintable(androidGateway()));
                } else {
                    m_androidNetworkTuned = false;      // 下次轮询再试
                    qWarning("[Host] 安卓网络配置失败: %s", qPrintable(out));
                }
            });
    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        if (m_netFixProc == proc)
            m_netFixProc = nullptr;
        m_androidNetworkTuned = false;
        proc->deleteLater();
    });
    proc->start(program, args);
}

void Host::pollAndroidBoot()
{
    if (m_waydroidState != QLatin1String("running"))
        return;                                         // 交给 applyWaydroidState 维护

    refreshAndroidPhase();                              // 进度按当前条件重算
    ensureAndroidNetwork();                             // 起来后补默认路由（只做一次）
    if (m_bootCompleted || m_pmAnswered || m_bootProc)
        return;                                         // 不用再查开机标志了

    QString program = waydroidBinary();
    QStringList args = {QStringLiteral("shell"), QStringLiteral("--"),
                        QStringLiteral("getprop"), QStringLiteral("sys.boot_completed")};
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return;
        args = QStringList{QStringLiteral("-n"), QStringLiteral("env"),
                           QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                           QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                           program} + args;
        program = sudo;
    }

    QProcess *proc = new QProcess(this);
    m_bootProc = proc;
    proc->setProcessEnvironment(waydroidEnv());
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc](int, QProcess::ExitStatus) {
                if (m_bootProc == proc)
                    m_bootProc = nullptr;
                const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput()).trimmed();
                proc->deleteLater();
                if (out == QLatin1String("1") && !m_bootCompleted) {
                    m_bootCompleted = true;
                    qInfo("[Host] 安卓开机完成（sys.boot_completed=1）");
                    refreshAndroidPhase();
                }
            });
    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        if (m_bootProc == proc)
            m_bootProc = nullptr;
        proc->deleteLater();
    });
    proc->start(program, args);
}


void Host::waydroidStartSession()
{
    const QString binary = waydroidBinary();
    if (binary.isEmpty())
        return;

    // 会话本来就是本次桌面亲手拉起来的：只要确保容器没被冻住就行。
    // 千万别顺手重启 —— 那等于让安卓重新开机，要等一分钟。
    if (m_sessionOwned) {
        unfreezeContainer();
        refreshWaydroidState();
        return;
    }
    if (m_sessionProc)
        return;                                     // 正在重建，别重复拉

    // 关键：WAYLAND_DISPLAY 必须真的传进去，安卓才会把画面连到我们的合成器。
    // 这里不能用 setProcessEnvironment + startDetached —— 实测那条路径会把环境
    // 变量丢掉（会话拿到的是 WSLg 的 wayland-0），于是 Waydroid 的 HWComposer
    // 跑去连 WSLg 的 weston、当场 abort，连带 SurfaceFlinger / system_server
    // 一起崩，安卓就卡在开机循环里。改用 /usr/bin/env 把变量当参数传，稳。
    const auto beginSession = [this, binary]() {
        const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
        if (envBin.isEmpty())
            return;
        m_bootStartedMs = QDateTime::currentMSecsSinceEpoch();
        m_bootCompleted = false;
        m_pmAnswered = false;
        m_pmAnsweredMs = 0;
        m_surfacesWithContent.clear();          // 新会话，画面重新算
        m_androidTuned = false;                 // 新会话要重新调一次息屏策略
        m_androidNetworkTuned = false;          // 新会话要重新补一次网络路由
        QProcess::startDetached(envBin,
                                {QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                                 QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                                 binary, QStringLiteral("session"), QStringLiteral("start")});
        m_sessionOwned = true;
        qInfo("[Host] 已拉起安卓会话（WAYLAND_DISPLAY=%s）", qPrintable(m_waylandSocket));
        setAndroidPhase(QStringLiteral("starting"), 0.05);
        refreshWaydroidState();
    };

    // 只有"明确读到 stopped"才走快路径（省掉一次 session stop）。
    // 状态还是 unknown 时（异步探测还没回来）必须走重建路径 ——
    // 否则会把上一轮遗留、且连不上本合成器的会话当成好的，安卓窗口永远不出现。
    if (m_waydroidState == QLatin1String("stopped")) {
        beginSession();
        return;
    }

    // 否则重建。上一次桌面退出时，waydroid 会话进程还活着，但它连的是那个已经
    // 消失的旧合成器 socket：应用列表照样能扫出来（走 binder，跟画面无关），
    // 窗口却永远不再出现 —— 就是"图标在、点了没反应"。
    // 这里 stop 改成异步：之前 waitForFinished(20000) 会把界面冻住 20 秒。
    QProcess *stop = new QProcess(this);
    m_sessionProc = stop;
    stop->setProcessEnvironment(waydroidEnv());
    stop->setProcessChannelMode(QProcess::MergedChannels);
    const auto done = [this, stop]() {
        if (m_sessionProc == stop)
            m_sessionProc = nullptr;
        stop->deleteLater();
    };
    connect(stop, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [done, beginSession](int, QProcess::ExitStatus) {
                done();
                qInfo("[Host] 已清理上一轮遗留的安卓会话");
                beginSession();
            });
    connect(stop, &QProcess::errorOccurred, this,
            [this, done, beginSession](QProcess::ProcessError) {
                done();
                beginSession();
            });

    qInfo("[Host] 发现遗留安卓会话，正在重建…");
    setAndroidPhase(QStringLiteral("starting"), 0.02);
    stop->start(binary, {QStringLiteral("session"), QStringLiteral("stop")});
}

void Host::waydroidStopSession()
{
    const QString binary = waydroidBinary();
    if (binary.isEmpty())
        return;
    m_sessionOwned = false;
    m_androidTuned = false;
    m_bootCompleted = false;
    m_pmAnswered = false;
    m_bootStartedMs = 0;
    // 会话都要停了：取消后台倒计时，别再把"拉起下一个"派进已停止的容器
    m_androidIdleTimer.stop();
    m_androidForegroundPkg.clear();
    m_androidPendingPkg.clear();
    resetAndroidBootSettle();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (envBin.isEmpty())
        return;
    QProcess::startDetached(envBin,
                            {QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                             QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                             binary, QStringLiteral("session"), QStringLiteral("stop")});
    setAndroidPhase(QStringLiteral("idle"), 0.0);
    refreshWaydroidState();
}

// 调试用：同步枚举（会阻塞调用线程，QML 里不要用）
QVariantList Host::waydroidAppsBlocking()
{
    const QString out = waydroidShellOutput({QStringLiteral("pm"), QStringLiteral("list"),
                                             QStringLiteral("packages"), QStringLiteral("-3")},
                                            30000);
    QVariantList list;
    const QStringList lines = out.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    for (const QString &line : lines) {
        const QString trimmed = line.trimmed();
        if (!trimmed.startsWith(QStringLiteral("package:")))
            continue;
        const QString package = trimmed.mid(8).trimmed();
        if (package.isEmpty())
            continue;
        QVariantMap app;
        app.insert(QStringLiteral("id"), QStringLiteral("apk:") + package);
        app.insert(QStringLiteral("name"), prettifyPackage(package));
        app.insert(QStringLiteral("kind"), QStringLiteral("apk"));
        app.insert(QStringLiteral("exec"), QString());
        app.insert(QStringLiteral("package"), package);
        list.append(app);
    }
    return list;
}

// 触发一次后台扫描：全程用信号回调，不用 waitForFinished，
// 所以 UI 线程一次都不会被卡住。
void Host::kickAndroidScan()
{
    if (m_scanProc)
        return;                                    // 上一轮还没结束

    // 定期兜底刷新：直接装在安卓里的应用也要能被发现。
    // 异步扫描代价很低（约 1 秒，且不占 UI 线程），30 秒一次完全可接受。
    if (++m_androidScanTicks % 8 == 0)
        m_androidAppsDirty = true;

    if (m_waydroidState == QLatin1String("unsupported")
            || m_waydroidState == QLatin1String("notinstalled"))
        return;
    if (!m_androidAppsDirty && !m_androidAppsCache.isEmpty())
        return;                                    // 没变化就别扫

    const QString binary = waydroidBinary();
    if (binary.isEmpty())
        return;

    QString program = binary;
    QStringList args = {QStringLiteral("shell"), QStringLiteral("--"),
                        QStringLiteral("pm"), QStringLiteral("list"),
                        QStringLiteral("packages"), QStringLiteral("-3")};
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return;
        args = QStringList{QStringLiteral("-n"), QStringLiteral("env"),
                           QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                           QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                           binary} + args;
        program = sudo;
    }

    m_scanProc = new QProcess(this);
    m_scanProc->setProcessEnvironment(waydroidEnv());
    m_scanProc->setProcessChannelMode(QProcess::MergedChannels);

    connect(m_scanProc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &Host::onAndroidScanFinished);
    connect(m_scanProc, &QProcess::errorOccurred, this, [this](QProcess::ProcessError) {
        if (m_scanProc) {
            m_scanProc->deleteLater();
            m_scanProc = nullptr;
        }
    });

    m_scanProc->start(program, args);
}

void Host::onAndroidScanFinished()
{
    QProcess *proc = m_scanProc;
    m_scanProc = nullptr;
    if (!proc)
        return;

    // 先把结果读干净，再安排回收（顺序反过来虽然也能跑，但读已排废的对象容易埋雷）
    const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput());
    const bool normalExit = (proc->exitStatus() == QProcess::NormalExit);
    const int exitCode = proc->exitCode();
    proc->deleteLater();

    // 关键：探测失败时**必须保留旧列表**。
    // 安卓的 package 服务冷启动要 30~60 秒才应答，失败时如果拿空列表去覆盖缓存，
    // 界面上已安装的应用就会瞬间消失 —— 这正是"时隐时现"的根因。
    if (!normalExit || exitCode != 0
            || out.contains(QStringLiteral("Can't find service"))
            || out.contains(QStringLiteral("session is stopped"))
            || out.contains(QStringLiteral("container is STOPPED"))) {
        return;
    }

    // 安卓已经能应答 pm，说明 system_server 起来了 —— 趁这时候把息屏策略调好。
    // 默认 60 秒息屏 → waydroid 会把容器冻上，用户看着导航也会被冻。只做一次。
    if (!m_androidTuned) {
        m_androidTuned = true;
        applyAndroidPowerSettings();
        qInfo("[Host] 已关闭安卓自动息屏（车机常亮）");
    }

    // pm 应答 = 安卓应用层可用。注意：这**还不等于**就绪 ——
    // 还要等安卓画面真的送到桌面（见 refreshAndroidPhase）
    if (!m_pmAnswered) {
        m_pmAnswered = true;
        m_pmAnsweredMs = QDateTime::currentMSecsSinceEpoch();
        // 带上耗时，方便量化"到底快了多少"
        const double secs = m_bootStartedMs > 0
                ? (m_pmAnsweredMs - m_bootStartedMs) / 1000.0 : -1.0;
        qInfo("[Host] 安卓应用层可应答（pm 应答），距拉起会话 %.1f 秒", secs);
    }
    refreshAndroidPhase();

    QStringList packages;
    const QStringList lines = out.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    for (const QString &line : lines) {
        const QString trimmed = line.trimmed();
        if (trimmed.startsWith(QStringLiteral("package:")))
            packages << trimmed.mid(8).trimmed();
    }

    QVariantList list;
    bool iconPending = false;
    for (const QString &package : packages) {
        if (package.isEmpty())
            continue;

        const QString name = registryValue(package, QStringLiteral("name"));
        QString iconSource = registryValue(package, QStringLiteral("iconSource"));
        if (!isValidPng(iconSource)) {
            const QString cached = iconsDir() + QLatin1Char('/') + package + QStringLiteral(".png");
            iconSource = isValidPng(cached) ? cached : QString();
        }

        // 缺图标的交给独立子进程去抽（拉 APK + aapt 很慢），绝不在 UI 线程做
        if (iconSource.isEmpty() && !m_iconRequested.contains(package)) {
            m_iconRequested.insert(package);
            QProcess::startDetached(QCoreApplication::applicationFilePath(),
                                    {QStringLiteral("--android-icon"), package});
            iconPending = true;
        }

        QVariantMap app;
        app.insert(QStringLiteral("id"), QStringLiteral("apk:") + package);
        app.insert(QStringLiteral("name"), name.isEmpty() ? prettifyPackage(package) : name);
        app.insert(QStringLiteral("kind"), QStringLiteral("apk"));
        app.insert(QStringLiteral("exec"), QString());
        app.insert(QStringLiteral("package"), package);
        app.insert(QStringLiteral("accent"), QStringLiteral("#3DDC84"));
        app.insert(QStringLiteral("icon"), QString());
        app.insert(QStringLiteral("iconSource"), iconSource);
        list.append(app);
    }

    m_androidAppsCache = list;
    m_androidAppsDirty = iconPending;      // 还有图标在生成 → 下一轮再收一次
    qInfo("[Host] 安卓第三方应用: %d 个", int(list.size()));
    emit waydroidAppsChanged();
}

// 真正把 Android 应用拉到桌面上的窗口里显示。
//
// ★★ 必须走 `waydroid app launch <包名>`，**不能**用容器内的 `am start` / `monkey`。
//    Waydroid 的 HWComposer 用 `waydroid.active_apps` 这个属性决定"要不要开窗口"
//    （它的 select_mode()：active_apps == "none" → closed_mode，会**主动把窗口关掉**）。
//    `am start` 只把 Activity 拉到前台，不会更新 active_apps，于是现象就是
//    "安卓里应用确实起来了（dumpsys 能看到 topResumedActivity），桌面却一个窗口都没有"。
//    `waydroid app launch` 会把 active_apps 一并设好，HWC 才切到 single_window_mode，
//    窗口才真正落到我们的合成器上。实测：调用后立刻出现 hasContent=true 的客户端表面。
//
// 也正因为走的是 app launch，下面这些"猜 Activity / 退回 monkey"的逻辑全都不需要了。
void Host::startAndroidApp(const QString &package)
{
    if (package.isEmpty())
        return;
    m_androidLaunchClock.start();
    qInfo("[Host] 启动安卓应用到桌面: %s", qPrintable(package));
    runWaydroidAsUser({QStringLiteral("app"), QStringLiteral("launch"), package});
}

bool Host::waydroidLaunch(const QString &package)
{
    if (waydroidBinary().isEmpty() || package.isEmpty())
        return false;

    // 安卓息屏后容器会被冻住，这时发什么都不会有反应。
    // 先把容器叫醒；没被冻的话这里是空操作，几乎不花时间。
    unfreezeContainer();

    // 重新打开（或刚点了另一个应用）：取消后台倒计时
    m_androidIdleTimer.stop();

    const QString previous = m_androidForegroundPkg;
    m_androidForegroundPkg = package;

    // 同一时间只让一个安卓应用占前台：先结束上一个，再拉起新的。
    // 否则 Android 里可能还留着旧应用的前台任务，第二个窗口会沿用旧画面 / 切不过来。
    if (!previous.isEmpty() && previous != package) {
        forceStopAndroidApp(previous, package);
        return true;
    }

    // 上一个还在清理（例如 15 秒宽限刚到又被点开）：等它结束再拉起，保证顺序
    if (m_androidStopProc) {
        m_androidPendingPkg = package;
        return true;
    }

    // ★ 同一个应用再次打开（双击图标 / 启动中途回主页又点回来）：
    //   桌面只是把窗口收起过（clientsHidden），Android 里它仍是前台任务，
    //   补一发 `app launch` 等于把 LAUNCHER intent 再次塞进正在启动的应用 ——
    //   部分应用的启动页会因此重入初始化，卡死在启动画面动不了。
    //   所以同包重开默认不再打扰；刚发过 launch（4 秒内）时连探测都省了，
    //   之后的情形先探测应用是否还持有窗口，确认已退出才重新拉起。
    if (!previous.isEmpty()) {
        if (m_androidLaunchClock.isValid() && m_androidLaunchClock.elapsed() < 4000)
            return true;
        probeAndroidAppThenLaunch(package);
        return true;
    }

    startAndroidApp(package);
    return true;
}

// 在 Android 里彻底结束一个应用（异步，不阻塞 UI）。
// thenLaunch 非空时，等 force-stop 结束后再拉起它 —— 两条 waydroid 子命令不会乱序。
void Host::forceStopAndroidApp(const QString &package, const QString &thenLaunch)
{
    if (package.isEmpty()) {
        if (!thenLaunch.isEmpty())
            startAndroidApp(thenLaunch);
        return;
    }

    const QString binary = waydroidBinary();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (binary.isEmpty() || envBin.isEmpty()) {
        if (!thenLaunch.isEmpty())
            startAndroidApp(thenLaunch);
        return;
    }

    // 与 runDetachedOrSudo 相同的包装规则：环境变量显式传，非 root 外面套 sudo -n
    QStringList full{QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                     QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                     binary,
                     QStringLiteral("shell"), QStringLiteral("--"),
                     QStringLiteral("am"), QStringLiteral("force-stop"), package};
    QString program = envBin;
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty()) {
            if (!thenLaunch.isEmpty())
                startAndroidApp(thenLaunch);
            return;
        }
        program = sudo;
        full = QStringList{QStringLiteral("-n"), envBin} + full;
    }

    QProcess *proc = new QProcess(this);
    proc->setProcessEnvironment(waydroidEnv());
    m_androidStopProc = proc;
    m_androidPendingPkg = thenLaunch;

    const auto finish = [this, proc]() {
        if (m_androidStopProc != proc)
            return;
        m_androidStopProc = nullptr;
        proc->deleteLater();
        const QString next = m_androidPendingPkg;
        m_androidPendingPkg.clear();
        if (!next.isEmpty())
            startAndroidApp(next);
    };

    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [finish](int, QProcess::ExitStatus) { finish(); });
    connect(proc, &QProcess::errorOccurred, this, [finish](QProcess::ProcessError) { finish(); });

    // 清理命令不该拖住切换：2.5 秒还没结束就强杀，照常拉起下一个
    QTimer::singleShot(2500, this, [this, proc]() {
        if (m_androidStopProc != proc)
            return;
        m_androidStopProc = nullptr;
        proc->kill();
        proc->deleteLater();
        const QString next = m_androidPendingPkg;
        m_androidPendingPkg.clear();
        if (!next.isEmpty())
            startAndroidApp(next);
    });

    qInfo("[Host] 结束安卓应用（切走 / 后台超时）: %s", qPrintable(package));
    proc->start(program, full);
}

// 同包重开的存活探测：读一次 HWC 依赖的 waydroid.active_apps，
// 属性里还挂着这个包 = 窗口还在（启动中 / 已运行），不再补发 launch；
// 读不到这个包 = 应用已自行退出（例如在安卓里按了返回退到桌面），重新正常拉起。
// 探测失败 / 超时一律按"活着"处理 —— 宁可少发一次 launch，也不能把正在
// 启动的应用再按一次启动键。
void Host::probeAndroidAppThenLaunch(const QString &package)
{
    if (waydroidBinary().isEmpty() || package.isEmpty())
        return;

    if (m_androidProbeProc) {              // 上一次探测还没回来：以最后一次点击为准
        m_androidProbePkg = package;
        return;
    }

    const QString binary = waydroidBinary();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (envBin.isEmpty())
        return;

    QStringList full{QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                     QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                     binary,
                     QStringLiteral("shell"), QStringLiteral("--"),
                     QStringLiteral("getprop"), QStringLiteral("waydroid.active_apps")};
    QString program = envBin;
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return;
        program = sudo;
        full = QStringList{QStringLiteral("-n"), envBin} + full;
    }

    QProcess *proc = new QProcess(this);
    proc->setProcessEnvironment(waydroidEnv());
    m_androidProbeProc = proc;
    m_androidProbePkg = package;

    const auto finish = [this, proc](const QString &out) {
        if (m_androidProbeProc != proc)
            return;
        m_androidProbeProc = nullptr;
        proc->deleteLater();
        const QString pkg = m_androidProbePkg;
        m_androidProbePkg.clear();
        if (pkg.isEmpty() || m_androidForegroundPkg != pkg)
            return;                        // 期间已切到别的应用，交给后续流程
        if (!out.contains(pkg)) {
            qInfo("[Host] 同包重开探测：应用已不在前台任务里，重新拉起 %s", qPrintable(pkg));
            startAndroidApp(pkg);
        }
    };

    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [this, finish, proc](int, QProcess::ExitStatus) {
                if (m_androidProbeProc == proc)
                    finish(QString::fromUtf8(proc->readAllStandardOutput()).trimmed());
            });
    connect(proc, &QProcess::errorOccurred, this, [this, finish, proc](QProcess::ProcessError) {
        if (m_androidProbeProc == proc)
            finish(QStringLiteral("?"));   // 读不到就当作还活着，不打扰
    });

    // 探测不该挡住重开：3 秒还没回来就放弃，按"活着"处理
    QTimer::singleShot(3000, this, [this, proc]() {
        if (m_androidProbeProc != proc)
            return;
        m_androidProbeProc = nullptr;
        m_androidProbePkg.clear();
        proc->kill();
        proc->deleteLater();
    });

    proc->start(program, full);
}

void Host::waydroidAppLeftForeground()
{
    if (m_androidForegroundPkg.isEmpty())
        return;
    // 15 秒宽限：期间重新打开同一应用会在 waydroidLaunch 里取消；
    // 已经在倒计时就不重置，保持"离开后台那一刻起算"的语义。
    if (!m_androidIdleTimer.isActive())
        m_androidIdleTimer.start();
}

void Host::waydroidKey(const QString &name)
{
    static const QHash<QString, int> keyCodes = {
        { QStringLiteral("back"), 4 },
        { QStringLiteral("home"), 3 },
        { QStringLiteral("recents"), 187 }
    };
    if (!keyCodes.contains(name))
        return;
    runDetachedOrSudo({QStringLiteral("shell"), QStringLiteral("--"), QStringLiteral("input"),
                       QStringLiteral("keyevent"), QString::number(keyCodes.value(name))});
}

// ─────────────────────────────────────────────────────────────
// 屏幕键盘：把按键注入合成器的默认 seat
//
// 走 seat 而不是直接写安卓 —— 无论焦点在 Linux 原生应用还是安卓窗口
// （安卓窗口本身也是一个 Wayland 客户端），按键都会送进当前获得键盘焦点的那个。
// 注意：seat 的注入是按"扫描码"走的，只对 ASCII 键有效；中文由键盘侧另走
// 本系统应用的输入框（详见 Keyboard.qml 里的说明）。
// ─────────────────────────────────────────────────────────────
void Host::setWaylandSeat(QObject *seat)
{
    m_seat = seat;
    qInfo("[Host] 屏幕键盘已绑定合成器 seat：%s", m_seat ? "OK" : "失败");

    // ★ 预热时机：必须等合成器的 Wayland socket **真的就绪**之后才拉安卓会话。
    //   在此之前（用固定延时）拉，会话连不上我们的 socket，画面永远不出现，
    //   然后还得再 stop + start 重建一次 —— 等于白付一遍安卓启动时间。
    //   seat 是在 Main.qml 里绑定的，那时 socket 已经存在，是可靠的信号。
    if (m_sessionOwned || m_sessionProc || m_androidAutostartDone)
        return;
    m_androidAutostartDone = true;
    if (!binderSupported() || waydroidBinary().isEmpty())
        return;
    if (getString(QStringLiteral("androidAutostart"), QStringLiteral("1")) == QLatin1String("0"))
        return;
    qInfo("[Host] 合成器就绪，开始拉起安卓会话");
    waydroidStartSession();
}

void Host::sendKey(int qtKey, bool pressed)
{
    if (!m_seat)
        return;
    QMetaObject::invokeMethod(m_seat, "sendKeyEvent", Q_ARG(int, qtKey), Q_ARG(bool, pressed));
}

// ─────────────────────────────────────────────────────────────
// 模拟触控：以 QPA 通道注入鼠标事件，模拟真实触控
//
// 路径与 AgentBridge::doClick 完全一致（QWindowSystemInterface +
// flushWindowSystemEvents）：事件先过合成器 QML 场景，再按常规
// Wayland 流程分发给客户端 —— 内置界面与第三方客户端都能命中。
// 滑动用 QTimer 以 ~16ms 步进推送 move（贴近 60Hz 触摸采样率），
// 位移按 OutCubic 缓动，结尾一次 release，与手指抬起的手感一致。
// ─────────────────────────────────────────────────────────────
bool Host::setEventWindow(QObject *window)
{
    m_eventWindow = qobject_cast<QWindow *>(window);
    qInfo("[Host] 模拟触控事件窗口：%s", m_eventWindow ? "已注册" : "注册失败");
    return m_eventWindow != nullptr;
}

bool Host::injectSwipe(double x1, double y1, double x2, double y2, int durationMs)
{
    if (!m_eventWindow)
        return false;
    if (m_swipeTimer.isActive())
        return false;                     // 上一次滑动还在走：丢弃新请求（防重入）
    m_swipeFrom = QPointF(x1, y1);
    m_swipeTo   = QPointF(x2, y2);
    m_swipeDuration = qBound(120, durationMs, 1200);
    m_swipeStartMs = QDateTime::currentMSecsSinceEpoch();

    injectTouch(QEvent::MouseButtonPress, m_swipeFrom);
    m_swipeTimer.start(16);
    return true;
}

bool Host::injectClick(double x, double y, int holdMs)
{
    if (!m_eventWindow)
        return false;
    if (m_swipeTimer.isActive() || m_clickPending)
        return false;                     // 注入尚未收场：丢弃新请求（防重入）

    const QPointF p(x, y);
    m_clickPending = true;
    injectTouch(QEvent::MouseButtonPress, p);
    QTimer::singleShot(qBound(20, holdMs, 400), this, [this, p]() {
        m_clickPending = false;
        if (m_eventWindow)
            injectTouch(QEvent::MouseButtonRelease, p);
    });
    return true;
}

void Host::injectTouch(QEvent::Type type, const QPointF &local)
{
    QWindow *win = m_eventWindow.data();
    if (!win)
        return;
    const ulong ts = static_cast<ulong>(QDateTime::currentMSecsSinceEpoch());
    const QPointF global = win->mapToGlobal(local.toPoint());
    switch (type) {
    case QEvent::MouseButtonPress:
        QWindowSystemInterface::handleMouseEvent(win, ts, local, global,
                                                 Qt::LeftButton, Qt::LeftButton, type);
        break;
    case QEvent::MouseMove:
        QWindowSystemInterface::handleMouseEvent(win, ts, local, global,
                                                 Qt::LeftButton, Qt::NoButton, type);
        break;
    default:                              // MouseButtonRelease
        QWindowSystemInterface::handleMouseEvent(win, ts, local, global,
                                                 Qt::NoButton, Qt::LeftButton, type);
        break;
    }
    QWindowSystemInterface::flushWindowSystemEvents();
}

void Host::swipeStep()
{
    if (!m_eventWindow) {                 // 窗口先没了：停表收场
        m_swipeTimer.stop();
        return;
    }
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    const double t = m_swipeDuration > 0
        ? double(now - m_swipeStartMs) / double(m_swipeDuration) : 1.0;
    if (t >= 1.0) {
        finishSwipe();
        return;
    }
    // OutCubic：1-(1-t)³ —— 手指起步快、末段收缓的真实手感
    const double e = 1.0 - std::pow(1.0 - t, 3.0);
    injectTouch(QEvent::MouseMove, m_swipeFrom + (m_swipeTo - m_swipeFrom) * e);
}

void Host::finishSwipe()
{
    m_swipeTimer.stop();
    injectTouch(QEvent::MouseButtonRelease, m_swipeTo);
}

// 从 APK 里读包名 / 名称 / 图标。用 aapt + unzip，不需要 Android 运行时
bool Host::extractApkMeta(const QString &apkPath, QString *package,
                            QString *label, QString *iconPath) const
{
    package->clear();
    label->clear();
    iconPath->clear();

    const QString aapt = QStandardPaths::findExecutable(QStringLiteral("aapt"));
    if (aapt.isEmpty())
        return false;

    QProcess proc;
    proc.start(aapt, {QStringLiteral("dump"), QStringLiteral("badging"), apkPath});
    if (!proc.waitForFinished(20000))
        return false;

    const QString out = QString::fromLocal8Bit(proc.readAllStandardOutput());

    const QRegularExpression packageRe(QStringLiteral("package: name='([^']+)'"));
    // 优先取中文名（很多国内应用 Name= 是英文，中文才是真名）
    const QRegularExpression labelZhRe(QStringLiteral("application-label-zh[^:]*:'([^']*)'"));
    const QRegularExpression labelRe(QStringLiteral("application-label:'([^']*)'"));
    const QRegularExpression iconRe(QStringLiteral("application-icon-([0-9]+):'([^']+)'"));

    const QRegularExpressionMatch packageMatch = packageRe.match(out);
    if (packageMatch.hasMatch())
        *package = packageMatch.captured(1);

    const QRegularExpressionMatch labelZhMatch = labelZhRe.match(out);
    const QRegularExpressionMatch labelMatch = labelRe.match(out);
    if (labelZhMatch.hasMatch())
        *label = labelZhMatch.captured(1);
    else if (labelMatch.hasMatch())
        *label = labelMatch.captured(1);

    if (package->isEmpty())
        return false;

    // 收集候选图标：只认真正的 .png。
    // 自适应图标（mipmap-anydpi-v26/ic_launcher.xml）解出来是 XML，渲染不了 —— 这是
    // 之前 B 站图标出不来的原因。按密度从高到低依次尝试，直到解出一张合法 PNG。
    struct IconCandidate { int density; QString path; };
    QList<IconCandidate> candidates;
    QRegularExpressionMatchIterator it = iconRe.globalMatch(out);
    while (it.hasNext()) {
        const QRegularExpressionMatch match = it.next();
        const QString path = match.captured(2);
        if (!path.endsWith(QStringLiteral(".png"), Qt::CaseInsensitive))
            continue;
        candidates.append({ match.captured(1).toInt(), path });
    }
    std::sort(candidates.begin(), candidates.end(),
              [](const IconCandidate &a, const IconCandidate &b) { return a.density > b.density; });

    for (const IconCandidate &candidate : candidates) {
        const QString target = iconsDir() + QLatin1Char('/') + *package + QStringLiteral(".png");
        QProcess unzip;
        unzip.setStandardOutputFile(target);
        unzip.start(QStringLiteral("unzip"), {QStringLiteral("-p"), apkPath, candidate.path});
        if (!unzip.waitForFinished(15000)) {
            QFile::remove(target);
            continue;
        }

        // 校验确实是 PNG（头 8 字节），不是的话换下一张
        QFile file(target);
        bool valid = false;
        if (file.open(QIODevice::ReadOnly)) {
            const QByteArray head = file.read(8);
            valid = head.startsWith(QByteArray("\x89PNG\r\n\x1a\n", 8));
        }
        if (valid) {
            *iconPath = target;
            break;
        }
        QFile::remove(target);
    }

    // ── 路线二：从资源表里找真正的启动图标 ──────────────────
    // 很多应用（比如 B 站）图标是"自适应图标"：application-icon 指向一个 XML，
    // 真图在 res/<混淆名>.png 里。好在 resources.arsc 里的资源名没混淆
    // （mipmap/ic_launcher_round 等），可以用 aapt 把名字 → 文件 解出来。
    {
        QStringList roundIcons;
        QStringList plainIcons;
        QStringList fgIcons;
        QStringList bgIcons;

        QProcess res;
        res.start(aapt, {QStringLiteral("dump"), QStringLiteral("--values"),
                         QStringLiteral("resources"), apkPath});
        if (res.waitForFinished(90000)) {
            const QString dump = QString::fromLocal8Bit(res.readAllStandardOutput());
            const QStringList dumpLines = dump.split(QLatin1Char('\n'));
            QString currentName;
            for (const QString &raw : dumpLines) {
                const QString line = raw.trimmed();
                if (line.startsWith(QStringLiteral("resource 0x"))) {
                    // resource 0x7f0e0061 pkg:mipmap/ic_launcher_round: t=...
                    const int slash = line.indexOf(QLatin1Char('/'));
                    if (slash < 0) {
                        currentName.clear();
                        continue;
                    }
                    currentName = line.mid(slash + 1).section(QLatin1Char(':'), 0, 0).trimmed();
                } else if (line.startsWith(QStringLiteral("(string8)"))) {
                    const QString path = line.section(QLatin1Char('"'), 1, 1);
                    if (path.isEmpty() || !currentName.startsWith(QStringLiteral("ic_launcher")))
                        continue;
                    if (!path.endsWith(QStringLiteral(".png"), Qt::CaseInsensitive)
                            && !path.endsWith(QStringLiteral(".webp"), Qt::CaseInsensitive))
                        continue;
                    if (currentName == QLatin1String("ic_launcher_round"))
                        roundIcons << path;
                    else if (currentName == QLatin1String("ic_launcher"))
                        plainIcons << path;
                    else if (currentName.startsWith(QStringLiteral("ic_launcher_foreground")))
                        fgIcons << path;
                    else if (currentName == QLatin1String("ic_launcher_background"))
                        bgIcons << path;
                }
            }
        }

        const QString target = iconsDir() + QLatin1Char('/') + *package + QStringLiteral(".png");

        // 1) 完整的启动图标（圆的优先），直接取密度最高的一张
        QStringList direct = roundIcons.isEmpty() ? plainIcons : roundIcons;
        if (!direct.isEmpty()) {
            QProcess unzip;
            unzip.setStandardOutputFile(target);
            unzip.start(QStringLiteral("unzip"),
                        {QStringLiteral("-p"), apkPath, direct.last()});
            if (unzip.waitForFinished(30000)) {
                QFile file(target);
                bool valid = false;
                if (file.open(QIODevice::ReadOnly))
                    valid = file.read(8).startsWith(QByteArray("\x89PNG\r\n\x1a\n", 8));
                if (valid)
                    *iconPath = target;
                else
                    QFile::remove(target);
            } else {
                QFile::remove(target);
            }
        }

        // 2) 只有前景 + 背景，就自己合成一张
        if (iconPath->isEmpty() && !fgIcons.isEmpty() && !bgIcons.isEmpty()) {
            const QString fgTemp = stagingDir() + QStringLiteral("/fg-%1.png").arg(*package);
            const QString bgTemp = stagingDir() + QStringLiteral("/bg-%1.png").arg(*package);

            const auto extract = [&apkPath](const QString &entry, const QString &dest) {
                QProcess unzip;
                unzip.setStandardOutputFile(dest);
                unzip.start(QStringLiteral("unzip"),
                            {QStringLiteral("-p"), apkPath, entry});
                return unzip.waitForFinished(30000);
            };
            extract(fgIcons.last(), fgTemp);
            extract(bgIcons.last(), bgTemp);

            QImage foreground(fgTemp);
            QImage background(bgTemp);
            if (!foreground.isNull() && !background.isNull()) {
                const int size = qMax(192, qMax(background.width(), foreground.width()));
                QImage composed(size, size, QImage::Format_ARGB32_Premultiplied);
                composed.fill(Qt::transparent);
                QPainter painter(&composed);
                painter.setRenderHint(QPainter::SmoothPixmapTransform, true);
                painter.drawImage(QRect(0, 0, size, size),
                                  background.scaled(size, size, Qt::IgnoreAspectRatio,
                                                    Qt::SmoothTransformation));
                const int fgSize = int(size * 0.66);   // 自适应图标惯例：前景约占 2/3
                painter.drawImage(QRect((size - fgSize) / 2, (size - fgSize) / 2, fgSize, fgSize),
                                  foreground.scaled(fgSize, fgSize, Qt::KeepAspectRatio,
                                                    Qt::SmoothTransformation));
                painter.end();
                if (composed.save(target, "PNG"))
                    *iconPath = target;
            }
            QFile::remove(fgTemp);
            QFile::remove(bgTemp);
        }
    }

    return true;
}

QString Host::prettifyPackage(const QString &package) const
{
    QString name = package.section(QLatin1Char('.'), -1);
    if (name.isEmpty())
        name = package;
    name[0] = name.at(0).toUpper();
    return name;
}

QString Host::registryValue(const QString &package, const QString &field) const
{
    for (const QVariant &entry : m_registry) {
        const QVariantMap map = entry.toMap();
        if (map.value(QStringLiteral("package")).toString() == package)
            return map.value(field).toString();
    }
    return QString();
}

// ═════════════════════════════════════════════════════════════
// 媒体 / 音量
// ═════════════════════════════════════════════════════════════

QString Host::wpctlBinary() const
{
    return QStandardPaths::findExecutable(QStringLiteral("wpctl"));
}

void Host::setSystemVolume(double value)
{
    if (qFuzzyCompare(1.0 + m_systemVolume, 1.0 + value))
        return;
    m_systemVolume = value;
    emit systemVolumeChanged();
}

// 读系统音量（PipeWire）。真实数据：读不到就保持 -1（界面显示未知），不编造。
//
// ★ 必须异步：之前这里是同步 waitForFinished(1500)，而定时器每 2 秒触发一次 ——
//   在没有音频后端（wpctl 会一直卡着）的机器上，等于每 2 秒把 UI 线程冻 1.5 秒，
//   整个桌面看起来就是"一卡一卡的、随时要死"。改成信号回调后 UI 一次都不冻。
void Host::pollSystemVolume()
{
    if (m_volumeProc)
        return;                                     // 上一轮还没回来，别堆进程
    const QString wpctl = wpctlBinary();
    if (wpctl.isEmpty())
        return;

    QProcess *proc = new QProcess(this);
    m_volumeProc = proc;
    proc->setProcessChannelMode(QProcess::MergedChannels);

    const auto done = [this, proc]() {
        if (m_volumeProc == proc)
            m_volumeProc = nullptr;
        proc->deleteLater();
    };

    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc, done](int, QProcess::ExitStatus) {
                const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput()).trimmed();
                done();
                // 形如 "Volume: 0.50" 或 "Volume: 0.50 [MUTED]"
                static const QRegularExpression re(QStringLiteral("Volume:\\s*([0-9.]+)"));
                const QRegularExpressionMatch m = re.match(out);
                if (m.hasMatch())
                    setSystemVolume(m.captured(1).toDouble());
            });
    connect(proc, &QProcess::errorOccurred, this, [done](QProcess::ProcessError) { done(); });

    // 兜底：wpctl 卡住时别让"正在读"这个状态一直挂着
    QTimer::singleShot(2500, this, [this, proc]() {
        if (m_volumeProc == proc)
            proc->kill();
    });

    proc->start(wpctl, {QStringLiteral("get-volume"), QStringLiteral("@DEFAULT_AUDIO_SINK@")});
}

void Host::systemVolumeStep(int deltaPercent)
{
    const QString wpctl = wpctlBinary();
    if (wpctl.isEmpty())
        return;
    const QString amount = (deltaPercent >= 0 ? QStringLiteral("+") : QString())
                           + QString::number(qAbs(deltaPercent)) + QStringLiteral("%");
    QProcess::startDetached(wpctl, {QStringLiteral("set-volume"), QStringLiteral("-l"),
                                    QStringLiteral("1.0"),
                                    QStringLiteral("@DEFAULT_AUDIO_SINK@"), amount});
}

void Host::systemVolumeSet(double value)
{
    const QString wpctl = wpctlBinary();
    if (wpctl.isEmpty())
        return;
    QProcess::startDetached(wpctl, {QStringLiteral("set-volume"),
                                    QStringLiteral("@DEFAULT_AUDIO_SINK@"),
                                    QString::number(qBound(0.0, value, 1.0), 'f', 2)});
}

void Host::systemVolumeToggleMute()
{
    const QString wpctl = wpctlBinary();
    if (wpctl.isEmpty())
        return;
    QProcess::startDetached(wpctl, {QStringLiteral("set-mute"),
                                    QStringLiteral("@DEFAULT_AUDIO_SINK@"),
                                    QStringLiteral("toggle")});
}

void Host::setLinuxMedia(bool active, const QString &title, const QString &artist)
{
    if (active == m_linuxMediaActive && title == m_linuxMediaTitle && artist == m_linuxMediaArtist)
        return;
    m_linuxMediaActive = active;
    m_linuxMediaTitle = title;
    m_linuxMediaArtist = artist;
    emit linuxMediaChanged();
}

// 通过 MPRIS（D-Bus）探测 Linux 侧正在播放的播放器。
// 这是"一般播放"形态的数据来源：不管哪个原生应用在放，都能拿到标题并控制它。
void Host::pollLinuxMedia()
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        setLinuxMedia(false, QString(), QString());
        return;
    }
    QDBusConnectionInterface *iface = bus.interface();
    if (!iface) {
        setLinuxMedia(false, QString(), QString());
        return;
    }

    const QDBusReply<QStringList> names = iface->registeredServiceNames();
    if (!names.isValid()) {
        setLinuxMedia(false, QString(), QString());
        return;
    }

    QString bestBus;
    bool bestPlaying = false;
    QString bestTitle;
    QString bestArtist;
    for (const QString &service : names.value()) {
        if (!service.startsWith(QStringLiteral("org.mpris.MediaPlayer2.")))
            continue;
        QDBusInterface player(service, QStringLiteral("/org/mpris/MediaPlayer2"),
                              QStringLiteral("org.mpris.MediaPlayer2.Player"), bus);
        if (!player.isValid())
            continue;
        // ★ 限死超时：D-Bus 默认 25 秒。某个播放器卡住不回时，
        //   这里会把整个 UI 线程拖住 25 秒（桌面假死）。0.7 秒足够本地进程应答。
        player.setTimeout(700);
        const QString status = player.property("PlaybackStatus").toString();
        if (status != QLatin1String("Playing") && status != QLatin1String("Paused"))
            continue;

        const QVariantMap meta = player.property("Metadata").toMap();
        const QString title = meta.value(QStringLiteral("xesam:title")).toString();
        const QStringList artists = meta.value(QStringLiteral("xesam:artist")).toStringList();
        const bool playing = (status == QLatin1String("Playing"));

        // 优先正在播放的；其次第一个可用的
        if (bestBus.isEmpty() || (playing && !bestPlaying)) {
            bestBus = service;
            bestPlaying = playing;
            bestTitle = title;
            bestArtist = artists.join(QStringLiteral(", "));
        }
    }

    m_linuxMediaBus = bestBus;
    setLinuxMedia(!bestBus.isEmpty(), bestTitle, bestArtist);
}

void Host::mprisCommand(const QString &command)
{
    QString bus = m_linuxMediaBus;
    if (bus.isEmpty()) {
        pollLinuxMedia();
        bus = m_linuxMediaBus;
    }
    if (bus.isEmpty())
        return;

    QString method;
    if (command == QLatin1String("next"))
        method = QStringLiteral("Next");
    else if (command == QLatin1String("previous"))
        method = QStringLiteral("Previous");
    else
        method = QStringLiteral("PlayPause");

    QDBusInterface player(bus, QStringLiteral("/org/mpris/MediaPlayer2"),
                          QStringLiteral("org.mpris.MediaPlayer2.Player"),
                          QDBusConnection::sessionBus());
    if (player.isValid())
        player.asyncCall(method);
}

void Host::setAndroidMediaActive(bool active)
{
    if (active == m_androidMediaActive)
        return;
    m_androidMediaActive = active;
    emit androidMediaChanged();
}

// ── 蓝牙（BlueZ / D-Bus）──────────────────────────────────
// 统一从系统总线读 org.bluez 的 ObjectManager：适配器、设备、AVRCP 播放器
// 都在一次 GetManagedObjects 里拿全。读取全部走异步，BlueZ 卡住也不会拖住 UI。

void Host::setBluetoothBusy(const QString &address, const QString &error)
{
    if (m_btBusy == address && m_btError == error)
        return;
    m_btBusy = address;
    m_btError = error;
    emit bluetoothChanged();
}

void Host::pollBluetooth()
{
    if (m_btPolling)
        return;

    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected()) {
        if (m_btAvailable || m_btPowered || !m_btDevices.isEmpty()) {
            m_btAvailable = false;
            m_btPowered = false;
            m_btDiscovering = false;
            m_btAdapterPath.clear();
            m_btDevices.clear();
            m_btAudioDevice.clear();
            m_btAgentRegistered = false;
            if (m_btPairingArmed) {
                m_btPairingTimer.stop();
                m_btPairingArmed = false;
                emit bluetoothPairingArmedChanged();
            }
            emit bluetoothChanged();
        }
        return;
    }

    m_btPolling = true;
    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.bluez"), QStringLiteral("/"),
        QStringLiteral("org.freedesktop.DBus.ObjectManager"),
        QStringLiteral("GetManagedObjects"));
    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(msg, 1500), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this](QDBusPendingCallWatcher *w) {
        m_btPolling = false;
        const QDBusMessage reply = w->reply();
        w->deleteLater();
        applyBluetoothSnapshot(bluezManagedObjects(reply));
    });
}

void Host::applyBluetoothSnapshot(const QVariantMap &objects)
{
    static const QString kA2dpSink = QStringLiteral("0000110B-0000-1000-8000-00805F9B34FB");
    static const QString kA2dpSource = QStringLiteral("0000110A-0000-1000-8000-00805F9B34FB");

    QString adapterPath;
    QVariantMap adapter;
    QVariantMap devices;          // 对象路径 → Device1 属性
    QVariantMap players;          // 对象路径 → MediaPlayer1 属性
    QHash<QString, int> batteries; // 对象路径 → 电量百分比

    for (auto it = objects.cbegin(); it != objects.cend(); ++it) {
        const QVariantMap ifaces = it.value().toMap();
        if (adapterPath.isEmpty() && ifaces.contains(QStringLiteral("org.bluez.Adapter1"))) {
            adapterPath = it.key();
            adapter = bluezMapValue(ifaces.value(QStringLiteral("org.bluez.Adapter1")));
        }
        if (ifaces.contains(QStringLiteral("org.bluez.Device1")))
            devices.insert(it.key(), bluezMapValue(ifaces.value(QStringLiteral("org.bluez.Device1"))));
        if (ifaces.contains(QStringLiteral("org.bluez.MediaPlayer1")))
            players.insert(it.key(), bluezMapValue(ifaces.value(QStringLiteral("org.bluez.MediaPlayer1"))));
        if (ifaces.contains(QStringLiteral("org.bluez.Battery1"))) {
            const QVariantMap battery = bluezMapValue(ifaces.value(QStringLiteral("org.bluez.Battery1")));
            batteries.insert(it.key(), battery.value(QStringLiteral("Percentage")).toInt());
        }
    }

    const bool available = !adapterPath.isEmpty();
    const bool powered = adapter.value(QStringLiteral("Powered")).toBool();
    const bool discovering = adapter.value(QStringLiteral("Discovering")).toBool();

    // 适配器消失或断电时，配对窗口立即失效（安全默认是拒绝）
    if ((!available || !powered) && m_btPairingArmed) {
        m_btPairingTimer.stop();
        m_btPairingArmed = false;
        emit bluetoothPairingArmedChanged();
    }

    QVariantList list;
    QHash<QString, QString> deviceAddrs;   // 地址 → 对象路径
    QString audioDevice;                  // 有 A2DP 能力的已连接设备（音频走它）
    QString anyConnected;                 // 兜底：任意已连接设备

    for (auto it = devices.cbegin(); it != devices.cend(); ++it) {
        const QVariantMap props = it.value().toMap();
        const QString address = props.value(QStringLiteral("Address")).toString();
        if (address.isEmpty())
            continue;

        QString name = props.value(QStringLiteral("Alias")).toString();
        if (name.isEmpty())
            name = props.value(QStringLiteral("Name")).toString();
        if (name.isEmpty())
            name = address;

        bool hasAudio = false;
        const QVariantList uuids = props.value(QStringLiteral("UUIDs")).toList();
        for (const QVariant &uuid : uuids) {
            if (uuid.toString().compare(kA2dpSink, Qt::CaseInsensitive) == 0
                || uuid.toString().compare(kA2dpSource, Qt::CaseInsensitive) == 0) {
                hasAudio = true;
                break;
            }
        }

        const bool connected = props.value(QStringLiteral("Connected")).toBool();
        const bool paired = props.value(QStringLiteral("Paired")).toBool();

        QVariantMap item;
        item.insert(QStringLiteral("address"), address);
        item.insert(QStringLiteral("name"), name);
        item.insert(QStringLiteral("paired"), paired);
        item.insert(QStringLiteral("connected"), connected);
        item.insert(QStringLiteral("audio"), hasAudio);
        item.insert(QStringLiteral("battery"), batteries.value(it.key(), -1));
        list.append(item);

        deviceAddrs.insert(address, it.key());

        if (connected) {
            if (anyConnected.isEmpty())
                anyConnected = name;
            if (hasAudio && audioDevice.isEmpty())
                audioDevice = name;
        }
    }

    // 少数 BlueZ 版本在连接前不填 UUIDs：退回任意已连接设备，避免媒体页误报未连接
    if (audioDevice.isEmpty())
        audioDevice = anyConnected;

    std::sort(list.begin(), list.end(), [](const QVariant &a, const QVariant &b) {
        const QVariantMap ma = a.toMap();
        const QVariantMap mb = b.toMap();
        const bool ca = ma.value(QStringLiteral("connected")).toBool();
        const bool cb = mb.value(QStringLiteral("connected")).toBool();
        if (ca != cb)
            return ca;
        const bool pa = ma.value(QStringLiteral("paired")).toBool();
        const bool pb = mb.value(QStringLiteral("paired")).toBool();
        if (pa != pb)
            return pa;
        return QString::localeAwareCompare(ma.value(QStringLiteral("name")).toString(),
                                           mb.value(QStringLiteral("name")).toString()) < 0;
    });

    // AVRCP：优先取正在播放的播放器，其次暂停，最后才是停止态的。
    QString playerPath;
    QVariantMap player;
    int bestRank = 99;
    for (auto it = players.cbegin(); it != players.cend(); ++it) {
        const QVariantMap props = it.value().toMap();
        const QString status = props.value(QStringLiteral("Status")).toString();
        const int rank = status == QLatin1String("playing") ? 0
                       : status == QLatin1String("paused") ? 1 : 2;
        if (rank < bestRank) {
            bestRank = rank;
            playerPath = it.key();
            player = props;
        }
    }

    QString mediaTitle;
    QString mediaArtist;
    QString mediaAlbum;
    QString mediaStatus;
    int mediaPosition = 0;
    int mediaDuration = 0;
    if (!playerPath.isEmpty()) {
        const QVariantMap track = bluezMapValue(player.value(QStringLiteral("Track")));
        mediaTitle = track.value(QStringLiteral("Title")).toString();
        mediaArtist = track.value(QStringLiteral("Artist")).toString();
        mediaAlbum = track.value(QStringLiteral("Album")).toString();
        mediaStatus = player.value(QStringLiteral("Status")).toString();
        mediaPosition = player.value(QStringLiteral("Position")).toInt() / 1000;
        mediaDuration = track.value(QStringLiteral("Duration")).toInt() / 1000;
    }

    const bool mediaActive = !playerPath.isEmpty() && mediaStatus != QLatin1String("stopped");

    // 设备列表 / 适配器状态：有变化才发信号，避免 2.5 秒一次的无效刷新。
    bool changed = available != m_btAvailable
            || powered != m_btPowered
            || discovering != m_btDiscovering
            || adapterPath != m_btAdapterPath
            || audioDevice != m_btAudioDevice
            || list != m_btDevices;

    if (!m_btBusy.isEmpty() && !deviceAddrs.contains(m_btBusy)) {
        m_btBusy.clear();
        changed = true;
    }
    if (audioDevice != m_btAudioDevice && !audioDevice.isEmpty() && !m_btError.isEmpty()) {
        m_btError.clear();
        changed = true;
    }
    if (!available)
        m_btAgentRegistered = false;

    m_btAvailable = available;
    m_btPowered = powered;
    m_btDiscovering = discovering;
    m_btAdapterPath = adapterPath;
    m_btAudioDevice = audioDevice;
    m_btDevices = list;
    if (changed)
        emit bluetoothChanged();

    const bool mediaChanged = mediaActive != m_btMediaActive
            || playerPath != m_btMediaPlayerPath
            || mediaTitle != m_btMediaTitle
            || mediaArtist != m_btMediaArtist
            || mediaAlbum != m_btMediaAlbum
            || mediaStatus != m_btMediaStatus
            || mediaPosition != m_btMediaPosition
            || mediaDuration != m_btMediaDuration;

    m_btMediaActive = mediaActive;
    m_btMediaPlayerPath = playerPath;
    m_btMediaTitle = mediaTitle;
    m_btMediaArtist = mediaArtist;
    m_btMediaAlbum = mediaAlbum;
    m_btMediaStatus = mediaStatus;
    m_btMediaPosition = mediaPosition;
    m_btMediaDuration = mediaDuration;
    if (mediaChanged)
        emit bluetoothMediaChanged();
}

QString Host::bluetoothDevicePath(const QString &address) const
{
    if (m_btAdapterPath.isEmpty() || address.isEmpty())
        return QString();
    QString normalized = address.toUpper();
    normalized.replace(QLatin1Char(':'), QLatin1Char('_'));
    return m_btAdapterPath + QStringLiteral("/dev_") + normalized;
}

void Host::bluetoothAdapterProperty(const QString &name, const QVariant &value,
                                    const std::function<void(bool)> &done)
{
    if (m_btAdapterPath.isEmpty()) {
        if (done)
            done(false);
        return;
    }

    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.bluez"), m_btAdapterPath,
        QStringLiteral("org.freedesktop.DBus.Properties"), QStringLiteral("Set"));
    msg << QStringLiteral("org.bluez.Adapter1") << name
        << QVariant::fromValue(QDBusVariant(value));

    auto *watcher = new QDBusPendingCallWatcher(
        QDBusConnection::systemBus().asyncCall(msg, 5000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [done](QDBusPendingCallWatcher *w) {
        const bool ok = w->reply().type() == QDBusMessage::ReplyMessage;
        w->deleteLater();
        if (done)
            done(ok);
    });
}

void Host::ensureBluetoothAgent(const std::function<void(bool)> &done)
{
    QDBusConnection bus = QDBusConnection::systemBus();
    if (!bus.isConnected()) {
        if (done)
            done(false);
        return;
    }

    if (!m_btAgent) {
        // 代理在构造函数里自注册 /zcarplay/agent（org.bluez.Agent1）；
        // 挂在 Host 下是为了让代理沿父链读到 bluetoothPairingArmed。
        m_btAgent = new BluetoothAgent(this);
    }
    if (!m_btAgent->isRegistered()) {
        if (done)
            done(false);
        return;
    }
    if (m_btAgentRegistered) {
        if (done)
            done(true);
        return;
    }

    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.bluez"), QStringLiteral("/org/bluez"),
        QStringLiteral("org.bluez.AgentManager1"), QStringLiteral("RegisterAgent"));
    msg << QVariant::fromValue(QDBusObjectPath(QStringLiteral("/zcarplay/agent")))
        << QStringLiteral("NoInputNoOutput");

    auto *watcher = new QDBusPendingCallWatcher(bus.asyncCall(msg, 5000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this, done](QDBusPendingCallWatcher *w) {
        const QDBusMessage reply = w->reply();
        w->deleteLater();
        const bool ok = reply.type() == QDBusMessage::ReplyMessage
                || reply.errorName() == QLatin1String("org.bluez.Error.AlreadyExists");
        m_btAgentRegistered = ok;
        if (ok) {
            QDBusMessage def = QDBusMessage::createMethodCall(
                QStringLiteral("org.bluez"), QStringLiteral("/org/bluez"),
                QStringLiteral("org.bluez.AgentManager1"), QStringLiteral("RequestDefaultAgent"));
            def << QVariant::fromValue(QDBusObjectPath(QStringLiteral("/zcarplay/agent")));
            QDBusConnection::systemBus().asyncCall(def, 5000);
        }
        if (done)
            done(ok);
    });
}

void Host::bluetoothSetPowered(bool on)
{
    if (m_btAdapterPath.isEmpty())
        return;
    setBluetoothBusy(QString());
    bluetoothAdapterProperty(QStringLiteral("Powered"), on, [this, on](bool ok) {
        if (!ok) {
            setBluetoothBusy(QString(), QStringLiteral("无法切换蓝牙电源"));
            return;
        }
        if (!on) {
            m_btScanTimer.stop();
            // 蓝牙关闭时配对窗口一并关闭
            m_btPairingTimer.stop();
            if (m_btPairingArmed) {
                m_btPairingArmed = false;
                emit bluetoothPairingArmedChanged();
            }
        }
        // 开机（上电）只保持 Powered，不再自动 Discoverable / Pairable；
        // 配对窗口必须由用户在蓝牙设置页点「配对新设备」显式打开。
        QTimer::singleShot(600, this, &Host::pollBluetooth);
    });
}

// 配对窗口：开启时为适配器打开 Discoverable + Pairable，并启动超时定时器
// （设置键 bluetoothPairingTimeoutSec，默认 120 秒）；关闭时两者置 false。
void Host::setBluetoothPairing(bool on)
{
    if (m_btAdapterPath.isEmpty()) {
        setBluetoothBusy(QString(), QStringLiteral("蓝牙不可用"));
        return;
    }
    if (on && !m_btPowered) {
        setBluetoothBusy(QString(), QStringLiteral("请先打开蓝牙"));
        return;
    }

    if (on) {
        // 确保 BlueZ 默认代理已注册：代理内部同样检查配对窗口开关，
        // 窗口未开时一律拒绝，因此这里只在用户主动开窗时注册即可。
        ensureBluetoothAgent([](bool ok) {
            if (!ok)
                qWarning("[Host] 蓝牙配对代理注册失败，手机发起的配对可能被拒绝");
        });
        bluetoothAdapterProperty(QStringLiteral("Discoverable"), true);
        bluetoothAdapterProperty(QStringLiteral("Pairable"), true);

        int seconds = getString(QStringLiteral("bluetoothPairingTimeoutSec"),
                                QStringLiteral("120")).toInt();
        if (seconds <= 0 || seconds > 1800)
            seconds = 120;
        m_btPairingTimer.start(seconds * 1000);

        if (!m_btPairingArmed) {
            m_btPairingArmed = true;
            emit bluetoothPairingArmedChanged();
        }
        qInfo("[Host] 蓝牙配对窗口已打开（%d 秒）", seconds);
    } else {
        m_btPairingTimer.stop();
        bluetoothAdapterProperty(QStringLiteral("Discoverable"), false);
        bluetoothAdapterProperty(QStringLiteral("Pairable"), false);
        if (m_btPairingArmed) {
            m_btPairingArmed = false;
            emit bluetoothPairingArmedChanged();
        }
    }
    QTimer::singleShot(600, this, &Host::pollBluetooth);
}

void Host::bluetoothSetDiscovering(bool on)
{
    if (m_btAdapterPath.isEmpty() || !m_btPowered)
        return;

    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.bluez"), m_btAdapterPath,
        QStringLiteral("org.bluez.Adapter1"),
        on ? QStringLiteral("StartDiscovery") : QStringLiteral("StopDiscovery"));
    auto *watcher = new QDBusPendingCallWatcher(
        QDBusConnection::systemBus().asyncCall(msg, 15000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this, [this, on](QDBusPendingCallWatcher *w) {
        const QDBusMessage reply = w->reply();
        w->deleteLater();
        const bool ok = reply.type() == QDBusMessage::ReplyMessage
                || reply.errorName() == QLatin1String("org.bluez.Error.InProgress");
        if (on && ok)
            m_btScanTimer.start();
        else if (!on)
            m_btScanTimer.stop();
        if (!ok)
            setBluetoothBusy(QString(), reply.errorMessage());
        pollBluetooth();
    });
}

void Host::bluetoothDeviceCall(const QString &address, const QString &method,
                               const std::function<void(bool, const QString &)> &done)
{
    const QString path = bluetoothDevicePath(address);
    if (path.isEmpty()) {
        if (done)
            done(false, QStringLiteral("设备不存在"));
        return;
    }

    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.bluez"), path, QStringLiteral("org.bluez.Device1"), method);
    auto *watcher = new QDBusPendingCallWatcher(
        QDBusConnection::systemBus().asyncCall(msg, 60000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [done](QDBusPendingCallWatcher *w) {
        const QDBusMessage reply = w->reply();
        w->deleteLater();
        if (reply.type() == QDBusMessage::ReplyMessage) {
            if (done)
                done(true, QString());
            return;
        }
        const QString name = reply.errorName();
        if (name == QLatin1String("org.bluez.Error.AlreadyExists")
            || name == QLatin1String("org.bluez.Error.AlreadyConnected")) {
            if (done)
                done(true, QString());
            return;
        }
        if (done)
            done(false, reply.errorMessage().isEmpty() ? name : reply.errorMessage());
    });
}

void Host::bluetoothPair(const QString &address)
{
    if (address.isEmpty() || !m_btAvailable)
        return;

    setBluetoothBusy(address);
    ensureBluetoothAgent([this, address](bool ok) {
        if (!ok) {
            setBluetoothBusy(QString(), QStringLiteral("蓝牙配对代理不可用"));
            return;
        }
        bluetoothDeviceCall(address, QStringLiteral("Pair"), [this, address](bool paired, const QString &error) {
            if (!paired) {
                setBluetoothBusy(QString(), error);
                return;
            }
            bluetoothDeviceCall(address, QStringLiteral("Connect"), [this](bool connected, const QString &error) {
                setBluetoothBusy(QString(), connected ? QString() : error);
                pollBluetooth();
            });
        });
    });
}

void Host::bluetoothConnect(const QString &address)
{
    if (address.isEmpty() || !m_btAvailable)
        return;

    bool isPaired = false;
    for (const QVariant &entry : m_btDevices) {
        const QVariantMap device = entry.toMap();
        if (device.value(QStringLiteral("address")).toString() == address) {
            isPaired = device.value(QStringLiteral("paired")).toBool();
            break;
        }
    }
    if (!isPaired) {
        bluetoothPair(address);
        return;
    }

    setBluetoothBusy(address);
    bluetoothDeviceCall(address, QStringLiteral("Connect"), [this](bool ok, const QString &error) {
        setBluetoothBusy(QString(), ok ? QString() : error);
        pollBluetooth();
    });
}

void Host::bluetoothDisconnect(const QString &address)
{
    if (address.isEmpty())
        return;
    setBluetoothBusy(address);
    bluetoothDeviceCall(address, QStringLiteral("Disconnect"), [this](bool ok, const QString &error) {
        setBluetoothBusy(QString(), ok ? QString() : error);
        pollBluetooth();
    });
}

void Host::bluetoothForget(const QString &address)
{
    const QString path = bluetoothDevicePath(address);
    if (path.isEmpty() || m_btAdapterPath.isEmpty())
        return;

    setBluetoothBusy(address);
    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.bluez"), m_btAdapterPath,
        QStringLiteral("org.bluez.Adapter1"), QStringLiteral("RemoveDevice"));
    msg << QVariant::fromValue(QDBusObjectPath(path));
    auto *watcher = new QDBusPendingCallWatcher(
        QDBusConnection::systemBus().asyncCall(msg, 10000), this);
    connect(watcher, &QDBusPendingCallWatcher::finished, this,
            [this](QDBusPendingCallWatcher *w) {
        const QDBusMessage reply = w->reply();
        w->deleteLater();
        setBluetoothBusy(QString(), reply.type() == QDBusMessage::ReplyMessage
                                       ? QString() : reply.errorMessage());
        pollBluetooth();
    });
}

void Host::bluetoothMediaCommand(const QString &command)
{
    if (m_btMediaPlayerPath.isEmpty())
        return;

    QString method;
    if (command == QLatin1String("next"))
        method = QStringLiteral("Next");
    else if (command == QLatin1String("previous"))
        method = QStringLiteral("Previous");
    else if (command == QLatin1String("stop"))
        method = QStringLiteral("Stop");
    else if (command == QLatin1String("play"))
        method = QStringLiteral("Play");
    else if (command == QLatin1String("pause"))
        method = QStringLiteral("Pause");
    else
        method = m_btMediaStatus == QLatin1String("playing") ? QStringLiteral("Pause")
                                                            : QStringLiteral("Play");

    QDBusMessage msg = QDBusMessage::createMethodCall(
        QStringLiteral("org.bluez"), m_btMediaPlayerPath,
        QStringLiteral("org.bluez.MediaPlayer1"), method);
    QDBusConnection::systemBus().asyncCall(msg, 5000);
    // 状态由下一轮轮询带回；这里先请求一次刷新，让按钮反馈更快。
    QTimer::singleShot(300, this, &Host::pollBluetooth);
}


// 安卓侧"是否有媒体在放"：查 media_session。探测失败就保持上一次的值，
// 绝不用空结果覆盖（跟应用列表一个道理，否则胶囊形态会来回跳）。
void Host::pollAndroidMedia()
{
    if (m_waydroidState != QLatin1String("running") || waydroidBinary().isEmpty())
        return;

    const QString binary = waydroidBinary();
    const QString envBin = QStandardPaths::findExecutable(QStringLiteral("env"));
    if (envBin.isEmpty())
        return;

    QStringList args{QStringLiteral("XDG_RUNTIME_DIR=") + xdgRuntimeDir(),
                     QStringLiteral("WAYLAND_DISPLAY=") + m_waylandSocket,
                     binary, QStringLiteral("shell"), QStringLiteral("--"),
                     QStringLiteral("dumpsys"), QStringLiteral("media_session")};
    QString program = envBin;
    if (::geteuid() != 0) {
        const QString sudo = QStandardPaths::findExecutable(QStringLiteral("sudo"));
        if (sudo.isEmpty())
            return;
        program = sudo;
        args = QStringList{QStringLiteral("-n"), envBin} + args;
    }

    QProcess *proc = new QProcess(this);
    proc->setProcessEnvironment(waydroidEnv());
    proc->setProcessChannelMode(QProcess::MergedChannels);
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc](int, QProcess::ExitStatus) {
                const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput());
                proc->deleteLater();
                // PlaybackState {state=3 ...} 表示 PLAYING
                if (out.isEmpty())
                    return;                         // 探测失败：保持原状
                const bool playing = out.contains(QStringLiteral("state=PlaybackState {state=3"));
                setAndroidMediaActive(playing);
            });
    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        proc->deleteLater();
    });
    proc->start(program, args);
}

void Host::androidMediaKey(const QString &command)
{
    static const QHash<QString, int> keys = {
        { QStringLiteral("playpause"), 85 },   // KEYCODE_MEDIA_PLAY_PAUSE
        { QStringLiteral("next"),      87 },   // KEYCODE_MEDIA_NEXT
        { QStringLiteral("previous"),  88 },   // KEYCODE_MEDIA_PREVIOUS
        { QStringLiteral("volumeUp"),  24 },   // KEYCODE_VOLUME_UP
        { QStringLiteral("volumeDown"),25 }    // KEYCODE_VOLUME_DOWN
    };
    if (!keys.contains(command))
        return;
    runDetachedOrSudo({QStringLiteral("shell"), QStringLiteral("--"), QStringLiteral("input"),
                       QStringLiteral("keyevent"), QString::number(keys.value(command))});
}

// ── U 盘音视频扫描 ───────────────────────────────────────
// 用 `find` 异步跑（大 U 盘上递归目录可能好几秒），边读边收集，超过上限或
// 超过 30 秒就收手 —— 绝不把 UI 线程卡住，也绝不用"假列表"充数。
// ★ 只扫**真正的可移动盘**：以前直接扫 /mnt，find 会先扎进 /mnt/c（Windows C 盘），
//   20 秒超时后根本走不到 /mnt/e，U 盘里的东西永远搜不出来。
QStringList Host::mediaRoots()
{
    QStringList roots;

    // 测试 / 调试用：显式指定目录（冒号分隔）
    const QByteArray extra = qgetenv("ZC_USB_DIRS");
    if (!extra.isEmpty())
        roots = QString::fromLocal8Bit(extra).split(QLatin1Char(':'), Qt::SkipEmptyParts);
    const QByteArray fake = qgetenv("ZC_FAKE_USB");
    if (!fake.isEmpty())
        roots << QString::fromLocal8Bit(fake);
    if (!roots.isEmpty()) {
        for (int i = 0; i < roots.size();) {
            if (QDir(roots.at(i)).exists())
                ++i;
            else
                roots.removeAt(i);
        }
        return roots;
    }

    if (m_isWsl) {
        // WSL：/mnt/c、/mnt/d、/mnt/e 都是 drvfs，文件系统层面分不出来，
        // 只能问 Windows 哪些盘是 DriveType=2（可移动）。查询异步缓存，
        // 过期就重查；查完会在回调里接着扫。
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        if (!m_removableQuery && now - m_removableFetchedMs > 5000)
            refreshRemovableMounts();
        for (const QString &dir : m_removableMounts) {
            if (QDir(dir).exists() && !roots.contains(dir))
                roots << dir;
        }
        return roots;
    }

    // 真机：桌面自动挂载点 + /proc/mounts 里的可移动文件系统
    static const QStringList removableFs = {
        QStringLiteral("vfat"), QStringLiteral("exfat"), QStringLiteral("ntfs"),
        QStringLiteral("ntfs3"), QStringLiteral("fuseblk"), QStringLiteral("msdos"),
        QStringLiteral("iso9660"), QStringLiteral("udf")
    };
    QFile mounts(QStringLiteral("/proc/mounts"));
    if (mounts.open(QIODevice::ReadOnly | QIODevice::Text)) {
        while (!mounts.atEnd()) {
            const QString line = QString::fromLocal8Bit(mounts.readLine());
            const QStringList parts =
                line.split(QLatin1Char(' '), Qt::SkipEmptyParts);
            if (parts.size() < 3)
                continue;
            QString mountPoint = parts.at(1);
            mountPoint.replace(QStringLiteral("\\040"), QStringLiteral(" "));  // 挂载点里的空格
            const bool autoMounted = mountPoint.startsWith(QStringLiteral("/media/"))
                    || mountPoint.startsWith(QStringLiteral("/run/media/"));
            if (!autoMounted && !removableFs.contains(parts.at(2)))
                continue;
            if (QDir(mountPoint).exists() && !roots.contains(mountPoint))
                roots << mountPoint;
        }
    }
    return roots;
}

// WSL 下异步问 Windows：哪些盘符是可移动盘（DriveType == 2）
void Host::refreshRemovableMounts()
{
    if (m_removableQuery)
        return;

    const QString ps =
        QStandardPaths::findExecutable(QStringLiteral("powershell.exe"));
    if (ps.isEmpty()) {
        m_removableFetchedMs = QDateTime::currentMSecsSinceEpoch();
        return;
    }

    QProcess *proc = new QProcess(this);
    m_removableQuery = proc;
    proc->setProcessChannelMode(QProcess::MergedChannels);

    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, proc](int, QProcess::ExitStatus) {
                if (m_removableQuery == proc)
                    m_removableQuery = nullptr;
                const QString out = QString::fromLocal8Bit(proc->readAllStandardOutput());
                proc->deleteLater();

                m_removableMounts.clear();
                // 输出形如 "E:\r\n"，只取盘符
                static const QRegularExpression re(QStringLiteral("([A-Za-z]):"));
                auto it = re.globalMatch(out);
                while (it.hasNext()) {
                    const QString dir = QStringLiteral("/mnt/")
                                        + it.next().captured(1).toLower();
                    if (QDir(dir).exists() && !m_removableMounts.contains(dir))
                        m_removableMounts << dir;
                }
                m_removableFetchedMs = QDateTime::currentMSecsSinceEpoch();
                qInfo("[Host] 可移动盘: %s",
                      qPrintable(m_removableMounts.isEmpty()
                                 ? QStringLiteral("（无）")
                                 : m_removableMounts.join(QStringLiteral(", "))));
                refreshUsbMedia();          // 拿到盘符后立刻续扫
            });
    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        if (m_removableQuery == proc)
            m_removableQuery = nullptr;
        m_removableFetchedMs = QDateTime::currentMSecsSinceEpoch();
        proc->deleteLater();
    });
    // 兜底：PowerShell 卡住时最多等 8 秒
    QTimer::singleShot(8000, this, [this, proc]() {
        if (m_removableQuery == proc) {
            m_removableQuery = nullptr;
            m_removableFetchedMs = QDateTime::currentMSecsSinceEpoch();
            proc->kill();
        }
    });

    proc->start(ps, {QStringLiteral("-NoProfile"), QStringLiteral("-Command"),
                     QStringLiteral("(Get-CimInstance -ClassName Win32_LogicalDisk "
                                    "| Where-Object {$_.DriveType -eq 2}).DeviceID")});
}

void Host::refreshUsbMedia()
{
    if (m_mediaScanProc)
        return;                                  // 上一轮还在跑

    const QStringList roots = mediaRoots();
    if (roots.isEmpty())
        return;

    static const QStringList patterns = {
        // 音频
        QStringLiteral("*.mp3"), QStringLiteral("*.m4a"), QStringLiteral("*.aac"),
        QStringLiteral("*.flac"), QStringLiteral("*.wav"), QStringLiteral("*.ogg"),
        QStringLiteral("*.opus"), QStringLiteral("*.wma"), QStringLiteral("*.ape"),
        QStringLiteral("*.aiff"), QStringLiteral("*.aif"), QStringLiteral("*.alac"),
        QStringLiteral("*.amr"), QStringLiteral("*.mid"), QStringLiteral("*.midi"),
        QStringLiteral("*.ac3"), QStringLiteral("*.mka"),
        // 视频
        QStringLiteral("*.mp4"), QStringLiteral("*.m4v"), QStringLiteral("*.mkv"),
        QStringLiteral("*.webm"), QStringLiteral("*.avi"), QStringLiteral("*.mov"),
        QStringLiteral("*.wmv"), QStringLiteral("*.flv"), QStringLiteral("*.ts"),
        QStringLiteral("*.m2ts"), QStringLiteral("*.mts"), QStringLiteral("*.mpg"),
        QStringLiteral("*.mpeg"), QStringLiteral("*.3gp"), QStringLiteral("*.3g2"),
        QStringLiteral("*.ogv"), QStringLiteral("*.rmvb"), QStringLiteral("*.vob"),
        QStringLiteral("*.asf")
    };

    // -name .nomedia -prune：安卓/相机卡用 .nomedia 标记"这里别展示"
    // （.thumbnails、缩略图缓存目录都靠它跳过）
    QStringList args;
    args << QStringLiteral("(")
         << QStringLiteral("-name") << QStringLiteral(".nomedia")
         << QStringLiteral("-o") << QStringLiteral("-name") << QStringLiteral(".thumbnails")
         << QStringLiteral("-o") << QStringLiteral("-name") << QStringLiteral("$RECYCLE.BIN")
         << QStringLiteral("-o") << QStringLiteral("-name") << QStringLiteral("System Volume Information")
         << QStringLiteral(")")
         << QStringLiteral("-prune")
         << QStringLiteral("-o") << QStringLiteral("-type") << QStringLiteral("f")
         << QStringLiteral("(");
    for (int i = 0; i < patterns.size(); ++i) {
        if (i > 0)
            args << QStringLiteral("-o");
        args << QStringLiteral("-iname") << patterns.at(i);
    }
    args << QStringLiteral(")") << QStringLiteral("-print");
    args = roots + args;

    QProcess *proc = new QProcess(this);
    m_mediaScanProc = proc;
    m_mediaScanBuffer.clear();
    proc->setProcessEnvironment(QProcessEnvironment::systemEnvironment());
    proc->setProcessChannelMode(QProcess::MergedChannels);

    connect(proc, &QProcess::readyReadStandardOutput, this, [this, proc]() {
        m_mediaScanBuffer += proc->readAllStandardOutput();
        // 攒够就收手：别让异常大的目录把内存吃光
        if (m_mediaScanBuffer.size() > 1024 * 1024)
            proc->kill();
    });
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            &Host::onUsbMediaFinished);
    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        if (m_mediaScanProc == proc) {
            m_mediaScanProc = nullptr;
            proc->deleteLater();
        }
    });

    QTimer::singleShot(30000, this, [this]() {
        if (m_mediaScanProc)
            m_mediaScanProc->kill();
    });
    proc->start(QStringLiteral("find"), args);
}

void Host::onUsbMediaFinished()
{
    QProcess *proc = m_mediaScanProc;
    m_mediaScanProc = nullptr;
    if (!proc)
        return;
    m_mediaScanBuffer += proc->readAllStandardOutput();      // 收尾：把剩下的也读进来
    proc->deleteLater();

    static const QStringList audios = {
        QStringLiteral("mp3"), QStringLiteral("m4a"), QStringLiteral("aac"),
        QStringLiteral("flac"), QStringLiteral("wav"), QStringLiteral("ogg"),
        QStringLiteral("opus"), QStringLiteral("wma"), QStringLiteral("ape"),
        QStringLiteral("aiff"), QStringLiteral("aif"), QStringLiteral("alac"),
        QStringLiteral("amr"), QStringLiteral("mid"), QStringLiteral("midi"),
        QStringLiteral("ac3"), QStringLiteral("mka")
    };

    QVariantList list;
    const QString out = QString::fromLocal8Bit(m_mediaScanBuffer);
    m_mediaScanBuffer.clear();
    QStringList lines = out.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    // 固定顺序，避免每次扫描（不同文件系统返回顺序不同）导致列表跳动
    std::sort(lines.begin(), lines.end(), [](const QString &a, const QString &b) {
        return a.compare(b, Qt::CaseInsensitive) < 0;
    });
    for (const QString &line : lines) {
        if (list.size() >= 5000)
            break;
        const QString path = line.trimmed();
        if (path.isEmpty())
            continue;
        // 双保险：就算根目录判断漏了，也绝不把 Windows 系统目录里的东西列出来
        if (path.contains(QStringLiteral("/$RECYCLE.BIN/"))
                || path.contains(QStringLiteral("/System Volume Information/")))
            continue;
        const QFileInfo info(path);
        if (!info.exists())
            continue;
        const QString ext = info.suffix().toLower();
        const bool isAudio = audios.contains(ext);
        QVariantMap item;
        item.insert(QStringLiteral("name"), info.completeBaseName());
        item.insert(QStringLiteral("file"), info.fileName());
        item.insert(QStringLiteral("path"), info.absoluteFilePath());
        item.insert(QStringLiteral("dir"), info.absolutePath());
        item.insert(QStringLiteral("kind"), isAudio ? QStringLiteral("audio")
                                                    : QStringLiteral("video"));
        item.insert(QStringLiteral("ext"), ext);
        item.insert(QStringLiteral("sizeText"), formatSize(info.size()));
        list.append(item);
    }

    m_usbMedia = list;
    qInfo("[Host] U 盘媒体文件: %d 个", int(list.size()));
    emit usbMediaChanged();
}

// ─────────────────────────────────────────────────────────────
// 文件管理器 / 文件系统
//
// 「文件管理器 + 本地媒体库」的 C++ 底座：真实文件系统层级浏览、
// 搜索（异步 find）、删除、分片异步复制、后缀→应用关联表（openwith.json）。
// QML 侧的稳定门面是 Core/Files.qml 单例 —— 这一组接口只增不改，前向兼容。
// ─────────────────────────────────────────────────────────────
namespace {
// 人话大小：B → KB → MB → GB（文件管理器列表用）
QString fsSizeText(qint64 bytes)
{
    if (bytes >= 1024LL * 1024 * 1024)
        return QString::number(double(bytes) / (1024.0 * 1024 * 1024), 'f', 2) + QStringLiteral(" GB");
    if (bytes >= 1024LL * 1024)
        return QString::number(double(bytes) / (1024.0 * 1024), 'f', 1) + QStringLiteral(" MB");
    if (bytes >= 1024)
        return QString::number(double(bytes) / 1024.0, 'f', 1) + QStringLiteral(" KB");
    return QString::number(bytes) + QStringLiteral(" B");
}
} // namespace

QString Host::kindForSuffix(const QString &ext)
{
    static const QSet<QString> images = {
        QStringLiteral("png"), QStringLiteral("jpg"), QStringLiteral("jpeg"),
        QStringLiteral("gif"), QStringLiteral("webp"), QStringLiteral("bmp"),
        QStringLiteral("svg"), QStringLiteral("heic"), QStringLiteral("heif"),
        QStringLiteral("tiff")
    };
    static const QSet<QString> audios = {
        QStringLiteral("mp3"), QStringLiteral("m4a"), QStringLiteral("aac"),
        QStringLiteral("flac"), QStringLiteral("wav"), QStringLiteral("ogg"),
        QStringLiteral("opus"), QStringLiteral("wma"), QStringLiteral("ape"),
        QStringLiteral("aiff"), QStringLiteral("aif"), QStringLiteral("alac"),
        QStringLiteral("amr"), QStringLiteral("mid"), QStringLiteral("midi"),
        QStringLiteral("ac3"), QStringLiteral("mka")
    };
    static const QSet<QString> videos = {
        QStringLiteral("mp4"), QStringLiteral("m4v"), QStringLiteral("mkv"),
        QStringLiteral("webm"), QStringLiteral("avi"), QStringLiteral("mov"),
        QStringLiteral("wmv"), QStringLiteral("flv"), QStringLiteral("ts"),
        QStringLiteral("m2ts"), QStringLiteral("mts"), QStringLiteral("mpg"),
        QStringLiteral("mpeg"), QStringLiteral("3gp"), QStringLiteral("3g2"),
        QStringLiteral("ogv"), QStringLiteral("rmvb"), QStringLiteral("vob"),
        QStringLiteral("asf")
    };
    static const QSet<QString> documents = {
        QStringLiteral("txt"), QStringLiteral("md"), QStringLiteral("pdf"),
        QStringLiteral("doc"), QStringLiteral("docx"), QStringLiteral("xls"),
        QStringLiteral("xlsx"), QStringLiteral("ppt"), QStringLiteral("pptx"),
        QStringLiteral("csv"), QStringLiteral("json"), QStringLiteral("log"),
        QStringLiteral("xml"), QStringLiteral("yaml"), QStringLiteral("yml")
    };
    static const QSet<QString> archives = {
        QStringLiteral("zip"), QStringLiteral("tar"), QStringLiteral("gz"),
        QStringLiteral("bz2"), QStringLiteral("xz"), QStringLiteral("tgz"),
        QStringLiteral("rar"), QStringLiteral("7z")
    };
    if (images.contains(ext))     return QStringLiteral("image");
    if (audios.contains(ext))     return QStringLiteral("audio");
    if (videos.contains(ext))     return QStringLiteral("video");
    if (documents.contains(ext))  return QStringLiteral("document");
    if (archives.contains(ext))   return QStringLiteral("archive");
    return QStringLiteral("other");
}

QVariantMap Host::fsItem(const QFileInfo &info) const
{
    QVariantMap m;
    const bool isDir = info.isDir();
    const QString ext = isDir ? QString() : info.suffix().toLower();
    const QString path = info.absoluteFilePath();
    const qint64 ms = info.lastModified().toMSecsSinceEpoch();
    m.insert(QStringLiteral("name"), isDir ? info.fileName() : info.completeBaseName());
    m.insert(QStringLiteral("file"), info.fileName());
    m.insert(QStringLiteral("ext"), ext);
    m.insert(QStringLiteral("dir"), isDir);
    m.insert(QStringLiteral("kind"), isDir ? QStringLiteral("dir") : kindForSuffix(ext));
    m.insert(QStringLiteral("size"), isDir ? 0 : info.size());
    m.insert(QStringLiteral("sizeText"), isDir ? QString() : fsSizeText(info.size()));
    m.insert(QStringLiteral("mtime"), ms);
    m.insert(QStringLiteral("mtimeText"),
             isDir ? QString() : QDateTime::fromMSecsSinceEpoch(ms).toString(QStringLiteral("yyyy-MM-dd HH:mm")));
    m.insert(QStringLiteral("path"), path);
    m.insert(QStringLiteral("url"), QUrl::fromLocalFile(path).toString());
    return m;
}

QString Host::homeDir() const
{
    return QDir::homePath();
}

QString Host::storageRoot()
{
    // 本地媒体库：单一目录（不分分类子目录，分类靠后缀判定，易于维护）
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation)
                        + QStringLiteral("/zcarplay/storage");
    QDir().mkpath(dir);
    return dir;
}

QString Host::androidSharedDir() const
{
    // 宿主 data/shared ↔ 安卓 /sdcard/：安卓应用下载的文件在宿主这边直接可见。
    // rootless 装在 ~/.local/share/waydroid，rootful 装在 /var/lib/waydroid。
    const QString rootless = QDir::homePath() + QStringLiteral("/.local/share/waydroid/data/shared");
    if (QFileInfo::exists(rootless))
        return rootless;
    const QString rootful = QStringLiteral("/var/lib/waydroid/data/shared");
    if (QFileInfo::exists(rootful))
        return rootful;
    return QDir::homePath();     // 没装安卓：如实退化到主目录（QML 侧会隐藏该位置）
}

// 规范化到真实路径（解开符号链接）；不存在的路径退回绝对路径，便于做前缀判断。
static QString canonicalOrAbsolute(const QString &path)
{
    const QString canonical = QFileInfo(path).canonicalFilePath();
    return canonical.isEmpty() ? QFileInfo(path).absoluteFilePath() : canonical;
}

QVariantList Host::browseRoots()
{
    // 白名单：文件管理器与 Files API 只能看到用户自己的内容目录。
    // 主目录本身、/、/etc 等系统目录一律不暴露（连列目录都不允许）。
    QVariantList roots;
    const auto add = [&roots](const QString &key, const QString &path) {
        if (path.isEmpty() || !QFileInfo(path).isDir())
            return;
        QVariantMap m;
        m.insert(QStringLiteral("key"), key);
        m.insert(QStringLiteral("path"), canonicalOrAbsolute(path));
        roots.append(m);
    };

    // 下载：浏览器等第三方应用下载文件的落点
    add(QStringLiteral("downloads"),
        QStandardPaths::writableLocation(QStandardPaths::DownloadLocation));
    // 本地媒体库（唯一存放目录）
    add(QStringLiteral("storage"), storageRoot());
    // 安卓共享目录（与 /sdcard/ 同一块盘）；没装安卓时 androidSharedDir 返回主目录，排除
    const QString shared = androidSharedDir();
    if (shared != QDir::homePath())
        add(QStringLiteral("android"), shared);
    return roots;
}

bool Host::isBrowsablePath(const QString &path)
{
    if (path.isEmpty())
        return false;
    const QString target = canonicalOrAbsolute(path);
    const QVariantList roots = browseRoots();
    for (const QVariant &entry : roots) {
        const QString root = entry.toMap().value(QStringLiteral("path")).toString();
        if (!root.isEmpty()
                && (target == root || target.startsWith(root + QLatin1Char('/'))))
            return true;
    }
    return false;
}

QVariantList Host::fsList(const QString &dir)
{
    QVariantList list;
    // 白名单外的目录（主目录、/etc、/usr …）一律当作不存在
    if (!isBrowsablePath(dir))
        return list;
    QDir d(dir);
    if (!d.exists())
        return list;
    QFileInfoList entries = d.entryInfoList(QDir::Dirs | QDir::Files | QDir::NoDotAndDotDot,
                                            QDir::NoSort);
    // 目录在前、名称不区分大小写排序：固定顺序，避免列表跳动
    std::sort(entries.begin(), entries.end(), [](const QFileInfo &a, const QFileInfo &b) {
        if (a.isDir() != b.isDir())
            return a.isDir();
        return a.fileName().compare(b.fileName(), Qt::CaseInsensitive) < 0;
    });
    for (const QFileInfo &info : entries) {
        if (list.size() >= 2000)
            break;
        // 指向白名单外的符号链接不显示（防止借链接绕过根目录）
        if (info.isSymLink() && !isBrowsablePath(info.absoluteFilePath()))
            continue;
        list.append(fsItem(info));
    }
    return list;
}

void Host::fsSearch(const QString &root, const QString &query)
{
    // 上一轮没跑完就杀掉重开：搜索是"新意图覆盖旧意图"。
    // 先断开旧进程对本对象的信号连接，否则它的 finished 会误触发新一轮的收尾。
    if (m_searchProc) {
        QProcess *old = m_searchProc;
        m_searchProc = nullptr;
        old->disconnect(this);
        old->kill();
        old->deleteLater();
    }

    const QString trimmed = query.trimmed();
    // 白名单外的根目录不搜索（主目录、系统目录对文件管理器不可见）
    if (!isBrowsablePath(root) || trimmed.isEmpty()) {
        emit searchFinished(root, trimmed, QVariantList());
        return;
    }

    // 直接 exec find（不经 shell），参数无需转义；只清掉会破坏 -iname 模式的字符
    QString pattern = trimmed;
    pattern.remove(QLatin1Char('[')).remove(QLatin1Char(']'));

    QStringList args;
    args << root
         << QStringLiteral("(")
         << QStringLiteral("-name") << QStringLiteral(".git")
         << QStringLiteral("-o") << QStringLiteral("-name") << QStringLiteral("node_modules")
         << QStringLiteral("-o") << QStringLiteral("-name") << QStringLiteral(".cache")
         << QStringLiteral(")")
         << QStringLiteral("-prune")
         << QStringLiteral("-o") << QStringLiteral("-type") << QStringLiteral("f")
         << QStringLiteral("-iname") << (QStringLiteral("*") + pattern + QStringLiteral("*"))
         << QStringLiteral("-print");

    QProcess *proc = new QProcess(this);
    m_searchProc = proc;
    m_searchRoot = root;
    m_searchQuery = trimmed;
    m_searchBuffer.clear();
    proc->setProcessChannelMode(QProcess::MergedChannels);

    connect(proc, &QProcess::readyReadStandardOutput, this, [this, proc]() {
        m_searchBuffer += proc->readAllStandardOutput();
        if (m_searchBuffer.count('\n') > 200 || m_searchBuffer.size() > 512 * 1024)
            proc->kill();
    });
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &Host::onSearchFinished);
    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError) {
        if (m_searchProc == proc) {
            m_searchProc = nullptr;
            proc->deleteLater();
        }
    });

    QTimer::singleShot(30000, this, [this]() {
        if (m_searchProc)
            m_searchProc->kill();
    });
    proc->start(QStringLiteral("find"), args);
}

void Host::onSearchFinished()
{
    QProcess *proc = m_searchProc;
    m_searchProc = nullptr;
    if (!proc)
        return;
    m_searchBuffer += proc->readAllStandardOutput();
    proc->deleteLater();

    QVariantList list;
    QStringList lines = QString::fromLocal8Bit(m_searchBuffer).split(QLatin1Char('\n'),
                                                                     Qt::SkipEmptyParts);
    m_searchBuffer.clear();
    std::sort(lines.begin(), lines.end(), [](const QString &a, const QString &b) {
        return a.compare(b, Qt::CaseInsensitive) < 0;
    });
    for (const QString &line : lines) {
        if (list.size() >= 200)
            break;
        const QFileInfo info(line.trimmed());
        if (!info.exists())
            continue;
        list.append(fsItem(info));
    }
    emit searchFinished(m_searchRoot, m_searchQuery, list);
}

bool Host::fsDelete(const QString &path)
{
    if (!isBrowsablePath(path))
        return false;               // 白名单外的文件一律拒绝删除
    const QFileInfo info(path);
    if (!info.exists() || info.isDir())
        return false;               // v1 只删文件；目录一律拒绝（防误删整个树）
    QFile f(info.absoluteFilePath());
    if (!f.remove())
        return false;
    emit fsChanged(info.absolutePath());
    return true;
}

QString Host::fsCopy(const QString &srcPath, const QString &dstDir)
{
    if (m_copyActive)
        return QString();           // 同一时间只允许一个复制任务
    // 源与目标都必须在白名单内：不能把主目录里的配置 / 密钥复制进媒体库再读取
    if (!isBrowsablePath(srcPath) || !isBrowsablePath(dstDir))
        return QString();
    const QFileInfo src(srcPath);
    if (!src.exists() || src.isDir())
        return QString();
    QDir d(dstDir);
    if (!d.exists() && !QDir().mkpath(dstDir))
        return QString();

    // 同名自动加 " (2)" 序号：只做 stat，同步足够快
    const QFileInfo probe(src.fileName());
    const QString stem = probe.completeBaseName();
    const QString suffix = probe.suffix();
    QString dst = d.filePath(src.fileName());
    int n = 2;
    while (QFileInfo::exists(dst)) {
        if (n > 1000)
            return QString();
        dst = d.filePath(suffix.isEmpty()
                         ? stem + QStringLiteral(" (%1)").arg(n)
                         : stem + QStringLiteral(" (%1).").arg(n) + suffix);
        ++n;
    }

    m_copySrc.setFileName(src.absoluteFilePath());
    if (!m_copySrc.open(QIODevice::ReadOnly))
        return QString();
    m_copyDst.setFileName(dst);
    if (!m_copyDst.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        m_copySrc.close();
        return QString();
    }

    m_copyDstPath = dst;
    m_copyTotal = m_copySrc.size();
    m_copyDone = 0;
    m_copyActive = true;
    QTimer::singleShot(0, this, &Host::copyStep);
    return dst;
}

void Host::copyStep()
{
    static const qint64 kChunk = 4 * 1024 * 1024;   // 4MB/片，每片之间让出事件循环

    const QByteArray buf = m_copySrc.read(kChunk);
    if (buf.isEmpty() && !m_copySrc.atEnd()) {
        m_copyActive = false;
        m_copySrc.close();
        m_copyDst.close();
        m_copyDst.remove();
        emit copyFinished(m_copyDstPath, false, QStringLiteral("读取失败"));
        return;
    }
    if (m_copyDst.write(buf) != buf.size()) {
        m_copyActive = false;
        m_copySrc.close();
        m_copyDst.close();
        m_copyDst.remove();
        emit copyFinished(m_copyDstPath, false, QStringLiteral("写入失败"));
        return;
    }
    m_copyDone += buf.size();
    emit copyProgress(m_copyDstPath,
                      m_copyTotal > 0 ? double(m_copyDone) / double(m_copyTotal) : 1.0);

    if (m_copySrc.atEnd()) {
        m_copyActive = false;
        m_copySrc.close();
        m_copyDst.close();
        emit copyProgress(m_copyDstPath, 1.0);
        emit copyFinished(m_copyDstPath, true, QString());
        emit fsChanged(QFileInfo(m_copyDstPath).absolutePath());
        return;
    }
    QTimer::singleShot(0, this, &Host::copyStep);
}

bool Host::fileExists(const QString &path)
{
    // 只回答白名单内的存在性，避免被当成系统文件探测接口
    return isBrowsablePath(path) && QFileInfo::exists(path);
}

// ── 主题色自适应壁纸：提取壁纸主导色 ──────────────────────────
// 用 QImageReader 直接按 64×64 缩放解码（不整图载入），
// 按色相分 24 桶统计"饱和且可视"的像素（权重 = 饱和度×明度），
// 取占比最高桶的加权平均色，再整形到适合当主题色的饱和度/明度区间。
// 解码失败 / 彩色像素太少（黑白壁纸）返回空串，QML 侧保留原主题色。
QString Host::wallpaperDominantColor(const QString &path)
{
    const QString p = path.startsWith(QStringLiteral("file://"))
            ? QUrl(path).toLocalFile() : path;
    if (p.isEmpty())
        return {};

    QImageReader reader(p);
    reader.setAutoTransform(true);
    const QSize src = reader.size();
    if (src.isValid())
        reader.setScaledSize(src.scaled(64, 64, Qt::KeepAspectRatioByExpanding));
    const QImage img = reader.read();
    if (img.isNull())
        return {};

    double weight[24] = {};
    double hueSum[24] = {};
    double satSum[24] = {};
    for (int y = 0; y < img.height(); ++y) {
        for (int x = 0; x < img.width(); ++x) {
            const QColor c = img.pixelColor(x, y);
            float h = 0, s = 0, v = 0;
            c.getHsvF(&h, &s, &v);
            if (h < 0 || s < 0.12 || v < 0.12 || v > 0.97)
                continue;                      // 无彩 / 近黑 / 近白：不适合当主题色
            const int bin = int(h * 24.0) % 24;
            const double w = s * v;
            weight[bin] += w;
            hueSum[bin] += h * w;
            satSum[bin] += s * w;
        }
    }

    int best = -1;
    double bestWeight = 0;
    for (int i = 0; i < 24; ++i) {
        if (weight[i] > bestWeight) {
            bestWeight = weight[i];
            best = i;
        }
    }
    if (best < 0 || bestWeight < 4.0)          // 彩色区域太少：拿不准，交给 QML 保留原色
        return {};

    const double total = weight[best];
    const double h = hueSum[best] / total;
    const double s = std::clamp(satSum[best] / total, 0.50, 0.72);
    return QColor::fromHsvF(h, s, 0.86).name(QColor::HexRgb);
}

// ── ZUI 应用设置：声明式接入系统设置中心 ──────────────────────
// 值与 shell 自己的配置放在同一份 QSettings 里（键带 appsettings/ 前缀），
// 应用侧通过 ZUI 的 AppSettings 单例读写，系统设置中心遍历注册表里的 settings 渲染。
QVariant Host::appSettingGet(const QString &appId, const QString &key, const QVariant &def)
{
    const QString id = appId.trimmed();
    const QString k = key.trimmed();
    if (id.isEmpty() || k.isEmpty())
        return def;
    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    return settings.value(QStringLiteral("appsettings/") + id + QLatin1Char('/') + k, def);
}

void Host::appSettingSet(const QString &appId, const QString &key, const QVariant &value)
{
    const QString id = appId.trimmed();
    const QString k = key.trimmed();
    if (id.isEmpty() || k.isEmpty())
        return;
    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    settings.setValue(QStringLiteral("appsettings/") + id + QLatin1Char('/') + k, value);
}

// ── ZUI 应用权限：manifest 声明 + 用户实时调控 ─────────────────
// 权限默认值来自 manifest.json（安装时规范化进注册表），用户改动存在
// apppermissions/<appId>/<permission>/ 下；未存过值时回落到声明默认值。
static QString zuiPermissionAppKey(const QString &appId)
{
    QString id = appId.trimmed();
    if (id.startsWith(QLatin1String("zui:")))
        id = id.mid(4);
    return id;
}

static QString zuiPermissionImportance(const QString &value)
{
    const QString v = value.trimmed().toLower();
    if (v == QLatin1String("low") || v == QLatin1String("high"))
        return v;
    return QStringLiteral("default");
}

QVariantMap Host::permissionGet(const QString &appId, const QString &name)
{
    const QString id = zuiPermissionAppKey(appId);
    const QString perm = name.trimmed();
    const ZuiPermissionDef *def = zuiPermissionDef(perm);

    QVariantMap out;
    out.insert(QStringLiteral("name"), perm);
    out.insert(QStringLiteral("declared"), false);
    out.insert(QStringLiteral("granted"), false);
    out.insert(QStringLiteral("standard"), def != nullptr);
    out.insert(QStringLiteral("sensitive"), def != nullptr && def->sensitive);
    out.insert(QStringLiteral("banner"), false);
    out.insert(QStringLiteral("importance"), QStringLiteral("default"));
    out.insert(QStringLiteral("asked"), false);
    if (id.isEmpty() || perm.isEmpty())
        return out;

    // 先在注册表里确认应用确实声明了这项权限；系统级设备权限即使旧记录
    // 还没补上，也视为已声明（缺省不授权）。
    QVariantMap spec;
    bool declared = false;
    for (int i = 0; i < m_registry.size() && !declared; ++i) {
        const QVariantMap app = m_registry.at(i).toMap();
        if (app.value(QStringLiteral("kind")).toString() != QLatin1String("zui"))
            continue;
        const QString settingsId = app.value(QStringLiteral("settingsId")).toString();
        if (settingsId != id)
            continue;
        const QVariantList permissions = app.value(QStringLiteral("permissions")).toList();
        for (const QVariant &raw : permissions) {
            const QVariantMap candidate = raw.toMap();
            if (candidate.value(QStringLiteral("name")).toString() != perm)
                continue;
            spec = candidate;
            declared = true;
            break;
        }
    }
    const bool autoDeclared = def != nullptr && def->autoDeclare;
    if (!declared && !autoDeclared)
        return out;

    out.insert(QStringLiteral("declared"), true);
    // 标准权限使用目录里的缺省值（设备权限缺省拒绝），未知权限保持旧行为。
    out.insert(QStringLiteral("granted"), def != nullptr ? def->defaultGranted : true);
    out.insert(QStringLiteral("banner"), spec.value(QStringLiteral("banner"), true).toBool());
    out.insert(QStringLiteral("importance"),
               zuiPermissionImportance(spec.value(QStringLiteral("importance")).toString()));

    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    const QString base = QStringLiteral("apppermissions/") + id + QLatin1Char('/')
                         + perm + QLatin1Char('/');
    out.insert(QStringLiteral("granted"),
               settings.value(base + QStringLiteral("granted"),
                              out.value(QStringLiteral("granted"))).toBool());
    out.insert(QStringLiteral("banner"),
               settings.value(base + QStringLiteral("banner"),
                              out.value(QStringLiteral("banner"))).toBool());
    out.insert(QStringLiteral("importance"),
               zuiPermissionImportance(
                   settings.value(base + QStringLiteral("importance"),
                                  out.value(QStringLiteral("importance"))).toString()));
    out.insert(QStringLiteral("asked"),
               settings.value(base + QStringLiteral("asked"), false).toBool());
    return out;
}

// ── 受权限保护的系统信息（只读）────────────────────────────────
// 原则：没有权限时连字段都不返回，避免应用通过字段是否存在侧信道拿到信息。
static QString zuiReadTextFile(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly | QIODevice::Text))
        return QString();
    return QString::fromLocal8Bit(file.readAll()).trimmed();
}

static QString zuiRunCommand(const QString &program, const QStringList &args, int timeoutMs)
{
    QProcess proc;
    proc.setProcessChannelMode(QProcess::MergedChannels);
    proc.start(program, args);
    if (!proc.waitForStarted(200))
        return QString();
    if (!proc.waitForFinished(timeoutMs)) {
        proc.kill();
        proc.waitForFinished(120);
        return QString();
    }
    return QString::fromLocal8Bit(proc.readAllStandardOutput()).trimmed();
}

static bool zuiRfkillBlocked(const QString &type)
{
    QDir dir(QStringLiteral("/sys/class/rfkill"));
    const QStringList entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot);
    for (const QString &entry : entries) {
        const QString base = dir.filePath(entry);
        if (zuiReadTextFile(base + QStringLiteral("/type")) != type)
            continue;
        if (zuiReadTextFile(base + QStringLiteral("/soft")) == QLatin1String("1")
                || zuiReadTextFile(base + QStringLiteral("/hard")) == QLatin1String("1"))
            return true;
    }
    return false;
}

static QString zuiInterfaceIpv4(const QString &name)
{
    const QNetworkInterface iface = QNetworkInterface::interfaceFromName(name);
    for (const QNetworkAddressEntry &entry : iface.addressEntries()) {
        if (entry.ip().protocol() == QAbstractSocket::IPv4Protocol)
            return entry.ip().toString();
    }
    return QString();
}

static QStringList zuiWirelessInterfaces()
{
    QStringList out;
    QDir dir(QStringLiteral("/sys/class/net"));
    const QStringList entries = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot);
    for (const QString &name : entries) {
        const QString base = dir.filePath(name);
        if (QFileInfo::exists(base + QStringLiteral("/wireless"))
                || QFileInfo::exists(base + QStringLiteral("/phy80211")))
            out << name;
    }
    return out;
}

// 蓝牙：优先 bluetoothctl（能拿到供电 / 名称 / 设备），没有就退回 sysfs。
static QVariantMap zuiBluetoothInfo()
{
    QVariantMap out;
    QDir dir(QStringLiteral("/sys/class/bluetooth"));
    const QStringList adapters = dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot);

    out.insert(QStringLiteral("available"), !adapters.isEmpty());
    out.insert(QStringLiteral("powered"), false);
    out.insert(QStringLiteral("blocked"), false);
    out.insert(QStringLiteral("adapter"), QString());
    out.insert(QStringLiteral("address"), QString());
    out.insert(QStringLiteral("name"), QString());
    out.insert(QStringLiteral("devices"), QVariantList());
    out.insert(QStringLiteral("deviceCount"), 0);
    out.insert(QStringLiteral("source"), QStringLiteral("sysfs"));
    out.insert(QStringLiteral("reason"), adapters.isEmpty()
                     ? QStringLiteral("no-adapter") : QString());
    if (adapters.isEmpty())
        return out;

    const QString adapter = adapters.first();
    const QString base = dir.filePath(adapter);
    const bool blocked = zuiRfkillBlocked(QStringLiteral("bluetooth"));
    out.insert(QStringLiteral("adapter"), adapter);
    out.insert(QStringLiteral("address"), zuiReadTextFile(base + QStringLiteral("/address")));
    out.insert(QStringLiteral("name"), zuiReadTextFile(base + QStringLiteral("/name")));
    out.insert(QStringLiteral("blocked"), blocked);
    out.insert(QStringLiteral("powered"), !blocked);

    const QString show = zuiRunCommand(QStringLiteral("bluetoothctl"),
                                       QStringList{QStringLiteral("show")}, 400);
    if (!show.isEmpty()) {
        out.insert(QStringLiteral("source"), QStringLiteral("bluetoothctl"));
        for (const QString &raw : show.split(QLatin1Char('\n'))) {
            const QString line = raw.trimmed();
            if (line.startsWith(QStringLiteral("Powered:"))) {
                out.insert(QStringLiteral("powered"),
                           line.section(QLatin1Char(':'), 1, 1).trimmed()
                                   == QLatin1String("yes"));
            } else if (line.startsWith(QStringLiteral("Discoverable:"))) {
                out.insert(QStringLiteral("discoverable"),
                           line.section(QLatin1Char(':'), 1, 1).trimmed()
                                   == QLatin1String("yes"));
            } else if (line.startsWith(QStringLiteral("Pairable:"))) {
                out.insert(QStringLiteral("pairable"),
                           line.section(QLatin1Char(':'), 1, 1).trimmed()
                                   == QLatin1String("yes"));
            } else if (line.startsWith(QStringLiteral("Name:"))
                       || line.startsWith(QStringLiteral("Alias:"))) {
                const QString value = line.section(QLatin1Char(':'), 1).trimmed();
                if (!value.isEmpty())
                    out.insert(QStringLiteral("name"), value);
            } else if (line.startsWith(QStringLiteral("Address:"))) {
                out.insert(QStringLiteral("address"),
                           line.section(QLatin1Char(':'), 1).trimmed());
            }
        }
    }

    QSet<QString> connected;
    const QString connectedText = zuiRunCommand(QStringLiteral("bluetoothctl"),
                                                 QStringList{QStringLiteral("devices"),
                                                             QStringLiteral("Connected")},
                                                 300);
    for (const QString &raw : connectedText.split(QLatin1Char('\n'))) {
        const QString line = raw.trimmed();
        if (line.startsWith(QStringLiteral("Device ")))
            connected.insert(line.mid(7).section(QLatin1Char(' '), 0, 0));
    }

    QVariantList devices;
    const QString deviceText = zuiRunCommand(QStringLiteral("bluetoothctl"),
                                              QStringList{QStringLiteral("devices")}, 400);
    for (const QString &raw : deviceText.split(QLatin1Char('\n'))) {
        const QString line = raw.trimmed();
        if (!line.startsWith(QStringLiteral("Device ")))
            continue;
        const QString rest = line.mid(7).trimmed();
        const int space = rest.indexOf(QLatin1Char(' '));
        const QString address = space < 0 ? rest : rest.left(space);
        if (address.isEmpty())
            continue;
        QVariantMap device;
        device.insert(QStringLiteral("address"), address);
        device.insert(QStringLiteral("name"),
                      space < 0 ? QString() : rest.mid(space + 1).trimmed());
        device.insert(QStringLiteral("paired"), true);
        device.insert(QStringLiteral("connected"), connected.contains(address));
        devices.append(device);
    }
    out.insert(QStringLiteral("devices"), devices);
    out.insert(QStringLiteral("deviceCount"), devices.size());
    return out;
}

// 无线网络：sysfs 找无线网卡，iw / iwgetid 补 SSID、信号与频段。
static QVariantMap zuiWifiInfo()
{
    QVariantMap out;
    const QStringList interfaces = zuiWirelessInterfaces();
    out.insert(QStringLiteral("available"), !interfaces.isEmpty());
    out.insert(QStringLiteral("connected"), false);
    out.insert(QStringLiteral("interface"), QString());
    out.insert(QStringLiteral("ssid"), QString());
    out.insert(QStringLiteral("ip"), QString());
    out.insert(QStringLiteral("signal"), 0);
    out.insert(QStringLiteral("signalPercent"), 0);
    out.insert(QStringLiteral("frequencyMhz"), 0);
    out.insert(QStringLiteral("interfaces"), QVariantList());
    out.insert(QStringLiteral("source"), QStringLiteral("sysfs"));
    out.insert(QStringLiteral("reason"), interfaces.isEmpty()
                     ? QStringLiteral("no-adapter") : QString());
    if (interfaces.isEmpty())
        return out;

    QVariantList list;
    QString primary;
    bool primaryConnected = false;
    for (const QString &name : interfaces) {
        const QString base = QStringLiteral("/sys/class/net/") + name;
        QVariantMap item;
        item.insert(QStringLiteral("name"), name);
        item.insert(QStringLiteral("state"),
                    zuiReadTextFile(base + QStringLiteral("/operstate")));
        item.insert(QStringLiteral("mac"),
                    zuiReadTextFile(base + QStringLiteral("/address")));
        item.insert(QStringLiteral("ip"), zuiInterfaceIpv4(name));
        item.insert(QStringLiteral("connected"), false);
        item.insert(QStringLiteral("ssid"), QString());
        item.insert(QStringLiteral("signal"), 0);
        item.insert(QStringLiteral("signalPercent"), 0);
        item.insert(QStringLiteral("frequencyMhz"), 0);

        QString link = zuiRunCommand(QStringLiteral("iw"),
                                     QStringList{QStringLiteral("dev"), name,
                                                 QStringLiteral("link")}, 350);
        if (!link.isEmpty()) {
            out.insert(QStringLiteral("source"), QStringLiteral("iw"));
            for (const QString &raw : link.split(QLatin1Char('\n'))) {
                const QString line = raw.trimmed();
                if (line.startsWith(QStringLiteral("SSID:"))) {
                    item.insert(QStringLiteral("ssid"),
                                line.section(QLatin1Char(':'), 1).trimmed());
                } else if (line.startsWith(QStringLiteral("signal:"))) {
                    bool ok = false;
                    const double dbm = line.section(QLatin1Char(':'), 1, 1)
                                               .trimmed().section(QLatin1Char(' '), 0, 0)
                                               .toDouble(&ok);
                    if (ok) {
                        item.insert(QStringLiteral("signal"), dbm);
                        item.insert(QStringLiteral("signalPercent"),
                                    qBound(0, int((dbm + 100.0) * 2.0), 100));
                    }
                } else if (line.startsWith(QStringLiteral("freq:"))) {
                    bool ok = false;
                    const double mhz = line.section(QLatin1Char(':'), 1, 1)
                                               .trimmed().section(QLatin1Char(' '), 0, 0)
                                               .toDouble(&ok);
                    if (ok)
                        item.insert(QStringLiteral("frequencyMhz"), int(mhz));
                }
            }
        } else {
            // 没有 iw 时退回 iwgetid（只给 SSID）
            const QString ssid = zuiRunCommand(QStringLiteral("iwgetid"),
                                               QStringList{name, QStringLiteral("-r")}, 250);
            if (!ssid.isEmpty() && !ssid.contains(QLatin1Char('\n'))) {
                item.insert(QStringLiteral("ssid"), ssid);
                out.insert(QStringLiteral("source"), QStringLiteral("iwgetid"));
            }
        }

        const bool connected = !item.value(QStringLiteral("ssid")).toString().isEmpty()
                || item.value(QStringLiteral("state")).toString() == QLatin1String("up");
        item.insert(QStringLiteral("connected"), connected);
        if (primary.isEmpty() || (connected && !primaryConnected)) {
            primary = name;
            primaryConnected = connected;
        }
        list.append(item);
    }

    out.insert(QStringLiteral("interfaces"), list);
    out.insert(QStringLiteral("interface"), primary);
    for (const QVariant &raw : list) {
        const QVariantMap item = raw.toMap();
        if (item.value(QStringLiteral("name")).toString() != primary)
            continue;
        for (const QString &key : {QStringLiteral("connected"), QStringLiteral("ssid"),
                                   QStringLiteral("ip"), QStringLiteral("signal"),
                                   QStringLiteral("signalPercent"),
                                   QStringLiteral("frequencyMhz")})
            out.insert(key, item.value(key));
        break;
    }
    out.insert(QStringLiteral("connected"), primaryConnected);
    return out;
}

// 定位：当前没有 GNSS 服务，只给系统时区 / 区域级别的粗略位置。
static QVariantMap zuiLocationInfo()
{
    QVariantMap out;
    const QTimeZone zone = QTimeZone::systemTimeZone();
    const QLocale locale = QLocale::system();
    const QString localeName = locale.name();
    out.insert(QStringLiteral("available"), true);
    out.insert(QStringLiteral("reason"), QString());
    out.insert(QStringLiteral("source"), QStringLiteral("system-timezone"));
    out.insert(QStringLiteral("precision"), QStringLiteral("coarse"));
    out.insert(QStringLiteral("timezone"),
               zone.isValid() ? QString::fromUtf8(zone.id()) : QString());
    out.insert(QStringLiteral("utcOffsetMinutes"),
               zone.isValid()
                       ? zone.offsetFromUtc(QDateTime::currentDateTime()) / 60
                       : 0);
    out.insert(QStringLiteral("locale"), localeName);
    out.insert(QStringLiteral("language"), QLocale::languageToString(locale.language()));
    out.insert(QStringLiteral("country"), localeName.section(QLatin1Char('_'), 1, 1));
    out.insert(QStringLiteral("latitude"), QVariant());
    out.insert(QStringLiteral("longitude"), QVariant());
    out.insert(QStringLiteral("note"), QStringLiteral("未接入 GNSS，按系统时区 / 区域给出粗略位置"));
    return out;
}

// Wi-Fi / 蓝牙读取要起外部进程，做一层短缓存，避免应用高频调用时反复 spawn。
struct ZuiInfoCacheEntry {
    qint64 at = 0;
    QVariantMap data;
};

static QHash<QString, ZuiInfoCacheEntry> &zuiInfoCache()
{
    static QHash<QString, ZuiInfoCacheEntry> cache;
    return cache;
}

static bool zuiCachedInfo(const QString &key, QVariantMap *out)
{
    const auto it = zuiInfoCache().constFind(key);
    if (it == zuiInfoCache().constEnd())
        return false;
    if (QDateTime::currentMSecsSinceEpoch() - it->at > 4000)
        return false;
    *out = it->data;
    return true;
}

static void zuiStoreInfo(const QString &key, const QVariantMap &data)
{
    ZuiInfoCacheEntry entry;
    entry.at = QDateTime::currentMSecsSinceEpoch();
    entry.data = data;
    zuiInfoCache().insert(key, entry);
}

QVariantMap Host::systemInfoGet(const QString &appId, const QString &section)
{
    const QString id = zuiPermissionAppKey(appId);
    QString sec = section.trimmed().toLower();
    if (sec == QLatin1String("device") || sec == QLatin1String("network")
            || sec == QLatin1String("controlcenter"))
        sec = QStringLiteral("system");

    QVariantMap out;
    out.insert(QStringLiteral("section"), sec);
    out.insert(QStringLiteral("permission"), sec);
    out.insert(QStringLiteral("declared"), false);
    out.insert(QStringLiteral("granted"), false);
    out.insert(QStringLiteral("available"), false);
    out.insert(QStringLiteral("reason"), QStringLiteral("unknown-section"));

    if (sec != QLatin1String("bluetooth") && sec != QLatin1String("wifi")
            && sec != QLatin1String("location") && sec != QLatin1String("system"))
        return out;

    const QVariantMap permission = permissionGet(id, sec);
    out.insert(QStringLiteral("declared"), permission.value(QStringLiteral("declared")));
    out.insert(QStringLiteral("granted"), permission.value(QStringLiteral("granted")));
    if (!permission.value(QStringLiteral("declared")).toBool()) {
        out.insert(QStringLiteral("reason"), QStringLiteral("permission-not-declared"));
        return out;
    }
    if (!permission.value(QStringLiteral("granted")).toBool()) {
        out.insert(QStringLiteral("reason"), QStringLiteral("permission-denied"));
        return out;
    }

    QVariantMap data;
    if (sec == QLatin1String("bluetooth")) {
        if (!zuiCachedInfo(QStringLiteral("bluetooth"), &data)) {
            data = zuiBluetoothInfo();
            zuiStoreInfo(QStringLiteral("bluetooth"), data);
        }
    } else if (sec == QLatin1String("wifi")) {
        if (!zuiCachedInfo(QStringLiteral("wifi"), &data)) {
            data = zuiWifiInfo();
            zuiStoreInfo(QStringLiteral("wifi"), data);
        }
        data.insert(QStringLiteral("networkOnline"), networkOnline());
        data.insert(QStringLiteral("networkInterface"), networkInterface());
        data.insert(QStringLiteral("networkIp"), networkIp());
        data.insert(QStringLiteral("netRxBytesPerSec"), netRxBytesPerSec());
        data.insert(QStringLiteral("netTxBytesPerSec"), netTxBytesPerSec());
    } else if (sec == QLatin1String("location")) {
        data = zuiLocationInfo();
    } else {
        // ── 系统 / 控制中心状态（只读）────────────────────────
        double uptimeSec = 0;
        const QString uptime = zuiReadTextFile(QStringLiteral("/proc/uptime"));
        if (!uptime.isEmpty())
            uptimeSec = uptime.section(QLatin1Char(' '), 0, 0).toDouble();

        QVariantList volumes;
        for (const QStorageInfo &storage : QStorageInfo::mountedVolumes()) {
            if (!storage.isValid() || !storage.isReady() || storage.bytesTotal() <= 0)
                continue;
            const QString mount = storage.rootPath();
            if (mount != QLatin1String("/")
                    && !mount.startsWith(QStringLiteral("/media"))
                    && !mount.startsWith(QStringLiteral("/mnt"))
                    && !mount.startsWith(QStringLiteral("/home")))
                continue;
            QVariantMap volume;
            volume.insert(QStringLiteral("name"), storage.name());
            volume.insert(QStringLiteral("displayName"), storage.displayName());
            volume.insert(QStringLiteral("mount"), mount);
            volume.insert(QStringLiteral("fs"), storage.fileSystemType());
            volume.insert(QStringLiteral("totalBytes"), storage.bytesTotal());
            volume.insert(QStringLiteral("freeBytes"), storage.bytesAvailable());
            volume.insert(QStringLiteral("usedBytes"),
                          storage.bytesTotal() - storage.bytesAvailable());
            volume.insert(QStringLiteral("readOnly"), storage.isReadOnly());
            if (mount == QLatin1String("/"))
                volumes.prepend(volume);
            else
                volumes.append(volume);
        }

        QVariantMap battery;
        battery.insert(QStringLiteral("present"), false);
        QDir powerSupply(QStringLiteral("/sys/class/power_supply"));
        const QStringList supplies = powerSupply.entryList(QDir::Dirs | QDir::NoDotAndDotDot);
        for (const QString &name : supplies) {
            const QString base = powerSupply.filePath(name);
            if (zuiReadTextFile(base + QStringLiteral("/type")) != QLatin1String("Battery"))
                continue;
            battery.insert(QStringLiteral("present"), true);
            battery.insert(QStringLiteral("name"), name);
            battery.insert(QStringLiteral("percent"),
                           zuiReadTextFile(base + QStringLiteral("/capacity")).toInt());
            battery.insert(QStringLiteral("status"),
                           zuiReadTextFile(base + QStringLiteral("/status")));
            break;
        }

        const QTimeZone zone = QTimeZone::systemTimeZone();
        data.insert(QStringLiteral("available"), true);
        data.insert(QStringLiteral("reason"), QString());
        data.insert(QStringLiteral("product"), QSysInfo::prettyProductName());
        data.insert(QStringLiteral("kernel"),
                    QSysInfo::kernelType() + QLatin1Char(' ') + QSysInfo::kernelVersion());
        data.insert(QStringLiteral("arch"), QSysInfo::currentCpuArchitecture());
        data.insert(QStringLiteral("hostname"), QSysInfo::machineHostName());
        data.insert(QStringLiteral("uptimeSec"), uptimeSec);
        data.insert(QStringLiteral("bootTime"),
                    QDateTime::currentMSecsSinceEpoch() - qint64(uptimeSec * 1000.0));
        data.insert(QStringLiteral("cpuUsage"), cpuUsage());
        data.insert(QStringLiteral("memUsage"), memUsage());
        data.insert(QStringLiteral("memUsedMb"), memUsedMb());
        data.insert(QStringLiteral("memTotalMb"), memTotalMb());
        data.insert(QStringLiteral("temperatureC"), temperatureC());
        data.insert(QStringLiteral("networkOnline"), networkOnline());
        data.insert(QStringLiteral("networkInterface"), networkInterface());
        data.insert(QStringLiteral("networkIp"), networkIp());
        data.insert(QStringLiteral("netRxBytesPerSec"), netRxBytesPerSec());
        data.insert(QStringLiteral("netTxBytesPerSec"), netTxBytesPerSec());
        data.insert(QStringLiteral("systemVolume"), systemVolume());
        data.insert(QStringLiteral("mediaActive"),
                    linuxMediaActive() || androidMediaActive());
        data.insert(QStringLiteral("mediaTitle"),
                    linuxMediaActive() ? linuxMediaTitle() : QString());
        data.insert(QStringLiteral("mediaArtist"),
                    linuxMediaActive() ? linuxMediaArtist() : QString());
        data.insert(QStringLiteral("version"), version());
        data.insert(QStringLiteral("vendor"), vendor());
        data.insert(QStringLiteral("timezone"),
                    zone.isValid() ? QString::fromUtf8(zone.id()) : QString());
        data.insert(QStringLiteral("locale"), QLocale::system().name());
        data.insert(QStringLiteral("storage"), volumes);
        data.insert(QStringLiteral("battery"), battery);
    }

    data.insert(QStringLiteral("section"), sec);
    data.insert(QStringLiteral("permission"), sec);
    data.insert(QStringLiteral("declared"), true);
    data.insert(QStringLiteral("granted"), true);
    if (!data.contains(QStringLiteral("available")))
        data.insert(QStringLiteral("available"), true);
    if (!data.contains(QStringLiteral("reason")))
        data.insert(QStringLiteral("reason"), QString());
    return data;
}

void Host::permissionSet(const QString &appId, const QString &name,
                         const QString &key, const QVariant &value)
{
    const QString id = zuiPermissionAppKey(appId);
    const QString perm = name.trimmed();
    const QString k = key.trimmed();
    if (id.isEmpty() || perm.isEmpty())
        return;

    const QVariantMap current = permissionGet(id, perm);
    if (!current.value(QStringLiteral("declared")).toBool())
        return;

    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    const QString base = QStringLiteral("apppermissions/") + id + QLatin1Char('/')
                         + perm + QLatin1Char('/');
    if (k == QLatin1String("granted") || k == QLatin1String("banner")) {
        settings.setValue(base + k, value.toBool());
    } else if (k == QLatin1String("importance")) {
        settings.setValue(base + k, zuiPermissionImportance(value.toString()));
    } else {
        return;                         // 未知选项：不做任何事，保持前向兼容
    }
    settings.sync();
    emit permissionChanged(id, perm);
}

QVariantMap Host::permissionRequest(const QString &appId, const QString &name)
{
    const QString id = zuiPermissionAppKey(appId);
    const QString perm = name.trimmed();
    const QVariantMap current = permissionGet(id, perm);

    QVariantMap out;
    out.insert(QStringLiteral("appId"), id);
    out.insert(QStringLiteral("name"), perm);
    out.insert(QStringLiteral("declared"), current.value(QStringLiteral("declared")));
    out.insert(QStringLiteral("granted"), current.value(QStringLiteral("granted")));
    out.insert(QStringLiteral("requestId"), 0);

    if (id.isEmpty() || perm.isEmpty() || !current.value(QStringLiteral("declared")).toBool()) {
        out.insert(QStringLiteral("status"), QStringLiteral("not-declared"));
        return out;
    }
    if (current.value(QStringLiteral("granted")).toBool()) {
        out.insert(QStringLiteral("status"), QStringLiteral("granted"));
        return out;
    }

    // 只允许在第一次申请时弹窗：之后（无论允许还是拒绝）都只能去设置里改
    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    const QString base = QStringLiteral("apppermissions/") + id + QLatin1Char('/')
                         + perm + QLatin1Char('/');
    if (settings.value(base + QStringLiteral("asked"), false).toBool()) {
        out.insert(QStringLiteral("status"), QStringLiteral("must-use-settings"));
        return out;
    }

    const QString key = id + QLatin1Char('\n') + perm;
    if (m_permissionPending.contains(key)) {
        out.insert(QStringLiteral("status"), QStringLiteral("pending"));
        return out;
    }
    m_permissionPending.insert(key);

    QString appName;
    for (const QVariant &raw : m_registry) {
        const QVariantMap app = raw.toMap();
        if (app.value(QStringLiteral("kind")).toString() != QLatin1String("zui"))
            continue;
        if (app.value(QStringLiteral("settingsId")).toString() != id)
            continue;
        appName = app.value(QStringLiteral("name")).toString();
        break;
    }
    if (appName.isEmpty())
        appName = id;

    out.insert(QStringLiteral("status"), QStringLiteral("pending"));
    emit permissionRequested(id, perm, appName);
    return out;
}

void Host::permissionReply(const QString &appId, const QString &name, bool granted)
{
    const QString id = zuiPermissionAppKey(appId);
    const QString perm = name.trimmed();
    if (id.isEmpty() || perm.isEmpty())
        return;

    const QVariantMap current = permissionGet(id, perm);
    if (!current.value(QStringLiteral("declared")).toBool())
        return;

    QSettings settings(QStringLiteral("ZCarPlay"), QStringLiteral("shell"));
    const QString base = QStringLiteral("apppermissions/") + id + QLatin1Char('/')
                         + perm + QLatin1Char('/');
    settings.setValue(base + QStringLiteral("granted"), granted);
    settings.setValue(base + QStringLiteral("asked"), true);
    settings.sync();

    m_permissionPending.remove(id + QLatin1Char('\n') + perm);
    emit permissionChanged(id, perm);
    emit permissionDecided(id, perm, granted);
}

bool Host::pushAppNotification(const QString &appId, const QString &title,
                               const QString &body, const QString &icon)
{
    const QString id = zuiPermissionAppKey(appId);
    const QVariantMap permission = permissionGet(id, QStringLiteral("notifications"));
    if (!permission.value(QStringLiteral("declared")).toBool()
            || !permission.value(QStringLiteral("granted")).toBool())
        return false;
    if (title.trimmed().isEmpty() && body.trimmed().isEmpty())
        return false;

    const QString importance =
            zuiPermissionImportance(permission.value(QStringLiteral("importance")).toString());
    QVariantMap payload;
    payload.insert(QStringLiteral("title"), title);
    payload.insert(QStringLiteral("body"), body);
    payload.insert(QStringLiteral("icon"),
                   icon.trimmed().isEmpty() ? QStringLiteral("info") : icon);
    payload.insert(QStringLiteral("importance"), importance);
    // 低重要程度按"静默"处理：只进消息中心，不弹横幅
    payload.insert(QStringLiteral("banner"),
                   permission.value(QStringLiteral("banner")).toBool()
                       && importance != QLatin1String("low"));
    payload.insert(QStringLiteral("time"), QDateTime::currentMSecsSinceEpoch());
    emit appNotification(id, payload);
    return true;
}

// ── 本机 AI：转发到 AiService ──────────────────────────────────
QString Host::aiAsk(const QString &appId, const QString &prompt, const QVariantMap &opts)
{
    if (!m_ai)
        return QString();
    return m_ai->ask(appId, prompt, opts);
}

void Host::aiCancel(const QString &requestId)
{
    if (m_ai)
        m_ai->cancel(requestId);
}

QVariantMap Host::aiStatus() const
{
    return m_ai ? m_ai->status() : QVariantMap();
}

QVariantList Host::aiContexts() const
{
    return m_ai ? m_ai->contexts() : QVariantList();
}

QVariantMap Host::aiContextInfo(const QString &appId) const
{
    return m_ai ? m_ai->contextInfo(appId) : QVariantMap();
}

void Host::aiClearContext(const QString &appId)
{
    if (m_ai)
        m_ai->clearContext(appId);
}

void Host::aiPrewarm(const QString &appId)
{
    if (m_ai)
        m_ai->prewarm(appId);
}

void Host::aiClearWarm(const QString &appId)
{
    if (m_ai)
        m_ai->clearWarm(appId);
}

QVariantMap Host::aiWarmInfo(const QString &appId) const
{
    return m_ai ? m_ai->warmInfo(appId) : QVariantMap();
}

void Host::aiSetModelActive(const QString &model, bool active)
{
    if (m_ai)
        m_ai->setModelActive(model, active);
}

void Host::aiSetIdleSeconds(int seconds)
{
    if (m_ai)
        m_ai->setIdleSeconds(seconds);
}

// ── 语音唤醒：与 models/ 下的检测运行时配合 ────────────────────
// 运行时是独立进程（numpy + onnxruntime + 麦克风），UI 线程只读 stdout：
//   READY            → 模型加载完成，开始监听
//   WAKE <prob>      → 检测到唤醒词
//   ERROR ...        → 依赖缺失 / 麦克风不可用（如实置 unavailable）
QString Host::modelsDir() const
{
    const auto usable = [](const QString &dir) {
        return !dir.isEmpty()
                && QFileInfo::exists(dir + QStringLiteral("/wake/wake_runtime.py"));
    };
    const QString envDir = qEnvironmentVariable("ZC_MODELS_DIR");
    if (usable(envDir))
        return envDir;
    const QString zui = qEnvironmentVariable("ZC_ZUI_DIR");
    if (!zui.isEmpty()) {
        const QString dir = QDir::cleanPath(zui + QStringLiteral("/../models"));
        if (usable(dir))
            return dir;
    }
    const QStringList candidates = {
        QCoreApplication::applicationDirPath() + QStringLiteral("/models"),
        QCoreApplication::applicationDirPath() + QStringLiteral("/../models"),
        QStringLiteral("/opt/zcarplay/models")
    };
    for (const QString &dir : candidates) {
        if (usable(dir))
            return QDir::cleanPath(dir);
    }
    return QString();
}

QString Host::wakePython() const
{
    // 允许用独立 venv（依赖较多，不建议污染系统 python）
    const QString env = qEnvironmentVariable("ZC_WAKE_PYTHON");
    if (!env.isEmpty() && QFileInfo(env).isExecutable())
        return env;
    const QString models = modelsDir();
    if (!models.isEmpty()) {
        const QString bundled = models + QStringLiteral("/.venv/bin/python3");
        if (QFileInfo(bundled).isExecutable())
            return bundled;
    }
    return QStandardPaths::findExecutable(QStringLiteral("python3"));
}

void Host::setVoiceWakeStatus(const QString &status)
{
    if (m_voiceWakeStatus == status)
        return;
    m_voiceWakeStatus = status;
    emit voiceWakeStatusChanged();
}

void Host::startVoiceWake()
{
    if (m_wakeProc)
        return;
    const QString models = modelsDir();
    const QString script = models + QStringLiteral("/wake/wake_runtime.py");
    if (models.isEmpty() || !QFileInfo::exists(script)) {
        qWarning("[Host] 语音唤醒：找不到 models/wake/wake_runtime.py");
        setVoiceWakeStatus(QStringLiteral("unavailable"));
        return;
    }
    const QString python = wakePython();
    if (python.isEmpty()) {
        qWarning("[Host] 语音唤醒：找不到 python3");
        setVoiceWakeStatus(QStringLiteral("unavailable"));
        return;
    }

    QProcess *proc = new QProcess(this);
    m_wakeProc = proc;
    m_wakeBuffer.clear();
    proc->setProcessChannelMode(QProcess::SeparateChannels);

    connect(proc, &QProcess::readyReadStandardOutput, this, [this, proc]() {
        m_wakeBuffer += proc->readAllStandardOutput();
        int nl = -1;
        while ((nl = m_wakeBuffer.indexOf('\n')) >= 0) {
            const QString line = QString::fromLocal8Bit(m_wakeBuffer.left(nl)).trimmed();
            m_wakeBuffer.remove(0, nl + 1);
            if (line == QLatin1String("READY")) {
                setVoiceWakeStatus(QStringLiteral("running"));
            } else if (line.startsWith(QLatin1String("WAKE"))) {
                bool ok = false;
                const double prob = line.mid(4).trimmed().toDouble(&ok);
                emit wakeWordDetected(ok ? prob : 1.0);
            } else if (line.startsWith(QLatin1String("ERROR"))) {
                qWarning("[Host] 语音唤醒: %s", qPrintable(line));
                setVoiceWakeStatus(QStringLiteral("unavailable"));
            }
        }
        if (m_wakeBuffer.size() > 8192)
            m_wakeBuffer.clear();
    });
    connect(proc, &QProcess::readyReadStandardError, this, [this, proc]() {
        const QByteArray err = proc->readAllStandardError().trimmed();
        if (!err.isEmpty())
            qInfo("[wake] %s", err.constData());
    });

    const auto failed = [this, proc]() {
        if (m_wakeProc != proc)
            return;
        m_wakeProc = nullptr;
        setVoiceWakeStatus(QStringLiteral("unavailable"));
        proc->deleteLater();
    };
    connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, [failed](int, QProcess::ExitStatus) { failed(); });
    connect(proc, &QProcess::errorOccurred,
            this, [failed](QProcess::ProcessError) { failed(); });

    setVoiceWakeStatus(QStringLiteral("starting"));
    qInfo("[Host] 语音唤醒：启动检测进程（%s）", qPrintable(python));
    proc->start(python, {script, QStringLiteral("--model-dir"), models,
                         QStringLiteral("--threshold"), QStringLiteral("0.5")});
}

void Host::stopVoiceWake()
{
    QProcess *proc = m_wakeProc;
    m_wakeProc = nullptr;
    if (proc) {
        proc->disconnect(this);
        proc->kill();
        proc->deleteLater();
    }
    m_wakeBuffer.clear();
    setVoiceWakeStatus(QStringLiteral("off"));
}

void Host::setVoiceWakeEnabled(bool on)
{
    if (on)
        startVoiceWake();
    else
        stopVoiceWake();
}

void Host::simulateWakeWord()
{
    // 仅调试：没有麦克风的环境（CI / WSL）用它验证提示 UI
    emit wakeWordDetected(1.0);
}

QString Host::openwithPath()
{
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::GenericConfigLocation)
                        + QStringLiteral("/zcarplay");
    QDir().mkpath(dir);
    return dir + QStringLiteral("/openwith.json");
}

QVariantMap Host::assocAll()
{
    QFile f(openwithPath());
    if (f.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QJsonParseError err;
        const QJsonDocument doc = QJsonDocument::fromJson(f.readAll(), &err);
        if (err.error == QJsonParseError::NoError && doc.isObject())
            return doc.object().toVariantMap();
    }

    // 内置默认表：常见图片/音频/视频 → media（图片走文件管理器预览，音视频走媒体 App）
    QVariantMap def;
    static const QStringList mediaExts = {
        QStringLiteral("png"), QStringLiteral("jpg"), QStringLiteral("jpeg"),
        QStringLiteral("gif"), QStringLiteral("webp"), QStringLiteral("bmp"),
        QStringLiteral("mp3"), QStringLiteral("m4a"), QStringLiteral("aac"),
        QStringLiteral("flac"), QStringLiteral("wav"), QStringLiteral("ogg"),
        QStringLiteral("opus"), QStringLiteral("mp4"), QStringLiteral("mkv"),
        QStringLiteral("webm"), QStringLiteral("mov"), QStringLiteral("avi")
    };
    for (const QString &ext : mediaExts)
        def.insert(ext, QStringLiteral("media"));

    QFile w(openwithPath());
    if (w.open(QIODevice::WriteOnly | QIODevice::Text))
        w.write(QJsonDocument(QJsonObject::fromVariantMap(def)).toJson(QJsonDocument::Indented));
    return def;
}

bool Host::assocSet(const QString &ext, const QString &appId)
{
    const QString key = ext.trimmed().toLower();
    if (key.isEmpty())
        return false;
    QVariantMap map = assocAll();
    if (appId.trimmed().isEmpty())
        map.remove(key);
    else
        map.insert(key, appId.trimmed());

    QFile w(openwithPath());
    if (!w.open(QIODevice::WriteOnly | QIODevice::Text))
        return false;
    w.write(QJsonDocument(QJsonObject::fromVariantMap(map)).toJson(QJsonDocument::Indented));
    return true;
}

bool Host::launchWithFile(const QString &exec, const QString &filePath)
{
    if (!isBrowsablePath(filePath))
        return false;
    // 与 launchApp 走同一套校验：否则 "bash -c id" 这类 exec 可借「用…打开」绕过白名单。
    QString program;
    QStringList args;
    if (!resolveLaunchCommand(exec, program, args))
        return false;
    args << QFileInfo(filePath).absoluteFilePath();   // 文件路径作为独立参数，空格安全
    return launchProcess(program, args);
}
