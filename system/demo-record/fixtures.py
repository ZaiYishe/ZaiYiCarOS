#!/usr/bin/env python3
"""生成演示素材：U 盘目录（音乐/视频/图片/应用包）+ 隔离 HOME 的用户文件。

用法: python3 fixtures.py <ZC_FAKE_USB 目录> <DEMO_HOME 目录>
所有素材都是 ffmpeg 合成 / python 打包，不依赖任何外部下载。
"""
import json
import os
import subprocess
import sys
import zipfile

USB = sys.argv[1] if len(sys.argv) > 1 else "/tmp/zcdemo-usb"
HOME = sys.argv[2] if len(sys.argv) > 2 else "/tmp/zcdemo-home"
CARPLAY = os.path.join(USB, "Carplay_App")


def sh(*args):
    subprocess.run(list(args), check=True, capture_output=True)


def ffmpeg_audio(out, f1, f2, dur, title, artist):
    sh("ffmpeg", "-y",
       "-f", "lavfi", "-i", "sine=frequency=%d:duration=%d" % (f1, dur),
       "-f", "lavfi", "-i", "sine=frequency=%d:duration=%d" % (f2, dur),
       "-filter_complex", "[0:a][1:a]amix=inputs=2,volume=0.6[a]",
       "-map", "[a]", "-codec:a", "libmp3lame", "-b:a", "160k",
       "-metadata", "title=%s" % title, "-metadata", "artist=%s" % artist,
       out)


def ffmpeg_image(out, src):
    sh("ffmpeg", "-y", "-f", "lavfi", "-i", src,
       "-frames:v", "1", out)


def make_audio():
    d = os.path.join(CARPLAY, "音乐")
    os.makedirs(d, exist_ok=True)
    ffmpeg_audio(os.path.join(d, "Aurora Drive.mp3"), 440, 554, 90,
                 "Aurora Drive", "Z Studio")
    ffmpeg_audio(os.path.join(d, "Midnight City.mp3"), 523, 659, 90,
                 "Midnight City", "Z Studio")
    ffmpeg_audio(os.path.join(d, "Sunset Boulevard.mp3"), 349, 440, 90,
                 "Sunset Boulevard", "Z Studio")
    print("audio ok")


def make_video():
    d = os.path.join(CARPLAY, "视频")
    os.makedirs(d, exist_ok=True)
    sh("ffmpeg", "-y", "-f", "lavfi",
       "-i", "testsrc2=size=640x360:rate=25:duration=20",
       "-c:v", "libx264", "-preset", "veryfast", "-crf", "26", "-pix_fmt", "yuv420p",
       os.path.join(d, "Z Showcase.mp4"))
    print("video ok")


def make_images():
    d = os.path.join(CARPLAY, "图片")
    os.makedirs(d, exist_ok=True)
    ffmpeg_image(os.path.join(d, "wall-aurora.png"),
                 "gradients=s=1280x834:c0=0x0b1e3a:c1=0x2a5bd7:x0=0:y0=0:x1=1279:y1=833:duration=1")
    ffmpeg_image(os.path.join(d, "wall-dusk.png"),
                 "mandelbrot=size=1280x834:rate=1")
    print("images ok")


QML_TEMPLATE = """import QtQuick

Rectangle {
    objectName: "zuiapp:@ID@"
    anchors.fill: parent
    color: "@BG@"

    Rectangle {
        anchors.centerIn: parent
        width: 420; height: 320; radius: 28
        color: "@CARD@"

        Column {
            anchors.centerIn: parent
            spacing: 18

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "@TITLE@"
                font.pixelSize: 44; font.bold: true
                color: "@ACCENT@"
            }

            Text {
                id: dynamic
                anchors.horizontalCenter: parent.horizontalCenter
                text: "@SUB@"
                font.pixelSize: 20
                color: "#EAF0FA"
            }
        }
    }

    Text {
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 28
        anchors.horizontalCenter: parent.horizontalCenter
        text: "@NAME@ · ZUI 演示应用"
        font.pixelSize: 14
        color: "#8A93A6"
    }
}
"""

APPS = [
    ("dev.zcarplay.clock", "时钟", "#3D6BFF", "#0D1420", "#16203A", "时钟",
     "ZUI 应用包安装演示", "table 10:24"),
    ("dev.zcarplay.weather", "天气", "#2FA8FF", "#0A1B2E", "#122B44", "晴 26°",
     "东南风 2 级 · 空气优", "cloud 3:00"),
    ("dev.zcarplay.notes", "备忘录", "#F5A623", "#1C1608", "#2A2410", "备忘录",
     "3 条待办 · 1 条今日到期", "note 09:30"),
    ("dev.zcarplay.gallery", "相册", "#9B59F6", "#140B22", "#221638", "相册",
     "本周新增 24 张照片", "photo 18:45"),
    ("dev.zcarplay.radio", "收音机", "#2ECC71", "#071A10", "#0F2B1C", "FM 98.8",
     "城市之声 · 信号良好", "radio 21:07"),
    ("dev.zcarplay.reader", "阅读", "#E74C3C", "#1E0A0A", "#331515", "阅读",
     "上次读到 第 3 章", "book 20:15"),
]


def make_packages():
    pkg_dir = os.path.join(CARPLAY, "应用包")
    os.makedirs(pkg_dir, exist_ok=True)
    icon = os.path.join(CARPLAY, "图片", "wall-aurora.png")
    for app_id, name, accent, bg, card, title, sub, sub2 in APPS:
        # ZUI 应用包 = 根目录带 manifest.json 的 .zip（kindForFile 只认 .zip 扩展名）
        pkg = os.path.join(pkg_dir, "%s-%s.zip" % (name, app_id.split(".")[-1]))
        manifest = {
            "id": app_id,
            "name": name,
            "version": "1.0.0",
            "description": "%s —— ZUI 应用包全流程演示（安装/打开/卸载）" % name,
            "entry": "main.qml",
            "accent": accent,
            "icon": "icon.png",
        }
        qml = (QML_TEMPLATE
               .replace("@ID@", app_id)
               .replace("@BG@", bg).replace("@CARD@", card)
               .replace("@ACCENT@", accent).replace("@TITLE@", title)
               .replace("@SUB@", "%s\n%s" % (sub, sub2))
               .replace("@NAME@", name))
        with zipfile.ZipFile(pkg, "w", zipfile.ZIP_DEFLATED) as z:
            z.writestr("manifest.json", json.dumps(manifest, ensure_ascii=False, indent=2))
            z.writestr("main.qml", qml)
            if os.path.exists(icon):
                z.write(icon, "icon.png")
        print("package ok:", pkg)


def make_home_files():
    down = os.path.join(HOME, "Downloads")
    storage = os.path.join(HOME, ".local/share/zcarplay/storage")
    os.makedirs(down, exist_ok=True)
    os.makedirs(storage, exist_ok=True)
    with open(os.path.join(down, "demo-readme.txt"), "w", encoding="utf-8") as f:
        f.write("Zaiyi CarOS 演示文件\n用于「打开方式」选择演示。\n")
    src_music = os.path.join(CARPLAY, "音乐", "Aurora Drive.mp3")
    if os.path.exists(src_music):
        subprocess.run(["cp", src_music, os.path.join(storage, "demo-song.mp3")], check=True)
    for png in ("wall-aurora.png", "wall-dusk.png"):
        p = os.path.join(CARPLAY, "图片", png)
        if os.path.exists(p):
            subprocess.run(["cp", p, os.path.join(storage, png)], check=True)
    print("home files ok")


if __name__ == "__main__":
    os.makedirs(CARPLAY, exist_ok=True)
    os.makedirs(HOME, exist_ok=True)
    make_audio()
    make_video()
    make_images()
    make_packages()
    make_home_files()
    print("ALL FIXTURES DONE")
