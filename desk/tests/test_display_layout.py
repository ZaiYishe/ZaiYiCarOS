"""应用显示方向设置模块的单元测试。

覆盖范围：
  · 配置归一化（竖屏只允许顶部/底部，横屏只允许底部/左侧/右侧，舵向左/右）
  · 横竖屏配置互不干扰、随视口方向实时切换
  · 2 种竖屏 × 3 种横屏 × 2 种舵向的全部组合下内容区 / 导航栏几何无越界、无重叠
  · 主页键舵向在横条 / 竖条导航栏下的落点
  · 分屏槽位矩形（竖屏上下、横屏左右）
  · Settings → Host 持久化：同一份 Host 存储在新引擎里能恢复上次配置

测试通过 offscreen 平台加载真实 QML 单例（DisplayLayout / Settings），
用一个只暴露属性与函数的包装对象把计算结果交给 Python 断言。
"""
from __future__ import annotations

import os
from pathlib import Path

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

import pytest  # noqa: E402
from PySide6.QtCore import Property, QObject, QUrl, Slot  # noqa: E402
from PySide6.QtGui import QGuiApplication  # noqa: E402
from PySide6.QtQml import QQmlComponent, QQmlEngine  # noqa: E402
from PySide6.QtQuick import QQuickWindow  # noqa: E402,F401  （确保 QtQuick 场景后端已初始化）

# QML 引擎（含 Theme / Settings 单例）需要一个 GUI 应用实例才能安全初始化
_APP = QGuiApplication.instance() or QGuiApplication([])

DESK_QML_DIR = Path(__file__).resolve().parents[1] / "qml"
REPO_ROOT = DESK_QML_DIR.parents[1]
ZUI_DIR = REPO_ROOT / "zui"

WRAPPER_QML = """
import QtQuick
import ZCarPlay
import ZCarPlay.Core

QtObject {
    // 当前生效状态（随视口 / 配置实时更新）
    property bool portrait: DisplayLayout.portrait
    property string orientation: DisplayLayout.orientation
    property string dockPosition: DisplayLayout.dockPosition
    property bool dockHorizontal: DisplayLayout.dockHorizontal
    property bool dockVertical: DisplayLayout.dockVertical
    property real dockThickness: DisplayLayout.dockThickness
    property real contentX: DisplayLayout.contentX
    property real contentY: DisplayLayout.contentY
    property real contentWidth: DisplayLayout.contentWidth
    property real contentHeight: DisplayLayout.contentHeight
    property bool splitVertical: DisplayLayout.splitVertical
    property string homeSide: DisplayLayout.homeSide
    property bool homeAtStart: DisplayLayout.homeAtStart

    // 持久化配置
    property string dockPortrait: Settings.dockPortrait
    property string dockLandscape: Settings.dockLandscape
    property string steering: Settings.steering

    // 几何令牌（设计基准）
    property int themeDockWidth: Theme.dockWidth
    property int themeDockBarHeight: Theme.dockBarHeight

    function setViewport(w, h) {
        DisplayLayout.viewportWidth = w
        DisplayLayout.viewportHeight = h
    }

    function setDockPortrait(v) { Settings.setDockPortrait(v) }
    function setDockLandscape(v) { Settings.setDockLandscape(v) }
    function setSteering(v) { Settings.setSteering(v) }

    function normalizeDockPortrait(v) { return DisplayLayout.normalizeDockPortrait(v) }
    function normalizeDockLandscape(v) { return DisplayLayout.normalizeDockLandscape(v) }
    function normalizeSteering(v) { return DisplayLayout.normalizeSteering(v) }
    function resolveDockPosition(isPortrait, a, b) {
        return DisplayLayout.resolveDockPosition(isPortrait, a, b)
    }
    function isHorizontalDock(p) { return DisplayLayout.isHorizontalDock(p) }
    function homeSideFor(p, s) { return DisplayLayout.homeSideFor(p, s) }
    function dockRectFor(w, h, p) { return DisplayLayout.dockRectFor(w, h, p) }
    function contentRectFor(w, h, p) { return DisplayLayout.contentRectFor(w, h, p) }
    function splitRectFor(w, h, r, side, vertical) {
        return DisplayLayout.splitRectFor(w, h, r, side, vertical)
    }
}
"""


class FakeHost(QObject):
    """最小可用的 Host：只实现 Settings 持久化需要的读写接口。"""

    def __init__(self):
        super().__init__()
        self.store: dict[str, str] = {}

    @Property(str, constant=True)
    def version(self):
        return "test"

    @Property(str, constant=True)
    def vendor(self):
        return "test"

    @Property(bool, constant=True)
    def developerMode(self):
        return False

    @Slot(str, str, result=str)
    def getString(self, key, default):
        return self.store.get(key, default)

    @Slot(str, str)
    def setString(self, key, value):
        self.store[key] = value

    # Platform 在少数路径上会探测这些接口；缺失时 QML 侧已 try/catch
    @Slot(str, result=bool)
    def fileExists(self, path):
        return False


def _make_ui(host: FakeHost | None):
    engine = QQmlEngine()
    engine.addImportPath(str(DESK_QML_DIR))
    engine.addImportPath(str(ZUI_DIR))
    if host is not None:
        engine.rootContext().setContextProperty("Host", host)
    component = QQmlComponent(engine)
    component.setData(WRAPPER_QML.encode("utf-8"), QUrl("qrc:/display_layout_test.qml"))
    obj = component.create()
    assert obj is not None, "\n".join(e.toString() for e in component.errors())
    # component 必须一起持有：它被回收时会把 create() 出来的根对象一并删掉
    return engine, component, obj


@pytest.fixture()
def ui():
    engine, component, obj = _make_ui(FakeHost())
    yield obj
    obj.deleteLater()
    component.deleteLater()
    engine.deleteLater()


def _rect(ui, fn: str, *args) -> dict:
    value = getattr(ui, fn)(*args)
    # QML 返回的 JS 对象在 PySide 里是 QJSValue，需要转成 Python 容器
    if hasattr(value, "toVariant"):
        value = value.toVariant()
    return value


def _assert_inside(rect: dict, w: float, h: float):
    assert rect["x"] >= 0
    assert rect["y"] >= 0
    assert rect["width"] > 0
    assert rect["height"] > 0
    assert rect["x"] + rect["width"] <= w
    assert rect["y"] + rect["height"] <= h


def _overlap(a: dict, b: dict) -> float:
    dx = min(a["x"] + a["width"], b["x"] + b["width"]) - max(a["x"], b["x"])
    dy = min(a["y"] + a["height"], b["y"] + b["height"]) - max(a["y"], b["y"])
    return max(0, dx) * max(0, dy)


# ── 归一化 ────────────────────────────────────────────────
@pytest.mark.parametrize("value,expected", [
    ("top", "top"),
    ("bottom", "bottom"),
    ("left", "bottom"),
    ("right", "bottom"),
    ("", "bottom"),
])
def test_normalize_dock_portrait(ui, value, expected):
    assert ui.normalizeDockPortrait(value) == expected


@pytest.mark.parametrize("value,expected", [
    ("left", "left"),
    ("right", "right"),
    ("bottom", "bottom"),
    ("top", "left"),
    ("", "left"),
])
def test_normalize_dock_landscape(ui, value, expected):
    assert ui.normalizeDockLandscape(value) == expected


@pytest.mark.parametrize("value,expected", [
    ("left", "left"),
    ("right", "right"),
    ("", "left"),
    ("up", "left"),
])
def test_normalize_steering(ui, value, expected):
    assert ui.normalizeSteering(value) == expected


def test_portrait_ignores_landscape_config(ui):
    for side in ("left", "right", "bottom"):
        assert ui.resolveDockPosition(True, "bottom", side) == "bottom"
        assert ui.resolveDockPosition(True, "top", side) == "top"
    # 竖屏传入非法值也只回落到底部
    assert ui.resolveDockPosition(True, "left", "left") == "bottom"


def test_landscape_ignores_portrait_config(ui):
    for side in ("top", "bottom"):
        assert ui.resolveDockPosition(False, side, "left") == "left"
        assert ui.resolveDockPosition(False, side, "right") == "right"
    # 横屏不提供顶部，非法值回落左侧
    assert ui.resolveDockPosition(False, "top", "top") == "left"


# ── 设置项（Setter）归一化与独立性 ─────────────────────────
def test_settings_setters_normalize_invalid_values(ui):
    ui.setDockPortrait("left")
    assert ui.property("dockPortrait") == "bottom"
    ui.setDockPortrait("top")
    assert ui.property("dockPortrait") == "top"

    ui.setDockLandscape("top")
    assert ui.property("dockLandscape") == "left"
    ui.setDockLandscape("right")
    assert ui.property("dockLandscape") == "right"
    ui.setDockLandscape("bottom")
    assert ui.property("dockLandscape") == "bottom"

    ui.setSteering("right")
    assert ui.property("steering") == "right"
    ui.setSteering("up")
    assert ui.property("steering") == "left"


def test_portrait_and_landscape_configs_are_independent(ui):
    ui.setDockPortrait("top")
    ui.setDockLandscape("right")
    assert ui.property("dockPortrait") == "top"
    assert ui.property("dockLandscape") == "right"

    ui.setDockLandscape("bottom")
    assert ui.property("dockPortrait") == "top"
    ui.setDockPortrait("bottom")
    assert ui.property("dockLandscape") == "bottom"


def test_config_switches_with_viewport_orientation(ui):
    ui.setDockPortrait("top")
    ui.setDockLandscape("right")

    ui.setViewport(1194, 834)
    assert ui.property("orientation") == "landscape"
    assert ui.property("dockPosition") == "right"

    ui.setViewport(834, 1194)
    assert ui.property("orientation") == "portrait"
    assert ui.property("dockPosition") == "top"

    # 切回横屏仍恢复横屏自己的配置，不需要重新设置
    ui.setViewport(1194, 834)
    assert ui.property("dockPosition") == "right"


# ── 主页键舵向 ────────────────────────────────────────────
@pytest.mark.parametrize("position", ["top", "bottom", "left", "right"])
@pytest.mark.parametrize("steering", ["left", "right"])
def test_home_side_matches_steering(ui, position, steering):
    # 把视口切到该位置所属的方向，再断言实时属性
    if position in ("left", "right"):
        ui.setViewport(1194, 834)
        ui.setDockLandscape(position)
    else:
        ui.setViewport(834, 1194)
        ui.setDockPortrait(position)
    ui.setSteering(steering)

    assert ui.property("dockPosition") == position

    if position in ("top", "bottom"):
        expected = "left" if steering == "left" else "right"
    else:
        expected = "bottom" if steering == "left" else "top"

    assert ui.homeSideFor(position, steering) == expected
    assert ui.property("homeSide") == expected
    assert ui.property("homeAtStart") == (expected in ("left", "top"))


def test_home_side_follows_steering_in_both_orientations(ui):
    ui.setSteering("right")
    ui.setDockPortrait("bottom")
    ui.setViewport(834, 1194)
    assert ui.property("homeSide") == "right"

    ui.setDockLandscape("left")
    ui.setViewport(1194, 834)
    assert ui.property("homeSide") == "top"

    ui.setSteering("left")
    assert ui.property("homeSide") == "bottom"

    ui.setViewport(834, 1194)
    assert ui.property("homeSide") == "left"


# ── 全组合几何：无越界 / 无重叠 / 与纯函数一致 ─────────────
VIEWPORTS = [(1194, 834), (1280, 720), (834, 1194), (720, 1280)]
PORTRAIT_SIDES = ["top", "bottom"]
LANDSCAPE_SIDES = ["bottom", "left", "right"]
STEERINGS = ["left", "right"]


@pytest.mark.parametrize("viewport", VIEWPORTS)
@pytest.mark.parametrize("landscape_side", LANDSCAPE_SIDES)
@pytest.mark.parametrize("portrait_side", PORTRAIT_SIDES)
@pytest.mark.parametrize("steering", STEERINGS)
def test_layout_geometry_all_combinations(ui, viewport, landscape_side,
                                          portrait_side, steering):
    w, h = viewport
    ui.setViewport(w, h)
    ui.setDockPortrait(portrait_side)
    ui.setDockLandscape(landscape_side)
    ui.setSteering(steering)

    is_portrait = h > w
    expected_position = portrait_side if is_portrait else landscape_side
    assert ui.property("portrait") == is_portrait
    assert ui.property("splitVertical") == is_portrait
    assert ui.property("dockPosition") == expected_position

    dock_w = ui.property("themeDockWidth")
    bar_h = ui.property("themeDockBarHeight")
    horizontal = expected_position in ("top", "bottom")
    assert ui.property("dockHorizontal") == horizontal
    assert ui.property("dockVertical") == (not horizontal)
    assert ui.property("dockThickness") == (bar_h if horizontal else dock_w)

    dock = _rect(ui, "dockRectFor", w, h, expected_position)
    content = _rect(ui, "contentRectFor", w, h, expected_position)
    _assert_inside(dock, w, h)
    _assert_inside(content, w, h)
    # 导航栏与内容区只允许共边，不允许真正重叠
    assert _overlap(dock, content) == 0

    # 实时属性与纯函数结果保持一致
    assert ui.property("contentX") == content["x"]
    assert ui.property("contentY") == content["y"]
    assert ui.property("contentWidth") == content["width"]
    assert ui.property("contentHeight") == content["height"]

    # 内容区必须是可用的正面积区域
    assert content["width"] > 0
    assert content["height"] > 0


@pytest.mark.parametrize("viewport", VIEWPORTS)
def test_setting_change_takes_effect_without_reload(ui, viewport):
    w, h = viewport
    ui.setViewport(w, h)
    ui.setDockLandscape("left")
    ui.setDockPortrait("bottom")

    before_x = ui.property("contentX")
    before_w = ui.property("contentWidth")
    before_h = ui.property("contentHeight")

    if h > w:
        ui.setDockPortrait("top")
        assert ui.property("dockPosition") == "top"
        assert ui.property("contentY") == ui.property("themeDockBarHeight")
        assert ui.property("contentHeight") == h - ui.property("themeDockBarHeight")
    else:
        ui.setDockLandscape("right")
        assert ui.property("dockPosition") == "right"
        assert ui.property("contentX") == 0
        assert ui.property("contentWidth") == w - ui.property("themeDockWidth")

    # 原方向另一套配置保持不动
    assert ui.property("contentWidth") > 0
    assert ui.property("contentHeight") > 0
    if h > w:
        assert ui.property("contentWidth") == before_w
    else:
        # 从左栏换到右栏：宽度不变（都是 宽-导航栏厚度），但内容区整体左右平移
        assert before_x != ui.property("contentX")
        assert before_h == ui.property("contentHeight")


# ── 分屏槽位 ──────────────────────────────────────────────
@pytest.mark.parametrize("ratio", [0.0, 0.2, 0.5, 0.8, 1.0])
def test_split_rect_landscape_left_right(ui, ratio):
    w, h = 1000, 600
    a = _rect(ui, "splitRectFor", w, h, ratio, "left", False)
    b = _rect(ui, "splitRectFor", w, h, ratio, "right", False)

    assert a["y"] == 0 and a["height"] == h
    assert b["y"] == 0 and b["height"] == h
    assert a["x"] == 0
    assert b["x"] == a["width"]
    assert a["width"] + b["width"] == w
    assert abs(a["width"] - round(w * ratio)) <= 1


@pytest.mark.parametrize("ratio", [0.0, 0.2, 0.5, 0.8, 1.0])
def test_split_rect_portrait_top_bottom(ui, ratio):
    w, h = 600, 1000
    a = _rect(ui, "splitRectFor", w, h, ratio, "left", True)
    b = _rect(ui, "splitRectFor", w, h, ratio, "right", True)

    assert a["x"] == 0 and a["width"] == w
    assert b["x"] == 0 and b["width"] == w
    assert a["y"] == 0
    assert b["y"] == a["height"]
    assert a["height"] + b["height"] == h
    assert abs(a["height"] - round(h * ratio)) <= 1


@pytest.mark.parametrize("bad_ratio", [-1.0, 2.0])
def test_split_rect_clamps_ratio(ui, bad_ratio):
    a = _rect(ui, "splitRectFor", 1000, 600, bad_ratio, "left", False)
    b = _rect(ui, "splitRectFor", 1000, 600, bad_ratio, "right", False)
    assert a["width"] + b["width"] == 1000
    assert max(a["width"], b["width"]) == 1000


# ── 持久化：写入 Host，新引擎恢复 ──────────────────────────
def test_settings_persist_across_engines():
    host = FakeHost()
    engine1, comp1, ui1 = _make_ui(host)

    ui1.setDockPortrait("top")
    ui1.setDockLandscape("right")
    ui1.setSteering("right")

    assert host.store["dockPortrait"] == "top"
    assert host.store["dockLandscape"] == "right"
    assert host.store["steering"] == "right"

    # 模拟重启：全新引擎 + 同一份宿主存储
    engine2, comp2, ui2 = _make_ui(host)
    assert ui2.property("dockPortrait") == "top"
    assert ui2.property("dockLandscape") == "right"
    assert ui2.property("steering") == "right"

    ui2.setViewport(834, 1194)
    assert ui2.property("dockPosition") == "top"
    assert ui2.property("homeSide") == "right"

    ui1.deleteLater()
    comp1.deleteLater()
    engine1.deleteLater()
    ui2.deleteLater()
    comp2.deleteLater()
    engine2.deleteLater()


def test_settings_normalizes_stale_persisted_values():
    host = FakeHost()
    # 历史配置里可能残留当前方向不允许的位置
    host.store.update({
        "dockPortrait": "left",
        "dockLandscape": "top",
        "steering": "sideways",
    })
    engine, component, ui = _make_ui(host)
    assert ui.property("dockPortrait") == "bottom"
    assert ui.property("dockLandscape") == "left"
    assert ui.property("steering") == "left"

    ui.deleteLater()
    component.deleteLater()
    engine.deleteLater()
