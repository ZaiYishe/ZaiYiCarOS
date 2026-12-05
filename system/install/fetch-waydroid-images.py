#!/usr/bin/env python3
"""构建期预置 Waydroid 系统镜像（只下载一次，之后首次开机完全离线）。

Waydroid 官方支持「预置镜像」：只要下面两个文件存在，`waydroid init` 就会
直接使用它们，不再访问 OTA 频道（见 tools/actions/initializer.py 的
preinstalled_images_paths 分支）：

    /etc/waydroid-extra/images/system.img
    /etc/waydroid-extra/images/vendor.img

本脚本在构建期从官方 OTA 频道取最新一版 VANILLA 系统镜像 + MAINLINE 厂商镜像，
校验 sha256 后解压到该目录；不依赖 binder，所以能在普通 chroot 里跑。

用法：
    python3 fetch-waydroid-images.py --arch x86_64
    python3 fetch-waydroid-images.py --arch arm64 --dest /etc/waydroid-extra/images
"""

import argparse
import hashlib
import json
import os
import sys
import tempfile
import urllib.request
import zipfile

DEFAULT_DEST = "/etc/waydroid-extra/images"


def log(msg):
    print("  " + msg, flush=True)


def fetch_json(url):
    req = urllib.request.Request(url, headers={"User-Agent": "zcarplay-image-builder"})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return json.loads(resp.read().decode("utf-8"))


def pick_latest(url, label):
    """频道 JSON 形如 {"response": [{"url","filename","id","datetime"}, ...]}。"""
    log("%s 频道：%s" % (label, url))
    entries = fetch_json(url).get("response") or []
    if not entries:
        raise RuntimeError("频道里没有镜像：%s" % url)
    return max(entries, key=lambda e: int(e["datetime"]))


def sha256sum(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def fetch_image(entry, dest):
    """下载一个镜像 zip，校验后解压到 dest。"""
    log("下载 %s（%s）" % (entry["filename"], entry["url"]))
    fd, tmp = tempfile.mkstemp(prefix=".zcarplay-waydroid-", suffix=".zip", dir=dest)
    try:
        with os.fdopen(fd, "wb") as out, urllib.request.urlopen(entry["url"], timeout=300) as src:
            while True:
                chunk = src.read(1024 * 1024)
                if not chunk:
                    break
                out.write(chunk)
        digest = sha256sum(tmp)
        if digest != entry["id"]:
            raise RuntimeError("sha256 不匹配：期望 %s，实际 %s" % (entry["id"], digest))
        log("校验通过，解压到 %s" % dest)
        with zipfile.ZipFile(tmp) as zf:
            zf.extractall(dest)
    finally:
        try:
            os.remove(tmp)
        except OSError:
            pass


def main():
    ap = argparse.ArgumentParser(description="预置 Waydroid 系统镜像（离线首启）")
    ap.add_argument("--arch", default="x86_64", choices=["x86_64", "arm64"],
                    help="Waydroid 镜像架构（必须与目标系统一致）")
    ap.add_argument("--dest", default=DEFAULT_DEST, help="预置目录（默认 %s）" % DEFAULT_DEST)
    ap.add_argument("--ota-base", default="https://ota.waydro.id", help="OTA 根地址")
    ap.add_argument("--rom-type", default="lineage", help="系统镜像分支（默认 lineage）")
    ap.add_argument("--system-type", default="VANILLA", help="系统镜像类型（VANILLA / GAPPS）")
    ap.add_argument("--vendor-type", default="MAINLINE", help="厂商镜像类型（默认 MAINLINE）")
    args = ap.parse_args()

    os.makedirs(args.dest, exist_ok=True)
    system_img = os.path.join(args.dest, "system.img")
    vendor_img = os.path.join(args.dest, "vendor.img")
    if os.path.isfile(system_img) and os.path.isfile(vendor_img):
        log("已存在预置镜像，跳过：%s" % args.dest)
        return 0

    try:
        # 注意：system 频道路径带 rom_type，vendor 频道不带（与 waydroid 自身一致）
        system_url = "%s/system/%s/waydroid_%s/%s.json" % (
            args.ota_base, args.rom_type, args.arch, args.system_type)
        vendor_url = "%s/vendor/waydroid_%s/%s.json" % (
            args.ota_base, args.arch, args.vendor_type)
        fetch_image(pick_latest(system_url, "系统"), args.dest)
        fetch_image(pick_latest(vendor_url, "厂商"), args.dest)
    except Exception as exc:  # 构建期失败不应打断整台镜像的生成
        print("  ! 预置镜像失败：%s" % exc, file=sys.stderr)
        return 1

    if not (os.path.isfile(system_img) and os.path.isfile(vendor_img)):
        print("  ! 解压后没有 system.img / vendor.img，预置无效", file=sys.stderr)
        return 1
    for path in (system_img, vendor_img):
        log("%s  %.0f MB" % (path, os.path.getsize(path) / 1024 / 1024))
    log("预置完成：首次开机不需要联网")
    return 0


if __name__ == "__main__":
    sys.exit(main())
