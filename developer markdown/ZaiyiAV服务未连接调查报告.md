# ZaiyiAV「服务未连接」调查报告

- 日期：2026-11-22
- 现象：设置 → 安全 / 安全中心里，防病毒卡片（ZaiyiAV）一直显示「服务未连接」，点击「重新检测」无效。
- 运行环境：WSL（Ubuntu-24.04）开发模式，`zc-desktop` 进程 PID 17187，可执行文件位于 `~/.cache/zcarplay-build-6.8.3/zc-desktop`。

## 一、结论（根因）

安全服务脚本 `zcsecurity.py` **路径解析失败**，并非 Python、权限或引擎本身的问题。

`Host::securityApply()` 只按可执行文件所在目录（`appDir`）和几个固定安装路径查找脚本：

1. `<appDir>/../security/zcsecurity.py`
2. `<appDir>/security/zcsecurity.py`
3. `/opt/zcarplay/system/security/zcsecurity.py`
4. `/opt/zcarplay/security/zcsecurity.py`
5. `/usr/lib/zcarplay/security/zcsecurity.py`

开发模式下 `dev-run.sh` 把二进制构建在 `~/.cache/zcarplay-build-6.8.3/`，脚本却在 `/mnt/d/Z CarPlay/system/security/`，上述 5 个候选**全部不存在**。于是 `securityApply()` 直接返回：

```
{ ok: false, code: "security-service-missing" }
```

QML 侧 [Security.qml](file:///d:/Z%20CarPlay/desk/qml/ZCarPlay/Core/Security.qml#L157-L181) 的 `refresh()` 只要 `res.ok !== true` 就把 `statusState` 置为 `error`，`statusOffline` 变为 `true`，界面因此显示「服务未连接」。`av.available` 从未被赋值，与引擎能力无关。

## 二、排查证据

1. 逐项核对运行时 5 个候选路径（以实际进程环境为准）：

```
APP_DIR=/home/dev/.cache/zcarplay-build-6.8.3
SELF_QML=/mnt/d/Z CarPlay/system/qml
DESK_QML=/mnt/d/Z CarPlay/desk/qml
CWD=/mnt/d/Z CarPlay

miss  /home/dev/.cache/zcarplay-build-6.8.3/../security/zcsecurity.py
miss  /home/dev/.cache/zcarplay-build-6.8.3/security/zcsecurity.py
miss  /opt/zcarplay/system/security/zcsecurity.py
miss  /opt/zcarplay/security/zcsecurity.py
miss  /usr/lib/zcarplay/security/zcsecurity.py
```

2. 进程环境变量中**没有** `ZC_SECURITY_SCRIPT`（`dev-run.sh` 未导出）。

3. 直接对脚本执行 RPC，服务本身完全正常：

```bash
echo '{"action":"status"}' | python3 "/mnt/d/Z CarPlay/system/security/zcsecurity.py" rpc
# => ok:true, av.available:true, engine:"ZaiyiAV", database:"2026.11.22.1"
```

4. 系统 Python 3.12.3 可用，`zcav.py` 导入正常，无依赖缺失。

5. 镜像（`make-image.sh`）部署形态不受影响：脚本会被复制到 `/opt/zcarplay/system/security/`，命中候选 3；只有开发/调试形态会踩中此问题。当前演示环境正是开发形态。

## 三、修复

### 1. `system/src/Host.cpp`

在原有候选列表后追加两类来源，按顺序匹配：

- 由 `ZC_SELF_QML_DIR`（`<项目>/system/qml`）反推 `<项目>/system/security/zcsecurity.py`
- 由 `ZC_DESK_QML_DIR`（`<项目>/desk/qml`）反推 `<项目>/system/security/zcsecurity.py`
- 当前工作目录下的 `system/security/` 与 `security/`

这样无论二进制放在构建缓存、还是源码树内，都能找到脚本。

### 2. `system/dev-run.sh`

显式导出：

```bash
export ZC_SECURITY_SCRIPT="$HERE/security/zcsecurity.py"
```

### 3. `system/make-image.sh`

生成的 `/usr/local/bin/zcarplay` 启动器同样显式导出 `ZC_SECURITY_SCRIPT=$DEST/system/security/zcsecurity.py`，避免镜像内再次依赖路径猜测。

## 四、验证

- `Host.cpp` 单独编译通过：`ninja CMakeFiles/zc-desktop.dir/src/Host.cpp.o`。
- 完整重新链接通过，`--version` 输出正常：`Zaiyi CarOS 0.3.8 · Zaiyi© 载异社`。
- 按新逻辑模拟运行环境，候选路径命中 `/mnt/d/Z CarPlay/system/qml/../security/zcsecurity.py`。
- 对命中路径执行 `status` RPC，返回 `ok: true` 且 `av.available: true`。
- 已在独立会话中重启桌面（PID 512），新进程环境确认包含：
  - `ZC_SELF_QML_DIR=/opt/zc/system/qml`
  - `ZC_SECURITY_SCRIPT=/opt/zc/system/security/zcsecurity.py`
- 新二进制中已包含新增的路径探测逻辑，运行日志无 `[Security] 找不到 zcsecurity.py`。

说明：Agent 协议按设计把「安全」页列入 `agentHidden`，无法通过自动化点击进入该页做截图式验收；以上为宿主路径解析 + 服务 RPC 的链路验证。人工打开「设置 → 安全」即可看到防病毒卡片由「服务未连接」变为已连接状态。
