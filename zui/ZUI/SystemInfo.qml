pragma Singleton
import QtQuick

/*!
    SystemInfo —— 受权限保护的系统详细信息（只读）

    所有读取都要先通过 Permissions 校验。没有权限时只返回
    { declared, granted, available, reason }，不会返回任何数据字段；
    有权限但当前环境取不到数据时 available=false，reason 说明原因。

        const b = SystemInfo.bluetooth("dev.zcarplay.notes")
        if (b.granted && b.available)
            console.log(b.adapter, b.name, b.deviceCount)

        const w = SystemInfo.wifi("dev.zcarplay.notes")
        if (w.granted && w.available)
            console.log(w.ssid, w.signalPercent, w.ip)

        const l = SystemInfo.location("dev.zcarplay.notes")
        const s = SystemInfo.system("dev.zcarplay.notes")

    各 section 的主要字段：
    · bluetooth: adapter, address, name, powered, blocked, devices[]
    · wifi:      connected, interface, ssid, signal, signalPercent,
                 frequencyMhz, ip, interfaces[], networkOnline/Interface/Ip
    · location:  timezone, utcOffsetMinutes, locale, country, precision,
                 latitude / longitude（当前没有 GNSS，固定为空）
    · system:    product, kernel, arch, hostname, uptimeSec, cpuUsage,
                 memUsage, memUsedMb, memTotalMb, temperatureC,
                 networkOnline/Interface/Ip, netRx/TxBytesPerSec,
                 systemVolume, mediaActive/Title/Artist, version, vendor,
                 storage[], battery

    权限只提供读取，不提供任何系统控制能力。
    独立预览（没有 Host）时 available 恒为 false，reason 为 no-host。
*/
QtObject {
    id: systemInfo

    readonly property var sections: ["bluetooth", "wifi", "location", "system"]

    readonly property var _host: {
        try {
            return (typeof Host !== "undefined" && Host !== null) ? Host : null
        } catch (e) {
            return null
        }
    }

    /*!
        读取指定 section。
        appId 必须与 manifest.id 一致；section 支持 bluetooth / wifi /
        location / system（device、network 为 system 的别名）。
    */
    function read(appId, section) {
        const sec = String(section || "").trim().toLowerCase()
        if (_host) {
            try {
                return _host.systemInfoGet(String(appId || ""), sec)
            } catch (e) {}
        }
        return {
            section: sec,
            permission: sec,
            declared: false,
            granted: false,
            available: false,
            reason: "no-host"
        }
    }

    //! 蓝牙适配器与配对设备
    function bluetooth(appId) {
        return read(appId, "bluetooth")
    }

    //! 无线网络连接与信号
    function wifi(appId) {
        return read(appId, "wifi")
    }

    //! 粗略定位（系统时区 / 区域）
    function location(appId) {
        return read(appId, "location")
    }

    //! 系统 / 控制中心状态
    function system(appId) {
        return read(appId, "system")
    }

    //! 一次读取全部 section
    function snapshot(appId) {
        const out = ({})
        for (let i = 0; i < sections.length; ++i) {
            const key = sections[i]
            out[key] = read(appId, key)
        }
        return out
    }

    //! 当前是否真的能读到某项信息
    function available(appId, section) {
        const info = read(appId, section)
        return info.granted === true && info.available === true
    }

    //! 读取失败的原因：permission-not-declared / permission-denied /
    //! no-adapter / no-host / unknown-section
    function reason(appId, section) {
        return read(appId, section).reason || ""
    }
}
