#!/usr/bin/env bash
# 开发用：构建桌面合成器，并以内嵌（nested）方式跑在 WSLg 上。
#   wsl -d Ubuntu-24.04 -e bash "/mnt/d/ZaiyiCarOS/system/dev-run.sh"
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ── Qt 版本 ──────────────────────────────────────────────
# 要求 Qt > 6.5。Ubuntu 24.04 的 apt 只有 6.4.2，不达标。
# 优先用官方安装的 Qt（aqtinstall 装到 ~/Qt/6.8*/gcc_64），没有再回退系统 Qt。
QT_PREFIX=""
for d in "$HOME"/Qt/6.8*/gcc_64 "$HOME"/Qt/6.9*/gcc_64 "$HOME"/Qt/6.1[0-9]*/gcc_64; do
    [ -x "$d/bin/qmake6" ] && { QT_PREFIX="$d"; break; }
done
if [ -n "$QT_PREFIX" ]; then
    echo "--- 使用 Qt: $("$QT_PREFIX/bin/qmake6" -query QT_VERSION) ($QT_PREFIX) ---"
    export PATH="$QT_PREFIX/bin:$PATH"
    export LD_LIBRARY_PATH="$QT_PREFIX/lib:${LD_LIBRARY_PATH:-}"
    export QT_PLUGIN_PATH="$QT_PREFIX/plugins"
    export QML_IMPORT_PATH="$QT_PREFIX/qml"
    export QML2_IMPORT_PATH="$QT_PREFIX/qml"
    export QT_QPA_PLATFORM_PLUGIN_PATH="$QT_PREFIX/plugins/platforms"
    CMAKE_QT_ARGS=(-DCMAKE_PREFIX_PATH="$QT_PREFIX")
else
    echo "--- 未找到 ~/Qt 下的官方 Qt，回退系统 Qt（可能 < 6.5）---"
    CMAKE_QT_ARGS=()
fi

# 源码在 /mnt/d（drvfs），CMake 直接在 drvfs 上跑会报 "Operation not permitted"，
# 所以构建目录放到 Linux 原生文件系统里。用不同目录避免新旧 Qt 的产物混在一起。
BUILD_SUFFIX=""
if [ -n "$QT_PREFIX" ]; then
    BUILD_SUFFIX="-$(basename "$(dirname "$QT_PREFIX")")"   # 例如 -6.8.3
fi
BUILD="${ZC_BUILD_DIR:-$HOME/.cache/zcarplay-build$BUILD_SUFFIX}"

cmake -S "$HERE" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo "${CMAKE_QT_ARGS[@]}"
cmake --build "$BUILD"

# 可执行文件不在源码树旁，用环境变量告诉它 QML 在哪
export ZC_SELF_QML_DIR="$HERE/qml"
export ZC_DESK_QML_DIR="$(cd "$HERE/../desk/qml" && pwd)"
export ZC_ZUI_DIR="$(cd "$HERE/../zui" && pwd)"
# 安全服务脚本跟着源码走：二进制在 ~/.cache 里，不能靠 appDir 反推。
export ZC_SECURITY_SCRIPT="$HERE/security/zcsecurity.py"

# 必须走 X11(WSLg 的 XWayland)，不要让它变成 WSLg 的 Wayland 客户端：
# 那样 WSLg 的 HiDPI 会让嵌套合成器把输出缩放报成 2，
# Waydroid 的 HWComposer 就会按半尺寸建表面（1063x834 变成 532x417），
# 安卓画面缩在中间一小块。走 X11 时缩放恒为 1，安卓正好 1:1 铺满内容区。
export QT_QPA_PLATFORM=xcb

echo "--- 启动合成器（WSLg 里会弹出一个窗口；客户端用 WAYLAND_DISPLAY=wayland-zc）---"
exec "$BUILD/zc-desktop"
