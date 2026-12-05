#!/usr/bin/env bash
#
#  Zaiyi CarOS —— 成品镜像【准备】脚本（在 Linux 里跑）
#
#  它把这套桌面**连同它运行所需的整个 Linux 环境**整理成一个可以导出的成品系统：
#
#    1. 依赖自检 / 补齐（Qt6 系统侧库、Waydroid、构建工具、蓝牙固件）
#    2. 准备 **官方 Qt ≥ 6.5**（apt 的 6.4.2 不达标）→ /opt/Qt/<版本>/<架构目录>
#    3. 把项目源码装进 /opt/zcarplay（Linux 原生文件系统，drvfs 上不能构建）
#    4. 在 /opt/zcarplay/build 里用官方 Qt 构建出 zc-desktop
#    5. 预置安卓系统镜像（/etc/waydroid-extra/images，首次开机不需要联网）
#    6. 安装启动器 /usr/local/bin/zcarplay、自助启动项、systemd 单元（默认不启用）
#    7. 写 /etc/zcarplay-release、/etc/motd、/etc/issue（版本 + 出品方）
#    8. 清理 apt 缓存，尽量缩小镜像
#
#  做完之后在 **Windows PowerShell** 里跑 system/export-image.ps1 —— 它负责
#  `wsl --terminate` + `wsl --export`，把整台机器导成一个 Linux 镜像（rootfs tar）。
#
#  用法：
#      sudo bash system/make-image.sh
#      sudo bash system/make-image.sh --install-deps     # 缺依赖时自动 apt 安装
#      ZC_QT_VER=6.9.3 sudo bash system/make-image.sh    # 换官方 Qt 版本
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"     # .../ZaiyiCarOS/system
PROJ="$(cd "$HERE/.." && pwd)"                           # .../ZaiyiCarOS
DEST=/opt/zcarplay
BUILD="$DEST/build"
QT_PREFIX_DIR=/opt/Qt                                    # 官方 Qt 装这里
# 架构自检：官方 Qt 的包名 / 安装目录随宿主架构走。aqtinstall 里
# x86_64 是 host=linux + arch=linux_gcc_64；arm64 是 host=linux_arm64 +
# arch=linux_gcc_arm64（Qt 6.7 起官方才有 arm64 预编译，没有 6.8.3 补丁版 → 默认 6.8.1）。
case "$(uname -m)" in
    x86_64)
        QT_AQT_HOST=linux;       QT_AQT_ARCH=linux_gcc_64;    QT_DIR_NAME=gcc_64
        QT_VER="${ZC_QT_VER:-6.8.3}"                          # 要求 > 6.5
        ;;
    aarch64)
        QT_AQT_HOST=linux_arm64; QT_AQT_ARCH=linux_gcc_arm64; QT_DIR_NAME=linux_gcc_arm64
        QT_VER="${ZC_QT_VER:-6.8.1}"
        ;;
    *) echo "不支持的宿主架构：$(uname -m)（支持 x86_64 / aarch64）"; exit 1 ;;
esac
QTDIR="$QT_PREFIX_DIR/$QT_VER/$QT_DIR_NAME"
INSTALL_DEPS=0
for a in "$@"; do
    [ "$a" = "--install-deps" ] && INSTALL_DEPS=1 || true
done

say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

[ "$(id -u)" = "0" ] || { echo "需要 root：sudo bash $0"; exit 1; }

# ── 0. 项目在不在 ────────────────────────────────────────────
[ -f "$PROJ/system/CMakeLists.txt" ] || { echo "找不到项目根：$PROJ"; exit 1; }

# ── 1. 依赖 ──────────────────────────────────────────────────
# 系统侧：渲染/输入要 xcb/xkb/glib/fontconfig 等（apt 的 Qt 包顺带把运行时库拉齐）；
#         媒体要 GStreamer；音量与蓝牙音频要 PipeWire/wpctl（libspa-0.2-bluetooth
#         提供 A2DP sink）；安卓子系统要 Waydroid；读 APK 元信息要 aapt/unzip。
# 注意：Qt 本体**不用 apt 的 6.4.2**（< 6.5），下一步装官方 Qt。
say "检查依赖"
MISSING=()
# 注意：Ubuntu 24.04 起部分包名带 t64 后缀（time_t 迁移），所以按"任一命中"判断
pkg_present() { dpkg -s "$1" >/dev/null 2>&1; }
for p in build-essential cmake ninja-build qt6-base-dev qt6-declarative-dev \
         qt6-wayland-dev qt6-multimedia-dev aapt unzip sudo python3-pip python3-venv \
         libportaudio2 iptables lxc bluez rfkill libspa-0.2-bluetooth \
         libqt6svg6 pipewire pipewire-pulse pulseaudio-utils \
         gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-libav; do
    pkg_present "$p" || MISSING+=("$p")
done
pkg_present libqt6dbus6 || pkg_present libqt6dbus6t64 || MISSING+=("libqt6dbus6")
command -v wpctl >/dev/null 2>&1 || MISSING+=("wireplumber")
command -v waydroid >/dev/null 2>&1 || MISSING+=("waydroid")
if [ "${#MISSING[@]}" -gt 0 ]; then
    echo "缺少：${MISSING[*]}"
    if [ "$INSTALL_DEPS" = "1" ]; then
        DEBIAN_FRONTEND=noninteractive apt-get update -y
        DEBIAN_FRONTEND=noninteractive apt-get install -y "${MISSING[@]}"
    else
        echo "（加 --install-deps 可自动安装；或先手动装齐再跑）"
    fi
fi

# 蓝牙固件：Ubuntu 用 linux-firmware 整车打包；Debian 拆成 firmware-* 子包。
# 缺固件的适配器在 BlueZ 里表现为"能看到适配器、一配对就断"，所以尽力补齐
# （装不上不打断流程，BlueZ 本体由上面的依赖检查保证）。
for p in linux-firmware firmware-realtek firmware-atheros firmware-iwlwifi \
         firmware-mediatek firmware-brcm80211 bluez-firmware; do
    pkg_present "$p" && continue
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends "$p" \
        >/dev/null 2>&1 || true
done

# ── 1.5 官方 Qt ≥ 6.5（apt 只有 6.4.2，不达标）───────────────
# 用 aqtinstall 直接装进 /opt/Qt。不复制 ~/Qt 的现成品：aqt 会把 .prl/.pri 里的
# 路径 patch 成安装目录，换目录复制会让 CMake 的 Qt6 配置指向旧路径。
say "准备官方 Qt $QT_VER → $QTDIR"
if [ -x "$QTDIR/bin/qmake6" ]; then
    echo "已存在，跳过"
else
    command -v aqt >/dev/null 2>&1 || \
        pip3 install --break-system-packages aqtinstall
    aqt install-qt "$QT_AQT_HOST" desktop "$QT_VER" "$QT_AQT_ARCH" \
        -m qtmultimedia qtwaylandcompositor qtimageformats qtquicktimeline \
        -O "$QT_PREFIX_DIR" || true
fi
# aqt 装出来的目录名与预期不符时（官方 arm64 的目录命名随版本变过），按 qmake6 反查；
# arm64 拉不到官方包时退回系统 Qt（Debian 13 是 6.8，满足 > 6.5）。
if [ ! -x "$QTDIR/bin/qmake6" ] && [ -d "$QT_PREFIX_DIR/$QT_VER" ]; then
    FOUND="$(find "$QT_PREFIX_DIR/$QT_VER" -mindepth 3 -maxdepth 3 -path '*/bin/qmake6' 2>/dev/null | head -1)"
    [ -n "$FOUND" ] && QTDIR="$(dirname "$(dirname "$FOUND")")"
fi
if [ ! -x "$QTDIR/bin/qmake6" ] && [ "$(uname -m)" = "aarch64" ]; then
    SYS_QTDIR="$(qmake6 -query QT_INSTALL_PREFIX 2>/dev/null || true)"
    if [ -n "$SYS_QTDIR" ] && [ -x "$SYS_QTDIR/bin/qmake6" ]; then
        say "官方 arm64 包不可用，退回系统 Qt → $SYS_QTDIR"
        QTDIR="$SYS_QTDIR"
    fi
fi
[ -x "$QTDIR/bin/qmake6" ] || { echo "官方 Qt 未就位：$QTDIR"; exit 1; }
echo "镜像 Qt：$("$QTDIR/bin/qmake6" -query QT_VERSION)"

# ── 2. 源码装进 /opt/zcarplay ────────────────────────────────
say "把项目装到 $DEST"
mkdir -p "$DEST"
# 用 tar 复制（rsync 不一定有）；排掉构建产物 / 日志 / 缓存
tar -C "$PROJ" \
    --exclude=./dist --exclude=./system/build --exclude='*.log' \
    --exclude=./desk/screenshot.png --exclude='__pycache__' --exclude=./.git \
    --exclude=./models/.venv --exclude=./vm \
    --exclude='./引入的原型' --exclude=./redesign-tmp \
    --exclude=./.vscode --exclude=./.trae --exclude=./.screenshots \
    --exclude='./OMKA-单向多密钥归档' \
    --exclude=./CarOS-demo.mp4 --exclude=./shot-default.png \
    -cf - . | tar -C "$DEST" -xf -

# ── 2.2 llama-server 归位（预编译 ELF，按架构分目录）──────────
# 运行期 AiService 按宿主架构在 bin/<arch>/ 找推理引擎。新版自建引擎
# （tools/build-llama.sh）会带同目录运行库与 CPU/Vulkan 后端 .so，
# 必须整目录保留，不能只搬单个文件。
source "$HERE/tools/arrange-llama-bin.sh"
arrange_llama_bin "$DEST/models/llm/bin" "$(uname -m)"

# ── 2.5 语音唤醒运行时（独立 venv，宿主会自动优先使用）────────
# 模型/脚本随源码一起拷进 $DEST/models；这里只补 Python 依赖。
say "准备语音唤醒运行时（models/.venv）"
[ -x "$DEST/models/.venv/bin/python3" ] || python3 -m venv "$DEST/models/.venv" || true
if [ -x "$DEST/models/.venv/bin/pip" ]; then
    "$DEST/models/.venv/bin/pip" install -q -r "$DEST/models/wake/requirements.txt" \
        || echo "（pip 安装失败：语音唤醒会显示不可用，可稍后手动补装）"
fi

# ── 2.6 预置安卓系统镜像（首次开机不需要联网）──────────────
# /etc/waydroid-extra/images/{system.img,vendor.img} 是 Waydroid 官方的
# "preinstalled images" 目录：存在时 `waydroid init` 直接使用、完全不访问 OTA。
# 下载一次（约 1.5–3GB），之后每次开机/重装安卓都不需要网络。
say "预置安卓系统镜像（首次开机不需要联网）"
if [ "${ZC_ANDROID_IMAGE:-1}" = "0" ]; then
    echo "  ZC_ANDROID_IMAGE=0：跳过（首次开机将联网下载）"
elif [ -f /etc/waydroid-extra/images/system.img ] && \
     [ -f /etc/waydroid-extra/images/vendor.img ]; then
    echo "  已存在，跳过"
else
    case "$(uname -m)" in
        x86_64)  ZC_WAYDROID_ARCH=x86_64 ;;
        aarch64) ZC_WAYDROID_ARCH=arm64  ;;
        *)       ZC_WAYDROID_ARCH=""     ;;
    esac
    if [ -n "$ZC_WAYDROID_ARCH" ]; then
        python3 "$DEST/system/install/fetch-waydroid-images.py" \
            --arch "$ZC_WAYDROID_ARCH" \
            || echo "  ! 预置失败：首次开机将联网下载（其余功能不受影响）"
    else
        echo "  ! 未知架构：跳过预置，首次开机将联网下载"
    fi
fi

# ── 3. 构建 ──────────────────────────────────────────────────
say "构建 zc-desktop（官方 Qt $QT_VER）"
# 源码在 drvfs 上时 CMake 会报 Operation not permitted，所以这里一定在 /opt（Linux 原生）
cmake -S "$DEST/system" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo \
      -DCMAKE_PREFIX_PATH="$QTDIR" >/dev/null
cmake --build "$BUILD"

# ── 4. 版本 / 出品方（唯一权威来源是 CMakeLists 的 project VERSION）──
VER_LINE="$("$BUILD/zc-desktop" --version)"
VERSION="$(printf '%s' "$VER_LINE" | awk '{print $3}')"
say "成品版本：$VER_LINE"
cat > /etc/zcarplay-release <<EOF
# Zaiyi CarOS 车机桌面 —— 成品信息
NAME="Zaiyi CarOS"
VERSION=$VERSION
VENDOR=Zaiyi© 载异社
PROJECT_DIR=$DEST
LAUNCHER=/usr/local/bin/zcarplay
BUILT_AT=$(date -Iseconds)
OS=$( . /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-Linux}" )
EOF

# ── 5. 启动器 / 自助启动 / systemd 单元 ──────────────────────
say "安装启动器"
cat > /usr/local/bin/zcarplay <<EOF
#!/usr/bin/env bash
# Zaiyi CarOS 车机桌面启动器（版本见 /etc/zcarplay-release）
set -euo pipefail
export ZC_SELF_QML_DIR=$DEST/system/qml
export ZC_DESK_QML_DIR=$DEST/desk/qml
export ZC_ZUI_DIR=$DEST/zui
export ZC_SECURITY_SCRIPT=$DEST/system/security/zcsecurity.py

# 官方 Qt $QT_VER（apt 的 6.4.2 不满足 > 6.5）
export QTDIR=$QTDIR
export LD_LIBRARY_PATH="\$QTDIR/lib:\${LD_LIBRARY_PATH:-}"
export QT_PLUGIN_PATH="\$QTDIR/plugins"
export QML_IMPORT_PATH="\$QTDIR/qml"
export QML2_IMPORT_PATH="\$QTDIR/qml"
export QT_QPA_PLATFORM_PLUGIN_PATH="\$QTDIR/plugins/platforms"

# 平台选择：
#   · 真机 / 车机（有 DRM+GPU，无桌面） → eglfs 全屏直出
#   · 有 X / Wayland 桌面（开发、WSLg、虚拟机）→ 作为普通窗口嵌进去
if [ -z "\${QT_QPA_PLATFORM:-}" ]; then
    if [ -n "\${WAYLAND_DISPLAY:-}" ] || [ -n "\${DISPLAY:-}" ]; then
        export QT_QPA_PLATFORM=xcb
    else
        export QT_QPA_PLATFORM=eglfs
    fi
fi

# 无 GPU 的机器上让 Mesa 走软件渲染，至少能起来（会慢）
if [ ! -e /dev/dri/renderD128 ]; then
    export LIBGL_ALWAYS_SOFTWARE=\${LIBGL_ALWAYS_SOFTWARE:-1}
fi

exec $BUILD/zc-desktop "\$@"
EOF
chmod +x /usr/local/bin/zcarplay

# 桌面环境里的自助启动项（服务器/车机上一般用下面的 systemd 单元）
mkdir -p /usr/share/applications
cat > /usr/share/applications/zcarplay.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Zaiyi CarOS
Comment=Zaiyi CarOS 车机桌面（Wayland 合成器）
Exec=/usr/local/bin/zcarplay
Terminal=false
Categories=System;Utility;
EOF

# systemd 单元：默认**不启用**。车机要开机即用再 `systemctl enable zcarplay`
cat > /etc/systemd/system/zcarplay.service <<'EOF'
[Unit]
Description=Zaiyi CarOS 车机桌面（Wayland 合成器）
After=systemd-user-sessions.service zc-wireplumber.service waydroid-container.service \
      zcarplay-waydroid-init.service
Wants=zc-wireplumber.service waydroid-container.service \
      zcarplay-waydroid-init.service
Conflicts=getty@tty1.service

[Service]
Type=simple
User=root
PAMName=login
TTYPath=/dev/tty1
StandardInput=tty
StandardOutput=journal
StandardError=append:/var/log/zcarplay.log
# 合成器与音频服务共用运行时目录（音频服务见 install-runtime.sh）
RuntimeDirectory=zcarplay
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes
Environment=XDG_RUNTIME_DIR=/run/zcarplay
Environment=QT_QPA_PLATFORM=eglfs
Environment=PULSE_SERVER=unix:/run/zcarplay/pulse/native
ExecStart=/usr/local/bin/zcarplay
Restart=always
RestartSec=2

[Install]
WantedBy=graphical.target
EOF

# ── 5.1 运行期服务（音频 / 安卓初始化 / 蓝牙 / 救援终端）───────
# 与虚拟机镜像 make-vm.sh 共用同一份脚本，保证真机与虚拟机行为不分叉。
say "安装运行期服务（音频 / 安卓自动初始化 / 蓝牙 / 救援终端）"
bash "$DEST/system/install/install-runtime.sh" \
    || echo "  ! 运行期服务安装不完整，检查 system/install/install-runtime.sh"

# ── 5.5 网络互通（安卓 ⇄ Linux）────────────────────────────
# 宿主机侧：确保网桥 NAT / 转发规则一定存在。Waydroid 自带的 waydroid-net.sh
# 会做同样的事，但它依赖 LXC 与 nft/iptables 的组合，个别内核上会静默失败。
# 这里幂等地补一遍；安卓容器内的默认路由由桌面进程启动安卓会话后自动补齐。
say "配置网络互通（安卓 ⇄ Linux）"
cat > /usr/local/bin/zcarplay-net-up <<'EOF'
#!/usr/bin/env bash
# Zaiyi CarOS —— 宿主机侧网络互通（Waydroid ⇄ Linux），幂等，可重复执行
set -u
BRIDGE=waydroid0
NET=192.168.240.0/24
IPT="$(command -v iptables-legacy || command -v iptables || true)"
[ -n "$IPT" ] || exit 0

sysctl -q -w net.ipv4.ip_forward=1 2>/dev/null || true

# 等网桥出现（waydroid-container 刚启动时还没有）
for _ in $(seq 1 15); do
    ip link show "$BRIDGE" >/dev/null 2>&1 && break
    sleep 1
done
ip link show "$BRIDGE" >/dev/null 2>&1 || exit 0

$IPT -t nat -C POSTROUTING -s "$NET" ! -d "$NET" -j MASQUERADE 2>/dev/null || \
    $IPT -t nat -A POSTROUTING -s "$NET" ! -d "$NET" -j MASQUERADE
$IPT -C FORWARD -i "$BRIDGE" -j ACCEPT 2>/dev/null || $IPT -I FORWARD -i "$BRIDGE" -j ACCEPT
$IPT -C FORWARD -o "$BRIDGE" -j ACCEPT 2>/dev/null || $IPT -I FORWARD -o "$BRIDGE" -j ACCEPT
for p in 53 67; do
    $IPT -C INPUT -i "$BRIDGE" -p udp --dport "$p" -j ACCEPT 2>/dev/null || \
        $IPT -I INPUT -i "$BRIDGE" -p udp --dport "$p" -j ACCEPT
done
exit 0
EOF
chmod +x /usr/local/bin/zcarplay-net-up

cat > /etc/systemd/system/zcarplay-network.service <<'EOF'
[Unit]
Description=Zaiyi CarOS 网络互通（安卓 ⇄ Linux）
After=waydroid-container.service
Wants=waydroid-container.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/zcarplay-net-up
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
systemctl enable zcarplay-network.service >/dev/null 2>&1 || true

# ── 6. 登录横幅 ──────────────────────────────────────────────
say "写入版本横幅"
BANNER="Zaiyi CarOS $VERSION · Zaiyi© 载异社"
printf '%s\n' "$BANNER" > /etc/issue
printf '\n  %s\n  项目：%s    启动：zcarplay    版本详情：cat /etc/zcarplay-release\n\n' \
       "$BANNER" "$DEST" > /etc/motd

# ── 7. 瘦身 ─────────────────────────────────────────────────
say "清理 apt 缓存"
apt-get clean
rm -rf /var/lib/apt/lists/* 2>/dev/null || true

say "完成"
cat <<EOF
  项目已装到 : $DEST
  可执行文件 : $BUILD/zc-desktop   （zcarplay --version → $(printf '%s' "$VER_LINE")）
  启动器     : /usr/local/bin/zcarplay
  成品信息   : /etc/zcarplay-release

  下一步（在 Windows PowerShell 里执行，导出成 Linux 镜像）：
      powershell -ExecutionPolicy Bypass -File "system\\export-image.ps1"
EOF
