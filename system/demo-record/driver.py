#!/usr/bin/env python3
"""Zaiyi CarOS 全功能演示驱动 —— 通过 agent socket 操控真实合成器，边演示边截图。

环境变量:
  ZC_AGENT_BIN   zc-desktop 可执行文件（--agent CLI）
  ZC_GRAB        截图区域 "x,y,w,h"（合成器窗口在 Xvfb 里的位置）
  ZC_SHOTS       截图输出目录
  ZC_LOG         日志文件
"""
import json
import os
import subprocess
import sys
import time

BIN = os.environ.get("ZC_AGENT_BIN", "zc-desktop")
GRAB = [float(v) for v in os.environ.get("ZC_GRAB", "0,0,1194,834").split(",")]
SHOTS = os.environ.get("ZC_SHOTS", "/tmp/zcdemo-shots")
LOG_PATH = os.environ.get("ZC_LOG", "/tmp/zcdemo-driver.log")
os.makedirs(SHOTS, exist_ok=True)

T0 = time.time()
_shot_n = 0
_captions = []


def log(msg):
    line = "[%7.2f] %s" % (time.time() - T0, msg)
    print(line, flush=True)
    with open(LOG_PATH, "a", encoding="utf-8") as f:
        f.write(line + "\n")


def shot(caption):
    """抓一帧当前画面 → PNG，并记录清单。"""
    global _shot_n
    _shot_n += 1
    name = "%02d-%s.png" % (_shot_n, caption)
    path = os.path.join(SHOTS, name)
    x, y, w, h = int(GRAB[0]), int(GRAB[1]), int(GRAB[2]), int(GRAB[3])
    subprocess.run(
        ["ffmpeg", "-y", "-loglevel", "error",
         "-f", "x11grab", "-video_size", "%dx%d" % (w, h),
         "-i", os.environ.get("ZC_DISPLAY", ":99") + "+%d,%d" % (x, y),
         "-frames:v", "1", path],
        check=False, capture_output=True, timeout=30)
    ok = os.path.exists(path) and os.path.getsize(path) > 1000
    _captions.append((name, time.time() - T0, caption))
    log("SHOT %s %s" % (name, "ok" if ok else "FAILED"))
    return ok


# ───────────────────────── agent 基础操作 ─────────────────────────

def agent(cmd, params=None, timeout=25):
    args = [BIN, "--agent", cmd]
    if params is not None:
        args.append(json.dumps(params, ensure_ascii=False))
    try:
        r = subprocess.run(args, capture_output=True, text=True,
                           timeout=timeout, env=os.environ)
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "timeout"}
    out = (r.stdout or "").strip()
    if not out:
        return {"ok": False, "error": (r.stderr or "empty")[:200]}
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        return {"ok": False, "raw": out[:200]}


def elements():
    r = agent("elements")
    if not r.get("ok"):
        return []
    res = r.get("result", {})
    if isinstance(res, dict):
        return res.get("elements", [])
    if isinstance(res, list):
        return res
    return []


def walk(els, pred, out):
    for e in els:
        try:
            if pred(e):
                out.append(e)
        except Exception:
            pass
        walk(e.get("children") or [], pred, out)


def find(els, pred, many=False):
    out = []
    walk(els, pred, out)
    if many:
        return out
    return out[0] if out else None


def visible(e):
    return e.get("visible") and e.get("width", 0) > 2 and e.get("height", 0) > 2


def by_obj(name):
    return lambda e: e.get("objectName") == name


def by_obj_prefix(p):
    return lambda e: str(e.get("objectName", "")).startswith(p)


def by_text(*words):
    wl = [w.lower() for w in words]
    return lambda e: visible(e) and any(
        w in str(e.get("text", "")).lower() or w == str(e.get("name", "")).lower()
        for w in wl)


def by_text_exact(*words):
    wl = [w.strip().lower() for w in words]
    return lambda e: visible(e) and str(e.get("text", "")).strip().lower() in wl


def by_type(*types):
    tl = [t.lower() for t in types]
    return lambda e: visible(e) and any(t in str(e.get("type", "")).lower() for t in tl)


def do(target, action="click", **kw):
    p = {"action": action, "target": target}
    p.update(kw)
    r = agent("perform", p)
    if not r.get("ok"):
        log("PERFORM FAIL %s %s -> %s" % (action, target, json.dumps(r, ensure_ascii=False)[:120]))
    return r.get("ok", False)


def click_pred(pred, desc="", els=None, retries=2, wait=0.4):
    """按谓词查找元素并点击，返回元素或 None。"""
    for attempt in range(retries + 1):
        els = elements() if els is None else els
        e = find(els, pred)
        if e:
            if do(e["id"]):
                log("CLICK ok %s" % desc)
                return e
        if els is not None:
            break
        time.sleep(wait)
    log("CLICK MISS %s" % desc)
    return None


def click_obj(name, desc=None, **kw):
    return click_pred(by_obj(name), desc or name, **kw)


def wait_pred(pred, timeout=10, interval=0.5, desc=""):
    deadline = time.time() + timeout
    while time.time() < deadline:
        e = find(elements(), pred)
        if e:
            return e
        time.sleep(interval)
    log("WAIT MISS %s (%.0fs)" % (desc, timeout))
    return None


def invoke(intent, params=None):
    """执行 Intent，返回完整响应。注意嵌套结构:
    r.result = Intents.invoke 的返回 {ok, intent, result: <业务结果>}"""
    r = agent("perform", {"action": "invoke", "intent": intent, "params": params or {}})
    log("INVOKE %s %s" % (intent, "ok" if r.get("ok") else "FAIL"))
    return r


def invoke_ok(intent, params=None):
    return invoke(intent, params).get("ok", False)


def dig(d, key):
    """在 r / r.result / r.result.result 里找 key（invoke 结果嵌在第二层 result）。"""
    for box in (d, d.get("result"), (d.get("result") or {}).get("result")):
        if isinstance(box, dict) and box.get(key) is not None:
            return box[key]
    return None


def qml_file_of(e):
    f = e.get("file", "")
    return os.path.basename(f).split("?")[0] if f else ""


def near(ref, cands, dy=60):
    """在候选里找与 ref 同一水平带的元素。"""
    ry = ref.get("globalY", ref.get("y", 0)) + ref.get("height", 0) / 2
    best, bd = None, 1e9
    for c in cands:
        cy = c.get("globalY", c.get("y", 0)) + c.get("height", 0) / 2
        d = abs(cy - ry)
        if d < dy and d < bd:
            best, bd = c, d
    return best


# ───────────────────────── 组合操作 ─────────────────────────

def list_apps():
    """已安装应用注册表（system.listApps）。"""
    r = invoke("system.listApps")
    apps = dig(r, "apps")
    return apps if isinstance(apps, list) else None


def wait_apps(n, timeout=30, desc=""):
    """轮询注册表直到已安装应用数 >= n（安装是异步的，必须等）。"""
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        apps = list_apps()
        if apps is not None:
            last = len(apps)
            if last >= n:
                log("apps registry now %d (>= %d)" % (last, n))
                return True
        time.sleep(1.0)
    log("WAIT MISS apps>=%d %s (last=%s)" % (n, desc, last))
    return False


def open_tile(tile_id, marker_pred, desc, timeout=8):
    """点主屏磁贴并等到目标应用的标志元素出现（没等到就重试一次）。"""
    for attempt in (1, 2):
        if click_obj("appTile:" + tile_id, "open " + desc):
            if wait_pred(marker_pred, timeout, 0.5, desc + " marker"):
                return True
        log("retry open %s (attempt %d)" % (desc, attempt))
        time.sleep(0.8)
    return False


KB_TEXTS = ("空格", "回车")


def kb_visible():
    """屏幕键盘是否开着（空格/回车键文本是键盘独有）。"""
    return find(elements(), lambda e: visible(e)
                and str(e.get("text", "")) in KB_TEXTS) is not None


def ensure_kb_closed():
    """关闭可能遮挡界面的屏幕键盘（Dock 上第二个按钮 = 键盘开关）。"""
    if not kb_visible():
        return True
    for _ in range(2):
        btns = [e for e in elements()
                if visible(e) and "button" in str(e.get("type", "")).lower()
                and e.get("globalX", 9999) < 92
                and 600 < e.get("globalY", 0) < 720]
        if btns and do(btns[0]["id"]):
            time.sleep(0.6)
        deadline = time.time() + 4
        while time.time() < deadline:
            if not kb_visible():
                log("keyboard closed")
                return True
            time.sleep(0.4)
    log("KEYBOARD STILL OPEN")
    return False


def media_transport():
    """媒体播放器的播控按钮（IconButton 无 objectName，按几何行定位）。
    播控行从左到右: previous / play|pause / next / close。"""
    cands = find(elements(), by_type("iconbutton"), many=True)
    bands = {}
    for e in cands:
        cy = e.get("globalY", e.get("y", 0))
        key = next((k for k in bands if abs(k - cy) < 50), None)
        if key is None:
            key = cy
            bands[key] = []
        bands[key].append(e)
    best = max(bands.values(), key=len) if bands else []
    best.sort(key=lambda e: e.get("globalX", e.get("x", 0)))
    log("transport buttons: %d (y=%s)" % (
        len(best), best[0].get("globalY", 0) if best else "-"))
    return best


# ───────────────────────── 章节 ─────────────────────────

def ch_setup():
    """首启 4 步设置向导 + 自动弹出的使用提示。"""
    log("chapter: setup wizard")
    shot("setup-welcome")
    e = find(elements(), by_obj_prefix("setup:language"))
    if e:
        lang_opt = find(e.get("children") or [], by_text("中文"))
        if lang_opt and do(lang_opt["id"]):
            time.sleep(0.5)
            shot("setup-language")
    click_obj("setup:next", "wizard next1")
    time.sleep(0.8)
    shot("setup-network")
    click_obj("setup:android", "android autostart on")
    time.sleep(0.5)
    shot("setup-android")
    click_obj("setup:next", "wizard next2")
    time.sleep(0.8)
    shot("setup-look")
    click_obj("setup:wallpaper:dusk", "wallpaper dusk")
    click_obj("setup:accent:1", "accent 2")
    time.sleep(0.5)
    shot("setup-look-changed")
    click_obj("setup:next", "wizard next3")
    time.sleep(0.8)
    shot("setup-summary")
    click_obj("setup:next", "wizard start")
    # 完成后 2.5s 自动弹出「提示」App
    if wait_pred(lambda e: qml_file_of(e) == "TipsApp.qml", 8, 0.5, "tips auto open"):
        time.sleep(1.2)
        shot("tips-auto-open")
        click_pred(by_text("主屏与 Dock", "主屏"), "tips tab 2")
        time.sleep(0.8)
        shot("tips-page2")
        invoke_ok("system.closeApp")
    time.sleep(1.0)


def ch_home():
    log("chapter: home")
    time.sleep(0.6)
    shot("home")
    tiles = find(elements(), by_obj_prefix("appTile:"), many=True)
    log("home tiles: %d" % len(tiles))


def ch_media():
    log("chapter: media app")
    if not open_tile("media", by_text("Aurora Drive"), "media"):
        log("media app never opened")
        return
    shot("media-list")
    # U 盘扫描出的曲目行显示元数据标题（fixtures 里写入的 title）
    row = click_pred(by_text("Aurora Drive"), "play first track")
    if row:
        time.sleep(1.5)
        shot("media-playing")
        btns = media_transport()
        if len(btns) >= 3:
            # [prev, play/pause, next, close?] → 点第 2 个暂停、第 3 个下一首
            if do(btns[1]["id"]):
                log("CLICK ok pause")
            time.sleep(0.8)
            shot("media-paused")
            if do(btns[2]["id"]):
                log("CLICK ok next track")
            time.sleep(1.2)
            shot("media-next")
        else:
            log("transport row not found, skip pause/next")
        invoke_ok("system.goHome")
    time.sleep(0.8)
    shot("dock-capsule-playing")


def ch_files_keyboard():
    log("chapter: files + keyboard")
    if not open_tile("files", by_obj_prefix("filesPlace:"), "files"):
        log("files app never opened")
        return
    shot("files-home")
    click_pred(by_obj_prefix("filesPlace:storage"), "storage place")
    time.sleep(0.8)
    shot("files-storage")
    click_pred(by_obj_prefix("filesPlace:downloads"), "downloads place")
    time.sleep(0.6)
    click_pred(lambda e: visible(e) and str(e.get("type", "")).lower().find("textinput") >= 0
               and e.get("width", 0) < 420, "search input")
    if wait_pred(lambda e: visible(e) and str(e.get("text", "")) in KB_TEXTS,
                 6, 0.5, "keyboard up"):
        time.sleep(1.0)
        shot("keyboard-up")
    els = elements()
    keys = find(els, lambda e: visible(e) and len(str(e.get("text", ""))) == 1
                and e.get("globalY", e.get("y", 0)) > 480, many=True)
    keys.sort(key=lambda e: (e.get("globalY", e.get("y", 0)), e.get("globalX", e.get("x", 0))))
    typed = 0
    for ch in "demo":
        k = next((k for k in keys if str(k.get("text", "")).lower() == ch), None)
        if k and do(k["id"]):
            typed += 1
            time.sleep(0.35)
    log("typed %d keys" % typed)
    time.sleep(1.2)
    shot("keyboard-typed-results")
    # 收起键盘，避免遮挡后续章节（搜索词在下次切换位置时自动清空）
    ensure_kb_closed()
    invoke_ok("system.goHome")
    time.sleep(0.6)


def ch_files_picker():
    log("chapter: files picker (wallpaper)")
    ensure_kb_closed()
    if not invoke_ok("system.openApp", {"id": "settings"}):
        return
    if not wait_pred(by_obj("settingsWallpaperPick"), 8, 0.5, "settings open"):
        return
    time.sleep(0.6)
    shot("settings-appearance-2")
    click_obj("settingsWallpaperPick", "wallpaper pick")
    if not wait_pred(by_obj("filesPickConfirm"), 10, 0.5, "picker mode"):
        shot("picker-open-failed")
        return
    time.sleep(0.8)
    shot("picker-mode")
    # 切到 storage 位置（同时会清掉键盘章节遗留的搜索词），再选壁纸
    click_pred(by_obj_prefix("filesPlace:storage"), "picker storage place")
    row = wait_pred(lambda e: visible(e)
                    and str(e.get("objectName", "")).startswith("filesRow:")
                    and "wall-dusk" in str(e.get("objectName", "")),
                    8, 0.5, "wall-dusk row")
    if row:
        do(row["id"])
        time.sleep(0.6)
        shot("picker-selected")
        click_obj("filesPickConfirm", "confirm pick")
        time.sleep(1.5)
        shot("wallpaper-changed")
    invoke_ok("system.goHome")
    time.sleep(0.6)


def ch_store():
    log("chapter: store install")
    ensure_kb_closed()
    if not invoke_ok("system.openApp", {"id": "settings"}):
        return
    wait_pred(by_obj("settingsWallpaperPick"), 8, 0.5, "settings open")
    # 商城入口在设置页「应用」标签里（设置页默认停在外观标签）
    click_pred(by_text_exact("应用"), "apps tab", retries=3)
    time.sleep(0.6)
    click_pred(by_text("商城"), "open store from settings")
    if not wait_pred(lambda e: qml_file_of(e) == "StoreApp.qml", 10, 0.5, "store open"):
        shot("store-open-failed")
        invoke_ok("system.goHome")
        return
    time.sleep(1.0)
    shot("store-list")
    # ① 商城 UI 点「安装」装第一个（按钮文本精确匹配，避免点到背后的设置行）
    btn = find(elements(), by_text_exact("安装"))
    usb = "/tmp/zcdemo-usb/Carplay_App/应用包"
    done = 0
    if btn and do(btn["id"]):
        log("install clicked via UI")
        time.sleep(1.0)
        shot("store-installing")
        if wait_apps(1, 60, "UI install"):
            done += 1
        shot("store-installed-one")
    # ② 其余的走 installPackage intent（异步，逐个等注册表增长）
    try:
        pkgs = sorted(f for f in os.listdir(usb) if f.endswith(".zip"))
    except OSError:
        pkgs = []
    for p in pkgs[done:]:
        r = invoke("system.installPackage", {"path": os.path.join(usb, p)})
        if wait_apps(done + 1, 40, "install %s" % p):
            done += 1
        else:
            log("INSTALL UNCONFIRMED %s -> %s" % (p, json.dumps(r, ensure_ascii=False)[:160]))
    log("installed total: %d" % done)
    time.sleep(1.0)
    shot("store-installed-all")
    invoke_ok("system.goHome")
    time.sleep(0.8)


def ch_pagination_and_zui():
    log("chapter: home pagination + zui app")
    ensure_kb_closed()
    time.sleep(0.8)
    shot("home-page1")
    tiles = find(elements(), lambda e: visible(e)
                 and str(e.get("objectName", "")).startswith("appTile:"), many=True)
    log("tiles now %d" % len(tiles))
    # 翻页演示（intent 返回当前页码）
    invoke_ok("system.nextPage")
    time.sleep(0.9)
    shot("home-page2")
    # 时钟应用在第 1 页（安装顺序第 4），翻回第 1 页找它
    clock = find(elements(), lambda e: visible(e)
                 and "appTile:dev.zcarplay.clock" in str(e.get("objectName", "")))
    if not clock:
        invoke_ok("system.prevPage")
        time.sleep(0.9)
        clock = find(elements(), lambda e: visible(e)
                     and "appTile:dev.zcarplay.clock" in str(e.get("objectName", "")))
    if clock and do(clock["id"]):
        if wait_pred(lambda e: str(e.get("objectName", "")) == "zuiapp:dev.zcarplay.clock",
                     10, 0.5, "zui clock app"):
            time.sleep(1.0)
            shot("zui-app-running")
        else:
            shot("zui-app-open-failed")
        invoke_ok("system.goHome")
    time.sleep(0.6)


def ch_openwith():
    log("chapter: open-with txt")
    ensure_kb_closed()
    if not open_tile("files", by_obj_prefix("filesPlace:"), "files"):
        return
    click_pred(by_obj_prefix("filesPlace:downloads"), "downloads place")
    time.sleep(0.6)
    row = wait_pred(lambda e: visible(e)
                    and str(e.get("objectName", "")).startswith("filesRow:")
                    and "demo-readme" in str(e.get("objectName", "")),
                    6, 0.5, "demo-readme row")
    if row and do(row["id"]):
        time.sleep(0.8)
        shot("openwith-list")
        if click_pred(by_obj_prefix("filesApp:"), "choose app", retries=3):
            time.sleep(1.2)
            shot("opened-with-zui")
    invoke_ok("system.goHome")
    time.sleep(0.6)


def ch_settings():
    log("chapter: settings app")
    ensure_kb_closed()
    if not open_tile("settings", by_obj("settingsWallpaperPick"), "settings"):
        return
    shot("settings-appearance")
    click_pred(by_text_exact("浅色"), "light mode")
    time.sleep(0.9)
    shot("settings-light")
    click_pred(by_text_exact("深色"), "dark mode back")
    time.sleep(0.6)
    click_obj("settingsAccentBar", "accent bar pick")
    time.sleep(0.8)
    shot("settings-accent")
    # 语言切英文
    click_pred(by_text_exact("English"), "switch to English")
    time.sleep(1.0)
    shot("settings-english")
    click_pred(by_text_exact("中文"), "back to Chinese")
    time.sleep(0.8)
    # 系统页
    click_pred(by_text_exact("系统"), "system tab")
    time.sleep(0.8)
    shot("settings-system")
    click_obj("settingsVoiceWake", "voice wake toggle")
    time.sleep(0.6)
    # 应用页 + 卸载
    click_pred(by_text_exact("应用"), "apps tab", retries=3)
    time.sleep(0.8)
    shot("settings-apps")
    row = find(elements(), by_text("天气"))
    if row:
        uns = find(elements(), lambda e: visible(e)
                   and str(e.get("text", "")).strip() == "卸载", many=True)
        un = near(row, uns)
        if un and do(un["id"]):
            time.sleep(0.8)
            shot("uninstall-confirm")
            # 确认弹窗居中（globalX 在画布中部），列表行按钮在右缘
            conf = find(elements(), lambda e: visible(e)
                        and str(e.get("text", "")).strip() == "卸载"
                        and 250 < e.get("globalX", 0) < 900)
            if conf and do(conf["id"]):
                wait_apps(5, 20, "uninstall weather")
                time.sleep(1.0)
            shot("uninstalled-toast")
    # 关于
    click_pred(by_text_exact("关于"), "about tab")
    time.sleep(0.8)
    shot("settings-about")
    invoke_ok("system.goHome")
    time.sleep(0.6)


def dock_buttons():
    """Dock 上没有 objectName 的按钮，按类型+几何定位：从上往下。"""
    els = elements()
    btns = find(els, lambda e: visible(e) and str(e.get("type", "")).lower().find("button") >= 0
                and e.get("globalX", 9999) < 92, many=True)
    btns.sort(key=lambda e: e.get("globalY", 0))
    log("dock buttons: " + ", ".join(
        "%s@%d" % (e.get("type"), e.get("globalY", 0)) for e in btns))
    return btns


def ch_control_center():
    log("chapter: control center")
    ensure_kb_closed()
    btns = dock_buttons()
    if not btns:
        log("no dock buttons found")
        return
    if not do(btns[0]["id"]):
        return
    time.sleep(1.0)
    shot("control-center")
    click_pred(by_text_exact("浅色"), "cc light")
    time.sleep(0.8)
    shot("cc-light")
    click_pred(by_text_exact("深色"), "cc dark back")
    time.sleep(0.6)
    wd = find(elements(), by_obj_prefix("wd_start"))
    if wd and do(wd["id"]):
        log("waydroid start requested")
        time.sleep(2.0)
        shot("cc-waydroid-start")
    click_pred(by_text("关闭", "close"), "close cc", retries=3)
    time.sleep(0.6)
    shot("cc-closed")


def ch_wake():
    log("chapter: wake hint")
    invoke_ok("system.testWake")
    time.sleep(0.7)
    shot("wake-hint")
    time.sleep(2.4)


def ch_android():
    log("chapter: android app")
    tile = find(elements(), by_obj_prefix("appTile:apk:"))
    if not tile:
        log("no android tile (waydroid unusable?)")
        return
    do(tile["id"])
    time.sleep(2.5)
    shot("android-launching")
    surf = wait_pred(lambda e: visible(e) and "shellsurfaceitem" in str(e.get("type", "")).lower()
                     and e.get("width", 0) > 400, 60, 1.0, "android surface")
    if surf:
        time.sleep(2.0)
        shot("android-running")
        time.sleep(2.0)
    else:
        shot("android-launch-failed")
    invoke_ok("system.goHome")
    time.sleep(1.0)


def ch_media_via_files():
    log("chapter: media via files open")
    ensure_kb_closed()
    if not open_tile("files", by_obj_prefix("filesPlace:"), "files"):
        return
    click_pred(by_obj_prefix("filesPlace:storage"), "storage")
    row = wait_pred(lambda e: visible(e)
                    and str(e.get("objectName", "")).startswith("filesRow:")
                    and "demo-song" in str(e.get("objectName", "")),
                    6, 0.5, "demo-song row")
    if row and do(row["id"]):
        time.sleep(1.5)
        shot("media-opened-from-files")
    invoke_ok("system.goHome")
    time.sleep(0.6)


def main():
    log("driver start")
    deadline = time.time() + 90
    ok = False
    while time.time() < deadline:
        r = agent("describe")
        if r.get("ok"):
            ok = True
            break
        time.sleep(1.0)
    if not ok:
        log("agent not ready, abort")
        sys.exit(2)
    log("agent ready")

    chapters = [
        ("setup", ch_setup),
        ("home", ch_home),
        ("media", ch_media),
        ("files+keyboard", ch_files_keyboard),
        ("picker", ch_files_picker),
        ("store", ch_store),
        ("pagination+zui", ch_pagination_and_zui),
        ("openwith", ch_openwith),
        ("settings", ch_settings),
        ("control-center", ch_control_center),
        ("wake", ch_wake),
        ("android", ch_android),
        ("media-via-files", ch_media_via_files),
    ]
    for name, fn in chapters:
        try:
            fn()
        except Exception as e:
            log("CHAPTER FAIL %s: %r" % (name, e))

    time.sleep(0.8)
    shot("final-home")
    # 写截图清单
    md = os.path.join(SHOTS, "..", "shots.md")
    with open(md, "w", encoding="utf-8") as f:
        f.write("# 演示截图清单\n\n| # | 文件 | 时间 | 说明 |\n|---|------|------|------|\n")
        for name, t, cap in _captions:
            f.write("| %s | shots/%s | %02d:%02d | %s |\n"
                    % (name.split("-")[0], name, int(t) // 60, int(t) % 60, cap))
    log("driver done, %d shots" % len(_captions))


if __name__ == "__main__":
    main()
