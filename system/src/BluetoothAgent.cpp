#include "BluetoothAgent.h"

#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCall>
#include <QDebug>
#include <QRandomGenerator>

namespace {

// 配对 PIN / Passkey 的取值范围：BlueZ 要求 6 位十进制（0 ~ 999999）。
constexpr quint32 kPairingCodeMax = 1000000u;

// 归一化成 4 位短 UUID：完整形式 0000110b-0000-1000-8000-00805f9b34fb、
// 0x110b、110b 都能识别。
QString shortUuid(const QString &uuid)
{
    QString text = uuid.trimmed().toLower();
    if (text.startsWith(QLatin1String("0x")))
        text = text.mid(2);
    const int dash = text.indexOf(QLatin1Char('-'));
    if (dash >= 0)
        text = text.left(dash);
    while (!text.isEmpty() && text.size() < 4)
        text.prepend(QLatin1Char('0'));
    return text.right(4);
}

} // namespace

BluetoothAgent::BluetoothAgent(QObject *parent)
    : QObject(parent)
{
    // 自己以 org.bluez.Agent1 接口注册到系统总线；Host 通过 isRegistered()
    // 判断是否成功（失败时不再向 BlueZ 注册代理，配对请求会被 BlueZ 拒绝）。
    QDBusConnection bus = QDBusConnection::systemBus();
    if (bus.isConnected()) {
        m_registered = bus.registerObject(QStringLiteral("/zcarplay/agent"), this,
                                          QDBusConnection::ExportAllSlots);
    }
}

BluetoothAgent::~BluetoothAgent()
{
    if (m_registered)
        QDBusConnection::systemBus().unregisterObject(QStringLiteral("/zcarplay/agent"));
}

// 代理被 BlueZ 注销时回调；Host 会在下一次配对前重新注册。
void BluetoothAgent::Release()
{
    if (!m_pendingDevice.isEmpty())
        qInfo() << "[bluetooth] 配对代理被注销，清理挂起设备:" << m_pendingDevice;
    m_pendingDevice.clear();
}

// BlueZ 撤销当前配对流程。所有延迟回复都在拒绝时同步发出，这里只需要
// 丢掉挂起的设备记录，保证下一次配对从干净状态开始。
void BluetoothAgent::Cancel()
{
    if (!m_pendingDevice.isEmpty())
        qInfo() << "[bluetooth] 配对已取消:" << m_pendingDevice;
    m_pendingDevice.clear();
}

void BluetoothAgent::RequestAuthorization(const QDBusObjectPath &device)
{
    if (!pairingArmed()) {
        rejectPairing("RequestAuthorization", device,
                      QStringLiteral("配对窗口未开启"));
        return;
    }
    m_pendingDevice = device.path();
    auditAccepted("RequestAuthorization", device);
}

void BluetoothAgent::AuthorizeService(const QDBusObjectPath &device, const QString &uuid)
{
    if (!pairingArmed()) {
        rejectPairing("AuthorizeService", device,
                      QStringLiteral("配对窗口未开启"));
        return;
    }
    // 服务授权白名单：车机只提供免提 / 音乐播放 / 遥控 / 通讯录同步。
    // HID（把手机当键鼠）、PAN、FTP 等不在白名单里的一律拒绝，避免配对后
    // 拿到额外的输入或网络能力。
    if (!serviceAllowed(uuid)) {
        rejectPairing("AuthorizeService", device,
                      QStringLiteral("服务不在白名单: ") + uuid);
        return;
    }
    m_pendingDevice = device.path();
    auditAccepted("AuthorizeService", device, uuid);
}

void BluetoothAgent::RequestConfirmation(const QDBusObjectPath &device, quint32 passkey)
{
    if (!pairingArmed()) {
        rejectPairing("RequestConfirmation", device,
                      QStringLiteral("配对窗口未开启"));
        return;
    }
    m_pendingDevice = device.path();
    auditAccepted("RequestConfirmation", device,
                  QStringLiteral("passkey=") + QString::number(passkey));
}

QString BluetoothAgent::RequestPinCode(const QDBusObjectPath &device)
{
    if (!pairingArmed()) {
        rejectPairing("RequestPinCode", device,
                      QStringLiteral("配对窗口未开启"));
        return QString();
    }
    // 每次随机 6 位 PIN；固定 "0000" 等于没有配对保护。
    const quint32 pin = QRandomGenerator::system()->bounded(kPairingCodeMax);
    const QString text = QStringLiteral("%1").arg(pin, 6, 10, QLatin1Char('0'));
    m_pendingDevice = device.path();
    auditAccepted("RequestPinCode", device, QStringLiteral("PIN=") + text);
    return text;
}

quint32 BluetoothAgent::RequestPasskey(const QDBusObjectPath &device)
{
    if (!pairingArmed()) {
        rejectPairing("RequestPasskey", device,
                      QStringLiteral("配对窗口未开启"));
        return 0;
    }
    const quint32 passkey = QRandomGenerator::system()->bounded(kPairingCodeMax);
    m_pendingDevice = device.path();
    auditAccepted("RequestPasskey", device,
                  QStringLiteral("passkey=") + QString::number(passkey));
    return passkey;
}

void BluetoothAgent::DisplayPinCode(const QDBusObjectPath &device, const QString &pincode)
{
    // 只是展示通知，不需要回错；窗口外出现说明流程异常，记一条审计。
    if (!pairingArmed()) {
        qWarning() << "[bluetooth] 配对窗口未开启却收到 DisplayPinCode:"
                   << "设备=" << deviceAddress(device)
                   << "path=" << device.path()
                   << "PIN=" << pincode;
        return;
    }
    qInfo() << "[bluetooth] 显示 PIN:" << "设备=" << deviceAddress(device)
            << "PIN=" << pincode;
}

void BluetoothAgent::DisplayPasskey(const QDBusObjectPath &device, quint32 passkey,
                                    quint16 entered)
{
    if (!pairingArmed()) {
        qWarning() << "[bluetooth] 配对窗口未开启却收到 DisplayPasskey:"
                   << "设备=" << deviceAddress(device)
                   << "path=" << device.path()
                   << "passkey=" << passkey << "entered=" << entered;
        return;
    }
    qInfo() << "[bluetooth] 显示 Passkey:" << "设备=" << deviceAddress(device)
            << "passkey=" << passkey << "entered=" << entered;
}

bool BluetoothAgent::pairingArmed() const
{
    // ① 代理自身的动态属性（测试 / Host 注入标志时优先使用）。
    const QVariant own = property("bluetoothPairingArmed");
    if (own.isValid())
        return own.toBool();

    // ② Host 的只读属性 bluetoothPairingArmed：代理挂在 Host 的私有子对象下，
    //    沿父链查找即可，不需要 include Host.h，也不会形成循环依赖。
    for (QObject *obj = parent(); obj; obj = obj->parent()) {
        const QVariant value = obj->property("bluetoothPairingArmed");
        if (value.isValid())
            return value.toBool();
    }

    // 拿不到标志时按"窗口未开启"处理：安全默认是拒绝。
    return false;
}

QString BluetoothAgent::deviceAddress(const QDBusObjectPath &device) const
{
    const QString path = device.path();
    const int idx = path.lastIndexOf(QLatin1String("/dev_"));
    if (idx < 0)
        return path;
    QString tail = path.mid(idx + 5);
    tail.replace(QLatin1Char('_'), QLatin1Char(':'));
    return tail;
}

bool BluetoothAgent::serviceAllowed(const QString &uuid) const
{
    static const QStringList allowed = {
        QStringLiteral("111e"), // HFP（AG）
        QStringLiteral("111f"), // HFP（HF）
        QStringLiteral("110a"), // A2DP Source
        QStringLiteral("110b"), // A2DP Sink
        QStringLiteral("110c"), // AVRCP Target
        QStringLiteral("110e"), // AVRCP Controller
        QStringLiteral("112f"), // PBAP PCE
        QStringLiteral("1130")  // PBAP PSE
    };
    // HID（1124）等不在白名单里的 UUID 一律拒绝。
    return allowed.contains(shortUuid(uuid));
}

void BluetoothAgent::rejectPairing(const char *action, const QDBusObjectPath &device,
                                   const QString &reason)
{
    m_pendingDevice = device.path();

    // 审计日志：谁（地址 / 对象路径）、什么动作、被拒原因。
    qWarning() << "[bluetooth] 拒绝配对请求:"
               << "动作=" << action
               << "设备=" << deviceAddress(device)
               << "path=" << device.path()
               << "原因=" << reason;

    // 兜底：让 BlueZ 主动结束这次配对。即使错误回复没有送达（例如宿主对象
    // 没有继承 QDBusContext），这次配对也不会真的建链。
    if (!device.path().isEmpty()) {
        QDBusMessage cancel = QDBusMessage::createMethodCall(
            QStringLiteral("org.bluez"), device.path(),
            QStringLiteral("org.bluez.Device1"), QStringLiteral("CancelPairing"));
        QDBusConnection::systemBus().asyncCall(cancel, 3000);
    }

    // 代理只暴露 D-Bus 槽：void 方法的默认回包是"成功"，所以必须用
    // 延迟回复 + 错误回复显式拒绝，否则等于同意了这次配对。
    if (calledFromDBus()) {
        setDelayedReply(true);
        sendErrorReply(QStringLiteral("org.bluez.Error.Rejected"), reason);
    }
}

void BluetoothAgent::auditAccepted(const char *action, const QDBusObjectPath &device,
                                   const QString &detail) const
{
    qInfo() << "[bluetooth] 配对窗口内放行:"
            << "动作=" << action
            << "设备=" << deviceAddress(device)
            << "path=" << device.path()
            << (detail.isEmpty() ? QStringLiteral("") : QStringLiteral("备注=") + detail);
}
