import subprocess
import sys


DEFAULT_DISTRO = "Ubuntu-24.04"


def get_wsl_distros():
    result = subprocess.run(
        ["wsl", "-l", "--quiet"],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        print("获取 WSL 发行版失败：", result.stderr.strip())
        return []

    distros = []
    for line in result.stdout.splitlines():
        name = line.strip().strip("\x00").strip()
        if name:
            distros.append(name)
    return distros


def get_windows_drives():
    result = subprocess.run(
        [
            "powershell",
            "-NoProfile",
            "-Command",
            "Get-PSDrive -PSProvider FileSystem | Select-Object -ExpandProperty Name | Sort-Object",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        print("获取 Windows 盘符失败：", result.stderr.strip())
        return []

    drives = []
    for line in result.stdout.splitlines():
        drive = line.strip().upper()
        if len(drive) == 1 and drive.isalpha():
            drives.append(drive)
    return drives


def get_mounted_drives(distro):
    cmd = [
        "wsl",
        "-d",
        distro,
        "-u",
        "root",
        "sh",
        "-c",
        "mount | grep 'type drvfs' || true",
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        print("读取挂载状态失败：", result.stderr.strip())
        return {}

    mounted = {}
    for line in result.stdout.splitlines():
        line = line.strip()
        if not line:
            continue

        parts = line.split()
        if len(parts) < 3:
            continue

        src = parts[0].rstrip(":")
        mount_point = parts[2]

        if len(src) == 1 and src.isalpha():
            mounted[src.upper()] = mount_point
    return mounted


def mount_drive(distro, drive_letter):
    mount_point = f"/mnt/{drive_letter.lower()}"
    src = f"{drive_letter.upper()}:"

    print(f"正在挂载 {src} -> {mount_point} (distro: {distro})")

    cmds = [
        [
            "wsl",
            "-d",
            distro,
            "-u",
            "root",
            "sh",
            "-c",
            f"mkdir -p {mount_point}",
        ],
        [
            "wsl",
            "-d",
            distro,
            "-u",
            "root",
            "sh",
            "-c",
            f"mount -t drvfs {src} {mount_point}",
        ],
    ]

    for cmd in cmds:
        result = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if result.returncode != 0:
            err = result.stderr.strip()
            print(f"执行失败：{' '.join(cmd)}")
            print(err)
            return False

    print(f"已挂载：{src} -> {mount_point}")
    return True


def unmount_drive(distro, drive_letter):
    mount_point = f"/mnt/{drive_letter.lower()}"

    print(f"正在卸载 {mount_point} (distro: {distro})")

    cmd = [
        "wsl",
        "-d",
        distro,
        "-u",
        "root",
        "sh",
        "-c",
        f"umount {mount_point}",
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, check=False)

    if result.returncode != 0:
        err = result.stderr.strip()
        print(f"卸载失败：{mount_point}")
        print(err)
        return False

    print(f"已卸载：{mount_point}")
    return True


def choose_option(items, prompt):
    if not items:
        print("没有可选项。")
        return None

    for idx, item in enumerate(items, 1):
        print(f"{idx}. {item}")

    while True:
        choice = input(prompt).strip()
        if not choice:
            return None

        try:
            idx = int(choice)
        except ValueError:
            print("请输入数字。")
            continue

        if 1 <= idx <= len(items):
            return items[idx - 1]

        print("输入超出范围，请重新输入。")


def main():
    distros = get_wsl_distros()
    if not distros:
        print("未检测到 WSL 发行版。")
        sys.exit(1)

    print("可用 WSL 发行版：")
    distro = choose_option(distros, f"选择目标发行版编号（回车默认 {DEFAULT_DISTRO}）：")

    if not distro:
        distro = DEFAULT_DISTRO
        print(f"使用默认发行版：{distro}")

    print()

    while True:
        print("=" * 44)
        print("1. 挂载 Windows 盘到 WSL")
        print("2. 卸载 WSL 中的盘")
        print("3. 查看当前已挂载的盘")
        print("0. 退出")
        print("=" * 44)

        action = input("选择操作：").strip()

        if action == "1":
            drives = get_windows_drives()
            if not drives:
                print("未检测到可用盘符。")
                continue

            mounted = get_mounted_drives(distro)
            available = [d for d in drives if d not in mounted]

            if not available:
                print("\n当前所有盘都已挂载。")
                continue

            print("\n可挂载的盘：")
            drive = choose_option(available, "选择要挂载的盘符编号（回车跳过）：")
            if not drive:
                continue

            mount_drive(distro, drive)

        elif action == "2":
            mounted = get_mounted_drives(distro)
            if not mounted:
                print("\n当前没有通过 drvfs 挂载的盘。")
                continue

            print("\n当前已挂载：")
            keys = list(mounted.keys())
            for k in keys:
                print(f"  {k}: -> {mounted[k]}")

            drive = choose_option(keys, "选择要卸载的盘符编号（回车跳过）：")
            if not drive:
                continue

            unmount_drive(distro, drive)

        elif action == "3":
            mounted = get_mounted_drives(distro)
            if not mounted:
                print("\n当前没有通过 drvfs 挂载的盘。")
            else:
                print("\n当前已挂载：")
                for k, v in mounted.items():
                    print(f"  {k}: -> {v}")

        elif action == "0":
            break

        else:
            print("无效选项。")


if __name__ == "__main__":
    main()