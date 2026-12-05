# Zaiyi CarOS 车机桌面

> **版本 0.3.8** · **Zaiyi© 载异社**
> 版本号的唯一权威来源是 `system/CMakeLists.txt` 的 `project(zcarplay-desktop VERSION 0.3.8)`，
> 它会流到 `zc-desktop --version`、设置页「关于」和镜像里的 `/etc/zcarplay-release`（详见 §10）。

一套用 **Qt 6 + QML** 从零搭的 Linux 车机桌面：桌面本身就是 **Wayland 合成器**，自带一套叫 **ZUI** 的声明式 UI 框架，并能把 **Android 应用（Waydroid）** 当成普通应用一样托管进桌面。

---

## 写在前面：这是一个不成熟的项目

先把话说明白，免得看到后面有落差：

- **项目里有很大一部分代码是 AI 辅助生成的。** QML 界面、C++ 合成器宿主、安全模块和打包脚本，AI 都参与了大量实现，我们并没有把每一行都完全吃透。
- **它现在做得并不好。** 功能上属于「能跑起来的原型」：边界情况处理粗糙、测试覆盖很有限、性能和稳定性都还有明显问题，离装到车上天天用还有距离。
- **我们是学生，实在没时间。** 课业和考试占掉了大部分精力，只能先把想法做成一个能演示、能继续迭代的东西放出来，而不是打磨到满意再发布。

所以选择开源：如果你觉得某处写得很糟，那多半是真的糟，欢迎直接指出或提 PR。我们更希望它作为「学生用 AI 能做到什么程度」的一份样本，而不是一个成熟的车机系统。

> **关于本仓库包含什么**：这里只有**源代码和文档**（`system/` 桌面本体与打包脚本、`desk/` 应用、`zui/` 框架、`developer markdown/` 开发文档、语音唤醒模型与运行时）。以下内容**不在仓库里**，由脚本按需下载或构建：离线 LLM 的 GGUF 权重（数 GB）、预编译的 `llama-server` 推理引擎（`system/tools/build-llama.sh` 可自行构建）、自建内核产物（`system/kernel/` 下的构建脚本会产出）。成品镜像 / 虚拟机用 §11 的打包脚本生成；各目录去留的详细审计见 [系统成分审计.md](系统成分审计.md)。

---

## 1. 它是什么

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

三块拼起来：

| 组成 | 说明 |
|---|---|
| **合成器 Shell** | `QtWaylandCompositor` 写的 Wayland 合成器。它既是"桌面"，又是所有应用窗口的显示服务。开发时作为普通窗口嵌在 WSLg 里跑，真机上用 eglfs/DRM 全屏输出 |
| **ZUI 框架** | 独立于车机业务的轻量声明式 UI 库（设计令牌 + 链式修饰符 + 一组控件），系统自带应用都用它写 |
| **Waydroid 集成** | 安卓应用通过 Waydroid（LXC 里的 Android）运行，窗口作为 Wayland 客户端落进桌面的"客户端窗口层"，和本机应用待遇完全一致 |

---

## 2. 目录结构

```
Zaiyi CarOS/
├── zui/                     ← ZUI 框架（独立、可复用）
│   └── ZUI/                 ←   模块名 ZUI
│       └── assets/icons/    ←   矢量图库：把 .svg / .png 丢进来就能用（见 §6.6）
├── developer markdown/      ← 开发者文档：Develop.md 快速起手 + 11 篇功能板块
├── models/                  ← 语音唤醒：模型 + 独立运行时（见 §8.7）
│   ├── tc_resnet8_wakeword.onnx(+.data)
│   └── wake/wake_runtime.py
├── desk/                    ← 桌面 Shell（UI 层，合成器与原型共用）
│   ├── run.py               ←   纯 QML 原型启动器（PySide6，快速看效果）
│   └── qml/
│       ├── main.qml         ←   原型入口
│       └── ZCarPlay/        ←   模块名 ZCarPlay / ZCarPlay.*
│           ├── Theme.qml    ←   几何令牌（只放尺寸）
│           ├── Core/        ←   数据与状态（都是单例）
│           ├── Controls/    ←   原子控件
│           ├── Views/       ←   组合视图
│           ├── Apps/        ←   内置应用（用 ZUI 写；含 TipsApp「提示」系统指南）
│           └── Layers/      ←   层级容器（按 z 叠放；含 SetupLayer 首启向导 / PromptLayer 全局提示面板）
└── system/                  ← 产品本体：合成器宿主（C++ + QML）
    ├── CMakeLists.txt       ←   构建 + ★版本号唯一权威来源（project ... VERSION 0.3.8）
    ├── dev-run.sh           ←   一键构建 + 运行（开发用，WSLg 嵌套）
    ├── make-vm.sh           ←   从零造一台开箱即用的 Debian 车机 VM（vmdk，见 §11）
    ├── make-image.sh        ←   打包【准备】：项目装进 /opt/zcarplay 并构建（见 §11）
    ├── export-image.ps1     ←   打包【导出】：在 Windows 侧导成 Linux 镜像（见 §11）
    ├── kernel/              ←   最小内核 + 模块化组件（amd64 + arm64）与 binfmt 转译层
    │   ├── build-kernel.sh  ←   出镜像 + 全量模块 + 组件包（见 §13）
    │   ├── config/          ←   两架构基线 + 启动白名单 + 元信息片段
    │   ├── tools/           ←   配置最小化 / 漂移检查 / 组件打包
    │   └── test/            ←   QEMU 双架构启动自检
    ├── install/             ←   首次开机安装（payload 解压 → 进桌面）
    ├── wsl_mount_manager.py ←   WSL 盘符挂载辅助（开发/调试用）
    ├── src/
    │   ├── main.cpp         ←   宿主：建引擎、挂导入路径、注入 Host（--version / --android-icon / --agent）
    │   ├── Host.h/.cpp      ←   平台能力（系统负载/设置持久化/U 盘/安装/Waydroid/媒体/文件）
    │   ├── AgentBridge.h/.cpp ← AI Agent 的本地 socket 桥（见 §6.15）
    │   └── testclient_main.cpp
    └── qml/
        └── Main.qml         ←   合成器本体：WaylandCompositor + XdgShell + 各层
```

打包产物与镜像默认落在 `dist/`（见 §11）。

> `desk/` 里的 UI 层同时被**合成器**和**原型启动器**复用，两边不会分叉。

---

## 3. 层级：桌面是怎么叠起来的

`system/qml/Main.qml` 里按 `z` 从低到高叠放：

| z | 层 | 职责 |
|---|---|---|
| 10 | `BackgroundLayer` | 壁纸（跟随设置里的明暗/预设渐变） |
| 20 | `HomeLayer` | 应用网格 + 页码指示器；没有应用时显示空态 |
| 25 | `clientLayer` | **客户端窗口层**：第三方应用 / 安卓应用的 Wayland 表面。和内置应用窗口占据**完全相同的内容区**（Dock 右侧）。原生客户端按槽位 `configure` 1:1 重排；安卓由独立的"虚拟显示器"控制器（[AndroidDisplay.qml](file:///d:/Z CarPlay/system/qml/AndroidDisplay.qml)，见 §9.4）对齐槽位，生效前按同一比例等比缩放进槽位，绝不拉伸变形、绝不压到 Dock；桌面整体缩放时不改安卓分辨率，只缩放画面。装饰方面：先通过 `XdgDecorationManagerV1` 协商服务端装饰；对仍自绘 CSD 阴影/圆角的客户端（Edge/Chromium、GTK 等），按 `xdg_surface.windowGeometry` 反向偏移并裁掉阴影，使**真实内容矩形**严格对齐槽位。不给 `FullscreenState`（否则 Chromium 会把标签栏一起隐藏）。入场/退场只做透明度渐变、**不做任何位移**；有表面就显示，没有"等对齐才出现"的透明度门控；打开内置应用或按 Home 时一起淡出——**同一时间只显示一个前台应用**，看上去就是 ZUI 应用本身 |
| 30 | `AppWindowLayer` | 内置应用与系统面板（媒体 / 设置 / 应用商城） |
| 40 | `DockLayer` | 左侧 Dock（控制中心 + **自适应长胶囊** + 键盘 + 主页） |
| 50 | `DockPopupLayer` | 控制中心浮窗（永远最上层） |
| 58 | `KeyboardLayer` | **半屏屏幕键盘**（中英文 / 拼音），只在需要时滑入 |
| 60 | `ToastLayer` | 提示条 |
| 62 | `WakeHintLayer` | 语音唤醒反馈：检测到唤醒词后从底部弹出小提示方框，约 2.6 秒自动收起（见 §8.7） |
| 70 | `PromptLayer` | **全局提示面板**：`Prompts.show(...)` 后从内容区底部往上滑入（见 §6.8） |

**两条硬规则**（都踩过坑）：
1. 客户端窗口层被裁剪在 `x = dockWidth`、宽 `contentWidth` 的内容区内 → 任何应用的窗口都不可能盖住 Dock。
2. 打开客户端应用前必须先 `closePanel()` → 否则内置应用面板（z=30）会一直盖在客户端窗口（z=25）上面，表现就是"点了别的应用看到的还是设置"。

---

## 4. 跨层通信：平台门面 `Host`

UI 层不直接碰系统，统一走 `Platform`（QML 单例）→ `Host`（C++ 宿主注入的 context property）。

```
QML（Platform / Settings / Apps / ...）
        │  有宿主时走真实现
        ▼
Host（C++，system/src/Host.cpp）
        │  没有宿主时（PySide6 原型）自动降级为内置模拟数据
        ▼
Linux 系统
```

`Host` 提供的能力：

| 分类 | 接口 |
|---|---|
| 系统负载 | `cpuUsage` / `memUsage` / `memUsedMb` / `memTotalMb` / `temperatureC`（读 `/proc/stat`、`/proc/meminfo`、`/sys/class/thermal`） |
| 网络 | `networkOnline` / `networkInterface` / `networkIp` / `netRxBytesPerSec` / `netTxBytesPerSec` + `networkChanged` 信号（默认路由网卡 + `/sys/class/net/*/statistics` 实测吞吐）；启动安卓会话后自动补齐默认路由，保证**安卓 ⇄ Linux 互通** |
| 设置持久化 | `getString(key, def)` / `setString(key, value)`（QSettings） |
| U 盘 | `scanUsbPackages()`、`usbChanged` 信号（找挂载点里的 `Carplay_App` 目录） |
| 安装 | `install(path, kind)` / `installAuto(path)`（按扩展名判类型）、`installProgress` / `installFinished` 信号 |
| 应用注册表 | `installedApps()`、`uninstallApp(id)` |
| Waydroid | `waydroidState`、**`waydroidApps`（属性，只读缓存不阻塞）**、`waydroidLaunch(pkg)`、`waydroidStartSession()` / `waydroidStopSession()`、`waydroidAppLeftForeground()`、`waydroidKey(name)` |
| 安卓启动进度 | `androidBootProgress`（0~1）、`androidPhase`（`idle`/`starting`/`booting`/`ready`/`display`/`running`）、`androidPhaseDetail`（卡在哪一步）、`androidBootPromptMuted` + `androidBootProgressChanged` 信号 |
| 客户端表面 | `notifySurfaceContent(appId, hasContent)`：客户端"画面真的画出来"的硬证据（启动进度最后一步靠它） |
| 应用设置 | `appSettingGet(appId, key, def)` / `appSettingSet(appId, key, value)`：ZUI 包在 manifest 声明的配置项（见 §6.14.1） |
| 本机 AI | `aiAsk(appId, prompt, opts)` / `aiCancel(id)` / `aiStatus()` / `aiContexts()` / `aiContextInfo(appId)` / `aiClearContext(appId)` / `aiSetModelActive(key, on)` / `aiSetIdleSeconds(s)` + `aiChunk` / `aiDone` / `aiFailed` / `aiStateChanged` / `aiContextChanged` 信号；QML 侧门面是 `AI` 单例 |
| 开发者模式 | `developerMode`（属性）：带 `ZC_DEV=1` 启动才为真。本机 AI 没有独立应用、对普通用户完全隐形，只有开发者模式下设置中心才多出「AI」调试页 |
| 语音唤醒 | `voiceWakeStatus`（`running`/`starting`/`unavailable`）、`setVoiceWakeEnabled(on)`、`simulateWakeWord()` + `wakeWordDetected(prob)` / `voiceWakeStatusChanged` 信号（见 §8.7） |
| 文件系统 | `browseRoots` / `isBrowsablePath` / `fsList` / `fsSearch` / `fsCopy` / `fsDelete` / `fileExists` / `assocAll` / `assocSet` / `launchWithFile`；QML 侧稳定门面是 `Files` 单例（见 §8.6） |
| 媒体 | `usbMedia`（U 盘音视频列表）+ `usbMediaChanged`、`refreshUsbMedia()` |
| 音量 / 播放 | `systemVolume`（PipeWire `wpctl` 实测）、`systemVolumeStep/Set/ToggleMute`、`linuxMediaActive/Title/Artist`（MPRIS over D-Bus）、`mprisCommand(cmd)`、`androidMediaActive`、`androidMediaKey(cmd)` |
| 屏幕键盘 | `sendKey(qtKey, pressed)`、`setWaylandSeat(seat)`（把合成器的默认 seat 交给平台层） |

---

## 5. 运行与调试

### 5.1 环境

- Ubuntu 24.04（WSL2 或真机）
- **Qt ≥ 6.5**（WaylandCompositor + 常用 QML 模块）。Ubuntu 24.04 的 apt 只有 **6.4.2，不达标**，
  所以开发环境用 `aqtinstall` 装了官方 **Qt 6.8.3 LTS** 到 `~/Qt/6.8.3/gcc_64`；
  `dev-run.sh` 会自动优先用它（找不到才回退系统 Qt）。重装方法：
  ```bash
  python3 -m pip install --user --break-system-packages aqtinstall
  aqt install-qt linux desktop 6.8.3 linux_gcc_64 \
      -m qtmultimedia qtwaylandcompositor qtimageformats qtquicktimeline -O ~/Qt
  ```
  > 6.8 起 `qtwayland` 模块改名 `qtwaylandcompositor`；`qtdeclarative` / `qtsvg` 已并入 base 包，不用单独装。
- 矢量图标库需要 **Qt SVG 图片插件**：官方 Qt 自带（`plugins/imageformats/libqsvg.so`）；
  走 apt 系统 Qt 时才需要 `libqt6svg6`（缺了它 `.svg` 图标不显示，PNG 不受影响）
- 媒体 App 需要 **Qt Multimedia**：官方 Qt 用 `qtmultimedia` 模块；走 apt 时装 `qt6-multimedia-dev`、`qml6-module-qtmultimedia` 与 GStreamer 插件
- 中文字体（`fonts-noto-cjk`）——没有 CJK 字体界面会全是方块
- 安卓子系统另需：自定义内核（开 `CONFIG_ANDROID_BINDER_IPC` / `BINDERFS`）、`waydroid`、`libndk` ARM 翻译层、`aapt`、`unzip`、`lzip`
- 原型启动器（`desk/run.py`）走 PySide6，需要 `pip install PySide6 PySide6-Addons`
  —— QtMultimedia 在 **Addons** 里，只装 Essentials 会报 `module "QtMultimedia" is not installed`
- 可选（键鼠自动化验证用）：`imagemagick`、`xdotool`

### 5.2 构建运行

```bash
# 依赖（Debian / Ubuntu）
sudo apt-get install -y qt6-wayland qt6-multimedia-dev qml6-module-qtmultimedia \
     fonts-noto-cjk qt6-declarative-dev libqt6svg6 \
     gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad \
     gstreamer1.0-plugins-ugly gstreamer1.0-libav

# 源码在 /mnt/d（drvfs）时，CMake 构建目录必须放到 Linux 原生文件系统，否则报 Operation not permitted
wsl -d Ubuntu-24.04 -e bash "/mnt/d/ZaiyiCarOS/system/dev-run.sh"
```

`dev-run.sh` 做的事：自动挑选 Qt（优先 `~/Qt` 下的官方 ≥6.5，否则系统 Qt）→ `cmake -S system -B ~/.cache/zcarplay-build-<Qt 版本>` → 编译 → 用环境变量告诉可执行文件 QML 在哪 → 启动。

> ⚠️ **合成器必须走 X11（`QT_QPA_PLATFORM=xcb`）**，`dev-run.sh` 已经帮你设好了。
> 原因：如果它被当成 WSLg 的 Wayland 客户端跑，WSLg 的 HiDPI 会让嵌套合成器把输出缩放报成 2，
> 于是 Waydroid 的 HWComposer 按半尺寸建表面（1063×834 变成 532×417），安卓画面会缩在中间一小块。
> 只有**安卓会话**才用 `WAYLAND_DISPLAY=wayland-zc`。

### 5.2.1 分辨率策略（ZUI 锁定 / 安卓独立自适应）

**ZUI 桌面锁定分辨率**：启动时把设计画布（1194×834）等比放进屏幕得到锁定基准，之后

| 窗口大小 | 行为 |
|---|---|
| **≥ 基准** | 桌面逻辑分辨率**固定在基准**，内容整体等比放大贴合窗口（`pixelScale > 1`），多出来的空间露出窗口底色；客户端 / 安卓的 configure 尺寸也跟着固定 —— **分辨率不再改变，只有整体缩放** |
| **< 基准** | 随窗口自由自适应（`uiScale` 跟着缩，槽位尺寸跟着变） |

实现要点（合成器 `system/qml/Main.qml` 与原型 `desk/qml/main.qml` **同一套公式**）：

- `lockW/lockH`：初始窗口尺寸 = 锁定基准
- `deskW/deskH = Math.min(窗口, 基准)`：桌面逻辑尺寸，逐轴封顶在基准
- `pixelScale = Math.min(width/deskW, height/deskH)`：超过基准时 >1，否则恒为 1
- `uiScale` 基于 `deskW/deskH`：超过基准后令牌不再变
- 各层包进一个 `desk` 根 Item：`anchors.centerIn` + `scale: pixelScale` + `transformOrigin: Center`

锁定是为了**美观**：ZUI 永远按设计稿比例排版，窗口被拉成竖条也不会整块重排。

**需要自己适应尺寸的只有安卓窗口** —— 它不跟桌面分辨率走，而是由
[AndroidDisplay.qml](file:///d:/Z CarPlay/system/qml/AndroidDisplay.qml) 这个"虚拟显示器"控制器单独管：
全屏 = 整块内容区，分屏 = 安卓那一半（半屏窄高 → 宽 < 高 → 安卓自然走竖屏配置）。
变化后静默 400ms 才提交一次 `wm size`，同尺寸跳过，失败保留旧尺寸继续等比缩放（绝不黑屏）。

### 5.2.2 网络：安卓 ⇄ Linux 互通

网络分两段配置，**开发环境与成品镜像走同一套逻辑**：

**宿主机侧（Linux）**：Waydroid 建 `waydroid0` 网桥（`192.168.240.1/24`，安卓为 `192.168.240.112`）并做 NAT。
成品镜像里额外装了 `zcarplay-network.service` → `/usr/local/bin/zcarplay-net-up`，幂等保证
`net.ipv4.ip_forward=1`、`MASQUERADE` 与 `FORWARD` 规则存在（Waydroid 自带的 `waydroid-net.sh`
在某些内核/iptables 组合下会静默失败）。

**安卓侧**：容器里的默认路由不一定齐全（WSL2 这类内核上尤其明显，表现是"有 IP 但上不了网"）。
桌面进程在安卓启动完成（`sys.boot_completed=1` 或 `pm` 能应答）后自动执行：

```bash
ip rule add pref 31500 lookup 31500            # 未打标记流量的兜底（低于安卓的 29998/31000）
ip route replace default via 192.168.240.1 dev eth0 table 31500
```

网关取宿主机 `waydroid0` 的实际 IPv4 地址，不写死。补完后：

| 方向 | 地址 |
|---|---|
| 安卓 → 公网 / DNS | 经 `waydroid0` NAT 出宿主机的默认路由 |
| 安卓 → Linux | `192.168.240.1` |
| Linux → 安卓 | `192.168.240.112`（双向 TCP / ICMP 均实测可用） |

**控制中心**新增网络卡片：连接状态、网卡 + IPv4、下载/上传实时速率，
以及最近 40 秒的**流量折线缩略图**（`Sparkline`，每秒一个采样点，纵轴按峰值自适应）。
数据来自 `Platform.netRxHistory` / `netTxHistory`，无宿主时（纯 QML 原型）用模拟数据，
保证模拟端与部署端界面一致。

### 5.3 安卓子系统的启动顺序（冷启动）

```bash
# 1) 内核模块（已写入 /etc/modules-load.d/waydroid.conf 持久化）
sudo modprobe bridge br_netfilter iptable_filter iptable_mangle iptable_nat xt_comment xt_MASQUERADE
# 2) 容器
sudo systemctl start waydroid-container
# 3) 合成器（先起，安卓会话要连它）。必须走 X11，见 §5.2 的说明
QT_QPA_PLATFORM=xcb setsid nohup ~/.cache/zcarplay-build-6.8.3/zc-desktop &
# 4) 安卓会话（必须在同一用户会话环境里）
XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-zc setsid nohup waydroid session start &
# 5) 等 package 服务真的能应答（waydroid status 报 RUNNING ≠ 安卓就绪，还要 30~60 秒）
XDG_RUNTIME_DIR=/run/user/1000 waydroid shell -- pm list packages | head -1
```

> 打印安卓原生分辨率：`XDG_RUNTIME_DIR=/run/user/1000 waydroid shell wm size`
> 我们把它设成了内容区大小（`1063x834`），这样安卓窗口和内置应用窗口 1:1 对齐。

> **桌面会自动预热**：合成器的 seat 绑定完成（Wayland socket 已就绪）后自动执行 `waydroid session start`
> （可用设置项 `androidAutostart=0` 关掉）。
> 安卓要 30~60 秒才真正可用，等用户点开控制中心时它通常已经在跑了 —— 上面这套手动步骤只在
> **冷机器**（容器没起过）时才需要。
> 预热期间 Dock 的长胶囊会显示**真实的安卓启动进度**（见 §8.2），不会让用户对着黑屏干等。

### 5.4 安卓这一侧的稳定性设计（都踩过坑）

| 机制 | 为什么 |
|---|---|
| **异步扫描** | 列表扫描全程走 QProcess 信号回调，不用 `waitForFinished`。Waydroid 的 shell 调用要 0.5~2 秒，同步做会把 UI 冻住 |
| **全链路异步** | `waydroid status` 探测、`session stop` 重建会话、`sys.boot_completed` 查询、息屏策略下发、**APK 推送 + `pm install`**、启动应用时的 Activity 解析 —— 原来这些都是 `waitForFinished`，最坏情况分别会把 UI 冻住 4 秒 / 20 秒 / 15 秒 / 30 秒 / 最多 5 分钟。现在全部改成信号回调，界面（和进度条）全程能动 |
| **缓存保护** | 探测失败（`Can't find service: package` 等）时**保留旧列表**，只有"服务确实应答了"才允许替换缓存。否则已安装应用会瞬间消失再出现 —— 即"时隐时现" |
| **状态防抖** | 单次读到 `stopped` 不认账，连续两次才切换。避免一次抖动就让界面把安卓应用全部收起 |
| **图标抽取走独立子进程** | 拉 128MB APK + aapt dump 资源表要十几秒，放 UI 线程会明显卡顿。现在派 `zc-desktop --android-icon <包名>` 子进程去做，写完图标后下一轮扫描自动收进来 |
| **定期兜底刷新** | 每 32 秒强制扫一次，直接装在安卓里（不是经应用商城装）的应用也能被发现 |

**启动进度是怎么来的（判据是"应用真的能跑"，不是"服务起来了"）**：

```
拉起会话              → phase=starting  0.02 → 0.05
安卓开机中            → phase=booting   0.12 起，按时间平滑爬到 0.75（封顶，绝不谎报完成）
sys.boot_completed=1  → phase=ready     0.85（系统服务起来了）
pm 能应答             → phase=display   0.90（应用层能应答，但**还不算就绪**）
画面真的到桌面        → phase=running   1.00  ← ★ 只有到这一步才算"应用能跑"
```

**为什么最后一步必须等画面**：`pm` 应答只说明 system_server 起来了。实测过一种情况：
`sys.boot_completed=1`、`pm` 能应答、Bilibili 在安卓里已经是 `topResumedActivity`，
**但桌面这边一个安卓窗口都没有** —— 应用"跑着"，画面一个像素都没出来。
（根因见 §5.5：拉起安卓应用必须用 `waydroid app launch`，不能用容器内的 `am start`。）
所以进度只在客户端表面 `hasContent == true` 之后才到 100%；
卡在前面时胶囊停在 90%，并在控制中心如实写明卡在哪一步。

实测（这台机器）：`距拉起会话 7.2 秒` 时 pm 应答 —— 安卓这一侧本身并不慢。

### 5.5 已知限制

| 限制 | 说明 |
|---|---|
| **★ 安卓窗口要"点开应用"才会出现（不是故障）** | Waydroid 的 HWComposer 用 `waydroid.active_apps` 决定要不要开窗口（它的 `select_mode()`：`active_apps == "none"` → **closed_mode，会主动把窗口关掉**）。所以：<br>· 开机后一直不点任何安卓应用，桌面上就**不该**有安卓窗口 —— 这是设计行为，不是没显示出来；<br>· 打开安卓应用必须走 **`waydroid app launch <包名>`**（它会把 `active_apps` 一并设好，HWC 切到 `single_window_mode`）。<br>**这一条修之前正是"点了应用没窗口"的根因**：老代码用容器内的 `am start` / `monkey`，只把 Activity 拉到前台、不更新 `active_apps`，于是"应用在安卓里已经起来了（`dumpsys` 能看到 `topResumedActivity`），桌面一个窗口都没有"。<br>实测修完：调用后立刻出现 `hasContent == true` 的客户端表面，宽度正好等于内容区（1:1 铺满），进度如实升到 `running 100%`。<br>另外 `app launch` **不能加 `sudo`** —— 它要通过用户会话总线找 `id.waydro.Session`，`sudo` 会丢掉 `DBUS_SESSION_BUS_ADDRESS` 而静默失败 |
| 这台 WSL 没有 GPU（`/dev/dri`） | 与上面的问题**无关**（那是代码 bug）。本机 `dxgkrnl` 的 `dxgkio_query_adapter_info` 返回 -22，拿不到 GPU。<br>· 走 `QT_QPA_PLATFORM=xcb`：QtWayland 报 `Failed to initialize EGL display`，客户端缓冲只能走 `wl_shm` 软件路径；<br>· 走 Wayland 后端：EGL 能初始化，但缺 `EGL_WL_bind_wayland_display`（Mesa/llvmpipe 未提供）→ 同样只能走 `wl_shm`。<br>→ 结论：**能显示，只是软件合成、慢**。有 GPU 的真机/head unit 上会走零拷贝路径，不适用这条 |
| WSLg 的 X 服务器会自行重启 | 实测这台机器上 X 会周期性 `X connection to :0 broken`，合成器会被连带带走（不是程序崩溃）。做自动化验证时要注意。 |
| 安卓会话生命周期 | 合成器重启会断开安卓会话（会话进程还活着，但它连的旧合成器 socket 已经消失）。**桌面会自动识别这种"残骸会话"并停掉重建**，所以重启合成器后安卓会自己恢复。注意：只有 `waydroid status` **明确报 `stopped`** 时才走"直接 `session start`"的快路径；状态还是 `unknown`（异步探测没回来）时一律走重建，否则可能把残骸会话当成好的 |
| 重建比冷启动快 | 会话重建（stop→start）实测 **7~12 秒**就回到"应用层可应答"，而不是整机冷启动的 30~60 秒 —— 因为容器还热着 |
| **预热时机** | 以前是"启动 0.6 秒后"就拉安卓会话 —— 那时合成器的 Wayland socket 可能还没建好，会话连了个寂寞，之后必须 stop + start 重建一次，**等于白付一遍安卓启动时间**。现在改成**合成器 seat 绑定完成（socket 已就绪）之后**才拉，天然不会走那次冤枉的重建 |
| 会话环境变量 | 拉起安卓会话时必须真的把 `WAYLAND_DISPLAY=wayland-zc` 传进去。**`QProcess::startDetached` + `setProcessEnvironment` 那条路径会丢环境变量**，实测会话会拿到 WSLg 的 `wayland-0`，导致 HWComposer 去连 weston、当场 abort，连带 SurfaceFlinger / system_server 一起崩成开机死循环。代码里改用 `/usr/bin/env` 把变量当参数传 |
| 安卓"点了没反应" | 刚开机时应用处于 Android 的 *stopped* 状态，隐式 Intent（`monkey`）会被系统直接忽略；而且只跑容器内的 `am start` **不会让窗口出现**（见上面第一条）。所以启动应用统一走 **`waydroid app launch <包名>`**：由 Waydroid 会话负责设好 `waydroid.active_apps` 并拉起应用，窗口才真的落到合成器上 |
| **安卓应用切换** | 同一时间只让一个安卓应用占前台：点另一个应用前先 `am force-stop` 上一个，再 `app launch` 新的（异步串行，不卡 UI）。回主页 / 打开内置或本机应用视为"退到后台"：15 秒内重新打开同一应用则取消倒计时，超时才 force-stop。这样 Android 里不会留着旧应用占前台，切换第二个应用时不会沿用旧画面 / 切不过来 |
| **安卓运行测试 / 90% 收尾** | 安卓加载到 **90%** 后按「设置 → 系统 → 启动后等待」延迟若干秒收尾：Dock 不再显示启动进度（否则会永远停在 90%）。若「安卓运行测试」开启，收尾时自动启动「安卓设置」验证应用能真跑起来，6 秒后自动结束它（用户看到的是启动后自动关闭）。用户已经在用安卓应用时不打扰；测试结果不阻塞桌面 |
| 息屏冻结 | 安卓默认 60 秒息屏，息屏后 PowerManager 会通过 IHardware 让 waydroid **主动 `lxc-freeze` 容器**，此后所有调用都石沉大海。桌面起来后会把息屏时间拉满，并在每次启动应用前解冻容器 |
| 容器状态会被"玩坏" | 反复 `systemctl restart waydroid-container` 后可能残留 `Can't find service: package`，此时再做一次干净重启即可恢复（不是代码问题） |
| 只支持 ARM∪x86 的 APK | 纯 ARM 的应用依赖 `libndk` 翻译层；装了也可能有兼容/性能问题 |
| `/tmp` 属主坑 | 别用 root 手工创建 `/tmp` 下的临时文件，之后普通用户的应用无法覆盖（应用已改用 `~/.cache/zcarplay/`） |

---

## 6. 用 ZUI 开发应用（重点）

### 6.1 三层概念

```
Tokens   设计令牌：颜色 / 间距 / 圆角 / 字号 / 时长      ← 不要写魔法数字
Style    链式修饰符：Style.padding(16).background(...)   ← 外观描述
控件     Surface / Label / HStack / Button / ...         ← 拼界面
```

**命名规范**：组件名一律语义化、**不带任何前缀**（早先的 `Z` 前缀已全部去掉）。
老代码的对应关系：

| 旧 | 新 | 旧 | 新 |
|---|---|---|---|
| `ZTheme` | `Tokens` | `ZButton` | `Button` |
| `ZMod` | `Style` | `ZIconButton` | `IconButton` |
| `ZView` | `Surface` | `ZToggle` | `Toggle` |
| `ZText` | `Label` | `ZListRow` | `ListRow` |
| `ZRow` | `HStack` | `ZProgressBar` | `ProgressBar` |
| `ZColumn` | `VStack` | `ZSegmented` | `Segmented` |
| `ZSpacer` | `Spacer` | `ZAppScaffold` | `AppScaffold` |
| `ZDivider` | `Divider` | `ZIcon` | `Icon` |

> 应用级单例同样去掉了前缀：`ZLang→Lang`、`ZPlatform→Platform`、`ZApps→Apps`、
> `ZMedia→Media`、`ZKeyboard→Keyboard`、`ZSettings→Settings`；C++ 宿主 `ZcHost→Host`。
> 产品名现为 `Zaiyi CarOS`（原名 `Z Car Play`）；QML 模块名 `ZUI` / `ZCarPlay`、宏 `ZC_*`、可执行文件 `zc-desktop` 保持不变。
>
> 唯一要留意的重名：`Label` / `Button` / `ProgressBar` 与 `QtQuick.Controls` 同名。
> 若一个文件同时 `import QtQuick.Controls`，请写成 `import QtQuick.Controls as C` 并只用 `C.SwipeView` 这类限定名
> （见 [AppGridView.qml](desk/qml/ZCarPlay/Views/AppGridView.qml)）。

### 6.2 组件清单

| 组件 | 用途 |
|---|---|
| `Surface` | 通用容器/表面，**承载链式修饰符 `mod`**，子项自动按 padding 内缩 |
| `Label` | 文本。`role`：`title` / `headline` / `body` / `caption`，支持富文本 |
| `HStack` / `VStack` | 横排 / 纵排（基于 Row·ColumnLayout） |
| `Spacer` | 弹性占位，把相邻内容挤到两端 |
| `Divider` | 分隔线 |
| `Button` | 按钮。`kind`：`primary` / `secondary` / `ghost` / `danger` |
| `IconButton` | 圆形图标按钮 |
| `Toggle` | 开关 |
| `ListRow` | 设置项那种"图标 + 标题 + 右侧值 + 箭头"的行 |
| `ProgressBar` | 进度条 |
| `Segmented` | 分段选择器 |
| `AppScaffold` | **应用外壳**：顶栏（标题 + 可选返回）+ 内容区 |
| `AppWindow` | **应用窗口壳**：无系统标题栏/边框/关闭-最小化-最大化按钮，保留圆角框架；`source` 可直接拉起入口 QML（见 §6.14） |
| `Tabs` | **APP 内栏切换**（车机风格标签栏，见 §6.7） |
| `Icon` | 图标：内置矢量图形 + 图库 SVG/PNG（见 §6.6） |
| `Picture` | 图片组件：路径 / 图库名，SVG 与 PNG/JPG 通吃（见 §6.6） |
| `Prompt` / `Prompts` | **系统级提示面板**：自下而上滑入的弹窗（见 §6.8） |
| `Icons` | 图库单例：`名字 → assets/icons/<名字>.svg`（找不到用 `.png`，见 §6.6） |
| `Intents` | **应用 Intent 注册表**：`register / invoke / list`，AI Agent 的动作入口（见 §6.15） |
| `AppSettings` | **应用设置读写**：`get(appId, key, def)` / `set(...)`，与系统设置中心共用同一份值（见 §6.14.1） |

> 桌面自己的组合控件在 `desk/qml/ZCarPlay/Controls/`：`AppIcon`（应用图标）、`DockButton`、
> `SmartCapsule`（Dock 长胶囊，见 §8.2）、`PageIndicatorBar`、`FloatingPanel`。

### 6.3 最小可运行应用

```qml
// desk/qml/ZCarPlay/Apps/HelloApp.qml
import QtQuick
import QtQuick.Layouts
import ZUI
import ZCarPlay.Core

AppScaffold {
    id: root
    title: Lang.t("app_hello")          // 顶栏标题

    // AppScaffold 的默认属性就是内容区，直接往里写
    VStack {
        anchors.fill: parent
        anchors.margins: Tokens.spacingLg
        spacing: Tokens.spacingMd

        Label { text: Lang.t("hello_title"); role: "headline" }
        Label {
            text: Lang.t("hello_desc")
            role: "caption"
            color: Tokens.textSecondary
        }

        Divider {}

        ListRow {
            Layout.fillWidth: true
            icon: "info"
            iconBg: Tokens.accent
            title: Lang.t("hello_row")
            value: "0.3.8"
            onClicked: console.log("clicked")
        }

        Spacer {}

        Button {
            Layout.fillWidth: true
            title: Lang.t("ok")
            onClicked: DesktopState.closePanel()
        }
    }
}
```

### 6.4 链式修饰符 `Style`

只有 `Surface` 的 `mod` 属性接收它。每个链式方法返回**新对象**，不改原对象，可安全复用。

```qml
Surface {
    mod: Style.padding(24).radius(Tokens.radiusLg).background(Tokens.surface).shadow(true)
    // 子项会落在 padding 之内
    Label { text: "内容" }
}
```

| 修饰符 | 作用 |
|---|---|
| `padding(v)` / `paddingH(v)` / `paddingV(v)` | 内边距 |
| `background(color)` | 背景色 |
| `radius(r)` | 圆角 |
| `border(color, width)` | 描边（width 默认 1） |
| `shadow(bool)` | 外阴影 |
| `opacity(v)` | 不透明度 |
| `size(w, h)` | 隐式尺寸 |

### 6.5 设计令牌 `Tokens`

**明暗双主题**由 `Tokens.dark` 一个开关驱动（`Settings` 负责设置与持久化），所有颜色令牌自动跟随：

| 令牌 | 用在哪 |
|---|---|
| `Tokens.dark` | 当前是否深色 |
| `background` / `surface` / `surfaceAlt` / `material` | 底 / 卡片 / 次级表面 / 半透明材质 |
| `textPrimary` / `textSecondary` / `textMuted` | 文字三级层次 |
| `accent` / `accentSoft` | 强调色及其浅底 |
| `border` / `separator` / `shadow` | 描边 / 分隔 / 阴影 |
| `success` / `warning` / `danger` | 语义色 |
| `spacingXs/Sm/Md/Lg/Xl` | 间距（4/8/16/24/32） |
| `radiusSm/Md/Lg/Pill` | 圆角 |
| `fontTitle/Headline/Body/Caption` | 字号 |
| `durationFast/Base` | 动效时长 |

> 想加 token 或换肤：只改 `zui/ZUI/Tokens.qml` 一个文件。

### 6.6 图标与图片

**① 内置矢量图标** —— 用 `QtQuick.Shapes` 手绘，不依赖图标字体，能跟随 `color` 变色：

```
gear  sun  moon  globe  chevron  close  check  home  info  usb
cpu  memory  thermometer  store  refresh  trash  search  keyboard
play  pause  next  previous  music  video  media  volume  volumeUp  volumeDown
```

```qml
Icon { name: "gear"; size: 20; color: Tokens.textPrimary }
```

**② 矢量图库（可随时增补）** —— 就是一个普通文件夹：

```
zui/ZUI/assets/icons/          ← 把 .svg（矢量，推荐）或 .png 丢进来即可
```

放进去就能用，**不用登记、不用改代码、不用重新构建**（QML 运行期按名字解析路径）：

```qml
Icon    { name: "car";  size: 24 }          // 先找 car.svg，没有就回退 car.png
Picture { name: "logo"; width: 72; height: 72 }
Picture { source: "/tmp/photo.png" }        // 也可以直接给路径 / 网络 URL
```

- 同名时优先 `.svg`；`.svg` 打不开会自动回退 `.png`（PNG / JPG 位图一直可用）。
- 图库图标保留**自身配色，不受 `color` 影响**（只有内置图标跟随 `color`）。
- 仓库自带 5 个样例：`logo` / `car` / `gauge` / `bolt` / `signal`（设置 → 关于 里能看到）。
- SVG 依赖 Qt 的 svg 图片插件：官方 Qt（`~/Qt` / `/opt/Qt`）自带 `libqsvg.so`；走 apt 系统 Qt 时装 `libqt6svg6`。没插件时只有 PNG 能显示。

> `Picture` 是通用图片组件：`source`（路径/URL）/ `name`（图库名）/ `fillMode` / `asynchronous` / `status`。

**应用图标（`AppIcon`）的取值优先级**：

1. `iconSource` → **图片文件路径**（如从 APK 里还原出来的 PNG）
2. `icon` → 内置矢量图标名
3. 都没有 → 用应用名**首字母**做字母块

### 6.7 APP 内栏切换 `Tabs`

车机风格的大触控标签栏：整块可点、最小宽度有下限、选中态加粗 + 强调色 + 滑动下划线；
标签多时横向可滑动，切到当前标签会自动滚进可视区。

```qml
Tabs {
    Layout.fillWidth: true
    model: [
        { key: "appearance", text: "外观", icon: "sun" },
        { key: "apps",       text: "应用", icon: "store" },
        { key: "about",      text: "关于", icon: "info" }
    ]
    current: page                  // 绑定当前 key
    showIcon: true
    onSelected: (key) => page = key
}
```

| 属性 | 说明 |
|---|---|
| `model` | `[{ key, text, icon }]` |
| `current` | 当前选中的 `key` |
| `variant` | `underline`（下划线，默认）/ `pill`（药丸底） |
| `showIcon` | 是否显示标签图标 |
| `minTabWidth` / `tabHeight` | 每个标签的最小宽度 / 栏高 |
| `selected(key)` | 点了某个标签时发出 |

> 切内容一般配 `StackLayout`：`currentIndex: ["appearance","apps","about"].indexOf(page)`。
> 设置 App（[SettingsApp.qml](desk/qml/ZCarPlay/Apps/SettingsApp.qml)）就是这么用的。

### 6.8 全局提示面板 `Prompt` / `Prompts`

系统级的「提示」弹窗：调用后从**右侧应用区底部往上滑入**，面板结构固定 ——
顶部图标 · 标题（加粗）· 富文本正文 · 扩展内容 · 底部操作栏。
操作栏固定有「确定」；配了 `jumpText` 才显示「跳转」（没配就自动隐藏）。

**最简用法（推荐）**：任何地方直接调全局单例。

```qml
Prompts.show({
    icon: "trash",                       // 内置图标名；也可用 iconSource 给图片路径
    iconColor: Tokens.danger,
    title: "卸载应用",
    text: "确定要卸载「微信」吗？这会<b>同时删除</b>它的程序文件。",   // 支持富文本
    confirmText: "卸载",                  // 默认「确定」
    confirmKind: "danger",               // primary / danger
    jumpText: "去设置",                   // 不配则不显示「跳转」
    onConfirm: () => Platform.uninstall(id),
    onJump:    () => DesktopState.openPanel("settings", Lang.t("app_settings"))
})

Prompts.dismiss()                        // 手动收起
```

**在面板里塞图片 / 输入框等表单元素**：给 `content` 一个 `Component`。

```qml
Component {
    id: renameForm
    VStack {
        TextField { placeholderText: "新名称" }
        Picture { name: "logo"; Layout.fillWidth: true; Layout.preferredHeight: 120 }
    }
}
Prompts.show({ title: "重命名", content: renameForm, confirmText: "保存", onConfirm: ... })
```

**想自己控制面板（不走全局单例）**：直接实例化 `Prompt`，默认属性就是扩展内容。

```qml
Prompt {
    shown: true
    icon: "info"; title: "关于"; text: "版本 <b>0.3.8</b>"
    onConfirmed: ...
    Picture { Layout.fillWidth: true; Layout.preferredHeight: 100 }
}
```

| 项 | 说明 |
|---|---|
| 属性 | `icon` / `iconSource` / `iconColor` / `title` / `text`（富文本）/ `confirmText` / `confirmKind` / `jumpText` / `shown` |
| 扩展内容 | 默认属性（放进面板的图片 / 输入框…，用 `Layout.*` 描述尺寸） |
| 信号 | `confirmed()` / `jumped()` |
| `Prompts` | `show(opts)` / `dismiss()` / `confirm()` / `jump()`；`opts` 见上 |
| 遮罩 | 承载层 [PromptLayer.qml](desk/qml/ZCarPlay/Layers/PromptLayer.qml) 只盖 Dock 右侧内容区，点空白处在 `dismissible`（默认 true）时收起 |

> 承载层已挂在桌面上（z=70，最上层），所以 `Prompts.show(...)` 在任何应用 / 任何层里都能用。

### 6.9 布局注意（避开这些坑）

- **在 Layout 里不要用 `anchors`**。用 `Layout.fillWidth: true` / `Layout.alignment: Qt.AlignVCenter` / `Layout.fillHeight`。
- `VStack`/`HStack` 的 `spacing` 默认取 `Tokens.spacingMd`，一般显式写你要的值。
- `Surface` 的子项落在它内部的 `inner` 里（已按 padding 内缩），所以子项写 `anchors.fill: parent` 就是"填满内边距以内"。
- `Label` 默认 `wrapMode: WordWrap`，但需要换行时记得给它 `Layout.fillWidth: true`。

### 6.10 状态与数据

QML 的绑定本身就是响应式的，**不需要额外的状态引擎**：

- 组件内部状态：直接 `property` + 绑定
- 跨组件/跨层状态：放进 `ZCarPlay.Core` 的单例

| 单例 | 职责 |
|---|---|
| `DesktopState` | 当前页、面板开关、`clientsHidden`、`openApp` / `openPanel` / `goHome` |
| `Apps` | 应用注册表 + 分页（`all` / `pageCount` / `appsOnPage(i)`） |
| `Settings` | 明暗 / 壁纸 / 语言，并负责持久化与应用到 `Tokens`、`Lang` |
| `Platform` | 平台能力门面（见 §4） |
| `Media` | 媒体播放中枢（`MediaPlayer` + 播放列表 + 音量），见 §8.1 |
| `Keyboard` | 屏幕键盘状态（语言 / 拼音缓冲 / 候选 / 按键注入），见 §8.4 |
| `Files` | 文件管理器 / 本地媒体库的统一入口（列目录 / 搜索 / 复制 / 打开 / 关联），见 §8.6 |
| `Lang` | 多语言（见 §6.11） |
| `Theme` | **几何**令牌（`designWidth/Height`、`dockWidth`、`contentWidth`…），只放尺寸不放颜色 |

### 6.11 国际化

所有面向用户的字符串都走 `Lang.t()`，**不要写死中文**。

```qml
Label { text: Lang.t("app_settings") }
Label { text: Lang.t("usb_count", 3) }   // %1 占位替换
```

加词条的步骤（`desk/qml/ZCarPlay/Core/Lang.qml`）：

1. 在 `dict.zh` 加 `"key": "中文"`
2. 在 `dict.en` 加 `"key": "English"`
3. 界面里用 `Lang.t("key")`

切换语言时所有 `Lang.t(...)` 绑定会**自动刷新**（因为 `t()` 内部读了 `code`）。

### 6.12 把应用接到桌面上（4 步）

1. **写应用**：在 `desk/qml/ZCarPlay/Apps/` 下新建 `XxxApp.qml`，根用 `AppScaffold`。
2. **登记模块**：在该目录的 `qmldir` 里加一行 `XxxApp 1.0 XxxApp.qml`。
3. **挂到窗口层**：在 `desk/qml/ZCarPlay/Layers/AppWindowLayer.qml` 的 `Loader` 里加分支：

```qml
Loader {
    anchors.fill: parent
    sourceComponent: DesktopState.runningId === "settings" ? settingsComp
                   : DesktopState.runningId === "store"    ? storeComp
                   : DesktopState.runningId === "hello"    ? helloComp
                   : null
}
Component { id: helloComp; HelloApp {} }
```

4. **给个入口**：在设置页 / 控制中心里加一行，打开它：

```qml
ListRow {
    title: Lang.t("app_hello")
    icon: "info"
    onClicked: DesktopState.openPanel("hello", Lang.t("app_hello"))
}
```

> `openPanel(id, name)` 会把它开在 `AppWindowLayer` 里（占据 Dock 右侧内容区，受 Home 键关闭）。

### 6.13 完整参考实现

直接读这两个文件，它们覆盖了上面所有用法：

- [SettingsApp.qml](desk/qml/ZCarPlay/Apps/SettingsApp.qml) — **Tabs 内栏切换**、分段选择器、壁纸选择、列表行、
  语言切换、**Tabs 切页**，以及统一走 **Prompts** 的卸载确认
- [StoreApp.qml](desk/qml/ZCarPlay/Apps/StoreApp.qml) — 列表 + 进度 + 异步结果 + 状态提示

### 6.14 ZUI 应用包（`.zip`）—— 对外的极简应用形态

ZUI 应用包**就是一个普通的 `.zip`**（没有特殊扩展名）：**根目录**放 `manifest.json`、入口 QML 和可选资源。
和 APK 认 `AndroidManifest.xml` 一样，只有根目录带 `manifest.json` 的 zip 才被系统识别为应用 ——
普通压缩包不会出现在安装列表里，用户看到的每个 zip 条目都像 APK 一样"点开就能装、装完就能用"。

```
hello.zip
├── manifest.json       # 有它在根目录，这个 zip 就是应用
├── main.qml
└── icon.png            # 可选
```

`manifest.json`：

| 字段 | 必填 | 说明 |
|---|---|---|
| `id` | 推荐 | 全局唯一应用 id（如 `dev.zcarplay.hello`）。缺省时用包文件名；重装/升级靠它保持稳定 |
| `name` | 推荐 | 显示名称（主屏图标下方、商城列表） |
| `version` | 否 | 版本号，原样存进注册表 |
| `entry` | 否 | 入口 QML，默认 `main.qml`；必须位于包目录内 |
| `icon` | 否 | 图标相对路径，缺省时自动找包根目录的 `icon.png` |
| `accent` | 否 | 图标底色，默认 `#3D6BFF` |
| `description` | 否 | 说明文字 |
| `intents` | 否 | App Intent 声明数组（供 Agent 发现，见 §6.15） |
| `settings` | 否 | 设置项声明数组（自动接入系统设置中心，见 §6.14.1） |
| `permissions` | 否 | 权限声明数组（自动接入系统设置中心，见 §6.14.2） |

完整示例：[zui/examples/hello](zui/examples/hello/)（`manifest.json` + `main.qml`）。

**打包**（Windows PowerShell 用 `Compress-Archive`，Linux 用 `zip`）：

```bash
cd zui/examples/hello
zip -r ../../../hello.zip .        # 必须保证 manifest.json 在 zip 根目录
```

```powershell
Compress-Archive -Path .\* -DestinationPath .\hello.zip
```

**安装 / 卸载**（与 APK 同一条路径：拷进 U 盘 → 商城 → 安装）：

- 把 `.zip` 拷到 U 盘的 `Carplay_App/`，打开「应用商城」→ 安装；
  （只有根目录带 `manifest.json` 的 zip 会被列出，普通压缩包自动忽略）
- `Host` 解压到 `~/.local/share/zcarplay/apps/<包名>/`，读取 `manifest.json` 后写入注册表（`kind: "zui"`）；
- 应用立即出现在主屏；点击时由 `AppWindowLayer` 直接加载入口 QML —— **不启动外部进程**，所以布局、动画、生命周期与内置应用完全一致；
- 卸载就是删除该目录，没有系统级残留；
- 包不合法（缺 `manifest.json` / 入口不存在 / `entry` 指向包外）会明确安装失败，不会出现"装上了但打不开"。

**开发期独立运行**（同一个入口 QML，不用改代码）：

```qml
// dev.qml —— 开发时手动跑
import QtQuick
import ZUI

AppWindow {
    width: 960
    height: 600
    source: "main.qml"
}
```

**应用约定**：

- 入口根节点是**页面内容**（推荐 `AppScaffold`），不要自己创建 `Window`；
- 只 `import QtQuick` / `QtQuick.Layouts` / `ZUI`，不依赖 `ZCarPlay` 内部模块；
- 需要被 Agent 调用的动作，用 `Intents.register()` 声明（见 §6.15）；
- 想让 Agent 稳定定位某个元素时，给它设置 `objectName`（`Accessible.name` 会自动作为可读名称被采集）。

#### 6.14.1 应用设置接入系统设置中心

应用在 `manifest.json` 里声明 `settings` 数组，安装后设置中心会自动出现
「应用设置」页，把所有已接入应用的配置项聚合在一起，**用户不用进入应用**就能管理。
值统一存在 shell 配置里（命名空间 = `manifest.id`），应用内用 `AppSettings` 读写同一份值。

```json
{
  "id": "dev.zcarplay.notes",
  "settings": [
    { "key": "showToolbar", "type": "toggle", "title": "显示工具栏",
      "description": "关闭后只保留正文", "default": true },
    { "key": "fontSize", "type": "choice", "title": "字号", "default": "md",
      "options": [ { "value": "sm", "text": "小" },
                   { "value": "md", "text": "中" },
                   { "value": "lg", "text": "大" } ] }
  ]
}
```

| 字段 | 说明 |
|---|---|
| `key` | 配置键（必填，同一应用内唯一） |
| `type` | `toggle`（布尔开关）/ `choice`（`options` 分段选择）；缺省按 `toggle` 处理 |
| `title` | 设置中心显示的名称 |
| `description` | 可选说明文字 |
| `default` | 默认值（toggle 用布尔，choice 用 `value` 字符串） |
| `options` | `choice` 的选项：`[{ value, text }]` |

应用内读取 / 写入（`appId` 必须与 `manifest.id` 一致）：

```qml
import ZUI

property bool showToolbar: AppSettings.get("dev.zcarplay.notes", "showToolbar", true)
property string fontSize: AppSettings.get("dev.zcarplay.notes", "fontSize", "md")
// 改值：
AppSettings.set("dev.zcarplay.notes", "fontSize", "lg")
```

- 独立预览（没有 Host）时 `get` 返回默认值、`set` 无效，界面不会崩。
- 注册表在**安装时**读取 manifest：改了 `settings` 需要重新安装一次才会更新到设置中心。
- 示例见 [zui/examples/hello](zui/examples/hello/)（两个设置项 + 读回逻辑）。

#### 6.14.2 应用权限接入系统设置中心

应用在 `manifest.json` 里声明 `permissions`，安装后「应用设置」页会多出权限区，
用户可以随时开关、调整选项，**运行中的应用立即读到新值**（ZUI `Permissions.changed`）。

```json
{
  "id": "dev.zcarplay.notes",
  "permissions": [
    { "name": "notifications", "banner": true, "importance": "default" }
  ]
}
```

也支持最简写法 `"permissions": ["notifications"]`。标准权限：

| 权限 | 作用域 | 缺省 |
|---|---|---|
| `notifications` | 通知中心（`banner` / `importance` 选项） | 已授权 |
| `bluetooth` | 蓝牙适配器、供电、配对设备 | 未授权 |
| `wifi` | Wi-Fi 连接、SSID、信号、IP | 未授权 |
| `location` | 系统时区 / 区域级粗略定位 | 未授权 |
| `system` | 设备、性能、存储、网络、控制中心状态 | 未授权 |

蓝牙 / 无线网络 / 定位 / 系统信息由系统自动挂载到每个 ZUI 应用，用户可在
「设置 → 应用设置」里按应用开启。应用侧用 `Permissions` 读状态、用
`Notifier` 投递通知、用 `SystemInfo` 读取受权限保护的详细信息；没有权限时
`SystemInfo` 不返回任何数据字段：

```qml
if (Permissions.has("dev.zcarplay.notes", "notifications"))
    Notifier.post("dev.zcarplay.notes", { title: "已保存", body: "3 条笔记", icon: "check" })

// 首次可以主动申请一次：Shell 会弹出授权确认框
const result = Permissions.request("dev.zcarplay.notes", "wifi")
// status: granted / pending / must-use-settings / not-declared
// 之后无论允许还是拒绝都只返回 must-use-settings，只能去设置里改

const wifi = SystemInfo.wifi("dev.zcarplay.notes")
if (wifi.granted && wifi.available)
    console.log(wifi.ssid, wifi.signalPercent, wifi.ip)
```

完整说明见 [10 设置、权限、通知与本机 AI](developer%20markdown/10-设置权限通知与本机AI.md)。

### 6.15 AI Agent 接口

```
外部 Agent ──(一行一条 JSON / unix socket)── AgentBridge(C++)
                                              ├─ elements / tree：采集真实 QML 可视树
                                              ├─ watch：页面结构变化 → 推送 pageChanged 事件
                                              ├─ source：读取 ZUI 应用包源码
                                              ├─ click / input / set：元素级模拟操作（真实鼠标事件）
                                              └─ agentIntents() / agentPerform() / agentAppDir()
                                                     └─ Intents（应用注册的动作）
```

**两级能力模型**（对标 Apple Intelligence 的 App Intent，并补齐"没声明也能用"的兜底）：

1. **能力获取（不变）**：应用在 `manifest.json` 里声明 Intent，Agent 在应用
   **未启动**时就能经 `system.listApps` 拿到能力清单；运行时注册的动作经
   `intents` / `perform invoke` 调用。
2. **降级操控（声明不完整时）**：Agent 先用 `source` 读应用源码"读懂"页面 →
   打开应用并 `watch` 订阅 → 页面每次变化都收到**结构快照**（元素清单，
   不是像素 / 截图）→ 用 `click` / `input` / `set` 像真人一样点选按钮、输入、
   拨开关，操作直接落在真实 QML 树上，**界面实时反映**。

- **传输**：`$XDG_RUNTIME_DIR/zcarplay-agent.sock`（通常是 `/run/user/1000/zcarplay-agent.sock`）。
- **鉴权**：连接后首帧必须发送 `AUTH <token>\n`（token 位于 `$XDG_RUNTIME_DIR/zcarplay/agent.token`，目录 0700 / 文件 0600），之后仍是原来的单行 JSON；未通过鉴权的连接会被立即断开。`zc-desktop --agent` 会自动读取令牌并完成鉴权。
- **协议版本**：`describe` 里的 `schemaVersion` 当前为 **1.1**；新能力只增字段 / 命令，不改已有语义（前向兼容）。
- **采集**：C++ 侧遍历 `desk` Item 的 `childItems()`，输出类型、名称、几何、可见/可用、可交互、文本/开关值等；`tree` 保留层级，`elements` 拍平。
- **业务**：全部在 QML。C++ 不包含任何页面/应用业务逻辑，保证前向兼容；`click / input / set` 是元素级**通用**操作（不是业务动作），由 AgentBridge 直接实现，应用零改动即可被操控。

命令行（`zc-desktop --agent <command>`）：

```bash
zc-desktop --agent describe                 # 协议自描述：版本 / 能力 / 动作状态
zc-desktop --agent elements --depth 6       # 当前页面所有元素（扁平）
zc-desktop --agent tree --depth 8           # 组件树（结构化）
zc-desktop --agent intents                  # 已注册的 Intent
zc-desktop --agent perform '{"action":"invoke","intent":"system.openApp","params":{"id":"settings"}}'
zc-desktop --agent perform '{"action":"click","target":"appTile:settings"}'
zc-desktop --agent source '{"app":"zui:dev.zcarplay.hello"}'                 # 列包内文件
zc-desktop --agent source '{"app":"zui:dev.zcarplay.hello","file":"main.qml"}'  # 读源码
```

`elements` 返回示例（节选）：

```json
{
  "ok": true,
  "command": "elements",
  "result": {
    "root": "root",
    "count": 1,
    "elements": [
      {
        "id": "root/0/0",
        "name": "设置",
        "type": "AppIcon",
        "objectName": "appTile:settings",
        "file": "file:///.../AppPage.qml",
        "x": 120, "y": 240, "width": 96, "height": 120,
        "globalX": 251, "globalY": 357,
        "visible": true, "enabled": true,
        "interactive": true
      }
    ]
  }
}
```

元素字段：

| 字段 | 说明 |
|---|---|
| `id` | 树内位置路径（`root/0/2/1`），同一帧内唯一；页面结构变化后可能改变 |
| `objectName` | 应用显式设置的稳定选择器，**推荐 Agent 优先使用** |
| `name` | `Accessible.name` → `objectName` → `text/title` → 类型名 |
| `type` / `file` | 清理后的类型名 / 该对象所属 QML 文件 |
| `x y width height` | 相对父节点几何 |
| `globalX globalY` | 在页面坐标系里的位置（可直接换算点击点） |
| `visible` / `enabled` / `opacity` / `interactive` | 状态与是否可操作 |
| `text` / `title` / `value` / `checked` / ... | 只有属性真实存在时才输出 |

动作协议（`perform`）：

| `action` | 状态 | 实现 | 请求示例 |
|---|---|---|---|
| `invoke` | **已可用** | 转发 QML `agentPerform()` → `Intents.invoke()` | `{"action":"invoke","intent":"system.openApp","params":{"id":"settings"}}` |
| `click` | **已可用** | AgentBridge 向元素中心注入**真实鼠标事件**，走正常事件派发链，界面实时反馈 | `{"action":"click","target":"appTile:settings"}` |
| `input` | **已可用** | 写入元素 `text` 属性（TextInput / TextField 等） | `{"action":"input","target":"searchField","value":"周杰伦"}` |
| `set` | **已可用** | 写入任意已声明属性（如 `checked`） | `{"action":"set","target":"toggle:mute","property":"checked","value":true}` |

- `target` 支持两种写法：`objectName`（推荐，跨版本稳定）或 `elements[].id` 路径（`root/0/2/1`）。
- 失败返回明确的 `code`：`target-not-found` / `not-clickable` / `no-text-property` / `no-such-property` / `set-failed`。
- 结果里带操作元素的即时快照；`click` 的状态变化以 `watch` 推送为准（事件是排队派发的）。
- 业务动作继续走 `invoke`：新增能力 = 应用注册一个 Intent，QML / C++ 协议都不用动。

页面变化订阅（`watch`，长连接推送）：

```jsonc
// 外部 Agent 直接连 socket 发一行：
{"command":"watch","params":{"enabled":true,"intervalMs":400,"depth":-1}}
// 响应带回当前基线快照；此后页面"结构 + 语义"每次变化都收到一行事件：
{"event":"pageChanged","seq":3,"timestamp":1730000000000,
 "result":{"root":"root","count":42,"elements":[ ...同 elements... ]}}
```

- 签名只含 id / type / objectName / name / text / value / checked / currentIndex /
  visible / enabled / interactive，**不含几何与透明度** —— 动画过程不会刷屏，
  但切页、文本更新、开关状态变化都会触发推送。
- 有订阅者才轮询（默认 400ms，即去抖间隔）；连接断开自动退订。

应用源码读取（`source`，降级操控第一步）：

```bash
zc-desktop --agent source '{"app":"zui:dev.zcarplay.hello"}'                      # 列包内文件
zc-desktop --agent source '{"app":"zui:dev.zcarplay.hello","file":"main.qml"}'    # 读内容
```

- 应用目录由 QML 根对象的 `agentAppDir(appId)` 解析（只有 ZUI 包可读源码，
  内置面板 / 外部进程应用返回 `source-unavailable`）。
- 读取前做 `cleanPath` + 前缀校验，禁止穿越出包目录；单文件上限 512KB。

应用声明 Intent（对标 Apple Intelligence 的 App Intent）：

```qml
import ZUI

Intents.register({
    id: "notes.create",
    title: "新建笔记",
    description: "创建一条空笔记并返回 id",
    parameters: {
        type: "object",
        properties: { title: { type: "string" } },
        required: []
    },
    perform: function (params) {
        return { ok: true, id: "note-1" }
    }
})
```

- `Intents.list()` 只返回可 JSON 序列化的元数据（无函数），Agent 可直接消费；
- 注册 / 注销随应用加载 / 卸载进行（见 `zui/examples/hello/main.qml`）；
- 同一 `id` 重复注册视为升级实现，后注册的覆盖先前的；
- 系统已注册：`system.openApp` / `system.listApps` / `system.installPackage` / `system.uninstallApp` / `system.goHome` / `system.closeApp` / `system.testWake`（调试用，模拟一次唤醒） / `system.nextPage` / `system.prevPage`；
  文件管理器另有一组：`files.list` / `files.search` / `files.open` / `files.saveTo` / `files.delete` / `files.pick` / `files.setAssoc`（见 §8.6）。

---

## 7. 第三方应用（非 ZUI 应用）

桌面把应用分成三类，**统一在 `Apps` 里合并展示**：

| 类型 | `kind` | 打开时发生什么 |
|---|---|---|
| 内置应用 | `builtin` | 开在 `AppWindowLayer`（ZUI 写的界面） |
| ZUI 应用包 | `zui` | 解压安装的纯 QML 应用，同样开在 `AppWindowLayer`（不启进程，见 §6.14） |
| 本机应用 | `deb` / `rpm` / `appimage` / `targz` | 真的启动进程，它会作为 Wayland 客户端连到合成器 → 落到 `clientLayer` |
| 安卓应用 | `apk` | 走 **`waydroid app launch <包名>`**（**不能用 sudo**，否则丢掉会话总线）拉起，窗口落到 `clientLayer`。之所以不用容器内的 `am start`/`monkey`：它们不会更新 `waydroid.active_apps`，Waydroid 的 HWC 就一直停在 closed_mode，桌面上不会出现任何安卓窗口 |

- 应用来源：应用商城扫描 U 盘 `Carplay_App` 目录（`.zip`（根目录带 `manifest.json` 才算应用）`.deb` `.rpm` `.AppImage` `.tar.gz` `.apk`），装成功后写入应用注册表（QSettings `installedApps`）。
- **启动环境（关键）**：`Host::launchApp` 必须清掉 `DISPLAY`、设置 `WAYLAND_DISPLAY=wayland-zc` / `XDG_SESSION_TYPE=wayland` / `QT_QPA_PLATFORM=wayland` / `GDK_BACKEND=wayland`，并且用**非静态**的 `QProcess::startDetached()` 启动 —— 静态重载会忽略 `setProcessEnvironment`，导致 Chromium/GTK 继承 WSLg 的 `DISPLAY`，窗口跑到车机窗口外面（看起来像“额外弹了一个窗口”）。
- **安卓应用图标**：从 APK 的 `resources.arsc` 里把 `mipmap/ic_launcher_round` / `ic_launcher` 的资源名映射回真实 PNG（自适应图标的 XML 渲染不了）；没有就直接把 foreground + background 合成一张。

---

## 8. 媒体 / 文件管理器 / Dock 长胶囊 / 屏幕键盘

### 8.1 媒体 App（系统级）

`desk/qml/ZCarPlay/Apps/MediaApp.qml` + `desk/qml/ZCarPlay/Core/Media.qml`

- **播放 U 盘里的音频 / 视频**。文件列表由 C++ 侧异步 `find` 扫出来（`Host.usbMedia`），
  支持 mp3 / m4a / aac / flac / wav / ogg / opus / wma / ape / aiff / mka 与
  mp4 / m4v / mkv / webm / avi / mov / wmv / flv / ts / m2ts / mpg / 3gp / ogv / rmvb / vob / asf…
  扫描**只针对真正的可移动盘**：WSL 下问 Windows 要 `DriveType=2` 的盘符（`/mnt/e` 等），
  真机则看 `/proc/mounts` 里的 `vfat/exfat/ntfs/fuseblk` 等；**绝不扫 `/mnt/c`、`/mnt/d`**。
  递归不限深度，但`.nomedia` / `.thumbnails` / `$RECYCLE.BIN` / `System Volume Information` 会自动跳过。
  扫描**有上限**（最多 1MB 输出或 30 秒就收手、最多 5000 条），不会因为插了一块装满文件的硬盘就把桌面拖死；
  插拔 U 盘（挂载点变化）会自动重扫。
- **播放器本体在 `Media` 单例里，不在界面里**。这一点很关键：关掉媒体界面、或者按 Home 回主屏，
  播放都不会停，Dock 长胶囊也始终能控制它。
- 视频画面用 `VideoOutput`。⚠️ Qt 6.4 的接线方向是 **`MediaPlayer.videoOutput = videoOutput`**
  （`VideoOutput` 还没有 `source` 属性），写反了会直接报 `Cannot assign to non-existent property "source"`。
- 顶部有个搜索框，**点它会自动弹出屏幕键盘**（见 §8.4）。

### 8.2 Dock 长胶囊：一个控件，五种形态、五种颜色

`desk/qml/ZCarPlay/Controls/SmartCapsule.qml`，由 `DockBar` 按下表优先级选形态。
**不同任务 = 不同颜色**，内部结构也不一样：

| 优先级 | 形态 | 颜色 | 内部长什么样 | 能做什么 |
|---|---|---|---|---|
| 1 | `boot` | 蓝 `#0A84FF` | 普通进度条：**只有一条颜色填充** + 百分比 | 安卓子系统启动进度（真实值），**不可交互**。判据是"画面真的到桌面"：卡在前面就停在 90%，不会谎报完成（原因见 §5.4 / §5.5） |
| 2 | `install` | 绿 `#30D158` | 同上 | 应用安装进度 |
| 3 | `mediaApp` | 粉 `#FF375F` | 上端圆角里一个**小圆=上一首**、中间一个**大圆=播放/暂停**、下端圆角里一个小圆=下一首 | 点中间切换播放；**在中间的圆上上下拖动 = 调音量**（弹百分比） |
| 4 | `mediaExternal` | 橙 `#FF9F0A` | **只有中间那个播放/暂停圆**（上一首/下一首去掉） | 同上：点=播放暂停，上下拖=调音量 |
| 5 | `volume` | 靛蓝 `#5E5CE6` | 普通进度条：只有颜色填充 + 百分比 | 空闲时显示真实系统音量；点一下静音 |

补充几点：
- 两个"小圆"分别贴合胶囊**上、下两端的圆角**；中间的圆是主按钮，也是唯一的拖动区。
- 进度条类（boot / install / volume）的颜色是**按任务变的**，胶囊描边也跟着变，没填充时也能一眼看出现在是什么任务。
- 播放列表只有一首时，上一首/下一首两个圆会自动变暗（因为我们确实没得切）。
- 音量读不到（没有宿主 / 没有音频后端）时如实显示 `—`，不会假装是 0%。

> 之前这里显示的是写死的 `driveProgress = 0.62`（假数据）。现在五种形态绑的全是真实数据，
> 没有一处是编出来的。

### 8.3 音量与播放：Linux 和安卓一起管

| 来源 | 怎么探测 | 怎么控制 |
|---|---|---|
| Linux 系统音量 | `wpctl get-volume @DEFAULT_AUDIO_SINK@`（PipeWire） | `wpctl set-volume` / `set-mute` |
| Linux 应用播放 | **MPRIS over D-Bus**：枚举 `org.mpris.MediaPlayer2.*`，读 `PlaybackStatus` / `Metadata` | `PlayPause` / `Next` / `Previous` |
| 安卓播放 | `dumpsys media_session`，出现 `state=PlaybackState {state=3` 即"在放"（探测失败就保留上一次的值） | `input keyevent`：播放暂停 85 / 下一首 87 / 上一首 88 / 音量 24·25 |

探测不到就如实显示"未知 / 不会变成外部播放形态"，不会假装有东西在放。

### 8.4 半屏屏幕键盘（中英文 / 拼音 26 键）

`desk/qml/ZCarPlay/Layers/KeyboardLayer.qml` + `Core/Keyboard.qml` + `Core/PinyinDict.js`

- **半屏**：只占 Dock 右侧内容区的下半部分，滑入滑出；Dock 依然可点（随时能按 Home 收键盘）。
- **26 键全键盘** + 数字/符号页；`⇧` 单击一次大写（发 Shift 组合键，见下）。
- **中文全拼 + 候选词**，词库是**内置离线**的紧凑表（`PinyinDict.js`：约 400 个音节 + 约 100 个常用词），
  不联网、不依赖 fcitx/rime。策略是"整串词优先 + 最长音节匹配"，`空格` 上屏第一个候选。
  > 老实说：这是**紧凑手工词库**，覆盖日常高频字词，不是完整大词库。
- **唤出方式**：Dock 的键盘按钮、控制中心里的开关，或者**本系统应用自己的输入框获得焦点时自动弹出**
  （媒体 App 的搜索框就是例子）。

**按键是怎么送进应用的**（以及一个必须说清楚的限制）：

```
键盘 → Keyboard → Platform.sendKey → Host.sendKey → WaylandSeat.sendKeyEvent
                                                            │
                                              送给"当前有键盘焦点"的 Wayland 客户端
                                              （Linux 应用、安卓窗口都是客户端，同一条路）
```

- `WaylandSeat.sendKeyEvent` 是拿 **Qt 键去查扫描码**再发出去的，所以：
  - **ASCII（字母/数字/符号）能真正打进任何 Wayland 客户端**，大写靠先按下 `Shift` 再按键。已实测：
    往合成器里跑一个带 `TextInput` 的 Wayland 测试客户端，键盘打 `h`、`i`，客户端窗口拿到 `hi`。
  - **中文（CJK）没有对应扫描码**（实测报 `Unable to get scan code for Qt::Key(16777320)`）；
    而 Qt 6.4 的合成器把 text-input 协议的对象封在库里、符号不导出，外部拿不到，走不了 IME 协议。
    → 所以**中文能打进"本系统自己的应用"的输入框**（那条路不经过 Wayland），
      打向第三方应用时会弹一条提示，让用户切英文 —— 不假装能打进去。
- 本系统自己的输入框走另一条更直接的路：给 `Keyboard` 注册一个带 `insertText()` 的桥接对象即可
  （见媒体 App 里 `searchBridge` 的写法）。

### 8.5 控制中心浮窗（DockPopupLayer → ControlCenter）

- 内容（系统负载 / 网络 / 主题 / 语言 / 安卓状态与导航键 / 应用商城入口）**可以上下滑动翻阅**：
  整列放在 `Flickable` 里，`contentHeight` 由列自己算，所以窗口再矮也不会把底部按钮顶出浮窗。
- **不再重复放"打开键盘"和"打开媒体"**：键盘已经是 Dock 上的常驻按钮，媒体也已经在内置应用里，
  浮窗里再放一遍属于重复入口。

### 8.6 文件管理器与 Files API（本地媒体库）

内置「文件」应用是一个**真实文件系统浏览器**（层级目录、异步搜索、行内显示完整后缀名），
同时是所有应用读写本地文件的唯一入口：`Files` 单例（`desk/qml/ZCarPlay/Core/Files.qml`）。

**目录布局**

| 东西 | 位置 | 说明 |
|---|---|---|
| 本地媒体库 | `~/.local/share/zcarplay/storage` | 应用"存放东西"的约定位置；单一目录，不分分类子目录 |
| 下载 | `~/Downloads`（XDG 下载目录） | 浏览器等第三方应用下载文件的落点 |
| 后缀→应用关联 | `~/.config/zcarplay/openwith.json` | 形如 `{"png":"media"}`；缺文件时回落默认表（常见图/音/视频 → media） |
| 安卓 ⇄ Linux 共享 | `~/.local/share/waydroid/data/shared` | 对应安卓侧 `/sdcard/`；rootful 部署兜底 `/var/lib/waydroid/data/shared` |

**安全边界（白名单）**：文件管理器与 Files API 只认上面三个**用户内容目录**。
主目录本身、`/etc`、`/usr` 等系统目录**不暴露**：列目录返回空、搜索不执行、
复制/删除一律拒绝；判断在宿主侧 `Host::isBrowsablePath` 完成（符号链接按真实路径解析），
不依赖界面自觉。`Host.browseRoots()` 是这份白名单的唯一来源。

**Files API（只增不改，前向兼容）**

| 调用 | 说明 |
|---|---|
| `Files.places()` / `Files.list(dir)` | 快捷位置（下载/媒体库/安卓共享） / 列目录（同步，目录在前、名称排序，上限 2000 条） |
| `Files.search(root, query)` | 异步搜索，结果经 `Platform.searchDone` 回来（上限 200 条，30s 超时） |
| `Files.saveTo(path)` / `Files.copyTo(path, dir)` | 异步分片复制（大文件不卡 UI）；同名自动加 `" (2)"` 序号 |
| `Files.remove(path)` | 删除单个文件（目录一律拒绝） |
| `Files.open(item)` | 按后缀关联打开：media=图片预览 / 音视频播放，zui=前台加载并传 `DesktopState.runningArg`，本机进程=带文件参数启动；没有关联 → 进入「选择打开方式」 |
| `Files.setAssoc(ext, appId)` | 写 / 清一条关联（`appId` 传 `""` = 清除） |
| `Files.pick(kind, cb, opts)` | 打开文件管理器让用户选内容（换壁纸之类的流程）；`opts.returnPanel` 选完 / 取消后回到原面板 |

> **pick 回调约定**：`cb` 只允许引用单例（Settings / Files 等），不得捕获调用方组件 ——
> 打开 files 面板会销毁调用方的组件实例。取消时 `cb(null)`。

**安卓互通**：安卓下载的东西落在 `/sdcard/` → FilesApp「安卓共享」快捷位置直接可见、可直接打开 /
存进媒体库；Linux 侧往同一目录写，安卓也能看到。Waydroid 没装时该快捷位置如实隐藏。

**壁纸集成**：设置 → 外观 → 「从文件管理器选择壁纸」走 `Files.pick("image", …)`；
`Settings.wallpaperImage` 持久化，图片失效（被删 / 解码失败）自动回退渐变预设。

**files.\* Intent**（两个入口逐字一致注册）：`files.list{dir}`、`files.search{root,query}`
（异步；首次返回 `started:true`，同参数再调一次取回结果）、`files.open{path}`、`files.saveTo{path}`、
`files.delete{path}`、`files.pick{kind}`、`files.setAssoc{ext,appId}`。
所有带路径的参数同样受白名单约束：白名单外的路径不会返回内容，也不会被执行。

**无宿主降级**：纯 QML 原型（desk 入口）没有 Host —— list / save / delete 如实返回空 / false，
pick 仍可进选择模式但列表恒空；界面不崩，但不假装能用。

### 8.7 语音唤醒（Hey Zinnia）

唤醒词 **“Hey Zinnia”**；模型与运行时都在 [models/](models/)：

| 东西 | 位置 | 说明 |
|---|---|---|
| 检测模型 | `models/tc_resnet8_wakeword.onnx`（+ `.onnx.data`） | TC-ResNet8，输入 16kHz / 2 秒 log-mel（`fbank`，时间维动态） |
| 运行时 | `models/wake/wake_runtime.py` | 独立进程：麦克风 → log-mel → ONNX → stdout 协议 |
| 依赖 | `models/wake/requirements.txt` | `numpy` / `onnxruntime` / `sounddevice`（需要系统有 `libportaudio2`） |

**开关与反馈**
- 设置 → 系统 →「语音唤醒」是独立开关：开启后宿主拉起检测进程，关闭即停（状态栏会显示
  监听中 / 启动中 / 不可用）。状态持久化在 shell 配置的 `voiceWake`。
- 检测到唤醒词后，屏幕底部弹出一个小提示方框（`WakeHintLayer`），约 2.6 秒后自动收起；
  不承载后续对话 / 指令交互。

**进程协议**（`Host` 只读 stdout，一行一条）：`READY`（开始监听）、`WAKE <prob>`、
`ERROR <reason>`（依赖缺失 / 麦克风不可用）。运行时依赖较重，建议用独立 venv：

```bash
python3 -m venv models/.venv
models/.venv/bin/pip install -r models/wake/requirements.txt
# 宿主会自动优先使用 models/.venv/bin/python3；也可用 ZC_WAKE_PYTHON 指定解释器
```

无麦克风的环境可用 `system.testWake`（Agent Intent）或直接跑
`python3 models/wake/wake_runtime.py --selftest 某个16k单声道.wav` 验证检测链路。

### 8.8 提示 App（系统使用指南）

对标 Windows「开始使用」和 macOS「提示」的内置引导应用，`desk/qml/ZCarPlay/Apps/TipsApp.qml`。

- **内容**：7 章引导卡片（欢迎 / 主屏与 Dock / 控制中心 / 安装应用 / 安卓应用 / 文件与媒体 / 语音与实用技巧），
  每章 = 导语 + 3 张「图标 + 标题 + 正文」卡片，`Tabs` 切章。
- **弹出时机**：
  1. 首次开机 OOBE 向导完成 → `SetupLayer` 调 `DesktopState.showTips()` 立即打开；
  2. 已完成向导但没看过（老镜像升级）→ `DesktopState` 里的 `Timer` 在开机 2.5 秒后自动补弹；
  3. 打开即写 `Settings.tipsSeen`，之后不再自动弹。
- **入口**：主屏网格的「提示」图标（Apps 注册表第一个内置应用，icon `info`、amber 强调色）
  与「设置 → 关于 → 查看系统提示」。
- **文案**：量大且自成一体，中英文都内嵌在 `TipsApp.qml` 的 `chapters` 数据里（`Lang.code` 取词），不进全局 `Lang` 字典。

---

## 9. 自适应分辨率

桌面不写死像素：UI 全部按 1194×834 的设计比例换算成令牌。窗口小于设计基准时随窗口等比缩小；大于基准时**逻辑分辨率锁定**，整体等比放大（`pixelScale`），多出来的空间露出窗口底色 —— 这样 ZUI 的排版比例永远是设计稿那一套。安卓窗口不受这条规则影响，它有自己的虚拟显示器通道（§9.4）。

### 9.1 只有一个缩放系数

```
根窗口（system/qml/Main.qml 或 desk/qml/main.qml）
    uiScale = min(desk宽 / 1194, desk高 / 834)     ← 唯一来源，desk 尺寸一变就重算
                                                  （desk 逐轴封顶在锁定基准，见 §5.2.1）
         │ 写入
         ▼
    Tokens.uiScale          zui/ZUI/Tokens.qml       间距 / 圆角 / 字号
    Theme.uiScale    = 它   desk/qml/ZCarPlay/Theme.qml  桌面几何（Dock、浮窗、网格…）
         │ dp(v) = Math.round(v * uiScale)
         ▼
    所有令牌 × uiScale
```

写新界面时的两条规矩：

1. 几何尺寸一律走令牌（`Theme.dockWidth` / `Theme.appTileSize` …），别写魔法数字；
2. 组件里确实需要固定像素时，写成 `Tokens.dp(设计像素)`；**给组件传尺寸也用 `Tokens.dp(...)`**
   （`Icon.size`、`IconButton.buttonSize` 等参数都按"实际像素"解释）。

> 设计基准仍然是 1194×834：`uiScale == 1` 时所有 `dp()` 都是恒等变换，和改造前逐像素一致。

### 9.2 内容区靠 anchors 铺满，不靠算宽度

Dock 右侧的内容区**不再用 `designWidth - dockWidth` 去算**，而是锚定：

```qml
Item {
    anchors.left: parent.left
    anchors.leftMargin: Theme.dockWidth   // 只钉住左边
    anchors.right: parent.right           // 其余方向全部撑满
    anchors.top: parent.top
    anchors.bottom: parent.bottom
}
```

`HomeLayer`（应用网格）、`AppWindowLayer`（内置应用）、`clientLayer`（第三方与安卓窗口）都在同一块区域上，所以内置应用和客户端窗口**任何分辨率下都严丝合缝**。
Dock 的上下两个按钮也用 anchors 贴边（上 `topMargin`、下 `bottomMargin`），矮屏不会把主页按钮顶到屏幕中间。

### 9.3 客户端窗口（第三方 / 安卓）

合成器开窗时会把**当前内容区尺寸**作为 configure 发给客户端（`toplevel.sendConfigure`）；
窗口尺寸一变会重新发（`clientLayer.onWidthChanged → reflow()`）。
客户端接受就 1:1 铺满；不接受就等比缩到放得下、居中，**绝不越界压到 Dock**。

### 9.4 安卓的虚拟显示器（唯一的受控通道）

安卓在单窗口模式下，一块 Wayland 表面 = 整个安卓屏，Android 内部并不知道桌面槽位变了。
因此把"安卓该按多大渲染"这件事收敛成一个独立组件 ——
[AndroidDisplay.qml](file:///d:/Z CarPlay/system/qml/AndroidDisplay.qml)：
桌面只告诉它**安卓当前占据的逻辑矩形**（`area`）和**是否在桌面上**（`onScreen`），
它自己决定何时下发 `wm size`。以后修安卓显示问题只改这一个文件。

| 输入 | 来源 |
|---|---|
| `area` | `win.androidArea`：全屏 = 整块内容区；分屏 = 安卓那一半（`paneRect`），再乘 `androidRenderScale` |
| `onScreen` | `clientsHidden == false` 且（分屏里有安卓 / 前台是安卓应用） |

行为约定：

- **全屏**：`wm size <内容区宽>x<内容区高>`，安卓按桌面内容区重新排版，1:1 铺满；
- **分屏**：`wm size <半屏宽>x<半屏高>`，宽度 < 高度时 Android 自动走竖屏配置
  （Activity 走正常配置变更重建，这是预期行为）—— **只有安卓变竖屏，ZUI 桌面不变**；
- **按物理像素渲染**：`androidRenderScale = clamp(pixelScale × DPR, 1, 2)`。窗口比设计
  基准大时，ZUI 是整体放大的（会略糊），安卓则按它实际占用的像素重新渲染再缩回去，
  文字保持清晰；上限 2× 防止白烧性能；
- **防抖 400ms**：拖动窗口 / 拖动分隔缝的过程中零命令，停下来才提交一次，尺寸没变直接跳过；
- **失败保留旧尺寸**：合成器回读 `Override size`，没生效就继续按旧尺寸等比缩放，
  **绝不按一个没生效的尺寸去拉伸画面**，也绝不黑屏；
- **安卓不吃 configure**：`settle()` 对安卓直接跳过，尺寸只由这条通道决定 ——
  两套尺寸互相拉扯正是以前花屏 / 闪屏的根源；
- 回主页 / 被收起时不发命令（保留最后一次尺寸）；安卓会话重启、新表面出现时
  `forceSync()` 自动重新对齐。

> 实测：改 `/var/lib/waydroid/waydroid_base.prop` 的 `persist.waydroid.width/height` 后重启容器
> **并不会**改变显示分辨率，所以走 `wm size` 这条运行时通道。

---

## 10. 版本与版权

| 项 | 值 |
|---|---|
| 成品版本 | **0.3.8** |
| 出品 | **Zaiyi© 载异社** |

**版本号的唯一权威来源**是 [system/CMakeLists.txt](file:///d:/ZaiyiCarOS/system/CMakeLists.txt) 里的
`project(zcarplay-desktop VERSION 0.3.8 ...)`。改这一处就够了，它会自动流到下面三个地方：

| 出口 | 怎么拿到 | 用途 |
|---|---|---|
| `zc-desktop --version` | 构建时由 `ZC_VERSION` 编译进 C++ | 打包/部署脚本取版本号 |
| 设置页「关于」 | `Host.version` / `Host.vendor` → `Platform.version` / `Platform.vendor` | 桌面上显示 |
| `/etc/zcarplay-release` | 打包脚本用 `--version` 生成 | 镜像内可查（`cat /etc/zcarplay-release`） |

> 纯 QML 原型（`desk/run.py`，没有 `Host` 宿主）用的是 `Platform.qml` 里的兜底值，
> 改版本号时记得同步（这是唯一一处需要手动跟的地方）。

### 10.1 0.3.0 变更（历史）

- **安卓应用真的能上桌面了**：启动应用从容器内 `am start` / `monkey` 改为 **`waydroid app launch <包名>`**。
  Waydroid 的 HWComposer 用 `waydroid.active_apps` 决定要不要开窗口（`"none"` → closed_mode，会主动关窗口），
  `am start` 不会更新它 —— 这正是以前"应用在安卓里起来了、桌面却没有窗口"的根因（详见 §5.5）。
- **修掉一个必现崩溃**：安卓表面销毁时，Wayland 信号回调里重新求值 `Connections.target` 会拆坏 Qt 的
  notifier 端点链 → SIGSEGV。改成主线程轮询读取表面内容，整条上报路径不再落在信号回调栈上；
  顺带修掉"客户端窗口表从不清理导致悬空引用"的隐患（改用显式表 + 安全探测）。
- **去掉几处 UI 假死**：系统音量读取由同步 `waitForFinished` 改异步（没有音频后端时以前每 2 秒冻 1.5 秒）；
  MPRIS 的 D-Bus 超时从默认 25 秒限死到 0.7 秒。
- **修状态卡死**：安装进程起不来时不再残留"已有安装任务在进行"；卸载/启动/装 APK 都加了防重复回调。
- **媒体**：单曲播放完不再无限重播同一首。
- **成品化**：版本号收敛到一处（CMake）、加出品方、新增 `system/make-image.sh` +
  `system/export-image.ps1`（见 §11）。

### 10.2 ZUI 重构（组件去 `Z` 前缀 + 新增组件，历史）

- **组件命名去前缀**：`ZUI` 组件库、应用级单例、C++ 宿主全部改成常规语义名
  （`ZButton→Button`、`ZText→Label`、`ZView→Surface`、`ZTheme→Tokens`、`ZMod→Style`、
  `ZRow/ZColumn→HStack/VStack`、`ZcHost→Host` …；对照表见 §6.1），**模块名 / 产品名保持不变**。
- **新增 `Tabs`**：APP 内栏切换（车机风格大触控标签栏，滑动下划线 + 自动滚进可视区），见 §6.7；
  设置 App 已改用它做「外观 / 应用 / 关于」切页。
- **新增系统级提示面板 `Prompt` / `Prompts`**：调用后从右侧应用区**底部往上滑入**，
  面板固定包含 顶部图标 · 加粗标题 · 富文本正文 · 扩展内容（图片 / 输入框等）· 操作栏
  （「确定」必显，「跳转」配了 `jumpText` 才显），见 §6.8；卸载确认已统一改走它。
- **新增矢量图库 + 图片组件**：`zui/ZUI/assets/icons/` 是个普通文件夹，把 `.svg`（推荐）或 `.png`
  丢进去就能用（`Icon` / `Picture` / `Icons`，运行期按名字解析，无需登记、无需重新构建），见 §6.6；
  内置 5 个样例图标。SVG 由官方 Qt 自带的 svg 插件渲染（走 apt 系统 Qt 时需 `libqt6svg6`）。
- **设置 App 底部**新增淡灰声明：`开发过程中使用人工智慧辅助`（词条 `ai_notice`，中英双语）。

### 10.3 0.3.5 版本能力概览（历史）

- **ZUI 应用包**：`.zip`（根目录带 `manifest.json`）安装 / 卸载，入口 QML 由窗口层直接加载，并支持应用设置接入系统设置中心（见 §6.14 / §6.14.1）。
- **AI Agent 接口**：本地 socket 的 `elements` / `tree` / `source` / `click` / `input` / `set` / `watch` / `intents` / `perform`，协议 `schemaVersion 1.1`（见 §6.15）。
- **文件管理器与 Files API**：白名单目录浏览、异步搜索 / 复制、后缀关联、安卓共享目录（见 §8.6）。
- **语音唤醒（Hey Zinnia）**：独立检测进程 + `WakeHintLayer` 底部提示（见 §8.7）。
- **安卓启动体验**：真实启动进度（画面到桌面才算完成）、90% 后按设置延迟收尾并停止显示进度、可选的安卓运行测试（见 §5.4）。

### 10.4 0.3.8 变更

- **新增「提示」App（系统使用指南）**：对标 Windows「开始使用 / Get Started」与 macOS「提示」。
  7 章引导卡片（欢迎 / 主屏与 Dock / 控制中心 / 安装应用 / 安卓应用 / 文件与媒体 / 语音与实用技巧），
  首次开机 OOBE 向导完成后自动弹出一次；老镜像升级到 0.3.8 后会在开机 2.5 秒后自动补弹一次
  （`Settings.tipsSeen` 控制，只弹一次）；之后随时可从主屏网格或「设置 → 关于 → 查看系统提示」打开（见 §8.8）。
- **版本收敛到 0.3.8**，`export-image.ps1` 的兜底默认版本同步更新。
- **打包排除清单整理**：`make-vm.sh` / `make-image.sh` 把 IDE 配置（`.vscode` / `.trae`）、
  原型备份（`redesign-tmp` / `引入的原型`）、开发截图（`.screenshots`）、演示媒体
  （`CarOS-demo.mp4` / `shot-default.png`）与独立课题（`OMKA-单向多密钥归档`）全部挡在镜像外，镜像更干净也更小。
- **双架构内核进镜像**（承接此前的内核工作）：`make-vm.sh` 自动装入 `system/kernel/out` 里最新的
  amd64 自建内核，并在镜像里离线安装 binfmt_misc + qemu-user-static 转译层（见 `system/kernel/`）。

---

## 11. 打包成 Linux 镜像

把这套桌面**连同它运行所需的整个 Linux 环境**（Qt6、Waydroid、PipeWire、构建工具……）打成一个可分发、
可导入的 Linux 镜像。分两步，因为导出必须在 Windows 侧做：

```bash
# ① 在 Linux 里：装依赖自检 → 项目装到 /opt/zcarplay → 构建 → 装启动器/横幅 → 瘦身
sudo bash system/make-image.sh              # 缺依赖时加 --install-deps 自动 apt 安装
```

```powershell
# ② 在 Windows PowerShell 里：停机一致性 → 导出 rootfs 镜像 → （可选）zstd 压缩
powershell -ExecutionPolicy Bypass -File "system\export-image.ps1"
powershell -ExecutionPolicy Bypass -File "system\export-image.ps1" -NoCompress   # 不压缩
```

产物（默认在 `dist/`）：

| 文件 | 说明 |
|---|---|
| `ZaiyiCarOS-0.3.8-rootfs.tar` | **权威镜像**：整台 Linux 的根文件系统（项目在 `/opt/zcarplay`） |
| `ZaiyiCarOS-0.3.8-rootfs.tar.zst` | 同一份内容的 zstd 压缩版，方便分发（WSL 导入两种都认） |

### 11.1 镜像里装了什么

| 位置 | 内容 |
|---|---|
| `/opt/Qt/6.8.3/<gcc_64 或 linux_gcc_arm64>` | **官方 Qt ≥ 6.5**（apt 的 6.4.2 不达标）。构建和运行都用它，自带 SVG 图片插件（`libqsvg.so`）、QtMultimedia、QtWaylandCompositor。目录随宿主架构走：x86_64 是 `gcc_64`（Qt 6.8.3），arm64 是 `linux_gcc_arm64`（官方无 6.8.3 补丁版，`make-image.sh` 默认 6.8.1，拉不到官方包时自动退回系统 Qt） |
| `/opt/zcarplay` | 项目源码 + `build/zc-desktop`（Linux 原生文件系统，drvfs 上不能构建） |
| 矢量图库 | 官方 Qt 自带 SVG 渲染，图库里的 `.svg` 图标直接可用（见 §6.6）；镜像仍保留 apt 的 Qt 包提供 xcb/xkb 等系统侧运行时库 |
| `/usr/local/bin/zcarplay` | 启动器：自动挂 `/opt/Qt` 的库/插件/QML 路径，再选平台（有 X/Wayland → `xcb` 嵌套窗口；无桌面 → `eglfs` 全屏直出），无 GPU 时自动回落软件渲染 |
| `/etc/zcarplay-release` | 版本 / 出品方 / 构建时间 / 发行版 |
| `/etc/motd`、`/etc/issue` | 登录横幅：`Zaiyi CarOS 0.3.8 · Zaiyi© 载异社` |
| `/usr/share/applications/zcarplay.desktop` | 桌面环境里的启动项 |
| `/etc/systemd/system/zcarplay.service` | 车机开机自启用（**默认不启用**，需要时 `systemctl enable zcarplay`） |
| `/usr/local/bin/zcarplay-net-up` + `zcarplay-network.service` | 网络互通：幂等补齐 `ip_forward` / `MASQUERADE` / `FORWARD`（已默认 enable），保证安卓 ⇄ Linux 通网（见 §5.2.2） |
| `zc-pipewire` / `zc-wireplumber` / `zcarplay-waydroid-init` / `bluetooth` / `getty@tty2` | 运行期服务：音频总线、安卓首次开机自动初始化（离线）、蓝牙、救援终端（见 §11.4） |
| `/etc/waydroid-extra/images/` | 构建期预置的安卓系统镜像（Waydroid 官方 "preinstalled images" 目录），首次开机不需要联网 |

### 11.2 怎么用这个镜像

```powershell
# A) 作为 WSL 发行版导入（Windows）
wsl --import ZCarPlay D:\wsl\ZCarPlay "dist\ZaiyiCarOS-0.3.8-rootfs.tar"
wsl -d ZCarPlay -e /usr/local/bin/zcarplay
```

```bash
# B) 作为容器根文件系统
docker import dist/ZaiyiCarOS-0.3.8-rootfs.tar zcarplay:0.3.8

# C) 直接解包看/铺到目标机器
sudo mkdir -p /mnt/target && sudo tar -C /mnt/target -xf dist/ZaiyiCarOS-0.3.8-rootfs.tar
```

> `make-image.sh` 会 `apt-get clean` 并清掉 `/var/lib/apt/lists`（镜像瘦身），所以镜像里想再装包先跑一次 `apt-get update`。
>
> 导出时可能看到 `bsdtar: ... pax format cannot archive sockets`：这是 WSL 的 bsdtar 跳过了
> Waydroid 运行时残留的 Unix socket 文件（socket 本来也不该进镜像），**无害**，不影响镜像可用性。

### 11.3 这是「根文件系统镜像」，不是可启动盘

要说清楚边界：**镜像里是完整的 Linux 用户空间（rootfs），但没有内核和引导器** ——
这台开发机是 WSL，`/boot` 是空的（内核由 Windows 侧提供），所以导出的 tar **不能直接刷到车机上开机**。

| 需求 | 怎么做 |
|---|---|
| 跑起来看效果 / 当开发环境 | `wsl --import`（见 §11.2 A）—— ✅ 已实测可跑 |
| 当容器根文件系统 | `docker import`（见 §11.2 B） |
| 铺到已有的车机/工控机 Linux 上 | 解包后把 `/opt/zcarplay` + `/usr/local/bin/zcarplay` + `/etc/systemd/system/zcarplay.service` 拷过去即可（依赖见 `make-image.sh` 的依赖清单） |
| **要可启动的磁盘镜像**（raw/qcow2/ISO） | 得再补内核与引导：在镜像里装 `linux-image-generic` + `initramfs-tools` + `grub`，再按目标平台做成 qcow2/raw（本机没有 loop 设备与 DRM，无法在这里验证开机流程） |

> 落到车机上，更常见的做法是上表第三条：目标机自带发行版，只把 `/opt/zcarplay` 与启动器铺过去。

### 11.4 虚拟机镜像（VMware）与首次开机

```bash
# 在 Linux（WSL 亦可）里造一台开箱即用的 VMware 虚拟机：.vmdk + .vmx
sudo bash system/make-vm.sh
# 可选：ZC_ARCH=arm64 / ZC_DISK_GB=26 / ZC_VM_DIR=/root/zcvm
```

真机镜像（`make-image.sh`）与虚拟机镜像（`make-vm.sh`）共用同一份运行期服务脚本
`system/install/install-runtime.sh`，所以两边"开机即用"的行为一致：

| 开机自动完成 | 说明 |
|---|---|
| 进桌面 | tty1 直接跑合成器，没有任何登录框；崩了 `Restart=always` 拉起 |
| 音频就绪 | `zc-pipewire` + `zc-wireplumber` + `pipewire-pulse` 常驻 `/run/zcarplay`，桌面用 `wpctl` 调音量，媒体与安卓共用同一个 pulse socket |
| 安卓自动初始化 | 系统镜像在**构建期就预置**到 `/etc/waydroid-extra/images`，首次开机 `zcarplay-waydroid-init.service` 跑 `waydroid init` 时直接使用预置镜像，**不需要联网**；虚拟机上按官方要求在 `waydroid.cfg` 写入 `ro.hardware.gralloc=default` / `ro.hardware.egl=swiftshader` 后退回软件渲染，真机不写，保留硬件加速 |
| 蓝牙 | `bluetooth.service` 开机自启，`main.conf` 打开 `AutoEnable`（适配器自动上电），并在启动前 `rfkill unblock bluetooth` 解除主板软禁用；PipeWire 的 bluez5 插件提供 A2DP/HFP 音频。桌面通过 D-Bus `org.bluez` 直接操作，配对耳机 / 键盘 / 鼠标 / 手机等标准设备即开即用 |
| 救援终端 | `Ctrl+Alt+F2` 切到 tty2，免密 root 登录：`journalctl -u zcarplay -b`、`cat /var/log/zcarplay.log` |

两个必须知道的前提：

- **安卓首启默认离线**（镜像已预置）。只有两种情况会退回联网下载：构建时用了
  `ZC_ANDROID_IMAGE=0`，或在 x86 上交叉构建 arm64 镜像（架构不匹配，只能首启下载）。
  此时虚拟机 NAT 默认可用；离线首次开机会跳过，联网后重启自动重试。日志在
  `/var/log/zcarplay-waydroid-init.log`。
- **虚拟机本身没有蓝牙适配器**，蓝牙页面会显示"无设备"；这是硬件缺失，不是驱动问题。
  在 VMware 里接一个 USB 蓝牙棒并**手动直通**即可：虚拟机设置 → USB 控制器（USB 3.1）
  → 给蓝牙棒勾选"连接（断开与主机的连接）"。真机自带/插上适配器就可用，Realtek /
  Atheros / Intel / MediaTek / Broadcom 的固件都已随镜像安装。

真机用 rootfs 镜像部署时，最后补一条 `systemctl enable zcarplay`（rootfs 默认不启用桌面自启，
否则 `wsl --import` 后每次开 WSL 都会弹桌面；音频、安卓自动初始化、蓝牙、救援终端已由
`install-runtime.sh` 启用）。虚拟机镜像（`.vmx`）则已经默认启用，打开电源即进桌面。


---

## 12. 后续计划

- `waydroid-up.sh`：把 §5.3 的冷启动顺序固化成一条命令（现在桌面已自动预热，只剩内核模块/容器这两步需要）
- D-Bus 对外 API：让外部应用能把快捷按钮/状态条注册到 Dock 与控制中心
- ~~安卓分辨率与桌面分辨率对齐~~（已实现：`wm size` 受控通道，见 §9.4）
- 屏幕键盘的中文：等升级到提供公开 text-input API 的 Qt 版本后，改用 IME 协议提交字符串，
  就能把中文也直接打进第三方 Linux / 安卓应用（现在只有 ASCII 能，原因见 §8.4）

---

## 13. 内核：最小内核 + 模块化组件

内核本体只保留**能开机**的那一层（initramfs、devtmpfs、ext4、virtio/scsi/nvme/mmc、串口、binderfs 等，
白名单见 `system/kernel/config/core-builtin.config`），其余全部编成模块并按子系统打成组件包。
好处是内核几乎不用重编：换驱动/加组件只替换模块，两架构共用同一套配置片段。

```bash
# 构建（首次会自动下载 Debian 打过补丁的 6.12 源码；产物在 system/kernel/out/）
bash system/kernel/build-kernel.sh                     # amd64 + arm64
bash system/kernel/build-kernel.sh --arch amd64 --jobs 18
bash system/kernel/build-kernel.sh --arch amd64 --no-modules   # 只出镜像（快速验证配置）

# 启动自检（QEMU，两种架构各跑一次；串口出现 ZC-CORE:ALL-OK 即通过）
bash system/kernel/test/run-qemu.sh --arch amd64 --kdir system/kernel/out/<ver>-amd64
bash system/kernel/test/run-qemu.sh --arch arm64 --kdir system/kernel/out/<ver>-arm64
```

产物：

- `out/<kernelrelease>-<arch>/`：`vmlinuz`/`Image`、`System.map`、`config-<krel>`、`modules/`（全集）
- `components/*.tar.zst`：模块按 android/display/media/net-wifi/storage/sound… 切开的组件包，
  含 `manifest.json` 与组件间依赖；内核本体可以不动，只更新组件
- `minimize-report.txt` / `drift-report.txt`：本次把哪些 `=y` 改成了 `=m`、有没有基线的 `=y` 被悄悄关掉

把内核套进成品镜像：`bash system/kernel/apply-to-image.sh <vmdk|raw>`（会自动写
`/etc/modules-load.d/waydroid.conf` 让 Waydroid 启动前加载 `binder_linux`）。
