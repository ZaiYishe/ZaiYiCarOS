#pragma once

#include <QElapsedTimer>
#include <QEvent>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QObject>
#include <QPointF>
#include <QPointer>
#include <QProcess>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>
#include <QTimer>

#include <functional>

QT_BEGIN_NAMESPACE
class QWindow;
QT_END_NAMESPACE

class AiService;
class BluetoothAgent;

// ── 出品信息 ───────────────────────────────────────────────
// 版本号的唯一权威来源是 CMakeLists 的 project(... VERSION ...)，
// 由构建系统注入成 ZC_VERSION（直接用编译器单独编译本文件时给个兜底值）。
#ifndef ZC_VERSION
#define ZC_VERSION "0.0.0"
#endif

// 出品方：界面「关于」、--version、/etc/zcarplay-release 共用这一份文案
inline const char *zcVendor() { return "Zaiyi© 载异社"; }

/*!
    Host —— 暴露给 QML 的平台能力（context property 名：Host）

    系统负载  : /proc/stat、/proc/meminfo、/sys/class/thermal
    设置持久化: QSettings
    U 盘扫描  : 在挂载点里找 Carplay_App 目录
    安装      : .deb / .rpm / .AppImage / .tar.gz 走 Linux，.apk 走 Waydroid
*/
class Host : public QObject
{
    Q_OBJECT

    Q_PROPERTY(double cpuUsage READ cpuUsage NOTIFY statsChanged)
    Q_PROPERTY(double memUsage READ memUsage NOTIFY statsChanged)
    Q_PROPERTY(double memUsedMb READ memUsedMb NOTIFY statsChanged)
    Q_PROPERTY(double memTotalMb READ memTotalMb NOTIFY statsChanged)
    Q_PROPERTY(double temperatureC READ temperatureC NOTIFY statsChanged)

    // ── 网络 ────────────────────────────────────────────────
    // 默认路由所在网卡（eth0 / wlan0 …）与实时吞吐。
    // 控制中心的网络卡片用它们画状态和流量折线。
    Q_PROPERTY(bool networkOnline READ networkOnline NOTIFY networkChanged)
    Q_PROPERTY(QString networkInterface READ networkInterface NOTIFY networkChanged)
    Q_PROPERTY(QString networkIp READ networkIp NOTIFY networkChanged)
    Q_PROPERTY(double netRxBytesPerSec READ netRxBytesPerSec NOTIFY networkChanged)
    Q_PROPERTY(double netTxBytesPerSec READ netTxBytesPerSec NOTIFY networkChanged)

    // 成品版本 / 出品方（常量；界面「关于」显示的就是这两个）
    Q_PROPERTY(QString version READ version CONSTANT)
    Q_PROPERTY(QString vendor READ vendor CONSTANT)

    // 开发者模式：只有带 ZC_DEV=1 启动时才为真。
    // 本机 AI 对普通用户完全隐形（没有独立应用、设置里也没有入口），
    // 开发者模式下设置中心才会多出「AI」调试页。
    Q_PROPERTY(bool developerMode READ developerMode CONSTANT)

    // Android 侧（Waydroid）状态：unsupported / notinstalled / stopped / running
    Q_PROPERTY(QString waydroidState READ waydroidState NOTIFY waydroidStateChanged)

    // 安卓应用列表：只吐缓存，永不阻塞 UI。
    // 真正的扫描在后台异步做，完成后发 waydroidAppsChanged。
    Q_PROPERTY(QVariantList waydroidApps READ waydroidApps NOTIFY waydroidAppsChanged)

    // 安卓启动进度 [0,1] 与阶段：unsupported / notinstalled / idle /
    // starting（会话拉起中）/ booting（安卓开机中）/ ready（开机完成，服务就绪中）/
    // display（服务就绪但画面还没出来）/ running（应用真的能跑起来了）。
    //
    // ★ 判据是"应用能真的显示出来"，不是"pm 能应答"：
    //   pm 应答只说明 system_server 起来了，实测此时应用虽然在安卓里 resume 了，
    //   画面却可能一个像素都到不了桌面。所以最后一步必须等
    //   安卓的显示表面在我们的合成器上真的有了内容（notifySurfaceContent）。
    Q_PROPERTY(double androidBootProgress READ androidBootProgress NOTIFY androidBootProgressChanged)
    Q_PROPERTY(QString androidPhase READ androidPhase NOTIFY androidBootProgressChanged)
    Q_PROPERTY(QString androidPhaseDetail READ androidPhaseDetail NOTIFY androidBootProgressChanged)
    // 加载到 90% 并等完设定秒数后，把「启动进度」从 Dock 上撤掉（避免永远停在 90%）
    Q_PROPERTY(bool androidBootPromptMuted READ androidBootPromptMuted
               NOTIFY androidBootPromptMutedChanged)

    // ── 系统安装 ────────────────────────────────────────────
    // 出厂镜像里体积大的系统文件以压缩层（payload）形式存放，首次开机由
    // system/install/install-system.sh 解压落盘，装完写标记，之后开机跳过。
    // 开发环境没有安装脚本，一律视为"已安装"，dev-run 的行为保持不变。
    Q_PROPERTY(bool systemInstalled READ systemInstalled NOTIFY systemInstallChanged)
    Q_PROPERTY(bool systemInstalling READ systemInstalling NOTIFY systemInstallChanged)
    Q_PROPERTY(double systemInstallPercent READ systemInstallPercent NOTIFY systemInstallChanged)
    Q_PROPERTY(QString systemInstallPhase READ systemInstallPhase NOTIFY systemInstallChanged)
    Q_PROPERTY(QString systemInstallDetail READ systemInstallDetail NOTIFY systemInstallChanged)
    Q_PROPERTY(QString systemInstallError READ systemInstallError NOTIFY systemInstallChanged)

    // ── 系统更新（保留用户数据的增量更新）──────────────────
    // 更新包（*.zcupd）由 system/make-update.sh 生成；安装器只替换
    // build/system/desk/zui 四个运行时目录，不触碰 home、models、
    // Waydroid 用户数据与已安装应用。检查与安装都异步执行。
    Q_PROPERTY(bool systemUpdateChecking READ systemUpdateChecking NOTIFY systemUpdateChanged)
    Q_PROPERTY(bool systemUpdating READ systemUpdating NOTIFY systemUpdateChanged)
    Q_PROPERTY(double systemUpdatePercent READ systemUpdatePercent NOTIFY systemUpdateChanged)
    Q_PROPERTY(QString systemUpdatePhase READ systemUpdatePhase NOTIFY systemUpdateChanged)
    Q_PROPERTY(QString systemUpdateDetail READ systemUpdateDetail NOTIFY systemUpdateChanged)
    Q_PROPERTY(QString systemUpdateError READ systemUpdateError NOTIFY systemUpdateChanged)
    Q_PROPERTY(QVariantMap systemUpdateCandidate READ systemUpdateCandidate NOTIFY systemUpdateChanged)

    // 语音唤醒运行时状态：off / starting / running / unavailable
    Q_PROPERTY(QString voiceWakeStatus READ voiceWakeStatus NOTIFY voiceWakeStatusChanged)

    // U 盘里的音视频文件（媒体 App 用）；后台异步扫描，完成后发 usbMediaChanged
    Q_PROPERTY(QVariantList usbMedia READ usbMedia NOTIFY usbMediaChanged)

    // Linux 侧系统音量 [0,1]（PipeWire / wpctl 实测；-1 表示未知）
    Q_PROPERTY(double systemVolume READ systemVolume NOTIFY systemVolumeChanged)

    // Linux 侧外部播放器（MPRIS）状态，供 Dock 胶囊的"一般播放"形态使用
    Q_PROPERTY(bool linuxMediaActive READ linuxMediaActive NOTIFY linuxMediaChanged)
    Q_PROPERTY(QString linuxMediaTitle READ linuxMediaTitle NOTIFY linuxMediaChanged)
    Q_PROPERTY(QString linuxMediaArtist READ linuxMediaArtist NOTIFY linuxMediaChanged)

    // 安卓侧媒体播放状态（尽力而为，探测不到就保持上一次）
    Q_PROPERTY(bool androidMediaActive READ androidMediaActive NOTIFY androidMediaChanged)

    // ── 蓝牙（BlueZ / D-Bus）──────────────────────────────
    // 设置页的「蓝牙」页用前 6 项做配对界面；媒体 App 用后 8 项做蓝牙音乐页。
    // 所有状态都来自系统总线上 org.bluez 的实测数据；BlueZ 不存在时 available
    // 为 false，界面如实提示「未检测到蓝牙服务」，不伪造设备列表。
    Q_PROPERTY(bool bluetoothAvailable READ bluetoothAvailable NOTIFY bluetoothChanged)
    Q_PROPERTY(bool bluetoothPowered READ bluetoothPowered NOTIFY bluetoothChanged)
    Q_PROPERTY(bool bluetoothDiscovering READ bluetoothDiscovering NOTIFY bluetoothChanged)
    Q_PROPERTY(QVariantList bluetoothDevices READ bluetoothDevices NOTIFY bluetoothChanged)
    Q_PROPERTY(QString bluetoothBusy READ bluetoothBusy NOTIFY bluetoothChanged)
    Q_PROPERTY(QString bluetoothError READ bluetoothError NOTIFY bluetoothChanged)
    Q_PROPERTY(QString bluetoothAudioDevice READ bluetoothAudioDevice NOTIFY bluetoothChanged)
    // 配对窗口是否打开（可发现 + 可配对），超时后自动关闭。
    // 开机不再无条件可被发现，只有用户点「配对新设备」时才置 true。
    Q_PROPERTY(bool bluetoothPairingArmed READ bluetoothPairingArmed
               NOTIFY bluetoothPairingArmedChanged)
    Q_PROPERTY(bool bluetoothMediaActive READ bluetoothMediaActive NOTIFY bluetoothMediaChanged)
    Q_PROPERTY(QString bluetoothMediaTitle READ bluetoothMediaTitle NOTIFY bluetoothMediaChanged)
    Q_PROPERTY(QString bluetoothMediaArtist READ bluetoothMediaArtist NOTIFY bluetoothMediaChanged)
    Q_PROPERTY(QString bluetoothMediaAlbum READ bluetoothMediaAlbum NOTIFY bluetoothMediaChanged)
    Q_PROPERTY(QString bluetoothMediaStatus READ bluetoothMediaStatus NOTIFY bluetoothMediaChanged)
    Q_PROPERTY(int bluetoothMediaPosition READ bluetoothMediaPosition NOTIFY bluetoothMediaChanged)
    Q_PROPERTY(int bluetoothMediaDuration READ bluetoothMediaDuration NOTIFY bluetoothMediaChanged)

public:
    explicit Host(const QString &waylandSocketName, QObject *parent = nullptr,
                    bool headless = false);

    double cpuUsage() const { return m_cpuUsage; }
    double memUsage() const { return m_memUsage; }
    double memUsedMb() const { return m_memUsedMb; }
    double memTotalMb() const { return m_memTotalMb; }
    double temperatureC() const { return m_temperatureC; }
    bool networkOnline() const { return m_networkOnline; }
    QString networkInterface() const { return m_networkInterface; }
    QString networkIp() const { return m_networkIp; }
    double netRxBytesPerSec() const { return m_netRxBytesPerSec; }
    double netTxBytesPerSec() const { return m_netTxBytesPerSec; }
    QString version() const { return QString::fromUtf8(ZC_VERSION); }
    QString vendor() const { return QString::fromUtf8(zcVendor()); }
    bool developerMode() const
    {
        const QString v = QString::fromLocal8Bit(qgetenv("ZC_DEV")).trimmed().toLower();
        return v == QLatin1String("1") || v == QLatin1String("true") || v == QLatin1String("yes");
    }
    QString waydroidState() const { return m_waydroidState; }
    QVariantList waydroidApps() const { return m_androidAppsCache; }
    double androidBootProgress() const { return m_androidBootProgress; }
    QString androidPhase() const { return m_androidPhase; }
    QString androidPhaseDetail() const { return m_androidPhaseDetail; }
    bool androidBootPromptMuted() const { return m_androidBootPromptMuted; }
    bool systemInstalled() const { return m_systemInstalled; }
    bool systemInstalling() const { return m_systemInstalling; }
    double systemInstallPercent() const { return m_systemInstallPercent; }
    QString systemInstallPhase() const { return m_systemInstallPhase; }
    QString systemInstallDetail() const { return m_systemInstallDetail; }
    QString systemInstallError() const { return m_systemInstallError; }
    bool systemUpdateChecking() const { return m_systemUpdateChecking; }
    bool systemUpdating() const { return m_systemUpdating; }
    double systemUpdatePercent() const { return m_systemUpdatePercent; }
    QString systemUpdatePhase() const { return m_systemUpdatePhase; }
    QString systemUpdateDetail() const { return m_systemUpdateDetail; }
    QString systemUpdateError() const { return m_systemUpdateError; }
    QVariantMap systemUpdateCandidate() const { return m_systemUpdateCandidate; }
    QString voiceWakeStatus() const { return m_voiceWakeStatus; }
    QVariantList usbMedia() const { return m_usbMedia; }
    double systemVolume() const { return m_systemVolume; }
    bool linuxMediaActive() const { return m_linuxMediaActive; }
    QString linuxMediaTitle() const { return m_linuxMediaTitle; }
    QString linuxMediaArtist() const { return m_linuxMediaArtist; }
    bool androidMediaActive() const { return m_androidMediaActive; }
    bool bluetoothAvailable() const { return m_btAvailable; }
    bool bluetoothPowered() const { return m_btPowered; }
    bool bluetoothDiscovering() const { return m_btDiscovering; }
    QVariantList bluetoothDevices() const { return m_btDevices; }
    QString bluetoothBusy() const { return m_btBusy; }
    QString bluetoothError() const { return m_btError; }
    QString bluetoothAudioDevice() const { return m_btAudioDevice; }
    bool bluetoothPairingArmed() const { return m_btPairingArmed; }
    bool bluetoothMediaActive() const { return m_btMediaActive; }
    QString bluetoothMediaTitle() const { return m_btMediaTitle; }
    QString bluetoothMediaArtist() const { return m_btMediaArtist; }
    QString bluetoothMediaAlbum() const { return m_btMediaAlbum; }
    QString bluetoothMediaStatus() const { return m_btMediaStatus; }
    int bluetoothMediaPosition() const { return m_btMediaPosition; }
    int bluetoothMediaDuration() const { return m_btMediaDuration; }

    // 供 `zc-desktop --android-icon <包名>` 子进程模式使用（把图标抽取挪出 UI 线程）
    QString resolveAndroidIcon(const QString &package) const;

    Q_INVOKABLE QString getString(const QString &key, const QString &def = QString()) const;
    Q_INVOKABLE void setString(const QString &key, const QString &value);

    /*!
      本机独立安全服务的 JSON-RPC 桥。

      action: status / levels / setLevel / policyCheck / checkInstall /
              verify / scan / refreshPolicy / policy / audit
      返回安全服务给出的结果表；服务缺失时返回 ok=false，安装流程会失败关闭。
    */
    Q_INVOKABLE QVariantMap securityApply(const QString &action,
                                          const QVariantMap &args = QVariantMap());

    Q_INVOKABLE QVariantList scanUsbPackages();
    Q_INVOKABLE void install(const QString &path, const QString &kind);
    // 按扩展名自动判断类型（Agent / CLI 用，省得调用方复制一份 kindForFile）
    Q_INVOKABLE void installAuto(const QString &path);
    Q_INVOKABLE void uninstallApp(const QString &id);
    Q_INVOKABLE QVariantList installedApps() const;
    Q_INVOKABLE bool launchApp(const QString &exec);

    /*!
      应用存储管理（设置 → 应用 → 应用详情）。

      存储被拆成三部分，只有"应用本体"在卸载时才释放：
        · appBytes   应用本体（安装目录 / 包文件），不可单独删除
        · dataBytes  应用数据（~/.local/share/zcarplay/appdata/<id>，含设置）
        · cacheBytes 缓存（~/.cache/zcarplay/appdata/<id>），可安全重建
      安卓应用的数据在 Waydroid 内部，通过 `pm clear` 清除；
      其它系统包（deb / rpm 等）的数据目录不由本系统托管，返回 -1（未知）。
    */
    Q_INVOKABLE QVariantMap appStorageInfo(const QString &id) const;
    // scope: "data" | "cache" | "ai" | "all"；返回是否已经开始清理
    Q_INVOKABLE bool clearAppStorage(const QString &id, const QString &scope);

    /*!
      应用自己的数据 / 缓存目录（自动创建，ZUI 应用写入后会被计入存储管理）。

      传入 manifest.id（也接受注册表 id，如 "zui:dev.zcarplay.notes"）。
      系统按 <settingsId> 隔离目录，不同应用互不可见；清空应用数据时一并删除。
    */
    Q_INVOKABLE QString appDataDir(const QString &appId) const;
    Q_INVOKABLE QString appCacheDir(const QString &appId) const;

    // Waydroid
    Q_INVOKABLE void waydroidStartSession();
    Q_INVOKABLE void waydroidStopSession();
    Q_INVOKABLE QVariantList waydroidAppsBlocking();   // 仅调试用：会阻塞
    Q_INVOKABLE bool waydroidLaunch(const QString &package);

    /*!
        安卓应用退到后台时由 QML 调用（ZUI 回主页 / 打开内置应用）。

        规则：15 秒内没有重新打开同一个应用，就 force-stop 它 ——
        保证 Android 里不留后台占用，下次切换别的应用时不会串台；
        期间重新打开则取消倒计时，快速切回不会冷启动。
    */
    Q_INVOKABLE void waydroidAppLeftForeground();
    Q_INVOKABLE void waydroidKey(const QString &name);

    /*!
        把安卓自己的"屏幕尺寸"对齐到它当前占据的槽位（传 0 表示恢复原生尺寸）。

        安卓在单窗口模式下是一整块表面，Android 内部并不知道桌面窗口 / 槽位变了。
        改 DisplayInfo（`wm size`）等于让安卓以为屏幕尺寸变了，它会走正常的配置变更、
        按新尺寸重新布局 —— 这正是安卓自带的能力，也是全工程唯一的动态分辨率通道。
        异步执行，完成后发 androidDisplayResized，失败则报 0（当作没改过）。
    */
    Q_INVOKABLE void waydroidSetDisplaySize(int width, int height);

    // ── ZUI 应用设置（声明式接入系统设置中心）────────────────
    // 应用在 manifest.json 的 settings 里声明配置项，值统一存在 shell 配置里。
    // 应用侧用 ZUI 的 AppSettings 单例读写，系统设置中心用它渲染控件。
    Q_INVOKABLE QVariant appSettingGet(const QString &appId, const QString &key,
                                       const QVariant &def = QVariant());
    Q_INVOKABLE void appSettingSet(const QString &appId, const QString &key,
                                   const QVariant &value);

    // ── ZUI 应用权限（声明式，系统设置中心统一管理）──────────
    // 应用在 manifest.json 的 permissions 里声明权限；用户可在设置中心
    // 随时启用 / 关闭并调整权限选项，运行中的应用通过 ZUI Permissions 读到最新值。
    /*!
        查询某应用某项权限的当前状态。

        返回：{ name, declared, granted, standard, sensitive, banner, importance }
        · declared  : manifest 有没有声明这项权限（系统级设备权限由系统自动挂载）
        · granted   : 用户是否授权（未声明恒为 false）
        · standard  : 是否为系统内置的标准权限
        · sensitive : 是否为敏感权限（蓝牙 / 无线网络 / 定位）
        · banner    : 通知权限专用，是否允许横幅
        · importance: 通知权限专用，low / default / high

        标准权限目录：
        · notifications 通知中心（manifest 声明，缺省授权）
        · bluetooth     蓝牙（所有 ZUI 应用自动挂载，缺省拒绝）
        · wifi          无线网络（所有 ZUI 应用自动挂载，缺省拒绝）
        · location      定位（所有 ZUI 应用自动挂载，缺省拒绝）
        · system        系统 / 控制中心状态（所有 ZUI 应用自动挂载，缺省拒绝）

        未声明或 appId 不存在时返回 declared=false 的完整结构，方便 QML 直接读字段。
    */
    Q_INVOKABLE QVariantMap permissionGet(const QString &appId, const QString &name);

    /*!
        读取受权限保护的系统详细信息（只读，不做任何系统控制）。

        section 支持 bluetooth / wifi / location / system（device、network
        为 system 的别名）。返回结构固定包含：
        { section, permission, declared, granted, available, reason, ...数据 }

        · 未声明 / 未授权时不会返回任何数据字段，reason 为
          permission-not-declared / permission-denied；
        · 已授权但当前环境取不到数据时 available=false，reason 说明原因；
        · 只有 granted=true 且 available=true 时应用才能读到详细信息。
    */
    Q_INVOKABLE QVariantMap systemInfoGet(const QString &appId, const QString &section);

    /*!
        写入权限选项。key 仅接受 granted / banner / importance，
        未知 key、未声明的权限会被忽略；写入后发 permissionChanged。
    */
    Q_INVOKABLE void permissionSet(const QString &appId, const QString &name,
                                   const QString &key, const QVariant &value);

    /*!
        应用首次申请某项权限（确认弹窗由 Shell 负责）。

        · 已授权        → status=granted，不弹窗
        · manifest 未声明 → status=not-declared，不弹窗
        · 已经申请过一次 → status=must-use-settings，不再弹窗，
                           后续只能去「设置 → 应用设置」里修改
        · 首次申请      → status=pending，发 permissionRequested，
                           Shell 弹窗后由 permissionReply() 落盘

        返回：{ appId, name, status, declared, granted, requestId }
    */
    Q_INVOKABLE QVariantMap permissionRequest(const QString &appId, const QString &name);

    //! Shell 权限弹窗的用户选择：记录"已申请过"并落盘 granted，然后发 permissionDecided
    Q_INVOKABLE void permissionReply(const QString &appId, const QString &name, bool granted);

    /*!
        应用投递一条通知。Host 侧统一校验通知权限：未声明 / 未授权直接丢弃。
        通过后发 appNotification(appId, payload)，由 Shell 消息中心负责展示。

        payload: { title, body, icon, importance, banner, time }
    */
    Q_INVOKABLE bool pushAppNotification(const QString &appId, const QString &title,
                                         const QString &body, const QString &icon);

    // ── 语音唤醒 ────────────────────────────────────────
    /*! 开 / 关唤醒检测（Settings 的独立开关调用它）。 */
    Q_INVOKABLE void setVoiceWakeEnabled(bool on);
    /*! 仅调试：直接模拟一次唤醒（没有麦克风的环境用来验证提示 UI）。 */
    Q_INVOKABLE void simulateWakeWord();

    // ── 屏幕键盘 / 文本输入 ───────────────────────────────
    // 把按键注入合成器的默认 seat，交给当前获得键盘焦点的客户端
    // （Linux 原生应用与安卓应用都走这条路径）。qtKey 用 Qt::Key 值，
    // 需要输入 Unicode 字符时用 Qt::Key(0x01000000 + 码点)。
    Q_INVOKABLE void sendKey(int qtKey, bool pressed);
    Q_INVOKABLE void setWaylandSeat(QObject *seat);

    // ── 模拟触控：QPA 通道注入触控事件 ────────────────────
    // 与 AgentBridge 同一条路径（QWindowSystemInterface），
    // 内置 QML 界面与 Wayland 客户端都能命中，体验与真实触控一致。
    /*! 注册事件窗口（Main.qml 传入根窗口）。返回是否注册成功。 */
    Q_INVOKABLE bool setEventWindow(QObject *window);
    /*!
        注入一次滑动：按下 → 按 OutCubic 缓动分步 move → 抬起。
        坐标是窗口像素坐标；durationMs 为总时长（120~1200ms 钳制）。
        返回 false 表示没有事件窗口或上一次滑动尚未结束。
    */
    Q_INVOKABLE bool injectSwipe(double x1, double y1, double x2, double y2,
                                 int durationMs);
    /*!
        注入一次点击：按下 → 停留 holdMs → 抬起（辅助触控的 OK / 确定键）。
        坐标同为窗口像素坐标。返回 false 表示没有事件窗口或上一次注入未结束。
    */
    Q_INVOKABLE bool injectClick(double x, double y, int holdMs = 70);

    // 合成器里的客户端表面"有没有真的画出东西"。
    // 这是判断"安卓应用能不能显示"的硬证据：pm 能应答 ≠ 画面能出来。
    Q_INVOKABLE void notifySurfaceContent(const QString &appId, bool hasContent);

    // ── 系统安装 ──────────────────────────────────────────
    /*!
        开始首次开机安装（重复调用无副作用）。
        进度通过 systemInstallPercent / systemInstallPhase / systemInstallDetail
        实时反映；安装成功后本进程退出，由 systemd 重新拉起并直接进桌面。
    */
    Q_INVOKABLE void startSystemInstall();

    /*!
        系统更新（保留用户数据）

        scanSystemUpdates() 扫描 U 盘 Carplay_App 与 /var/lib/zcarplay/updates
        下的 *.zcupd，返回 {name,path,sizeBytes,sizeText} 列表。
        checkSystemUpdate() 异步读取包内 manifest，结果写入 systemUpdateCandidate
        （version/arch/compatible/newer/sizeText/notes/ok/error…）。
        applySystemUpdate() 异步安装，进度走 systemUpdatePhase/Detail/Percent；
        成功后本进程退出，由 systemd 重新拉起桌面，用户数据与安卓子系统保持不变。
    */
    Q_INVOKABLE QVariantList scanSystemUpdates();
    Q_INVOKABLE void checkSystemUpdate(const QString &path);
    Q_INVOKABLE void applySystemUpdate(const QString &path);
    Q_INVOKABLE void clearSystemUpdate();

    // ── 媒体 / 音量 ──────────────────────────────────────
    Q_INVOKABLE void refreshUsbMedia();          // 异步扫描 U 盘音视频
    Q_INVOKABLE void systemVolumeStep(int deltaPercent);
    Q_INVOKABLE void systemVolumeSet(double value);
    Q_INVOKABLE void systemVolumeToggleMute();
    Q_INVOKABLE void mprisCommand(const QString &command);      // playpause / next / previous
    Q_INVOKABLE void androidMediaKey(const QString &command);   // playpause / next / previous / volumeUp / volumeDown

    // ── 蓝牙（BlueZ / D-Bus）──────────────────────────────
    // 门面是 Core/Bluetooth.qml。配对前会自动注册 org.bluez.Agent1 代理
    // （NoInputNoOutput，Just Works 直接接受），因此从设置页发起的 Pair 不会卡在确认框。
    Q_INVOKABLE void bluetoothSetPowered(bool on);
    Q_INVOKABLE void bluetoothSetDiscovering(bool on);          // 扫描附近设备（45 秒后自动停）
    /*!
        打开 / 关闭配对窗口：开启时适配器 Discoverable=true、Pairable=true，
        并启动可配置超时（设置 bluetoothPairingTimeoutSec，默认 120 秒）自动关闭；
        关闭时两者置 false。蓝牙设置页点「配对新设备」时调用。
    */
    Q_INVOKABLE void setBluetoothPairing(bool on);
    Q_INVOKABLE void bluetoothPair(const QString &address);      // 配对并连接
    Q_INVOKABLE void bluetoothConnect(const QString &address);   // 已配对设备直接连接
    Q_INVOKABLE void bluetoothDisconnect(const QString &address);
    Q_INVOKABLE void bluetoothForget(const QString &address);    // 从适配器移除配对信息
    Q_INVOKABLE void bluetoothMediaCommand(const QString &command); // play / pause / playpause / next / previous / stop

    // ── 文件管理器 / 文件系统 ──────────────────────────────────
    // 这一组接口是「文件管理器 + 本地媒体库」的 C++ 底座，
    // 对 QML 侧的稳定门面是 Core/Files.qml 单例（前向兼容约定见 README）。
    // 同步/异步原则：目录列表同步（本地 ext4 小目录，上限 2000 条）；
    // 复制与搜索一律异步（大文件 / 跨盘同步会假死 UI —— 项目教训）。

    /*! 用户主目录（仅供路径计算；文件管理器不把它作为浏览根，见 browseRoots）。 */
    Q_INVOKABLE QString homeDir() const;

    /*! 本地媒体库目录（首次调用时创建）：应用「存放东西」的约定位置。 */
    Q_INVOKABLE QString storageRoot();

    /*!
        文件管理器 / Files API 的白名单根目录（只含用户内容目录）：
        [{key:"downloads"|"storage"|"android", path}]，只返回真实存在的目录。

        ★ 刻意不含主目录本身与任何系统目录：文件管理器只能看到用户的东西，
          主目录里的配置、源码、系统目录对浏览/搜索/复制/删除一律不可见。
    */
    Q_INVOKABLE QVariantList browseRoots();

    /*! path 是否落在上面某个白名单目录内（符号链接按真实路径判定）。 */
    Q_INVOKABLE bool isBrowsablePath(const QString &path);

    /*!
        安卓 ↔ Linux 共享目录：宿主侧 Waydroid 的 data/shared，
        与安卓里的 /sdcard/ 是同一块盘 —— 安卓应用下载的文件在这里能看到。
        rootless 优先、rootful 兜底；都没有时返回主目录（如实退化）。
    */
    Q_INVOKABLE QString androidSharedDir() const;

    /*!
        列目录：返回 [{name,file,ext,dir,kind,size,sizeText,mtime,mtimeText,path,url}]。
        目录在前、名称不区分大小写排序，上限 2000 条；跳过隐藏文件；不可读返回空。
        kind 由后缀判定：dir/image/audio/video/document/archive/other。
    */
    Q_INVOKABLE QVariantList fsList(const QString &dir);

    /*!
        异步按名称搜索（find -iname，上限 200 条、30s 超时）。
        结果经 searchFinished(root, query, items) 回来，items 字段同 fsList。
    */
    Q_INVOKABLE void fsSearch(const QString &root, const QString &query);

    /*! 删除单个文件（目录一律拒绝）。成功返回 true 并发 fsChanged。 */
    Q_INVOKABLE bool fsDelete(const QString &path);

    /*!
        异步分片复制（4MB/片，让出事件循环，不阻塞 UI）。
        同名自动加 " (2)" 序号。立即返回目标路径（失败返回空字符串）；
        进度 copyProgress(dst, pct)，结束 copyFinished(dst, ok, msg) + fsChanged。
        同一时间只允许一个复制任务：忙时返回空。
    */
    Q_INVOKABLE QString fsCopy(const QString &srcPath, const QString &dstDir);

    /*! 文件是否存在（仅白名单内；QML 侧做壁纸失效校验等）。 */
    Q_INVOKABLE bool fileExists(const QString &path);

    /*!
        提取壁纸图片的「主导色」（主题色自适应壁纸用）。
        缩小采样 → 按色相分桶统计饱和像素 → 取占比最高的桶，
        输出经饱和度 / 明度整形的 #RRGGBB（保证当主题色可读）。
        图片解码失败或没有可用彩色时返回空串，QML 侧保留原主题色。
    */
    Q_INVOKABLE QString wallpaperDominantColor(const QString &path);

    // ── 后缀名 → 应用 关联表（openwith.json）──────────────────
    /*! 关联表路径：~/.config/zcarplay/openwith.json。 */
    Q_INVOKABLE QString openwithPath();

    /*! 读关联表（小写后缀 → 应用 id）；文件不存在时写入内置默认表再返回。 */
    Q_INVOKABLE QVariantMap assocAll();

    /*! 写一条关联（appId 传空串 = 删除该后缀的关联）。 */
    Q_INVOKABLE bool assocSet(const QString &ext, const QString &appId);

    /*! 带文件参数启动本机应用（launchApp 的加参版，环境注入规则完全一致）。 */
    Q_INVOKABLE bool launchWithFile(const QString &exec, const QString &filePath);

    // ── 本机 AI（ZUI 的 AI 单例落在这一层）────────────────────
    // 模型与推理引擎的管理、上下文权重淘汰都在 AiService 里，Host 只做转发，
    // 保证应用侧只认 ZUI 的稳定门面，不依赖内部实现。
    /*!
        发起一次问答，返回 requestId（形如 "ai-12"）。
        opts: { context:bool, model:"auto"|"fast"|"smart", system:string,
                temperature:double, maxTokens:int, messages:[{role,content}] }
        context 缺省时按应用 manifest 的 `ai.context` 声明决定。
        结果通过 aiChunk / aiDone / aiFailed 信号回来。
    */
    Q_INVOKABLE QString aiAsk(const QString &appId, const QString &prompt,
                              const QVariantMap &opts = QVariantMap());
    Q_INVOKABLE void aiCancel(const QString &requestId);
    Q_INVOKABLE QVariantMap aiStatus() const;
    Q_INVOKABLE QVariantList aiContexts() const;
    Q_INVOKABLE QVariantMap aiContextInfo(const QString &appId) const;
    Q_INVOKABLE void aiClearContext(const QString &appId);
    Q_INVOKABLE void aiSetModelActive(const QString &model, bool active);
    Q_INVOKABLE void aiSetIdleSeconds(int seconds);
    // 按 manifest.ai 声明预热 / 查询 / 丢弃某应用的前缀缓存
    Q_INVOKABLE void aiPrewarm(const QString &appId);
    Q_INVOKABLE void aiClearWarm(const QString &appId);
    Q_INVOKABLE QVariantMap aiWarmInfo(const QString &appId) const;

signals:
    void statsChanged();
    void networkChanged();
    void usbChanged();
    void installProgress(const QString &path, double percent, const QString &message);
    void installFinished(const QString &path, bool ok, const QString &message);
    void waydroidStateChanged();
    void waydroidAppsChanged();
    // 安卓显示尺寸改完了：width/height = 实际生效的尺寸，0 = 原生尺寸或改失败
    void androidDisplayResized(int width, int height);
    void registryChanged();                                          // 安装/卸载后注册表变了
    // 应用存储被清理完成（异步操作，例如安卓的 pm clear）
    void appStorageChanged(const QString &id, const QString &scope, bool ok,
                           const QString &message);
    // 权限选项被用户改动（设置中心 → 应用设置）；运行中的应用据此实时响应
    void permissionChanged(const QString &appId, const QString &name);
    // 应用首次申请权限：Shell 弹出确认框（appName 是展示名，可能为空）
    void permissionRequested(const QString &appId, const QString &name,
                             const QString &appName);
    // 授权确认框已处理完（用户选择允许 / 不允许）
    void permissionDecided(const QString &appId, const QString &name, bool granted);
    // 应用通知（已通过权限校验），payload 见 pushAppNotification
    void appNotification(const QString &appId, const QVariantMap &payload);
    void uninstallFinished(const QString &id, bool ok, const QString &message);
    void androidBootProgressChanged();
    void androidBootPromptMutedChanged();
    void systemInstallChanged();
    void systemUpdateChanged();     // 系统更新检查 / 安装状态任意变化
    // 检测到唤醒词（probability 为 0~1 的置信度）
    void wakeWordDetected(double probability);
    void voiceWakeStatusChanged();
    void usbMediaChanged();
    void systemVolumeChanged();
    void linuxMediaChanged();
    void androidMediaChanged();
    void bluetoothChanged();        // 适配器状态 / 设备列表 / 正在操作的设备
    void bluetoothMediaChanged();   // 蓝牙音乐的曲目、状态、进度
    void bluetoothPairingArmedChanged();   // 配对窗口开 / 关

    // ── 本机 AI ────────────────────────────────────────────
    void aiChunk(const QString &requestId, const QString &delta);
    void aiDone(const QString &requestId, const QString &text, const QVariantMap &meta);
    void aiFailed(const QString &requestId, const QString &message);
    void aiStateChanged();
    void aiContextChanged(const QString &appId);
    void aiWarmChanged(const QString &appId);

    // ── 文件系统 ───────────────────────────────────────────
    void searchFinished(const QString &root, const QString &query, const QVariantList &items);
    void copyProgress(const QString &dst, double percent);
    void copyFinished(const QString &dst, bool ok, const QString &message);
    void fsChanged(const QString &dir);          // 某目录内容变了（删除/复制完成）

private slots:
    void pollStats();
    void pollNetwork();
    void refreshUsb();
    void refreshWaydroidState();
    void runNextCommand();
    void kickAndroidScan();
    void onAndroidScanFinished();
    void pollAndroidBoot();
    void pollSystemVolume();
    void pollLinuxMedia();
    void pollAndroidMedia();
    void onUsbMediaFinished();
    void onSearchFinished();

private:
    QVariantList carplayDirs() const;
    void         collectPackages(const QString &dir, QVariantList *out) const;

    void    setAndroidPhase(const QString &phase, double progress,
                            const QString &detail = QString());
    void    refreshAndroidPhase();
    // 安卓启动到 90% 后的统一收尾：延迟结束 → Dock 撤掉进度；
    // 开关打开时顺带跑一次「安卓运行测试」（拉起测试应用 → 自动退出）。
    void    scheduleAndroidBootSettle();
    void    onAndroidBootSettled();
    void    resetAndroidBootSettle();

    // ── 系统安装 ─────────────────────────────────────────
    QString systemInstallScript() const;    // 安装脚本路径（没有则为空）
    bool    systemInstallNeeded() const;    // 是否需要装（没有脚本 → 不需要）
    void    onSystemInstallOutput();        // 解析 PHASE / ERR 行
    void    onSystemInstallFinished(int exitCode, QProcess::ExitStatus status);
    void    setSystemInstallProgress(double percent, const QString &phase,
                                     const QString &detail);

    // ── 系统更新 ─────────────────────────────────────────
    QString systemUpdateScript() const;     // 更新安装器路径（没有则为空）
    void    onUpdateCheckOutput();          // 解析检查输出的 META / ERR 行
    void    onUpdateCheckFinished(int exitCode, QProcess::ExitStatus status);
    void    onUpdateOutput();               // 解析安装输出的 PHASE / ERR 行
    void    onUpdateFinished(int exitCode, QProcess::ExitStatus status);

    // ── 语音唤醒 ─────────────────────────────────────────
    QString modelsDir() const;              // models/ 目录（含 ONNX 与运行时脚本）
    QString wakePython() const;             // 运行唤醒脚本的 python
    void    startVoiceWake();               // 拉起外部检测进程（不阻塞 UI）
    void    stopVoiceWake();
    void    setVoiceWakeStatus(const QString &status);
    // 补齐安卓侧网络：默认路由 + "未打标记流量"的主表回退规则。
    // 缺这两条时安卓应用能拿到 IP 却上不了网，Linux 也连不过去。
    void    ensureAndroidNetwork();
    QString androidGateway() const;         // waydroid0 的 IPv4（默认 192.168.240.1）

    // ── 媒体扫描的根目录 ─────────────────────────────────
    // 只返回真正的可移动盘挂载点，绝不把 /mnt/c、/mnt/d 这类系统盘算进去。
    // WSL：问 Windows 要 DriveType=2 的盘符（异步缓存）；真机：看 /proc/mounts
    // 里的 vfat/exfat/ntfs 等可移动文件系统。
    QStringList mediaRoots();
    void        refreshRemovableMounts();   // WSL：异步查 Windows 可移动盘
    bool        isWsl() const { return m_isWsl; }
    void    applyWaydroidState(const QString &state);
    void    setSystemVolume(double value);
    void    setLinuxMedia(bool active, const QString &title, const QString &artist);
    void    setAndroidMediaActive(bool active);

    // ── 蓝牙内部实现 ─────────────────────────────────────
    void    pollBluetooth();                    // 异步读 GetManagedObjects，解析适配器/设备/播放器
    void    applyBluetoothSnapshot(const QVariantMap &objects);
    void    ensureBluetoothAgent(const std::function<void(bool)> &done);
    void    bluetoothAdapterProperty(const QString &name, const QVariant &value,
                                     const std::function<void(bool)> &done = {});
    QString bluetoothDevicePath(const QString &address) const;
    void    bluetoothDeviceCall(const QString &address, const QString &method,
                                const std::function<void(bool, const QString &)> &done);
    void    setBluetoothBusy(const QString &address, const QString &error = QString());
    QString wpctlBinary() const;
    void    runDetachedOrSudo(const QStringList &waydroidArgs, int timeoutMs = 15000);
    // 以当前用户身份跑（不加 sudo）：依赖用户会话总线的命令必须走这条
    void    runWaydroidAsUser(const QStringList &waydroidArgs);

    QString waydroidBinary() const;
    QString xdgRuntimeDir() const;
    QProcessEnvironment waydroidEnv() const;
    QString waydroidShellOutput(const QStringList &command, int timeoutMs = 20000) const;
    bool    containerFrozen() const;
    bool    unfreezeContainer();
    void    applyAndroidPowerSettings();
    void    startAndroidApp(const QString &package);
    // 在安卓容器里彻底结束一个应用（异步）；thenLaunch 非空时等它结束后再拉起，
    // 保证"先清场、再上场"，两条 waydroid 子命令不会乱序。
    void    forceStopAndroidApp(const QString &package, const QString &thenLaunch = QString());
    // 同一应用再次打开时先探测它是否还持有安卓窗口：活着就不再补发 launch
    // （重复的 LAUNCHER intent 会让部分应用卡死在启动页），确认退出才重新拉起。
    void    probeAndroidAppThenLaunch(const QString &package);
    void    installApk(const QString &apkPath);
    bool    isValidPng(const QString &path) const;
    bool    binderSupported() const;
    QString iconsDir() const;
    QString stagingDir() const;
    bool    extractApkMeta(const QString &apkPath, QString *package,
                           QString *label, QString *iconPath) const;
    QString prettifyPackage(const QString &package) const;
    QString registryValue(const QString &package, const QString &field) const;

    bool        needsRoot(const QString &program) const;
    // 需要 root 时把 (program, args) 就地包成 (sudo, [-n, program, ...args])
    void        wrapPrivileged(QString *program, QStringList *args) const;
    void        beginInstall(const QString &path, const QString &kind);
    void        finishInstall(bool ok, const QString &message);
    // ZUI 应用包解包前的 zip 条目校验（拒绝越界路径 / 符号链接 / 特殊文件）
    bool        validateZipEntries(const QString &zipPath, QString *error) const;
    // 返回值表示"能否注册"：zip 应用包缺 manifest / 入口不存在时必须失败，
    // 不能把"解压成功"当成"安装成功"。
    bool        registerInstalledApp();

    // 卸载
    void    removeFromRegistry(const QString &id);
    void    removeIconCache(const QString &package);
    QString debianPackageForExec(const QString &exec) const;
    QString destForApp(const QVariantMap &app) const;

    QString  findDesktopFile(const QString &packageName) const;
    QString  parseDesktopExec(const QString &desktopFile) const;
    QString  parseDesktopName(const QString &desktopFile) const;
    QString  findExecutableIn(const QString &dir) const;

    void loadRegistry();
    void saveRegistry();

    // ── 文件系统辅助 ───────────────────────────────────────
    static QString kindForSuffix(const QString &ext);    // 小写后缀 -> kind
    QVariantMap    appStorageInfoFor(const QVariantMap &app) const;
    // 卸载时清掉本机托管的数据 / 缓存目录、设置值与 AI 上下文
    void           purgeAppStorage(const QVariantMap &app);
    QVariantMap    fsItem(const QFileInfo &info) const;  // 统一条目字段（fsList/搜索共用）
    void           copyStep();                           // 分片复制驱动（singleShot 自调度）
    // 统一的进程启动通道：注入 Wayland 环境 + 移除 DISPLAY（项目硬约束），
    // launchApp / launchWithFile 共用，避免两份环境逻辑漂移。
    bool           launchProcess(const QString &program, const QStringList &args);
    // launchApp 的白名单：注册表 / 已安装应用 / 系统桌面项的 Exec 程序，
    // 外加"绝对路径且真实可执行"的文件（解释器 / 提权 / 包管理类除外）。
    QString        launchProgramOf(const QString &exec) const;
    void           buildLaunchWhitelist();
    // launchApp / launchWithFile 共用的启动目标校验（控制字符 / 危险程序 / 白名单）。
    bool           resolveLaunchCommand(const QString &exec, QString &program,
                                        QStringList &args);

    QString m_waylandSocket;

    // 是否运行在 WSL 里（可移动盘要靠 Windows 的盘符信息识别）
    bool m_isWsl = false;
    QStringList m_removableMounts;          // WSL 下缓存的可移动盘挂载点
    qint64 m_removableFetchedMs = 0;
    QProcess *m_removableQuery = nullptr;

    QTimer m_statsTimer;
    QTimer m_usbTimer;

    // 系统负载
    double m_cpuUsage = 0.0;
    double m_memUsage = 0.0;
    double m_memUsedMb = 0.0;
    double m_memTotalMb = 0.0;
    double m_temperatureC = -1.0;
    qint64 m_prevIdle = 0;
    qint64 m_prevTotal = 0;
    bool   m_firstSample = true;

    // 网络（默认路由网卡 + 吞吐）
    bool    m_networkOnline = false;
    QString m_networkInterface;
    QString m_networkIp;
    double  m_netRxBytesPerSec = 0.0;
    double  m_netTxBytesPerSec = 0.0;
    QString m_netPrevInterface;             // 上次采样的网卡（换卡就重置计数）
    qint64  m_netPrevRxBytes = -1;
    qint64  m_netPrevTxBytes = -1;
    qint64  m_netPrevMs = 0;

    // 安装
    QProcess    *m_proc = nullptr;
    QString      m_installPath;
    QString      m_installKind;
    QString      m_installPkgName;
    QString      m_installDest;
    // 安装步骤：program 与 args 显式分开，杜绝"拼字符串再 split('|')"的
    // argv 注入（C-04）。所有安装分支都按 (program, args) 构造。
    struct InstallStep {
        QString     program;
        QStringList args;
    };
    QList<InstallStep> m_installSteps;
    int          m_progressStep = 0;
    bool         m_installFailed = false;
    QString      m_installError;        // 注册阶段的具体失败原因

    QVariantList m_registry;
    // launchApp 白名单缓存（首次调用时惰性构建）
    QSet<QString> m_launchWhitelist;
    bool          m_launchWhitelistBuilt = false;

    // 正在等待用户确认的权限申请（appId/name），避免重复弹窗
    QSet<QString> m_permissionPending;

    // 本机 AI：两个 llama-server 槽位 + 各应用上下文
    AiService *m_ai = nullptr;

    // Waydroid
    QString m_waydroidState = QStringLiteral("unknown");
    QTimer  m_waydroidTimer;
    QTimer  m_androidScanTimer;
    QProcess *m_scanProc = nullptr;       // 异步扫描进程（不阻塞 UI）
    QProcess *m_statusProc = nullptr;     // 异步 waydroid status（不阻塞 UI）
    QProcess *m_sessionProc = nullptr;    // 异步 session stop（不阻塞 UI）
    QProcess *m_bootProc = nullptr;       // 异步查安卓开机标志
    QProcess *m_netFixProc = nullptr;     // 异步补安卓默认路由（不阻塞 UI）
    bool    m_androidNetworkTuned = false;// 本次会话是否已补过安卓网络
    QVariantList m_androidAppsCache;      // 安卓应用列表缓存
    bool    m_androidAppsDirty = true;
    int     m_androidScanTicks = 0;       // 定期兜底刷新用
    int     m_waydroidStopStreak = 0;     // 连续几次读到 stopped，防抖用
    bool    m_sessionOwned = false;       // 本次桌面进程是否亲手拉起过 waydroid 会话
    bool    m_androidTuned = false;       // 是否已把安卓息屏策略调好（一次性）
    QSet<QString> m_iconRequested;        // 已经派过图标抽取子进程的包，避免反复重试
    QString m_apkPackage;      // 安装中的 apk 解析结果
    QString m_apkLabel;
    QString m_apkIcon;

    // ── 安卓前台应用生命周期 ──────────────────────────────
    // 同一时间只让一个安卓应用占前台：切到别的应用前先 force-stop 上一个；
    // 回主页后给 15 秒宽限，超时仍未回来就结束它（Android 里不留占用）。
    QTimer   m_androidIdleTimer;
    QString  m_androidForegroundPkg;      // 最近一次由桌面拉起的安卓包
    QProcess *m_androidStopProc = nullptr; // 切换前的 force-stop（异步，不卡 UI）
    QString  m_androidPendingPkg;         // force-stop 完成后要拉起的包
    QElapsedTimer m_androidLaunchClock;   // 最近一次 launch 的时刻（同包重开去抖用）
    QProcess *m_androidProbeProc = nullptr; // 同包重开的存活探测（异步）
    QString  m_androidProbePkg;           // 探测中的包名

    // 90% + 延迟后的收尾（只做一次）
    QTimer   m_androidSettleTimer;
    bool     m_androidSettleScheduled = false;
    bool     m_androidSettleDone = false;
    bool     m_androidBootPromptMuted = false;

    // ── 系统安装 ─────────────────────────────────────────
    QProcess *m_sysInstallProc = nullptr;
    QByteArray m_sysInstallBuffer;
    bool    m_systemInstalled = true;       // 无安装脚本即为 true（开发环境）
    bool    m_systemInstalling = false;
    double  m_systemInstallPercent = 0.0;
    QString m_systemInstallPhase = QStringLiteral("idle");
    QString m_systemInstallDetail;
    QString m_systemInstallError;
    qint64  m_systemInstallStartedMs = 0;

    // ── 系统更新 ─────────────────────────────────────────
    QProcess *m_updateCheckProc = nullptr;
    QProcess *m_updateProc = nullptr;
    QByteArray m_updateCheckBuffer;
    QByteArray m_updateBuffer;
    bool    m_systemUpdateChecking = false;
    bool    m_systemUpdating = false;
    double  m_systemUpdatePercent = 0.0;
    QString m_systemUpdatePhase = QStringLiteral("idle");
    QString m_systemUpdateDetail;
    QString m_systemUpdateError;
    QString m_systemUpdatePath;             // 当前检查 / 安装的更新包路径
    QVariantMap m_systemUpdateCandidate;

    // ── 语音唤醒运行时 ────────────────────────────────────
    QProcess *m_wakeProc = nullptr;
    QByteArray m_wakeBuffer;
    QString  m_voiceWakeStatus = QStringLiteral("off");

    // ── 安卓启动进度 ─────────────────────────────────────
    QTimer  m_bootTimer;                  // 抢救式 1s 轮询（只在开机期间跑）
    double  m_androidBootProgress = 0.0;
    QString m_androidPhase = QStringLiteral("idle");
    QString m_androidPhaseDetail;         // 给人看的一句话（为什么还没就绪）
    qint64  m_bootStartedMs = 0;          // 拉起会话的时刻（用于进度缓慢爬升）
    qint64  m_pmAnsweredMs = 0;           // pm 应答时刻（用于"画面迟迟不出来"告警）
    bool    m_bootCompleted = false;      // getprop sys.boot_completed == 1
    bool    m_pmAnswered = false;         // pm 已能应答（system_server 起来了）
    bool    m_androidAutostartDone = false;  // 自动预热是否已经触发过（只触发一次）
    QSet<QString> m_surfacesWithContent;  // 真的画出画面的客户端表面（安卓就绪的硬证据）

    // ── 媒体 / 音量 ──────────────────────────────────────
    QTimer  m_volumeTimer;
    QTimer  m_linuxMediaTimer;
    QTimer  m_androidMediaTimer;
    QProcess *m_volumeProc = nullptr;     // 异步读系统音量（不阻塞 UI）
    QProcess *m_mediaScanProc = nullptr;
    QByteArray m_mediaScanBuffer;         // 边读边攒，超上限就 kill
    QVariantList m_usbMedia;
    double  m_systemVolume = -1.0;
    bool    m_linuxMediaActive = false;
    QString m_linuxMediaTitle;
    QString m_linuxMediaArtist;
    QString m_linuxMediaBus;              // 当前活动的 MPRIS 总线名
    bool    m_androidMediaActive = false;

    // ── 蓝牙（BlueZ / D-Bus）──────────────────────────────
    QTimer  m_btTimer;                    // 2.5 秒轮询 GetManagedObjects
    QTimer  m_btScanTimer;                // 扫描 45 秒后自动关，避免长时间抢占射频
    QTimer  m_btPairingTimer;             // 配对窗口超时自动关（默认 120 秒）
    bool    m_btPairingArmed = false;     // 当前是否处于可发现 / 可配对窗口
    bool    m_btPolling = false;          // 上一轮还没回来就不再堆请求
    bool    m_btAvailable = false;        // BlueZ 在线且找到适配器
    bool    m_btPowered = false;
    bool    m_btDiscovering = false;
    QVariantList m_btDevices;
    QString m_btAdapterPath;              // 如 /org/bluez/hci0
    QString m_btBusy;                     // 正在配对/连接的设备地址
    QString m_btError;                    // 最近一次失败原因（供设置页提示）
    QString m_btAudioDevice;              // 当前已连接的音频设备名（A2DP sink）
    BluetoothAgent *m_btAgent = nullptr;  // org.bluez.Agent1 配对代理（自注册到总线）
    bool    m_btAgentRegistered = false;
    bool    m_btMediaActive = false;
    QString m_btMediaPlayerPath;          // org.bluez.MediaPlayer1 对象路径（AVRCP）
    QString m_btMediaTitle;
    QString m_btMediaArtist;
    QString m_btMediaAlbum;
    QString m_btMediaStatus;              // playing / paused / stopped
    int     m_btMediaPosition = 0;        // 秒
    int     m_btMediaDuration = 0;        // 秒

    // ── 键盘：合成器的默认 seat（由 Main.qml 注入）────────
    QObject *m_seat = nullptr;

    // ── 模拟触控：事件窗口与滑动注入状态机 ────────────────
    QPointer<QWindow> m_eventWindow;        // 事件注入的目标窗口（自动清空防悬空）
    QTimer   m_swipeTimer;                  // ~16ms 步进（贴近 60Hz 触摸采样率）
    QPointF  m_swipeFrom;
    QPointF  m_swipeTo;
    qint64   m_swipeStartMs = 0;
    int      m_swipeDuration = 0;
    bool     m_clickPending = false;        // 按下与抬起之间：拒绝重复点击
    void injectTouch(QEvent::Type type, const QPointF &local);
    void swipeStep();                       // 定时步进：按缓动曲线推 move
    void finishSwipe();                     // 收尾：抬起并停表

    // ── 文件系统：异步搜索 / 分片复制 ─────────────────────
    QProcess *m_searchProc = nullptr;
    QByteArray m_searchBuffer;
    QString    m_searchRoot;
    QString    m_searchQuery;
    QFile      m_copySrc;
    QFile      m_copyDst;
    QString    m_copyDstPath;
    qint64     m_copyTotal = 0;
    qint64     m_copyDone = 0;
    bool       m_copyActive = false;
};
