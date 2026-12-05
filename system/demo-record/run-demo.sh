#!/usr/bin/env bash
# 无头全功能演示录制：
#   在 Xvfb 虚拟显示里启动真实合成器（与 dev-run.sh 完全相同的渲染路径），
#   ffmpeg 直抓 Xvfb 帧得到视频（窗口永远不会出现在真实桌面上），
#   driver.py 走 agent socket 驱动全功能演示，并同步截图。
#
# 用法: wsl -d Ubuntu-24.04 -e bash /opt/zc/system/demo-record/run-demo.sh
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
OUT="$REPO/demo-recording"
SHOTS="$OUT/shots"
DEMO_USB="/tmp/zcdemo-usb"
DEMO_HOME="/tmp/zcdemo-home"
DISP=":99"

log() { echo "[run $(date +%H:%M:%S)] $*"; }

mkdir -p "$OUT" "$SHOTS"
: > "$OUT/run.log"

# ── 0) 环境检查：录制需要独占 agent socket 与 wayland-zc ──
if pgrep -x zc-desktop >/dev/null 2>&1; then
    log "发现已运行的 zc-desktop，结束它（录制需独占 agent socket）"
    pkill -x zc-desktop || true
    sleep 1.5
fi
rm -f "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/zcarplay-agent.sock" 2>/dev/null || true
rm -f "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/wayland-zc" 2>/dev/null || true
pkill -f "Xvfb $DISP" 2>/dev/null || true
sleep 0.5

# ── 1) 解析 Qt 环境（与 dev-run.sh 一致）并增量构建 ──
# 注意：dev-run.sh 的 exec 不透传参数，不能借它做"只构建"，这里直接用 cmake。
QT_PREFIX=""
for d in "$HOME"/Qt/6.8*/gcc_64 "$HOME"/Qt/6.9*/gcc_64 "$HOME"/Qt/6.1[0-9]*/gcc_64; do
    [ -x "$d/bin/qmake6" ] && { QT_PREFIX="$d"; break; }
done
BUILD="${ZC_BUILD_DIR:-$HOME/.cache/zcarplay-build$([ -n "$QT_PREFIX" ] && echo "-$(basename "$(dirname "$QT_PREFIX")")")}"
log "增量构建: $BUILD"
CMAKE_QT_ARGS=()
if [ -n "$QT_PREFIX" ]; then
    export PATH="$QT_PREFIX/bin:$PATH"
    export LD_LIBRARY_PATH="$QT_PREFIX/lib:${LD_LIBRARY_PATH:-}"
    export QT_PLUGIN_PATH="$QT_PREFIX/plugins"
    export QML_IMPORT_PATH="$QT_PREFIX/qml"
    export QML2_IMPORT_PATH="$QT_PREFIX/qml"
    export QT_QPA_PLATFORM_PLUGIN_PATH="$QT_PREFIX/plugins/platforms"
    CMAKE_QT_ARGS=(-DCMAKE_PREFIX_PATH="$QT_PREFIX")
fi
if ! cmake -S "$REPO/system" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
        "${CMAKE_QT_ARGS[@]}" > "$OUT/build.log" 2>&1 \
   || ! cmake --build "$BUILD" >> "$OUT/build.log" 2>&1; then
    log "构建失败，见 $OUT/build.log"
    exit 1
fi
[ -x "$BUILD/zc-desktop" ] || { log "找不到构建产物 $BUILD/zc-desktop"; exit 1; }
log "构建产物: $BUILD/zc-desktop"

# ── 3) 演示素材（全新 U 盘目录 + 全新 HOME = 首启向导可见）──
log "生成演示素材"
sudo rm -rf "$DEMO_USB" "$DEMO_HOME"
rm -f "$SHOTS"/*.png "$OUT/shots.md" 2>/dev/null || true
python3 "$HERE/fixtures.py" "$DEMO_USB" "$DEMO_HOME" > "$OUT/fixtures.log" 2>&1

# ── 4) Xvfb 虚拟显示（窗口只活在这里，真实桌面看不到）──
log "启动 Xvfb $DISP (1280x900)"
Xvfb "$DISP" -screen 0 1280x900x24 -nolisten tcp > "$OUT/xvfb.log" 2>&1 &
XVFB_PID=$!
for i in $(seq 1 40); do xdpyinfo -display "$DISP" >/dev/null 2>&1 && break; sleep 0.25; done
xdpyinfo -display "$DISP" >/dev/null 2>&1 || { log "Xvfb 启动失败"; exit 1; }

# ── 5) 启动合成器（与 dev-run.sh 同一套环境，仅换 DISPLAY/HOME/USB）──
export PATH="$QT_PREFIX/bin:$PATH"
export LD_LIBRARY_PATH="$QT_PREFIX/lib:${LD_LIBRARY_PATH:-}"
export QT_PLUGIN_PATH="$QT_PREFIX/plugins"
export QML_IMPORT_PATH="$QT_PREFIX/qml"
export QML2_IMPORT_PATH="$QT_PREFIX/qml"
export QT_QPA_PLATFORM_PLUGIN_PATH="$QT_PREFIX/plugins/platforms"
export QT_QPA_PLATFORM=xcb
export ZC_SELF_QML_DIR="$REPO/system/qml"
export ZC_DESK_QML_DIR="$REPO/desk/qml"
export ZC_ZUI_DIR="$REPO/zui"
export ZC_FAKE_USB="$DEMO_USB"
export HOME="$DEMO_HOME"
export DISPLAY="$DISP"
# 音频演示只走画面不走声音：指向一个不存在的 PulseAudio 服务，
# Qt Multimedia 连不上就静音播放（否则 WSLg 的音频桥会把测试音送到 Windows 扬声器）
export PULSE_SERVER="unix:/tmp/zc-silent-pulse"

log "启动合成器（无头）"
FFMPEG_PID=""
"$BUILD/zc-desktop" > "$OUT/compositor.log" 2>&1 &
COMP_PID=$!
trap 'for p in "$COMP_PID" "$XVFB_PID" "$FFMPEG_PID"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done' EXIT

# ── 6) 等窗口出现并取几何 ──
GEO=""
for i in $(seq 1 80); do
    if ! kill -0 "$COMP_PID" 2>/dev/null; then
        log "合成器提前退出:"; tail -20 "$OUT/compositor.log"
        if grep -q "QT_QUICK\|GL\|glx\|EGL" "$OUT/compositor.log" 2>/dev/null; then
            log "尝试软件渲染回退 QT_QUICK_BACKEND=software"
            export QT_QUICK_BACKEND=software
            "$BUILD/zc-desktop" > "$OUT/compositor.log" 2>&1 &
            COMP_PID=$!
        else
            exit 1
        fi
    fi
    GEO=$(xwininfo -display "$DISP" -name "Zaiyi CarOS Desktop" -stats 2>/dev/null | awk '
        /Absolute upper-left X:/ {x=$4} /Absolute upper-left Y:/ {y=$4}
        /^  Width:/ {w=$2} /^  Height:/ {h=$2}
        END {if (w>0) print x","y","w","h}' || true)
    [ -n "$GEO" ] && break
    sleep 0.5
done
[ -n "$GEO" ] || { log "窗口未出现"; tail -20 "$OUT/compositor.log"; exit 1; }
log "窗口几何: $GEO"
IFS=',' read -r GX GY GW GH <<< "$GEO"

# ── 7) 开始录制（30fps / CRF16 / 原生分辨率）；ZC_VIDEO=0 时跳过视频、只出截图 ──
FFMPEG_PID=""
if [ "${ZC_VIDEO:-1}" != "0" ]; then
    log "开始录制视频"
    ffmpeg -y -loglevel warning -f x11grab -framerate 30 \
        -video_size "${GW}x${GH}" -i "$DISP+$GX,$GY" \
        -c:v libx264 -preset slow -crf 16 -pix_fmt yuv420p -movflags +faststart \
        "$OUT/Zaiyi-CarOS-full-demo.mp4" > "$OUT/ffmpeg.log" 2>&1 &
    FFMPEG_PID=$!
    sleep 1
    kill -0 "$FFMPEG_PID" 2>/dev/null || { log "ffmpeg 启动失败"; tail -10 "$OUT/ffmpeg.log"; exit 1; }
else
    log "ZC_VIDEO=0：跳过视频录制，仅截图"
fi

# ── 8) 驱动全功能演示（同步截图）──
log "驱动演示时间线"
set +e
ZC_AGENT_BIN="$BUILD/zc-desktop" ZC_GRAB="$GEO" ZC_SHOTS="$SHOTS" \
ZC_DISPLAY="$DISP" ZC_LOG="$OUT/driver.log" \
    python3 "$HERE/driver.py"
DRIVER_RC=$?
set -e
log "driver 退出码 $DRIVER_RC"

# ── 9) 收尾 ──
log "结束录制"
if [ -n "$FFMPEG_PID" ]; then
    kill -INT "$FFMPEG_PID" 2>/dev/null || true
    for i in $(seq 1 30); do kill -0 "$FFMPEG_PID" 2>/dev/null || break; sleep 0.5; done
fi
kill "$COMP_PID" 2>/dev/null || true
sleep 1
kill "$XVFB_PID" 2>/dev/null || true
waydroid session stop >/dev/null 2>&1 || true

# ── 10) 产物校验 ──
log "── 产物 ──"
if [ -n "$FFMPEG_PID" ]; then
    ffprobe -v error -show_entries format=duration,size -of default=nw=1 \
        "$OUT/Zaiyi-CarOS-full-demo.mp4" 2>/dev/null || log "视频缺失!"
fi
echo "截图数量: $(ls "$SHOTS"/*.png 2>/dev/null | wc -l)"
log "完成: $OUT"
exit 0
