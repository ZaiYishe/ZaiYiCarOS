<#
    Zaiyi CarOS —— 成品镜像【导出】脚本（在 Windows PowerShell 里跑）

    前置：先在 Linux 里执行过 `sudo bash system/make-image.sh`
          （它会构建好 /opt/zcarplay 并写好 /etc/zcarplay-release）

    做三件事：
      1. wsl --terminate        停机，保证文件系统一致（导出的镜像才干净）
      2. wsl --export           把整台 Linux（项目 + 运行环境 + 所有依赖）导成 rootfs 镜像
      3. 可选 zstd 压缩         方便分发（WSL 导入两种都认）

    产物（默认放在项目下的 dist/）：
      ZaiyiCarOS-<版本>-rootfs.tar           ← 权威镜像：可 `wsl --import`，也可当容器根文件系统
      ZaiyiCarOS-<版本>-rootfs.tar.zst       ← 同一份内容的压缩版（除非 -NoCompress）

    用法：
      powershell -ExecutionPolicy Bypass -File "system\export-image.ps1"
      powershell -ExecutionPolicy Bypass -File "system\export-image.ps1" -NoCompress
      powershell -ExecutionPolicy Bypass -File "system\export-image.ps1" -Distro Ubuntu-24.04 -OutDir D:\images
#>
param(
    [string]$Distro = "Ubuntu-24.04",
    [string]$OutDir = "",
    [switch]$NoCompress
)

$ErrorActionPreference = "Stop"
$proj = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if ([string]::IsNullOrWhiteSpace($OutDir)) { $OutDir = Join-Path $proj "dist" }

function Say($msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

# ── 0. 取版本号（权威来源：/etc/zcarplay-release，由 make-image.sh 写）──
Say "读取成品版本"
$ver = (& wsl -d $Distro -e bash -lc "sed -n 's/^VERSION=//p' /etc/zcarplay-release 2>/dev/null" | Out-String).Trim()
if ([string]::IsNullOrWhiteSpace($ver)) {
    Write-Warning "读不到 /etc/zcarplay-release，先用默认版本 0.3.8（记得先跑 system/make-image.sh）"
    $ver = "0.3.8"
}
Write-Host "版本：$ver"

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$tar = Join-Path $OutDir "ZaiyiCarOS-$ver-rootfs.tar"

# ── 1. 停机 ─────────────────────────────────────────────────
Say "停止发行版 $Distro（保证镜像一致）"
& wsl --terminate $Distro
Start-Sleep -Seconds 2

# ── 2. 导出 ─────────────────────────────────────────────────
Say "导出 rootfs 镜像 → $tar"
if (Test-Path $tar) { Remove-Item $tar -Force }
& wsl --export $Distro $tar
if ($LASTEXITCODE -ne 0) { throw "wsl --export 失败（退出码 $LASTEXITCODE）" }
$sizeGb = [math]::Round((Get-Item $tar).Length / 1GB, 2)
Write-Host "完成：$tar（$sizeGb GB）" -ForegroundColor Green

# ── 3. 压缩（可选）─────────────────────────────────────────
if (-not $NoCompress) {
    Say "压缩（zstd）"
    $tarWsl = (& wsl -d $Distro -e bash -lc "wslpath -u '$tar'").Trim()
    $zstWsl = "$tarWsl.zst"
    $job = "if ! command -v zstd >/dev/null; then sudo apt-get update -qq && sudo apt-get install -y -qq zstd; fi; " +
           "zstd -T0 -6 -f '$tarWsl' -o '$zstWsl'"
    & wsl -d $Distro -e bash -lc $job
    if ($LASTEXITCODE -eq 0) {
        $zst = "$tar.zst"
        $zstGb = [math]::Round((Get-Item $zst).Length / 1GB, 2)
        Write-Host "完成：$zst（$zstGb GB）" -ForegroundColor Green
    } else {
        Write-Warning "zstd 压缩失败，raw tar 仍然可用"
    }
}

# ── 4. 用法提示 ─────────────────────────────────────────────
Say "完成。可以这样用这个镜像"
$usage = @"
  # A) 作为 WSL 发行版导入（Windows PowerShell）
  wsl --import ZCarPlay <安装目录> "$tar"

  # B) 作为容器根文件系统（Linux 上有 docker 时）
  docker import "$tar" zcarplay:$ver

  # C) 直接解包查看（Linux）
  mkdir -p /tmp/zcarplay-rootfs && sudo tar -C /tmp/zcarplay-rootfs -xf "$tar"

  导入后进入系统跑桌面：
  wsl -d ZCarPlay -e /usr/local/bin/zcarplay

  版本 / 出品方：cat /etc/zcarplay-release
"@
Write-Host $usage
