# Zaiyi CarOS

**版本 0.3.8** · Zaiyi© 载异社

一套用 Qt 6 + QML 从零写的 Linux 车机桌面。桌面本身就是 Wayland 合成器，自带一套叫 ZUI 的声明式 UI 框架，还能把安卓应用（Waydroid）像普通应用一样请进桌面，窗口和本机应用同等待遇。

## 先说清楚几件事

- 这个项目很大一部分代码是 AI 辅助生成的。QML 界面、C++ 合成器宿主、安全模块、打包脚本都有 AI 参与的痕迹，我们也没有把每一行都吃透。
- 它现在只是个"能跑起来的原型"。边界处理粗糙、测试覆盖有限、性能和稳定性都有明显问题，离装到车上天天用还有距离。
- 我们是学生，课业和考试占掉了大部分精力。所以选择先放出来慢慢迭代，而不是打磨到满意再发布。

觉得哪里写得糟？那多半是真的糟，欢迎直接指出来或者提 PR。我们更把它当一份"学生用 AI 能做到什么程度"的样本，而不是什么成熟车机系统。

另外说明一下仓库的边界：这里只有源代码和文档。离线大模型的 GGUF 权重（好几个 GB）、预编译的 llama-server、自建内核产物都不在里面，脚本会按需下载或构建；成品镜像用下文的打包脚本自己生成。

## 它是什么

```
┌──────────────────────────────────────────────────────────────┐
│  Zaiyi CarOS 桌面 = Wayland 合成器（Shell）                     │
│                                                              │
│   ┌────────┐  ┌──────────────────────────────────────────┐   │
│   │        │  │  内置应用窗口（设置 / 应用商城，用 ZUI 写） │   │
│   │  Dock  │  │──────────────────────────────────────────│   │
│   │        │  │  客户端窗口层：第三方应用 & 安卓应用        │   │
│   │        │  │  （Wayland 客户端表面，真的进程）          │   │
│   │        │  │──────────────────────────────────────────│   │
│   │        │  │  主屏：应用网格 + 页码指示器               │   │
│   └────────┘  └──────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────┘
```

整块桌面由三部分拼成：

- 合成器 Shell：用 QtWaylandCompositor 写的 Wayland 合成器。它既是"桌面"，也是所有应用窗口的显示服务。开发时作为普通窗口嵌在 WSLg 里跑，真机上走 eglfs/DRM 全屏输出。
- ZUI 框架：独立于车机业务的轻量声明式 UI 库（设计令牌 + 链式修饰符 + 一组控件），系统自带的应用全是用它写的。
- Waydroid 集成：安卓应用跑在 LXC 容器里，窗口作为 Wayland 客户端落进桌面的客户端窗口层，跟本机应用待遇完全一致。

## 仓库结构

```
Zaiyi CarOS/
├── zui/                     ← ZUI 框架（独立、可复用）
│   └── ZUI/                 ←   模块名 ZUI，图标往 assets/icons/ 里丢就能用
│   └── examples/hello/      ←   一个最小的 ZUI 应用包示例
├── models/                  ← 语音唤醒：模型 + 独立运行时
│   ├── tc_resnet8_wakeword.onnx(+.data)
│   └── wake/wake_runtime.py
├── desk/                    ← 桌面 Shell 的 UI 层（合成器与原型共用）
│   ├── run.py               ←   纯 QML 原型启动器（PySide6，快速看效果）
│   └── qml/ZCarPlay/        ←   主题、单例、控件、内置应用、层级容器
└── system/                  ← 产品本体：合成器宿主（C++ + QML）
    ├── CMakeLists.txt       ←   构建；版本号的唯一权威来源
    ├── dev-run.sh           ←   一键构建 + 运行（开发用）
    ├── make-vm.sh           ←   造一台开箱即用的 Debian 车机 VM（vmdk）
    ├── make-image.sh        ←   打包：项目装进 /opt/zcarplay 并构建
    ├── export-image.ps1     ←   打包：在 Windows 侧导出镜像
    ├── kernel/              ←   最小内核 + 模块化组件（amd64 + arm64）
    ├── install/             ←   首次开机安装
    ├── src/                 ←   Host / AgentBridge / main.cpp
    └── qml/Main.qml         ←   合成器本体：WaylandCompositor + XdgShell + 各层
```

开发文档不在这个仓库里，见文末说明。

## 把它跑起来

环境：Ubuntu 24.04（WSL2 或真机）。

Qt 版本要注意：WaylandCompositor 需要 Qt ≥ 6.5，但 Ubuntu 24.04 的 apt 只有 6.4.2，不达标。所以建议用 aqtinstall 装官方 Qt 6.8.3 LTS 到 `~/Qt`，`dev-run.sh` 会自动优先用它：

```bash
python3 -m pip install --user --break-system-packages aqtinstall
aqt install-qt linux desktop 6.8.3 linux_gcc_64 \
    -m qtmultimedia qtwaylandcompositor qtimageformats qtquicktimeline -O ~/Qt
```

其他依赖：

```bash
sudo apt-get install -y qt6-wayland qt6-multimedia-dev qml6-module-qtmultimedia \
     fonts-noto-cjk qt6-declarative-dev libqt6svg6 \
     gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad \
     gstreamer1.0-plugins-ugly gstreamer1.0-libav
```

中文字体（fonts-noto-cjk）别漏，没有它界面全是方块。想跑安卓子系统的话，还需要自定义内核（要开 binder）、waydroid、libndk 翻译层这些，虚拟机镜像里已经都配好了。

然后一键构建运行：

```bash
wsl -d Ubuntu-24.04 -e bash "/mnt/d/ZaiyiCarOS/system/dev-run.sh"
```

两个小坑提前说：

- 源码放在 /mnt/d 这类 Windows 挂载盘上时，CMake 构建目录必须挪到 Linux 原生文件系统，否则会报 Operation not permitted（dev-run.sh 已经处理好了）。
- 开发时合成器必须走 X11（`QT_QPA_PLATFORM=xcb`，脚本已设好）。如果让它以 Wayland 客户端身份跑在 WSLg 里，HiDPI 缩放会让安卓画面缩成中间一小块。

`desk/run.py` 是纯 QML 原型启动器（PySide6），不编译 C++ 就能先看界面效果。

## 系统都有什么

挑几件值得一提的：

- 安卓应用托管。Waydroid 跑安卓，窗口作为 Wayland 客户端直接落进桌面，和内置应用一样 1:1 铺满内容区、不压 Dock。启动进度是真实的——画面真的画到桌面上了才算 100%，卡住了会如实告诉你卡在哪一步。
- 媒体。播放 U 盘里的音视频，关掉界面播放不会停（播放器在服务层，不在界面上）。音量和播放控制是 Linux、安卓两边一起管的：PipeWire / MPRIS / 安卓 media key。
- 文件管理器 + Files API。真实的文件系统浏览器，但只认下载、本地媒体库、安卓共享这三个用户目录，系统目录一律不暴露。所有应用读写本地文件都走 Files 这一个入口。
- 半屏屏幕键盘。26 键全键盘 + 中文全拼候选词，词库内置离线。英文字母数字能打进任何 Wayland 客户端；中文目前只能打给系统自己的输入框（Qt 6.4 没暴露 IME 协议，这是已知限制）。
- 语音唤醒。唤醒词 "Hey Zinnia"，TC-ResNet8 模型在独立进程里跑，设置里有开关，检测到唤醒屏幕底部会有小提示。
- 提示 App。对标 Windows「开始使用」的内置引导，首次开机会自动弹，7 章把桌面用法讲一遍。
- 控制中心。系统负载、网络速率（带实时流量图）、主题、语言、安卓状态。
- 自适应分辨率。UI 全部按 1194×834 的设计稿换算，窗口小就等比缩小，大了就锁定逻辑分辨率整体放大，排版比例永远不乱。安卓窗口走独立的虚拟显示器通道，全屏、分屏、竖屏都有人管。
- 应用安装。U 盘的 Carplay_App 目录里放 zip / deb / rpm / AppImage / tar.gz / apk 都认，装完直接出现在主屏。
- AI Agent 接口。本地 unix socket，外部 Agent 可以读页面结构、模拟点击和输入、调用应用注册的 Intent，带 token 鉴权。这是系统级能力，不是某个 App 的私有功能。
- 安全模块。应用包 Ed25519 签名校验、策略验签与防回滚、吊销判定、病毒扫描闸门、审计日志，原则是默认拒绝。详见 [system/security/](system/security/)。

## 想给它写应用？

ZUI 应用说穿了就是一个普通的 zip：根目录放一个 manifest.json，再加入口 QML 和图标，拷进 U 盘的 Carplay_App 目录，在应用商城里点一下就装上了。装完的纯 QML 应用直接跑在窗口层里，不另起进程，动画、布局、生命周期都和内置应用一模一样。[zui/examples/hello/](zui/examples/hello/) 里有个最小例子可以照着玩。

组件文档、Agent 协议细节、打包规范这些开发者指南不放在 GitHub 上。想深入玩的话，请移步我们官方哔哩哔哩账号，教程和最新动态都在那边更新。

## 打包成镜像

把桌面连同它需要的整个 Linux 环境（Qt6、Waydroid、PipeWire……）打成一份可分发的镜像。分两步走，因为导出必须在 Windows 侧做：

```bash
# ① 在 Linux 里：装依赖自检 → 项目装到 /opt/zcarplay → 构建 → 瘦身
sudo bash system/make-image.sh              # 缺依赖时加 --install-deps 自动 apt 安装
```

```powershell
# ② 在 Windows PowerShell 里：导出 rootfs 镜像（可选 zstd 压缩）
powershell -ExecutionPolicy Bypass -File "system\export-image.ps1"
```

产物在 dist/ 下：ZaiyiCarOS-0.3.8-rootfs.tar（以及 .zst 压缩版），是整台 Linux 的根文件系统，项目装在 /opt/zcarplay。

镜像的三种用法：

```powershell
# A) 作为 WSL 发行版导入（Windows）
wsl --import ZCarPlay D:\wsl\ZCarPlay "dist\ZaiyiCarOS-0.3.8-rootfs.tar"
wsl -d ZCarPlay -e /usr/local/bin/zcarplay
```

```bash
# B) 作为容器根文件系统
docker import dist/ZaiyiCarOS-0.3.8-rootfs.tar zcarplay:0.3.8

# C) 直接解包铺到已有的 Linux 机器上
sudo mkdir -p /mnt/target && sudo tar -C /mnt/target -xf dist/ZaiyiCarOS-0.3.8-rootfs.tar
```

要说明的是，这是根文件系统镜像，不是可启动盘——里面没有内核和引导器，不能直接刷机开机。想要开机即用的完整体验，用下面这条命令造一台 VMware 虚拟机（.vmdk + .vmx，开机直接进桌面，音频、安卓、蓝牙都配好了）：

```bash
sudo bash system/make-vm.sh                 # 可选：ZC_ARCH=arm64 / ZC_DISK_GB=26
```

## 内核

system/kernel/ 里是一套最小内核方案：内核本体只保留能开机的那一层（initramfs、ext4、virtio、串口、binderfs 这些），其余全部编成模块，按子系统打成组件包。好处是内核几乎不用重编，换驱动只替换组件包，amd64 和 arm64 共用同一套配置。

```bash
bash system/kernel/build-kernel.sh                     # amd64 + arm64
bash system/kernel/test/run-qemu.sh --arch amd64 --kdir system/kernel/out/<ver>-amd64
```

QEMU 启动自检会在串口打印 ZC-CORE:ALL-OK，见到它就是通过了。

## 接下来想做的

- waydroid-up.sh：把安卓冷启动顺序固化成一条命令
- D-Bus 对外 API：让外部应用往 Dock 和控制中心注册快捷按钮
- 屏幕键盘支持中文打进第三方应用：等 Qt 出公开的 text-input API 就改用 IME 协议
- 把开发者文档整理成更正式的版本

## 版本

版本号的唯一权威来源是 system/CMakeLists.txt 里的 `project(zcarplay-desktop VERSION 0.3.8)`。改这一处，它会自动流到 `zc-desktop --version`、设置页「关于」和镜像里的 /etc/zcarplay-release。

## 许可

见 [LICENSE](LICENSE)。
