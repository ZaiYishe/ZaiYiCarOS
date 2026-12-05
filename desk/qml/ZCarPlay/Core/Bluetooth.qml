pragma Singleton
import QtQuick

/*!
    Bluetooth —— 蓝牙能力门面（BlueZ / A2DP + AVRCP）

    宿主（zc-desktop 的 Host）通过系统总线直接和 org.bluez 通信：
    设置页负责配对/连接，媒体 App 的「蓝牙音乐」页只负责展示曲目和下发控制。
    车机侧是 A2DP sink，音频由 BlueZ 交给 PipeWire/ALSA 播放，QML 不碰音频流。

    Host 需要提供的接口（见 system/src/Host.h）：
        属性  bluetoothAvailable / bluetoothPowered / bluetoothDiscovering
              bluetoothDevices [{address,name,paired,connected,audio,battery}]
              bluetoothBusy / bluetoothError / bluetoothAudioDevice
              bluetoothMediaActive / MediaTitle / MediaArtist / MediaAlbum
              bluetoothMediaStatus / MediaPosition / MediaDuration
        信号  bluetoothChanged / bluetoothMediaChanged
        方法  bluetoothSetPowered(on) / bluetoothSetDiscovering(on)
              bluetoothPair(addr) / bluetoothConnect(addr)
              bluetoothDisconnect(addr) / bluetoothForget(addr)
              bluetoothMediaCommand(cmd: play|pause|playpause|next|previous|stop)
              setBluetoothPairing(on)      // 配对窗口，120 秒后自动关闭
        属性  bluetoothPairingArmed          // 配对窗口是否开启（H-03）
*/
QtObject {
    id: bt

    readonly property bool hasHost: {
        try { return (typeof Host !== "undefined") && Host !== null }
        catch (e) { return false }
    }

    // ── 适配器与设备 ────────────────────────────────────
    readonly property bool available: hasHost ? Host.bluetoothAvailable : false
    readonly property bool powered: hasHost ? Host.bluetoothPowered : false
    readonly property bool discovering: hasHost ? Host.bluetoothDiscovering : false
    readonly property var devices: hasHost ? Host.bluetoothDevices : []
    readonly property string busy: hasHost ? Host.bluetoothBusy : ""
    readonly property string error: hasHost ? Host.bluetoothError : ""
    readonly property string audioDevice: hasHost ? Host.bluetoothAudioDevice : ""

    readonly property bool audioConnected: audioDevice !== ""
    readonly property bool poweredOn: available && powered

    // ── AVRCP 媒体信息 ──────────────────────────────────
    readonly property bool mediaActive: hasHost ? Host.bluetoothMediaActive : false
    readonly property string title: hasHost ? Host.bluetoothMediaTitle : ""
    readonly property string artist: hasHost ? Host.bluetoothMediaArtist : ""
    readonly property string album: hasHost ? Host.bluetoothMediaAlbum : ""
    readonly property string status: hasHost ? Host.bluetoothMediaStatus : ""
    readonly property bool playing: status === "playing"
    readonly property int position: hasHost ? Host.bluetoothMediaPosition : 0
    readonly property int duration: hasHost ? Host.bluetoothMediaDuration : 0

    function setPowered(on) {
        if (hasHost)
            Host.bluetoothSetPowered(on)
    }

    function setDiscovering(on) {
        if (hasHost)
            Host.bluetoothSetDiscovering(on)
    }

    function pair(address) {
        if (!hasHost)
            return
        // 车机侧主动配对前先打开配对窗口：BlueZ 代理只在窗口开启时放行
        // 配对（H-03），否则这次 Pair 会被拒绝。
        if (typeof Host.setBluetoothPairing === "function")
            Host.setBluetoothPairing(true)
        Host.bluetoothPair(address)
    }

    // 配对窗口是否开启：开启期间代理才允许配对 / 授权服务。
    readonly property bool pairingArmed: {
        try { return hasHost && Host.bluetoothPairingArmed === true }
        catch (e) { return false }
    }

    // 打开 / 关闭配对窗口（由 Host 计时，默认 120 秒后自动关闭）。
    function setPairing(on) {
        if (!hasHost)
            return
        if (typeof Host.setBluetoothPairing === "function")
            Host.setBluetoothPairing(on === true)
    }

    function connect(address) {
        if (hasHost)
            Host.bluetoothConnect(address)
    }

    function disconnect(address) {
        if (hasHost)
            Host.bluetoothDisconnect(address)
    }

    function forget(address) {
        if (hasHost)
            Host.bluetoothForget(address)
    }

    function mediaCommand(command) {
        if (hasHost)
            Host.bluetoothMediaCommand(command)
    }

    function device(address) {
        for (let i = 0; i < devices.length; ++i) {
            if (devices[i].address === address)
                return devices[i]
        }
        return null
    }

    function isBusy(address) {
        return busy === address
    }

    // 媒体播放器：暂停/恢复走同一个入口，和 Dock 胶囊的交互保持一致。
    function toggle() {
        mediaCommand(playing ? "pause" : "play")
    }
}
