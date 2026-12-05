#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Zaiyi CarOS 车机桌面 —— 一键测试启动器

用鼠标 / 键盘就能把参考稿里的交互跑起来：

    鼠标按住拖动      模拟手指滑动，切换应用页（松手自动平滑吸附到整页）
    鼠标滚轮 上/下    上一页 / 下一页（平滑切换）
    ← / → 或 A / D    上一页 / 下一页
    空格              下一页
    单击应用图标      打开全屏应用（自右平滑滑入）
    单击 Dock 上按钮  开 / 关 Dock 浮窗（淡入 + 微移）
    Esc               关闭浮窗 → 再按关闭应用
    F11               全屏切换
    S                 截图（保存到 desk/screenshot.png）
    Q                 退出

用法：
    python desk/run.py                 # 按屏幕自适应缩放，一键运行
    python desk/run.py --fullscreen    # 全屏启动
    python desk/run.py --scale 1       # 强制按设计原尺寸 1194×834
    python desk/run.py --screenshot shot.png   # 启动 1 秒后自动截一张图
    python desk/run.py --open media --play a.wav --screenshot s.png   # 预览"媒体播放"形态的 Dock 胶囊
"""

import argparse
import json
import sys
from pathlib import Path

# ── 控制台按 UTF-8 输出，避免中文乱码 ──────────────────────────
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8")
    except Exception:
        pass

# ── 1. 选择 Qt 绑定：优先 PySide6，其次 PyQt6 ──────────────────
BINDING = ""
try:
    from PySide6 import QtCore
    from PySide6.QtCore import QEvent, QMetaObject, QTimer, QUrl, Qt
    from PySide6.QtGui import QGuiApplication, QWindow
    from PySide6.QtQml import QQmlApplicationEngine

    BINDING = "PySide6"
except ImportError:
    try:
        from PyQt6 import QtCore
        from PyQt6.QtCore import QEvent, QMetaObject, QTimer, QUrl, Qt
        from PyQt6.QtGui import QGuiApplication, QWindow
        from PyQt6.QtQml import QQmlApplicationEngine

        BINDING = "PyQt6"
    except ImportError:
        sys.stderr.write(
            "未检测到 PySide6 / PyQt6，请先安装其一：\n"
            "    pip install PySide6 PySide6-Addons\n"
            "（媒体 App 用到 QtMultimedia，它在 PySide6-Addons 里，不在 Essentials 里）\n"
        )
        sys.exit(1)

DESK_DIR = Path(__file__).resolve().parent
QML_DIR = DESK_DIR / "qml"
ZUI_DIR = DESK_DIR.parent / "zui"        # ZUI 框架模块（与 desk 同级）
MAIN_QML = QML_DIR / "main.qml"

DESIGN_W, DESIGN_H = 1194, 834          # 与 ZCarPlay/Theme.qml 保持一致
SHOT_PATH = DESK_DIR / "screenshot.png"


class Controller(QtCore.QObject):
    """把鼠标 / 键盘输入桥接到 QML 暴露的接口上。"""

    def __init__(self, root, app, args):
        super().__init__()
        self._root = root
        self._app = app
        self._args = args
        self._fullscreen = False

    # ── 调用 QML 里的函数（nextPage / prevPage / closeTop ...）──
    def call(self, name):
        try:
            QMetaObject.invokeMethod(self._root, name, Qt.ConnectionType.DirectConnection)
        except Exception:
            try:
                QMetaObject.invokeMethod(self._root, name)
            except Exception as exc:                # pragma: no cover
                print(f"[run.py] 调用 QML 方法 {name}() 失败: {exc}")

    # ── 交互事件：window 级事件先经过这里 ──────────────────
    def eventFilter(self, obj, event):
        et = event.type()

        if et == QEvent.Type.KeyPress:
            key = event.key()
            if key in (Qt.Key.Key_Right, Qt.Key.Key_D, Qt.Key.Key_PageDown, Qt.Key.Key_Space):
                self.call("nextPage")
                return True
            if key in (Qt.Key.Key_Left, Qt.Key.Key_A, Qt.Key.Key_PageUp):
                self.call("prevPage")
                return True
            if key == Qt.Key.Key_Escape:
                self.call("closeTop")
                return True
            if key == Qt.Key.Key_F11:
                self.set_fullscreen(not self._fullscreen)
                return True
            if key == Qt.Key.Key_S:
                self.screenshot()
                return True
            if key == Qt.Key.Key_Q:
                self._app.quit()
                return True

        elif et == QEvent.Type.Wheel:
            delta = event.angleDelta().y()
            if delta < 0:
                self.call("nextPage")
                return True
            if delta > 0:
                self.call("prevPage")
                return True

        return False

    def set_fullscreen(self, on):
        self._fullscreen = on
        vis = QWindow.Visibility.FullScreen if on else QWindow.Visibility.Windowed
        try:
            self._root.setVisibility(vis)
        except Exception:
            pass

    def screenshot(self):
        out = self._args.screenshot if self._args.screenshot else str(SHOT_PATH)
        image = None
        try:
            if hasattr(self._root, "grabWindow"):        # 直接就是 QQuickWindow 时
                image = self._root.grabWindow()
            else:                                        # QML Window 被包装成 QWindow，走屏幕抓取
                screen = QGuiApplication.primaryScreen()
                if screen is not None:
                    image = screen.grabWindow(self._root.winId()).toImage()
        except Exception as exc:                         # pragma: no cover
            print(f"[run.py] 截图异常：{exc}")
            return

        Path(out).parent.mkdir(parents=True, exist_ok=True)
        if image is not None and not image.isNull() and image.save(out):
            print(f"[run.py] 截图已保存：{out}")
        else:
            print("[run.py] 截图失败：offscreen 等无显示平台不支持抓屏，请在真实桌面环境运行")
        if self._args.screenshot:                # 自动截图模式：拍完就退出
            QTimer.singleShot(0, self._app.quit)


class SecurityHost(QtCore.QObject):
    """原型环境下的安全服务桥（替代 C++ Host.securityApply）。

    与 Host.cpp 同一套协议：用当前 Python 解释器跑
    system/security/zcsecurity.py rpc，stdin 收 JSON、stdout 回 JSON。
    """

    def __init__(self, parent=None):
        super().__init__(parent)
        self._script = (DESK_DIR.parent / "system" / "security" / "zcsecurity.py").resolve()

    _slot = (QtCore.Slot(str, dict, result=dict) if hasattr(QtCore, "Slot")
             else QtCore.pyqtSlot(str, dict, result=dict))

    # 与 Host.cpp 保持一致：慢操作给足时间，状态/改级别/审计等快速操作
    # 必须短超时，否则一次服务异常就会把整个界面卡住。
    _HEAVY_ACTIONS = {"checkInstall", "scan", "update", "avUpdate"}

    @_slot
    def securityApply(self, action, args):
        request = dict(args or {})
        request["action"] = action
        request.setdefault("lang", "zh")

        failed = {"ok": False}
        if not self._script.exists():
            failed.update({"code": "security-service-missing",
                           "message": f"找不到安全服务：{self._script}"})
            return failed

        proc = QtCore.QProcess()
        environ = QtCore.QProcessEnvironment.systemEnvironment()
        environ.insert("PYTHONIOENCODING", "utf-8")
        environ.insert("PYTHONUTF8", "1")
        proc.setProcessEnvironment(environ)
        proc.start(sys.executable, [str(self._script), "rpc"])
        if not proc.waitForStarted(5000):
            failed.update({"code": "security-start-failed", "message": "安全服务启动失败"})
            return failed

        proc.write(json.dumps(request, ensure_ascii=False).encode("utf-8"))
        proc.closeWriteChannel()
        timeout_ms = 180000 if action in self._HEAVY_ACTIONS else 8000
        if not proc.waitForFinished(timeout_ms):
            proc.kill()
            proc.waitForFinished(2000)
            failed.update({"code": "security-timeout", "message": "安全服务响应超时"})
            return failed

        raw = bytes(proc.readAllStandardOutput()).decode("utf-8", "replace").strip()
        try:
            result = json.loads(raw)
        except ValueError:
            err = bytes(proc.readAllStandardError()).decode("utf-8", "replace").strip()
            failed.update({"code": "security-bad-response",
                           "message": (err or raw or "安全服务没有返回结果")[:400]})
            return failed
        return result if isinstance(result, dict) else failed


def resolve_scale(requested):
    """auto：按屏幕可用区域等比缩小，保证 1194×834 完整可见。"""
    if requested and str(requested).lower() != "auto":
        try:
            return float(requested)
        except ValueError:
            pass
    screen = QGuiApplication.primaryScreen()
    if screen is None:
        return 1.0
    geo = screen.availableGeometry()
    return round(min(geo.width() / DESIGN_W, geo.height() / DESIGN_H, 1.0), 3)


def print_banner(scale, root, exit_code=None):
    w = root.property("width") if root else round(DESIGN_W * scale)
    h = root.property("height") if root else round(DESIGN_H * scale)
    print(
        "\n"
        "  Zaiyi CarOS 车机桌面 · 一键测试\n"
        f"  Qt 绑定 : {BINDING}\n"
        f"  窗口    : {w} × {h}  (缩放 {scale})\n"
        "  ─────────────────────────────────────────────\n"
        "  鼠标拖动 / 滚轮 / ← → A D 空格   切换应用页\n"
        "  单击图标                        打开全屏应用\n"
        "  单击 Dock 上按钮                开/关 Dock 浮窗\n"
        "  Esc 关闭浮窗/应用 · F11 全屏 · S 截图 · Q 退出\n"
        "  ─────────────────────────────────────────────\n"
    )


def main():
    parser = argparse.ArgumentParser(description="Zaiyi CarOS 车机桌面一键测试启动器")
    parser.add_argument("--scale", default="auto", help="画布缩放：auto 或数字，默认 auto")
    parser.add_argument("--size", default=None,
                        help="直接指定窗口尺寸（如 1600x900 / 720x1280），优先于 --scale")
    parser.add_argument("--fullscreen", action="store_true", help="全屏启动")
    parser.add_argument("--screenshot", default=None, help="启动后截一张图到指定路径")
    parser.add_argument("--open", choices=["settings", "store", "cc", "media", "kb", "security",
                                          "split", "split2"],
                        default=None,
                        help="启动后自动打开指定界面再截图（核对自适应布局用）")
    parser.add_argument("--play", default=None,
                        help="配合 --open media：把这个真实媒体文件塞进播放器，预览 Dock 胶囊的播放形态")
    parser.add_argument("--skip-setup", action="store_true",
                        help="跳过首次开机设置向导（截图 / 自动核对用）")
    args = parser.parse_args()

    if not MAIN_QML.exists():
        sys.stderr.write(f"[run.py] 找不到入口文件：{MAIN_QML}\n")
        sys.exit(1)

    app = QGuiApplication(sys.argv)
    app.setApplicationName("Zaiyi CarOS Test")

    engine = QQmlApplicationEngine()
    # 原型环境没有 C++ Host：注册一个只提供 securityApply 的桥，安全中心/设置页才能拿到真实数据
    security_host = SecurityHost()
    engine.rootContext().setContextProperty("SecurityHost", security_host)
    # 让 import ZCarPlay / ZCarPlay.Core / ZUI ... 能被解析（无需设环境变量）
    engine.addImportPath(str(QML_DIR))
    engine.addImportPath(str(ZUI_DIR))
    # 原型模式没有持久化：先实例化 Settings 并置 setupDone，
    # 这样 main.qml 里的设置向导从创建起就是隐藏的（截图核对时用）。
    if args.skip_setup:
        engine.loadData(b"import QtQuick\nimport ZCarPlay.Core\n"
                        b"QtObject { Component.onCompleted: Settings.setupDone = true }\n")
    engine.load(QUrl.fromLocalFile(str(MAIN_QML)))

    roots = engine.rootObjects()
    if not roots:
        sys.stderr.write("[run.py] QML 加载失败，请查看上方 QML 报错信息。\n")
        sys.exit(2)
    root = next((r for r in roots if isinstance(r, QWindow)), roots[0])

    # 自适应：按屏幕可用区等比缩放画布（不超过 1:1）并把窗口居中。
    # 窗口内部的 uiScale 由 QML 按真实宽高自己推算（见 main.qml），所以这里只定尺寸。
    scale = resolve_scale(args.scale)
    win_w, win_h = round(DESIGN_W * scale), round(DESIGN_H * scale)
    if args.size:
        try:
            win_w, win_h = (int(v) for v in args.size.lower().split("x"))
        except ValueError:
            sys.stderr.write(f"[run.py] --size 格式应为 宽x高，已忽略：{args.size}\n")
    root.setProperty("width", win_w)
    root.setProperty("height", win_h)
    screen = QGuiApplication.primaryScreen()
    if screen is not None:
        geo = screen.availableGeometry()
        root.setX(geo.x() + max(0, (geo.width() - root.property("width")) // 2))
        root.setY(geo.y() + max(0, (geo.height() - root.property("height")) // 2))

    controller = Controller(root, app, args)
    app.installEventFilter(controller)

    if args.fullscreen:
        controller.set_fullscreen(True)
    if args.open:
        hook = {"settings": "openSettings", "store": "openStore", "cc": "openControls",
                "media": "openMedia", "kb": "openKeyboard",
                "security": "openSecurity",
                "split": "openSplit", "split2": "openSplitPicked"}[args.open]
        if args.play and args.open == "media":
            root.setProperty("previewMediaPath", args.play)
            root.setProperty("previewMediaName", Path(args.play).stem)
            hook = "openMediaPlaying"
        QTimer.singleShot(400, lambda: controller.call(hook))
    if args.screenshot:
        QTimer.singleShot(1600 if args.open else 1000, controller.screenshot)

    print_banner(scale, root)
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
