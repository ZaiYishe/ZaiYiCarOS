#!/usr/bin/env bash
# install-runtime.sh [根目录] —— Zaiyi CarOS 运行期服务安装
#
# 虚拟机镜像（make-vm.sh，chroot 里 /）与真机镜像（make-image.sh）共用这一份，
# 保证两边"开机即用"的行为完全一致：
#
#   1) 音频：PipeWire + WirePlumber + pipewire-pulse 以**系统服务**常驻，
#      共用 /run/zcarplay 作为运行时目录。桌面（root）用 wpctl 直接读写音量，
#      Qt Multimedia 与 Waydroid 容器都通过同一个 pulse socket 出声。
#   2) 安卓：系统镜像由构建期预置到 /etc/waydroid-extra/images（官方
#      "preinstalled images" 目录），首次开机 `waydroid init` 完全离线；
#      只有预置缺失时才等网络下载。虚拟机上按官方要求强制 swiftshader。
#   3) 蓝牙：BlueZ 开机常驻、适配器自动上电，配合 PipeWire 的 bluez5 插件，
#      耳机 / 键盘 / 鼠标 / 手机等大部分标准蓝牙设备开箱可配对。
#   4) 内存：zram 压缩 swap（内存 1/4，最多 1.5GB），4GB 设备上防止 OOM。
#   5) 救援：tty2 保留一个免密 root 登录终端（Ctrl+Alt+F2）。
#      桌面 eglfs 起不来时不会变成"黑屏且无法进入"的死机。
#
# 用法：
#     sudo bash install-runtime.sh            # 装到当前系统
#     sudo bash install-runtime.sh /mnt       # 装到 chroot/镜像根目录
#
set -eu

ROOT="${1:-}"
ROOT="${ROOT%/}"
add() { printf '%s%s' "$ROOT" "$1"; }

if [ -n "$ROOT" ]; then
    SYSTEMCTL=(systemctl --root="$ROOT")
else
    SYSTEMCTL=(systemctl)
fi

# ── 1. /run/zcarplay：合成器 socket 与音频 socket 共用 ─────────
mkdir -p "$(add /etc/tmpfiles.d)"
cat > "$(add /etc/tmpfiles.d/zcarplay.conf)" <<'EOF'
# Zaiyi CarOS：合成器（wayland-zc）与音频（pipewire/pulse）共用运行时目录
d /run/zcarplay 0700 root root -
EOF
# 当前会话里也要立刻存在（tmpfiles 只在开机时生效，装完可能马上 enable --now）
mkdir -p "$(add /run/zcarplay)" 2>/dev/null || true
chmod 0700 "$(add /run/zcarplay)" 2>/dev/null || true
mkdir -p "$(add /etc/systemd/system)" "$(add /usr/local/bin)" 2>/dev/null || true

# 系统更新包投递目录（设置 → 关于 → 系统更新 会扫描这里，U 盘之外的另一条路）
mkdir -p "$(add /var/lib/zcarplay/updates)" 2>/dev/null || true

# ── 2. 音频服务（系统级，root 桌面可直接用 wpctl）────────────
cat > "$(add /etc/systemd/system/zc-pipewire.service)" <<'EOF'
[Unit]
Description=Zaiyi CarOS 音频总线（PipeWire）
After=dbus.service

[Service]
Type=simple
Environment=XDG_RUNTIME_DIR=/run/zcarplay
ExecStart=/usr/bin/pipewire
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

cat > "$(add /etc/systemd/system/zc-pipewire-pulse.service)" <<'EOF'
[Unit]
Description=Zaiyi CarOS 音频 PulseAudio 兼容层（pipewire-pulse）
After=zc-pipewire.service
Requires=zc-pipewire.service

[Service]
Type=simple
Environment=XDG_RUNTIME_DIR=/run/zcarplay
ExecStart=/usr/bin/pipewire-pulse
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

cat > "$(add /etc/systemd/system/zc-wireplumber.service)" <<'EOF'
[Unit]
Description=Zaiyi CarOS 音频策略（WirePlumber）
After=zc-pipewire.service
Requires=zc-pipewire.service

[Service]
Type=simple
Environment=XDG_RUNTIME_DIR=/run/zcarplay
ExecStart=/usr/bin/wireplumber
Restart=always
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF

# ── 3. 安卓子系统初始化（镜像已预置 → 完全离线）───────────────
cat > "$(add /usr/local/bin/zcarplay-waydroid-init)" <<'EOF'
#!/usr/bin/env bash
# 开机初始化安卓。镜像通常已由构建期预置（/etc/waydroid-extra/images），
# 这种情况下 `waydroid init` 不访问网络，几秒完成；预置缺失时才会等网络下载。
#
# 为什么必须自动做：系统开机直接进车机桌面，没有登录框、没有终端应用，
# 用户没有任何地方可以手敲 `waydroid init`。不自动做 = 安卓永远起不来。
set -u
CFG=/var/lib/waydroid/waydroid.cfg
IMG=/var/lib/waydroid/images/system.img
PRE=/etc/waydroid-extra/images/system.img
DONE=/var/lib/waydroid/.zcarplay-init-done

exec >>/var/log/zcarplay-waydroid-init.log 2>&1
echo "== $(date -Is) 安卓初始化开始 =="

[ -f "$DONE" ] && { echo "已初始化过，跳过"; exit 0; }
command -v waydroid >/dev/null 2>&1 || { echo "未安装 waydroid"; exit 0; }

modprobe binder_linux 2>/dev/null || true

if [ -f "$IMG" ] || [ -f "$PRE" ]; then
    echo "系统镜像已就绪（预置或已下载），离线初始化"
else
    # 等网络：虚拟机刚开机时 DHCP 还没完成，直接 init 会失败。
    # 只等 1 分钟——桌面（zcarplay.service）在 After 里等本服务，久等会变黑屏。
    ok=0
    for _ in $(seq 1 12); do
        if getent hosts ota.waydro.id >/dev/null 2>&1; then ok=1; break; fi
        sleep 5
    done
    if [ "$ok" != "1" ]; then
        echo "1 分钟内没有网络，且没有预置镜像，本次跳过（联网后重启会自动重试）"
        exit 0
    fi
    echo "开始下载安卓系统镜像（约 1.5–3GB，首次开机需要几分钟）"
fi

if [ ! -f "$CFG" ]; then
    timeout 3600 waydroid init -f || echo "waydroid init 返回失败，检查产物"
    if [ ! -f "$CFG" ]; then
        echo "没有生成 $CFG，放弃（可重启重试）"
        exit 0
    fi
fi

# 虚拟机上没有 GPU 直通。Waydroid 官方要求非 QEMU 环境强制软件渲染，
# 即 gralloc/EGL 都退回 CPU 实现；真机不写，保留硬件加速。
virt="$(systemd-detect-virt --vm 2>/dev/null || true)"
if [ -n "$virt" ] && [ "$virt" != "none" ]; then
    echo "检测到虚拟化环境：$virt，写入 swiftshader 软件渲染属性"
    python3 - "$CFG" <<'PY'
import sys
path = sys.argv[1]
props = {"ro.hardware.gralloc": "default", "ro.hardware.egl": "swiftshader"}
text = open(path).read()
if "[properties]" not in text:
    text = text.rstrip() + "\n\n[properties]\n"
for key, value in props.items():
    if key + "=" not in text:
        text = text.replace("[properties]", "[properties]\n%s=%s" % (key, value), 1)
open(path, "w").write(text)
PY
    # 离线重算 lxc 配置与 waydroid_base.prop（不下载任何东西），让属性生效
    timeout 600 waydroid upgrade -o >/dev/null 2>&1 || \
        echo "waydroid upgrade -o 未成功（属性已写入 cfg，重启后再试）"
fi

systemctl restart waydroid-container.service 2>/dev/null || true
touch "$DONE"
echo "== $(date -Is) 安卓初始化完成 =="
EOF
chmod +x "$(add /usr/local/bin/zcarplay-waydroid-init)" 2>/dev/null || true

cat > "$(add /etc/systemd/system/zcarplay-waydroid-init.service)" <<'EOF'
[Unit]
Description=Zaiyi CarOS 安卓子系统初始化
# 不挂 network-online.target：预置镜像的离线初始化不需要网络，
# 而 systemd-networkd-wait-online 在没网时会卡满 120 秒，连带拖住桌面。
# 真需要联网下载时，脚本内部自己等网（1 分钟）。
After=network.target
# 初始化过一次就不再跑（脚本末尾写这个标记）；预置镜像的离线初始化也会走一遍
ConditionPathExists=!/var/lib/waydroid/.zcarplay-init-done

[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=infinity
ExecStart=/usr/local/bin/zcarplay-waydroid-init

[Install]
WantedBy=multi-user.target
EOF

# ── 4. 蓝牙：BlueZ 常驻 + 适配器自动上电 ──────────────────────
# 桌面（Host.cpp）全部通过 D-Bus org.bluez 操作适配器/设备/媒体/配对代理，
# 不依赖 bluetoothctl 等命令行工具；只要 bluetooth.service 在跑、适配器上电即可。
mkdir -p "$(add /etc/bluetooth)" "$(add /etc/modprobe.d)"
BLT_CONF="$(add /etc/bluetooth/main.conf)"
if [ ! -f "$BLT_CONF" ]; then
    cat > "$BLT_CONF" <<'EOF'
# Zaiyi CarOS 蓝牙默认配置（BlueZ）
[General]
# 经典蓝牙（BR/EDR）与低功耗（LE）都开：耳机走经典蓝牙，键鼠/手环多为 LE
ControllerMode = dual
# 同时开启 Source/Sink/媒体传输/Socket，覆盖耳机、音箱、键盘、鼠标、手机
Enable = Source,Sink,Media,Socket

[Policy]
# 开机自动给第一个可用的适配器上电（车机没有登录会话去手动打开）
AutoEnable = true
EOF
elif grep -qE '^[[:space:]]*AutoEnable[[:space:]]*=' "$BLT_CONF"; then
    # 已有配置（真机重装/用户改过）：只把自动上电打开，其余保持原样
    sed -i -E 's/^[[:space:]]*AutoEnable[[:space:]]*=.*/AutoEnable = true/' "$BLT_CONF"
else
    printf '\n[Policy]\nAutoEnable = true\n' >> "$BLT_CONF"
fi
# 部分 CSR/Realtek USB 蓝牙棒在自动休眠后掉线或一配对就断，关掉 btusb 自动休眠
cat > "$(add /etc/modprobe.d/zcarplay-bluetooth.conf)" <<'EOF'
# Zaiyi CarOS：避免部分 USB 蓝牙适配器休眠后掉线 / 配对后立即断开
options btusb enable_autosuspend=0
EOF
# 有些主板（车机常见）开机把蓝牙软禁用在 rfkill，适配器根本不会出现。
# 启动 BlueZ 前先解禁；没装 rfkill 命令时用 - 前缀忽略该步。
mkdir -p "$(add /etc/systemd/system/bluetooth.service.d)"
cat > "$(add /etc/systemd/system/bluetooth.service.d/zcarplay.conf)" <<'EOF'
[Service]
ExecStartPre=-/usr/sbin/rfkill unblock bluetooth
EOF

# ── 5. 救援终端：tty2（Ctrl+Alt+F2，默认强制登录）──────────────
# 安全：不再默认免密 root。插一个 USB 键盘按 Ctrl+Alt+F2 就能拿到 root 是
# 物理接触型提权链的入口，也是绕过应用层全部门禁的最短路径。
# 需要救援时，在内核命令行临时追加 zc.rescue=1 再重启（grub 里按 e 编辑），
# 只有该开关存在时才免密登录；平时走普通 agetty 账号口令验证。
mkdir -p "$(add /etc/systemd/system/getty@tty2.service.d)" "$(add /usr/local/sbin)"
cat > "$(add /usr/local/sbin/zc-rescue-getty)" <<'EOF'
#!/bin/sh
# Zaiyi CarOS：tty2 救援终端入口。
# 内核命令行带 zc.rescue=1 时才允许免密 root（显式的物理救援动作），
# 否则按普通登录流程处理，避免默认暴露 root shell。
if grep -qw 'zc.rescue=1' /proc/cmdline 2>/dev/null; then
    exec /sbin/agetty --autologin root --noclear "$1" "$2"
fi
exec /sbin/agetty --noclear "$1" "$2"
EOF
chmod 0755 "$(add /usr/local/sbin/zc-rescue-getty)"
cat > "$(add /etc/systemd/system/getty@tty2.service.d/autologin.conf)" <<'EOF'
# Zaiyi CarOS 救援终端：本地物理按键切换，不经过桌面。
# 桌面进程崩溃或 eglfs 起不来时，用 Ctrl+Alt+F2 进来查
#   journalctl -u zcarplay -b
#   cat /var/log/zcarplay.log
# 默认需要登录；内核命令行加 zc.rescue=1 才免密（见 zc-rescue-getty）。
[Service]
ExecStart=
ExecStart=-/usr/local/sbin/zc-rescue-getty %I $TERM
EOF

# ── 6. 压缩内存 swap（zram）：4GB 设备的兜底 ──────────────────
# 不占磁盘、不用 TF 卡：把一部分内存压成 swap，桌面 + 安卓同时跑时
# 可以把冷页压起来，避免 OOM 杀掉合成器。zstd 压缩比更好，内核不支持时退 lz4。
cat > "$(add /usr/local/bin/zc-zram-setup)" <<'EOF'
#!/bin/sh
# Zaiyi CarOS：创建 zram swap（大小 = 内存 1/4，最多 1.5GB）
set -e
modprobe zram num_devices=1 2>/dev/null || exit 0
[ -e /dev/zram0 ] || exit 0
# 已经启用过就不重复创建（重复 mkswap 会打断正在使用的 swap）
if swapon --show=NAME --noheadings 2>/dev/null | grep -qx '/dev/zram0'; then
    exit 0
fi
mem_mb=$(awk '/MemTotal:/ {print int($2 / 1024)}' /proc/meminfo)
size_mb=$((mem_mb / 4))
if [ "$size_mb" -gt 1536 ]; then size_mb=1536; fi
if [ "$size_mb" -lt 256 ]; then size_mb=256; fi
echo zstd > /sys/block/zram0/comp_algorithm 2>/dev/null \
    || echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null || true
echo "${size_mb}M" > /sys/block/zram0/disksize
mkswap /dev/zram0 >/dev/null
swapon --priority 100 /dev/zram0
EOF
chmod 0755 "$(add /usr/local/bin/zc-zram-setup)"

cat > "$(add /etc/systemd/system/zc-zram.service)" <<'EOF'
[Unit]
Description=Zaiyi CarOS 压缩内存 swap（zram）
DefaultDependencies=no
After=systemd-modules-load.service
Before=swap.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/zc-zram-setup

[Install]
WantedBy=swap.target
EOF

# ── 7. 启用（关掉 getty@tty2 上可能存在的旧 mask）─────────────
"${SYSTEMCTL[@]}" unmask getty@tty2.service >/dev/null 2>&1 || true
"${SYSTEMCTL[@]}" enable --now zc-pipewire.service zc-pipewire-pulse.service \
                                zc-wireplumber.service >/dev/null 2>&1 || \
    "${SYSTEMCTL[@]}" enable zc-pipewire.service zc-pipewire-pulse.service \
                              zc-wireplumber.service >/dev/null 2>&1 || true
"${SYSTEMCTL[@]}" enable zcarplay-waydroid-init.service >/dev/null 2>&1 || true
"${SYSTEMCTL[@]}" enable getty@tty2.service >/dev/null 2>&1 || true
"${SYSTEMCTL[@]}" enable waydroid-container.service >/dev/null 2>&1 || true
"${SYSTEMCTL[@]}" enable bluetooth.service >/dev/null 2>&1 || true
"${SYSTEMCTL[@]}" enable zc-zram.service >/dev/null 2>&1 || true

echo "运行期服务安装完成：音频 / 安卓自动初始化 / 蓝牙 / zram / 救援终端（tty2）"
