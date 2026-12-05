pragma Singleton
import QtQuick
import QtMultimedia

/*!
    Media —— 媒体播放中枢（单例）

    播放器必须活在这里，而不是活在某一个界面的组件里：
    这样即使媒体 App 没开着（或用户按了 Home），Dock 长胶囊依然能继续
    控制播放 / 上一首 / 下一首，也依然能知道"现在在放什么"。

    播放源来自 Platform.usbMedia（C++ 侧异步扫描 U 盘得到的真实文件列表）。
*/
QtObject {
    id: media

    // ── 播放器 ───────────────────────────────────────────
    property MediaPlayer player: MediaPlayer {
        id: mp

        audioOutput: out

        onMediaStatusChanged: {
            // 播完自动下一首。只有一首时**不能**再 next() ——
            // 那会重新加载同一首、放完再 next，变成无限重播 + 疯狂读盘。
            if (mediaStatus === MediaPlayer.EndOfMedia)
                media.onFinished()
        }
        onPlaybackStateChanged: media._bump()
        onErrorOccurred: (error, errorString) => {
            media.errorText = errorString
        }
    }

    property AudioOutput out: AudioOutput {
        id: out
        volume: 0.8
    }

    // ── 播放列表 ─────────────────────────────────────────
    property var playlist: []
    property int currentIndex: -1
    property string errorText: ""

    readonly property var current: (currentIndex >= 0 && currentIndex < playlist.length)
                                   ? playlist[currentIndex] : null

    readonly property bool hasSource: player.source != ""
    readonly property bool playing: player.playbackState === MediaPlayer.PlayingState
    readonly property bool paused: player.playbackState === MediaPlayer.PausedState
    // 只要加载了媒体就算"活动"（暂停时胶囊也要能点播放）
    readonly property bool active: hasSource
    readonly property bool hasPlaylist: playlist.length > 1
    readonly property bool isVideo: current ? current.kind === "video" : false

    readonly property string title: {
        if (player.metaData && player.metaData.title)
            return String(player.metaData.title)
        return current ? current.name : ""
    }
    readonly property string artist: {
        if (!player.metaData)
            return ""
        var a = player.metaData.albumArtist
        if (!a) a = player.metaData.contributingArtist
        return a ? String(a) : ""
    }

    readonly property real position: player.position
    readonly property real duration: player.duration
    readonly property real volume: out.volume

    // 用于强制刷新界面的信号（position/duration 是 player 的属性，直接绑定即可）
    signal bumped()
    function _bump() { bumped() }

    // ── 文件路径 → 合法的 file URL ───────────────────────
    function toUrl(path) {
        var parts = String(path).split("/")
        for (var i = 0; i < parts.length; ++i)
            parts[i] = encodeURIComponent(parts[i])
        return "file://" + parts.join("/")
    }

    // ── 控制 ─────────────────────────────────────────────
    function playList(items, index) {
        playlist = items ? items.slice() : []
        setIndex(index === undefined ? 0 : index)
    }

    function setIndex(index) {
        if (index < 0 || index >= playlist.length)
            return
        currentIndex = index
        errorText = ""
        player.source = toUrl(playlist[index].path)
        player.play()
    }

    function playItem(items, item) {
        var list = items ? items.slice() : []
        var index = 0
        for (var i = 0; i < list.length; ++i) {
            if (list[i].path === item.path) { index = i; break }
        }
        playList(list, index)
    }

    function toggle() {
        if (!hasSource)
            return
        if (playing)
            player.pause()
        else
            player.play()
    }

    function next() {
        if (playlist.length <= 1)
            return
        setIndex((currentIndex + 1) % playlist.length)
    }

    // 一首放完：列表里还有别的才接着放；只有一首就停住。
    // （以前这里无条件 next()，单曲时会无限重播同一首、反复读盘）
    function onFinished() {
        if (playlist.length > 1)
            setIndex((currentIndex + 1) % playlist.length)
    }

    function previous() {
        if (playlist.length === 0)
            return
        // 播到 3 秒以后按"上一首"先回到本曲开头，符合常见播放器习惯
        if (player.position > 3000) {
            player.position = 0
            return
        }
        if (playlist.length <= 1)
            return
        setIndex((currentIndex - 1 + playlist.length) % playlist.length)
    }

    function stop() {
        player.stop()
        player.source = ""
        currentIndex = -1
    }

    function seek(ms) {
        player.position = ms
    }

    function volumeStep(delta) {
        out.volume = Math.max(0, Math.min(1, out.volume + delta))
    }

    function setVolume(value) {
        out.volume = Math.max(0, Math.min(1, value))
    }

    // 格式化 mm:ss
    function formatTime(ms) {
        if (!ms || ms < 0)
            return "0:00"
        var total = Math.floor(ms / 1000)
        var m = Math.floor(total / 60)
        var s = total % 60
        return m + ":" + (s < 10 ? "0" + s : s)
    }
}
