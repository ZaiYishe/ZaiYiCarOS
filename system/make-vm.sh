#!/usr/bin/env bash
#
#  Zaiyi CarOS —— 生成 VMware 虚拟机（在 WSL / 任意 Linux 里跑）
#
#  产出一台**开箱即用**的 Debian 车机：开机不出现任何发行版界面、没有登录框，
#  直接进 Zaiyi CarOS 桌面。产物是 Windows 侧 VMware Workstation 能直接打开的
#  .vmdk + .vmx。
#
#  为什么不用安装 ISO：那要在 VMware 里一步步点安装、还会让用户看到发行版界面。
#  这里用 debootstrap 在 Linux 里直接造一块**已经装好**的磁盘镜像，再转成 vmdk，
#  VMware 只是把它挂上去开机而已。
#
#  用法：
#      sudo bash system/make-vm.sh              # 全流程
#      sudo bash system/make-vm.sh base         # 只建基础系统（不装项目、不转 vmdk）
#      sudo bash system/make-vm.sh full         # 基础系统已存在时，只做项目 + 收尾
#
#  可调环境变量：
#      ZC_VM_DIR   产物目录（默认 /root/zcvm，必须在 Linux 原生文件系统上）
#      ZC_SUITE    Debian 版本（默认 trixie = Debian 13，Qt 6.8 满足 >= 6.5）
#      ZC_MIRROR   软件源（默认 deb.debian.org）
#      ZC_DISK_GB  磁盘容量（默认 26）
#      ZC_VM_MEM   虚拟机内存 MB（默认 4096，和车机目标内存一致；镜像内有 zram 兜底）
#      ZC_ARCH     目标架构（默认跟构建机走：amd64 / arm64）
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJ="$(cd "$HERE/.." && pwd)"

OUT="${ZC_VM_DIR:-/root/zcvm}"
SUITE="${ZC_SUITE:-trixie}"
MIRROR="${ZC_MIRROR:-http://deb.debian.org/debian}"
DISK_GB="${ZC_DISK_GB:-26}"
NAME=zcarplay
RAW="$OUT/$NAME.raw"
MNT="$OUT/mnt"
STAGE="${1:-full}"

say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m  ! %s\033[0m\n' "$*"; }
die() { printf '\033[1;31m  x %s\033[0m\n' "$*"; exit 1; }

[ "$(id -u)" = "0" ] || die "需要 root：sudo bash $0"

# 架构：默认跟构建机走（uname -m），可用 ZC_ARCH=amd64|arm64 强制指定做交叉构建。
# 交叉构建（如在 x86_64 宿主上造 arm64 镜像）需要宿主已装 qemu-user-static 且
# binfmt 已注册，否则 chroot 里的 apt/dpkg 跑不起来；同架构构建最省心。
case "${ZC_ARCH:-$(uname -m)}" in
    x86_64|amd64)  ZC_ARCH=amd64;  ZC_TAG=x86_64  ;;
    aarch64|arm64) ZC_ARCH=arm64;  ZC_TAG=aarch64 ;;
    *) die "不支持的架构：${ZC_ARCH:-$(uname -m)}（支持 amd64 / arm64）" ;;
esac

need() { command -v "$1" >/dev/null 2>&1 || die "缺少 $1（apt-get install $2）"; }
# 用 mmdebstrap 而不是 debootstrap：官方镜像早已不再提供未压缩的 Packages，
# 老版 debootstrap 会直接 404 失败；mmdebstrap 能自己处理 .gz/.xz，也更快。
need mmdebstrap mmdebstrap
need qemu-img qemu-utils
need sfdisk fdisk
need losetup util-linux
need mkfs.ext4 e2fsprogs
need zstd zstd
[ "$ZC_ARCH" = "arm64" ] && need mkfs.vfat dosfstools

mkdir -p "$OUT" "$MNT"

LOOP=""
MOUNTED=0
cleanup() {
    set +e
    [ "$MOUNTED" = "1" ] && umount -R "$MNT" 2>/dev/null
    [ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null
    return 0
}
trap cleanup EXIT

attach() {
    LOOP="$(losetup -fP --show "$RAW")"
    echo "  磁盘已挂到 $LOOP"
}
detach() {
    [ -n "$LOOP" ] && losetup -d "$LOOP" 2>/dev/null
    LOOP=""
}

# chroot 里的 DNS：宿主 resolv.conf 常是符号链接，直接 cp 会顺着链接写进宿主 /run，
# 所以先删目标再拷；拷不出可用 nameserver 时写一份固定的兜底。
use_host_dns() {
    rm -f "$MNT/etc/resolv.conf"
    cat /etc/resolv.conf > "$MNT/etc/resolv.conf" 2>/dev/null || true
    grep -q '^nameserver' "$MNT/etc/resolv.conf" 2>/dev/null || \
        printf 'nameserver 10.255.255.254\nnameserver 8.8.8.8\n' > "$MNT/etc/resolv.conf"
}

# ══════════════════════════════════════════════════════════════
#  A. 基础系统
# ══════════════════════════════════════════════════════════════
# 基础系统是否已建好（且架构一致：换 ZC_ARCH 后会强制重建 base）
base_exists() {
    [ -f "$RAW" ] && [ -f "$OUT/.base-done" ] && \
        grep -q "^ARCH=$ZC_ARCH$" "$OUT/.base-done" 2>/dev/null
}

if [ "$STAGE" != "full" ] || ! base_exists; then

    say "创建磁盘 $RAW（${DISK_GB}G，稀疏）"
    rm -f "$RAW"
    truncate -s "${DISK_GB}G" "$RAW"
    if [ "$ZC_ARCH" = "amd64" ]; then
        # MBR 单分区：VMware 走 BIOS 启动，不需要 ESP，分区越简单越不容易翻车
        sfdisk "$RAW" >/dev/null <<'EOF'
label: dos
2048,,83,*
EOF
        attach
        mkfs.ext4 -q -F -L ZCARPLAY "${LOOP}p1"
        mount "${LOOP}p1" "$MNT"
    else
        # GPT + ESP：arm64 世界基本只有 UEFI 引导，ESP 是必须的（512M 足够）
        sfdisk "$RAW" >/dev/null <<'EOF'
label: gpt
firstlba=2048
512M,type=uefi
,,type=linux
EOF
        attach
        mkfs.vfat -F32 -n ZCEFI "${LOOP}p1"
        mkfs.ext4 -q -F -L ZCARPLAY "${LOOP}p2"
        mkdir -p "$MNT/boot/efi"
        mount "${LOOP}p2" "$MNT"
        mount "${LOOP}p1" "$MNT/boot/efi"
    fi
    MOUNTED=1

    say "mmdebstrap $SUITE（minbase）→ $MNT"
    mmdebstrap --variant=minbase \
        --components=main,contrib,non-free,non-free-firmware \
        --include=systemd,systemd-sysv,dbus,ca-certificates \
        --arch=$ZC_ARCH \
        "$SUITE" "$MNT" "$MIRROR"

    say "写基础配置（主机名 / 源 / 网络 / 时区）"
    echo "zcarplay" > "$MNT/etc/hostname"
    cat > "$MNT/etc/hosts" <<'EOF'
127.0.0.1   localhost
127.0.1.1   zcarplay
::1         localhost ip6-localhost ip6-loopback
EOF
    cat > "$MNT/etc/apt/sources.list" <<EOF
deb $MIRROR $SUITE main contrib non-free non-free-firmware
deb $MIRROR $SUITE-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security $SUITE-security main contrib non-free non-free-firmware
# Waydroid 只进 backports（Debian 13 主源没有），安卓侧要用
deb $MIRROR $SUITE-backports main
EOF
    # 时区 / 语言：容器里没有 tzdata 的交互提问
    ln -sf /usr/share/zoneinfo/Asia/Shanghai "$MNT/etc/localtime"
    echo "zh_CN.UTF-8 UTF-8" > "$MNT/etc/locale.gen"
    echo "en_US.UTF-8 UTF-8" >> "$MNT/etc/locale.gen"

    # chroot 里要能装包、建 initramfs
    mount --bind /dev "$MNT/dev"
    mount --bind /dev/pts "$MNT/dev/pts"
    mount -t proc proc "$MNT/proc"
    mount -t sysfs sysfs "$MNT/sys"
    use_host_dns

    say "装内核 / 引导 / 桌面运行依赖（约 1.5G 下载，慢是正常的）"
    if [ "$ZC_ARCH" = "amd64" ]; then
        # BIOS 引导 + VMware 增强工具 + x86 上跑 ARM 应用所需的基础件
        BOOT_PKGS="linux-image-amd64 grub-pc open-vm-tools qemu-user-static"
    else
        # UEFI 引导（arm64 没有 BIOS grub）；安卓 APK 原生执行，无需转译层
        BOOT_PKGS="linux-image-arm64 grub-efi-arm64 grub-efi-arm64-bin"
    fi
    chroot "$MNT" /bin/bash -c "
        set -e
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq --no-install-recommends \
            $BOOT_PKGS initramfs-tools e2fsprogs \
            locales tzdata sudo zstd \
            systemd-timesyncd \
            >/dev/null
    "

    # 自建「双架构内核」：有产物就顶掉发行版内核（BINFMT_MISC 内建、binderfs 打开），
    # 没有就用官方内核，转译层照样能跑（只是 binfmt_misc 变成模块）。
    ZCKERNEL="$(ls -d "$PROJ"/system/kernel/out/*-"$ZC_ARCH" 2>/dev/null | sort | tail -1 || true)"
    if [ -n "${ZCKERNEL:-}" ] && [ -f "$ZCKERNEL/vmlinuz" ]; then
        ZCKVER="$(ls "$ZCKERNEL/modules/lib/modules" | head -1)"
        say "装入自建多架构内核 $ZCKVER"
        cp "$ZCKERNEL/vmlinuz"     "$MNT/boot/vmlinuz-$ZCKVER"
        cp "$ZCKERNEL/System.map"  "$MNT/boot/System.map-$ZCKVER"
        cp "$ZCKERNEL/config-$ZCKVER" "$MNT/boot/config-$ZCKVER"
        mkdir -p "$MNT/lib/modules"
        cp -a "$ZCKERNEL/modules/lib/modules/$ZCKVER" "$MNT/lib/modules/"
        chroot "$MNT" depmod -a "$ZCKVER"
        # 最小内核里 binder 是模块，Waydroid 启动前必须加载
        mkdir -p "$MNT/etc/modules-load.d"
        echo binder_linux > "$MNT/etc/modules-load.d/waydroid.conf"
    else
        warn "没找到自建内核产物（system/kernel/out/*-$ZC_ARCH），使用发行版内核"
    fi

    say "装 Qt6 与图形栈"
    # Qt 6.8（Debian 13）满足项目要求的 > 6.5，不用再折腾 aqtinstall。
    # GuiPrivate 对应 Qt6::GuiPrivate（Host 用到），要单独装 private-dev。
    chroot "$MNT" /bin/bash -c '
        set -e
        export DEBIAN_FRONTEND=noninteractive
        apt-get install -y -qq --no-install-recommends \
            build-essential cmake ninja-build pkg-config \
            qt6-base-dev qt6-base-private-dev \
            qt6-declarative-dev qt6-declarative-private-dev \
            qt6-wayland-dev qt6-multimedia-dev \
            qml6-module-qtquick qml6-module-qtquick-window \
            qml6-module-qtquick-controls qml6-module-qtquick-layouts \
            qml6-module-qtquick-shapes qml6-module-qtquick-templates \
            qml6-module-qtmultimedia qml6-module-qtwayland-compositor \
            libgl1-mesa-dri libegl1 libgles2 libglx-mesa0 \
            libqt6svg6 \
            gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-libav \
            fonts-noto-cjk fonts-dejavu-core \
            bluez libspa-0.2-bluetooth rfkill \
            >/dev/null
    ' || warn "Qt 包有一组没装上，继续（后面构建会暴露具体缺什么）"

    # 音频：PipeWire 系统服务 + WirePlumber 策略，root 桌面才能用 wpctl 调音量，
    # 媒体与安卓容器共用同一个 pulse socket（见 system/install/install-runtime.sh）。
    say "装音频服务（PipeWire / WirePlumber）"
    chroot "$MNT" /bin/bash -c '
        set -e
        export DEBIAN_FRONTEND=noninteractive
        apt-get install -y -qq --no-install-recommends \
            pipewire pipewire-pulse wireplumber pulseaudio-utils \
            >/dev/null
    ' || warn "音频服务没装上，音量会显示未知、媒体无声"

    # 蓝牙：BlueZ 本体在 Qt 组里已装，这里补固件与 PipeWire 的 bluez5 插件。
    # 内核驱动（btusb/hci_uart + 各家协议）都在自建内核里；缺固件时表现为
    # "能看到适配器、一配对就断"，所以 Realtek/Atheros/Intel/MTK/BCM 一并装上。
    say "装蓝牙固件（BlueZ + 各家芯片固件）"
    # 逐个装：某个固件包在源里不存在时不影响其它包（避免一个包名失败连累整组）
    chroot "$MNT" /bin/bash -c '
        export DEBIAN_FRONTEND=noninteractive
        for p in bluez bluez-firmware libspa-0.2-bluetooth \
                 firmware-realtek firmware-atheros firmware-iwlwifi \
                 firmware-mediatek firmware-brcm80211; do
            dpkg -s "$p" >/dev/null 2>&1 && continue
            apt-get install -y -qq --no-install-recommends "$p" >/dev/null 2>&1 || \
                echo "  ! $p 装不上（跳过）"
        done
    ' || warn "蓝牙固件没装齐，个别适配器可能配对失败（不影响桌面启动）"

    # 工具：unzip 装 .zui/APK；python3-venv 建唤醒运行时；libportaudio2 是
    # sounddevice 的底层库；curl/lxc/iptables 给 Waydroid 用。
    say "装安卓/打包工具与语音唤醒依赖"
    chroot "$MNT" /bin/bash -c '
        set -e
        export DEBIAN_FRONTEND=noninteractive
        apt-get install -y -qq --no-install-recommends \
            unzip python3-venv python3-pip libportaudio2 iptables lxc curl \
            >/dev/null
    ' || warn "unzip/唤醒依赖没装齐，.zui 安装或语音唤醒会不可用"

    # aapt 单独装：发行版偶尔会把它并进别的包，不能让它连累上面一整组。
    chroot "$MNT" /bin/bash -c '
        set -e
        export DEBIAN_FRONTEND=noninteractive
        apt-get install -y -qq --no-install-recommends aapt >/dev/null
    ' || warn "aapt 没装上，APK 应用名称/图标会抽取不到（安装本身不受影响）"

    say "装 Waydroid（安卓侧）"
    # 内核 6.12 自带 binder_linux 模块，装上 waydroid 后桌面状态会从
    # unsupported 变成 stopped，modprobe binder_linux 即可起容器。
    # 安卓系统镜像稍后在阶段 B 预置（见 fetch-waydroid-images.py），
    # 首次开机不需要联网下载。
    chroot "$MNT" /bin/bash -c "
        set -e
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq --no-install-recommends -t $SUITE-backports waydroid
    " || warn "Waydroid 没装上，安卓侧会停在 unsupported（不影响桌面启动）"

    say "收尾基础系统"
    chroot "$MNT" /bin/bash -c 'locale-gen >/dev/null 2>&1 || true'
    # fstab 用 UUID，换盘序也不会挂错
    if [ "$ZC_ARCH" = "amd64" ]; then
        ROOT_UUID="$(blkid -s UUID -o value "${LOOP}p1")"
        cat > "$MNT/etc/fstab" <<EOF
UUID=$ROOT_UUID  /  ext4  errors=remount-ro  0 1
EOF
    else
        ESP_UUID="$(blkid -s UUID -o value "${LOOP}p1")"
        ROOT_UUID="$(blkid -s UUID -o value "${LOOP}p2")"
        cat > "$MNT/etc/fstab" <<EOF
UUID=$ROOT_UUID  /         ext4  errors=remount-ro  0 1
UUID=$ESP_UUID   /boot/efi vfat  umask=0077         0 2
EOF
    fi
    echo "SUITE=$SUITE" > "$OUT/.base-done"
    echo "ARCH=$ZC_ARCH" >> "$OUT/.base-done"
    echo "BASE_BUILT_AT=$(date -Iseconds)" >> "$OUT/.base-done"
fi

# ══════════════════════════════════════════════════════════════
#  B. 项目 + 开机链（stage=base 就停在这之前）
# ══════════════════════════════════════════════════════════════
if [ "$STAGE" = "base" ]; then
    say "只建基础系统，完成"
    exit 0
fi

if [ "$MOUNTED" = "0" ]; then
    attach
    if [ "$ZC_ARCH" = "arm64" ]; then
        mount "${LOOP}p2" "$MNT"
        mkdir -p "$MNT/boot/efi"
        mount "${LOOP}p1" "$MNT/boot/efi"
    else
        mount "${LOOP}p1" "$MNT"
    fi
    MOUNTED=1
    mount --bind /dev "$MNT/dev"
    mount --bind /dev/pts "$MNT/dev/pts"
    mount -t proc proc "$MNT/proc"
    mount -t sysfs sysfs "$MNT/sys"
    use_host_dns
fi

say "把项目装到镜像里的 /opt/zcarplay"
mkdir -p "$MNT/opt/zcarplay"
tar -C "$PROJ" \
    --exclude=./dist --exclude=./system/build --exclude='*.log' \
    --exclude=./desk/screenshot.png --exclude='__pycache__' --exclude=./.git \
    --exclude=./models/.venv --exclude=./vm \
    --exclude='./引入的原型' --exclude=./redesign-tmp \
    --exclude=./.vscode --exclude=./.trae --exclude=./.screenshots \
    --exclude='./OMKA-单向多密钥归档' \
    --exclude=./CarOS-demo.mp4 --exclude=./shot-default.png \
    -cf - . | tar -C "$MNT/opt/zcarplay" -xf -

# llama-server 预编译产物按架构归位到 bin/<arch>/（运行期 AiService 按架构选）。
# 自建引擎（tools/build-llama.sh）带的 CPU 变体 / Vulkan 后端 .so 必须一起保留。
source "$HERE/tools/arrange-llama-bin.sh"
arrange_llama_bin "$MNT/opt/zcarplay/models/llm/bin" "$ZC_TAG" quiet

# 语音唤醒：运行时是独立 Python 进程（onnxruntime + sounddevice）。
# 真机镜像在 make-image.sh 里建同一份 venv，这里必须一样建，否则"AI 只能打字、
# 不能语音唤醒"。放在打包 payload 之前，这样 venv 会跟着 models 一起落盘。
say "构建语音唤醒运行时（models/.venv）"
chroot "$MNT" /bin/bash -c '
    set -e
    cd /opt/zcarplay
    [ -x models/.venv/bin/python3 ] || python3 -m venv models/.venv
    if [ -x models/.venv/bin/pip ]; then
        models/.venv/bin/pip install -q --no-input -r models/wake/requirements.txt
    fi
' || warn "语音唤醒依赖安装失败（唤醒不可用，其余功能不受影响）"

# 运行期服务：音频（PipeWire/WirePlumber）、安卓首次开机自动初始化、
# 救援终端 tty2。真机镜像用同一个脚本，保证两边行为一致。
say "安装运行期服务（音频 / 安卓自动初始化 / 蓝牙 / 救援终端）"
chroot "$MNT" /bin/bash /opt/zcarplay/system/install/install-runtime.sh \
    || warn "运行期服务安装不完整，检查 system/install/install-runtime.sh"

# ── 预置安卓系统镜像（首次开机不需要联网）────────────────────
# Waydroid 官方支持"预置镜像"：/etc/waydroid-extra/images/{system.img,vendor.img}
# 存在时，`waydroid init` 直接使用它们、完全不访问 OTA。这里在构建期下载一次
# （约 1.5–3GB），首启的 waydroid init 就会走离线分支。
# 交叉构建（x86 上造 arm64 镜像）拿到的是错误架构的镜像，跳过，保留首启下载。
if [ "${ZC_ANDROID_IMAGE:-1}" = "0" ]; then
    say "跳过预置安卓镜像（ZC_ANDROID_IMAGE=0），首次开机将联网下载"
elif [ "$(uname -m)" != "$ZC_TAG" ]; then
    warn "交叉构建（$(uname -m) → $ZC_TAG）：跳过预置安卓镜像，首次开机将联网下载"
else
    say "预置安卓系统镜像（构建期下载一次，之后首启离线可用）"
    chroot "$MNT" /bin/bash -c "
        set -e
        python3 /opt/zcarplay/system/install/fetch-waydroid-images.py --arch $ZC_TAG
    " || warn "预置安卓镜像失败，首次开机将联网下载（其余功能不受影响）"
fi

if [ "$ZC_ARCH" = "amd64" ]; then
    say "安装双架构转译层（binfmt_misc + qemu-user-static）"
    # --offline：只落盘配置，不往构建机的 /proc/sys/fs/binfmt_misc 里登记
    chroot "$MNT" /bin/bash -c '
        set -e
        bash /opt/zcarplay/system/kernel/multiarch/install-multiarch.sh --offline
    ' || warn "转译层安装未完成，检查 /etc/binfmt.d 与 qemu-*-static"
else
    say "arm64 架构：安卓 APK 原生执行，跳过 x86 转译层"
fi

say "在镜像里构建 zc-desktop"
chroot "$MNT" /bin/bash -c '
    set -e
    cmake -S /opt/zcarplay/system -B /opt/zcarplay/system/build \
          -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo >/dev/null
    cmake --build /opt/zcarplay/system/build
'

VER_LINE="$(chroot "$MNT" /opt/zcarplay/system/build/zc-desktop --version)"
VERSION="$(printf '%s' "$VER_LINE" | awk '{print $3}')"
say "成品版本：$VER_LINE"

# ── 首次开机安装载荷 ────────────────────────────────────────
# 体积大的系统文件不直接铺在 /opt 下：出厂镜像里只留压缩层，
# 第一次开机由 system/install/install-system.sh 解压落盘再进桌面。
# 以后系统变大也还是这一套流程（见 system/打包与安装流程设计.md）。
say "打首次开机安装载荷"
chroot "$MNT" /bin/bash -c '
    if ! command -v zstd >/dev/null 2>&1; then
        apt-get update -qq
        apt-get install -y -qq --no-install-recommends zstd >/dev/null
    fi
' || warn "镜像里没有 zstd，首次开机安装会失败"

PAYLOAD="$MNT/var/lib/zcarplay/payload"
rm -rf "$PAYLOAD"
mkdir -p "$PAYLOAD"
tar -C "$MNT/opt/zcarplay" -cf - models | zstd -9 -T0 -q -o "$PAYLOAD/models.tar.zst"
rm -rf "$MNT/opt/zcarplay/models"

PAYLOAD_BYTES="$(stat -c %s "$PAYLOAD/models.tar.zst")"
PAYLOAD_SHA="$(sha256sum "$PAYLOAD/models.tar.zst" | awk '{print $1}')"
cat > "$PAYLOAD/manifest.json" <<EOF
{
  "schema": 1,
  "product": "Zaiyi CarOS",
  "version": "$VERSION",
  "built_at": "$(date -Iseconds)",
  "arch": "$ZC_TAG",
  "layers": [
    {
      "id": "models",
      "path": "models.tar.zst",
      "bytes": $PAYLOAD_BYTES,
      "sha256": "$PAYLOAD_SHA",
      "mode": "extract",
      "target": "/opt/zcarplay/models",
      "required": true
    }
  ]
}
EOF
chmod 755 "$MNT/opt/zcarplay/system/install/install-system.sh"
# 未安装态：标记不在，第一次开机就会先进安装界面
rm -f "$MNT/var/lib/zcarplay/installed"

say "写启动器 / 开机服务 / 版本横幅"
chroot "$MNT" /bin/bash -c "cat > /etc/zcarplay-release <<EOF
# Zaiyi CarOS 车机桌面 —— 成品信息
NAME=\"Zaiyi CarOS\"
VERSION=$VERSION
VENDOR=Zaiyi© 载异社
PROJECT_DIR=/opt/zcarplay
LAUNCHER=/usr/local/bin/zcarplay
BUILT_AT=$(date -Iseconds)
OS=Zaiyi CarOS OS (Debian $SUITE base)
EOF"

cat > "$MNT/usr/local/bin/zcarplay" <<'EOF'
#!/usr/bin/env bash
# Zaiyi CarOS 车机桌面启动器（版本见 /etc/zcarplay-release）
set -euo pipefail
export ZC_SELF_QML_DIR=/opt/zcarplay/system/qml
export ZC_DESK_QML_DIR=/opt/zcarplay/desk/qml
export ZC_ZUI_DIR=/opt/zcarplay/zui

# 有 X/Wayland 就开窗口（调试用），否则 DRM 直出（车机形态）
if [ -z "${QT_QPA_PLATFORM:-}" ]; then
    if [ -n "${WAYLAND_DISPLAY:-}" ] || [ -n "${DISPLAY:-}" ]; then
        export QT_QPA_PLATFORM=xcb
    else
        export QT_QPA_PLATFORM=eglfs
    fi
fi
# 虚拟机里没有 GPU 直通，走软件渲染至少能起来
if [ ! -e /dev/dri/renderD128 ]; then
    export LIBGL_ALWAYS_SOFTWARE=${LIBGL_ALWAYS_SOFTWARE:-1}
fi

exec /opt/zcarplay/system/build/zc-desktop "$@"
EOF
chmod +x "$MNT/usr/local/bin/zcarplay"

# 桌面服务：占住 tty1 全屏直出，崩了自动拉起
cat > "$MNT/etc/systemd/system/zcarplay.service" <<'EOF'
[Unit]
Description=Zaiyi CarOS 车机桌面
After=systemd-user-sessions.service systemd-networkd.service \
      zc-wireplumber.service waydroid-container.service \
      zcarplay-waydroid-init.service
Conflicts=getty@tty1.service
Wants=systemd-networkd.service zc-wireplumber.service waydroid-container.service \
      zcarplay-waydroid-init.service

[Service]
Type=simple
User=root
PAMName=login
TTYPath=/dev/tty1
StandardInput=tty
StandardOutput=journal
StandardError=append:/var/log/zcarplay.log
# 合成器要在 $XDG_RUNTIME_DIR 下建 wayland-zc 套接字，缺了它只会黑屏
RuntimeDirectory=zcarplay
RuntimeDirectoryMode=0700
# 音频服务也在用这个目录，桌面重启时不能把它删掉
RuntimeDirectoryPreserve=yes
Environment=XDG_RUNTIME_DIR=/run/zcarplay
Environment=QT_QPA_PLATFORM=eglfs
Environment=QT_QUICK_BACKEND=software
# 虚拟机没有 GPU 直通：VMware 的 SVGA3D 与 Qt eglfs 兼容性不稳定，强制软件 GL 保底
Environment=LIBGL_ALWAYS_SOFTWARE=1
# 与 zc-pipewire-pulse 共用同一个运行时目录，媒体/安卓都从这里出声
Environment=PULSE_SERVER=unix:/run/zcarplay/pulse/native
ExecStart=/usr/local/bin/zcarplay
Restart=always
RestartSec=2

[Install]
WantedBy=graphical.target
EOF

# 开机链：默认图形目标 → 只跑我们的桌面，tty1 的 getty 彻底关掉，
# 不给任何登录框/发行版提示露面的机会。
# tty2 例外：留着做救援终端（桌面 eglfs 起不来时不至于完全进不去系统）。
chroot "$MNT" /bin/bash -c '
    set -e
    systemctl set-default graphical.target >/dev/null 2>&1 || true
    systemctl enable zcarplay.service >/dev/null 2>&1
    systemctl mask getty@tty1.service >/dev/null 2>&1 || true
    systemctl enable getty@tty2.service >/dev/null 2>&1 || true
    systemctl disable getty@tty3.service getty@tty4.service \
                     getty@tty5.service getty@tty6.service >/dev/null 2>&1 || true
    systemctl enable systemd-networkd.service systemd-resolved.service >/dev/null 2>&1 || true
'

# 安卓侧：开机先装 binder，否则 /proc/filesystems 里看不到 binder，
# 桌面会把 Waydroid 判成 unsupported。
mkdir -p "$MNT/etc/modules-load.d"
echo binder_linux > "$MNT/etc/modules-load.d/waydroid.conf"

# 网络（NAT 下走 DHCP）
mkdir -p "$MNT/etc/systemd/network"
cat > "$MNT/etc/systemd/network/20-eth.network" <<'EOF'
[Match]
Name=e* en* eth*
[Network]
DHCP=yes
EOF
ln -sf /run/systemd/resolve/stub-resolv.conf "$MNT/etc/resolv.conf"

say "静默启动（去掉一切发行版痕迹）"
cat > "$MNT/etc/default/grub" <<'EOF'
GRUB_DEFAULT=0
GRUB_TIMEOUT=0
GRUB_TIMEOUT_STYLE=hidden
GRUB_HIDDEN_TIMEOUT=0
GRUB_DISTRIBUTOR="Zaiyi CarOS"
GRUB_CMDLINE_LINUX_DEFAULT="quiet loglevel=0 vt.global_cursor_default=0 logo.nologo"
GRUB_CMDLINE_LINUX=""
EOF
cat > "$MNT/etc/issue" <<'EOF'
Zaiyi CarOS
EOF
: > "$MNT/etc/motd"
# 内核日志与系统文案不再往屏幕上吐 Debian 字样
cat > "$MNT/etc/sysctl.d/99-zcarplay-quiet.conf" <<'EOF'
kernel.printk = 0 0 0 0
EOF

say "写引导扇区 + initramfs"
if [ "$ZC_ARCH" = "amd64" ]; then
    chroot "$MNT" /bin/bash -c '
        set -e
        update-initramfs -u -k all >/dev/null
        update-grub >/dev/null
        grub-install --target=i386-pc --boot-directory=/boot --modules="part_msdos ext2" '"$LOOP"' >/dev/null
    '
else
    # UEFI：grub-efi-arm64 写 ESP；chroot 里没有 efivars，--no-nvram 跳过 NVRAM 登记，
    # --removable 落标准可移动路径 /EFI/BOOT/BOOTAA64.EFI，最大化各种板/虚机兼容性
    chroot "$MNT" /bin/bash -c "
        set -e
        update-initramfs -u -k all >/dev/null
        update-grub >/dev/null
        grub-install --target=arm64-efi --efi-directory=/boot/efi --boot-directory=/boot \
                     --no-nvram --removable $LOOP >/dev/null
    "
fi

say "清掉用户态痕迹（保证镜像首次开机会走设置向导）"
rm -rf "$MNT/root/.config/ZCarPlay" "$MNT/root/.cache" "$MNT/root/.local/share/ZCarPlay"

say "清理镜像内缓存"
chroot "$MNT" /bin/bash -c '
    apt-get clean
    rm -rf /var/lib/apt/lists/*
    rm -rf /tmp/* /var/tmp/*
' || true

say "卸载并转成 vmdk"
cd "$OUT"
umount -R "$MNT"
MOUNTED=0
detach

qemu-img convert -f raw -O vmdk -o subformat=monolithicSparse -S 4k "$RAW" "$OUT/$NAME.vmdk"
rm -f "$RAW"

if [ "$ZC_ARCH" = "amd64" ]; then
cat > "$OUT/$NAME.vmx" <<EOF
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "21"
displayName = "Zaiyi CarOS"
guestOS = "debian12-64"
memsize = "${ZC_VM_MEM:-4096}"
numvcpus = "4"
cpuid.coresPerSocket = "2"
firmware = "bios"
pciBridge0.present = "TRUE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
pciBridge5.functions = "8"
pciBridge6.present = "TRUE"
pciBridge6.virtualDev = "pcieRootPort"
pciBridge6.functions = "8"
pciBridge7.present = "TRUE"
pciBridge7.virtualDev = "pcieRootPort"
pciBridge7.functions = "8"
scsi0.present = "TRUE"
scsi0.virtualDev = "lsilogic"
scsi0:0.fileName = "$NAME.vmdk"
scsi0:0.present = "TRUE"
sata0.present = "TRUE"
ethernet0.present = "TRUE"
ethernet0.connectionType = "nat"
ethernet0.virtualDev = "e1000"
ethernet0.addressType = "generated"
sound.present = "TRUE"
sound.autoDetect = "TRUE"
usb.present = "TRUE"
usb_xhci.present = "TRUE"
# 宿主机插着键鼠/摄像头时 VMware 会弹「可移动设备」询问框，挡住开机画面；
# 禁掉自动连接即可，USB 控制器本身保留（不影响虚拟机内的键鼠输入）。
usb.autoConnect.disabled = "TRUE"
svga.autodetect = "TRUE"
svga.vramSize = "268435456"
mks.enable3d = "TRUE"
tools.syncTime = "TRUE"
bios.bootDelay = "0"
msg.autoAnswer = "TRUE"
EOF
else
    warn "arm64 产物：VMware Workstation（x86 宿主）跑不了 arm64 客户机，不生成 .vmx"
    warn "请把 $NAME.vmdk 挂到 ARM 虚机 / 真机上以 UEFI 引导验证"
fi

say "完成"
cat <<EOF
  架构     : $ZC_TAG
  磁盘镜像 : $OUT/$NAME.vmdk
  虚拟机   : $OUT/$NAME.vmx   （用 VMware 打开它即可）
  版本     : $VER_LINE

  下一步：把这两个文件复制到
      C:\\Users\\HP\\Documents\\Virtual Machines\\Zaiyi CarOS\\
  然后 vmrun start 或直接在 VMware 里打开。
EOF
