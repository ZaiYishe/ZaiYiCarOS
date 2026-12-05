#pragma once

#include <QDBusContext>
#include <QDBusObjectPath>
#include <QObject>
#include <QString>

// BlueZ 配对代理（org.bluez.Agent1）。
//
// 车机没有键盘输入，原实现声明为 NoInputNoOutput 后"全部接受"，PIN 固定 0000，
// 等于任何靠近的设备都能静默配对（H-03）。现在改为「配对窗口」模型：
//   · 只有 Host.bluetoothPairingArmed 为真（用户在设置页主动打开配对窗口）时才放行；
//   · PIN / Passkey 每次随机生成，不再固定；
//   · 服务授权按白名单放行（HFP / A2DP / AVRCP / PBAP），HID 等默认拒绝；
//   · 窗口外的一切配对请求都拒绝，并写 qWarning 审计日志。
//
// 关于注册方式：Qt 6 中 QDBusContext 只会附着到 QDBusConnection::registerObject()
// 传入的那个对象上，QDBusAbstractAdaptor 里的 calledFromDBus() 恒为 false、
// sendErrorReply() 静默失效（void 槽会被自动回"成功"，等于同意配对）。
// 因此这里不再用 adaptor，而是让代理自己以 org.bluez.Agent1 接口注册到
// 系统总线 /zcarplay/agent（Host 只负责 new 一个实例并检查 isRegistered()），
// 这样拒绝才能真正送达 BlueZ。
//
// 是否开启配对窗口通过父链上的 Host 只读属性读取（代理挂在 Host 的私有子对象下），
// 不 include Host.h，避免反向依赖 / 循环引用。
class BluetoothAgent : public QObject, public QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.bluez.Agent1")

public:
    explicit BluetoothAgent(QObject *parent);
    ~BluetoothAgent() override;

    // 是否成功把 /zcarplay/agent 注册到系统总线（Host 用来判断要不要继续注册代理）。
    bool isRegistered() const { return m_registered; }

public slots:
    void Release();
    void Cancel();
    void RequestAuthorization(const QDBusObjectPath &device);
    void AuthorizeService(const QDBusObjectPath &device, const QString &uuid);
    void RequestConfirmation(const QDBusObjectPath &device, quint32 passkey);
    QString RequestPinCode(const QDBusObjectPath &device);
    quint32 RequestPasskey(const QDBusObjectPath &device);
    void DisplayPinCode(const QDBusObjectPath &device, const QString &pincode);
    void DisplayPasskey(const QDBusObjectPath &device, quint32 passkey, quint16 entered);

private:
    // 配对窗口是否开启：先看自身动态属性，再沿父链找 Host 的
    // bluetoothPairingArmed；取不到时按"未开启"处理（安全默认是拒绝）。
    bool pairingArmed() const;
    // /org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF → AA:BB:CC:DD:EE:FF
    QString deviceAddress(const QDBusObjectPath &device) const;
    // 服务 UUID 白名单（HFP / A2DP / AVRCP / PBAP），其它一律拒绝。
    bool serviceAllowed(const QString &uuid) const;
    // 拒绝一次配对：审计日志 + 让 BlueZ 取消流程 + 通过 D-Bus 回错误。
    void rejectPairing(const char *action, const QDBusObjectPath &device,
                       const QString &reason);
    void auditAccepted(const char *action, const QDBusObjectPath &device,
                       const QString &detail = QString()) const;

    bool m_registered = false;
    // 当前正在处理的设备（Cancel / Release 时清理，避免残留挂起状态）。
    QString m_pendingDevice;
};
