#!/usr/bin/env bash
# make-update.sh —— 生成 Zaiyi CarOS 系统更新包（保留用户数据的增量更新）
#
# 更新包只包含系统运行时（程序、QML、内置 ZUI 应用、安装脚本）：
#   build/zc-desktop   system/   desk/   zui/
# 不含 models（离线模型）用户 home、安卓子系统数据；安装器也只会替换这几个目录。
#
# 用法（在已装好系统的机器 / WSL 里执行）：
#   sudo bash system/make-update.sh
#   ZC_SOURCE=/opt/zcarplay ZC_UPDATE_OUT=/mnt/d/Z\ CarPlay/dist/updates \
#       bash system/make-update.sh
#
# 环境变量：
#   ZC_SOURCE       已安装的运行时根目录（默认 /opt/zcarplay）
#   ZC_UPDATE_OUT   输出目录（默认 <仓库>/dist/updates）
#   ZC_UPDATE_VERSION  覆盖版本号（默认读 system/CMakeLists.txt 的 project VERSION）
#   ZC_ARCH         覆盖目标架构（默认 uname -m）
#   ZC_UPDATE_NOTES 覆盖更新说明
#
# 产物：
#   ZaiyiCarOS-Update-<version>-<arch>.zcupd         tar.zst 更新包
#   ZaiyiCarOS-Update-<version>-<arch>.zcupd.sha256  校验文件（可选一起拷到 U 盘）
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="${ZC_SOURCE:-/opt/zcarplay}"
OUT_DIR="${ZC_UPDATE_OUT:-$HERE/../dist/updates}"
ARCH="${ZC_ARCH:-$(uname -m)}"
NOTES="${ZC_UPDATE_NOTES:-系统更新包：仅替换系统运行时，保留个人设置、已安装应用、安卓子系统与模型。}"

say() { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
die() { printf '\033[1;31m错误：%s\033[0m\n' "$*" >&2; exit 1; }

command -v tar  >/dev/null 2>&1 || die "缺少 tar"
command -v zstd >/dev/null 2>&1 || die "缺少 zstd（apt install zstd）"

[ -d "$SOURCE" ] || die "找不到运行时目录：$SOURCE（先执行 sudo bash system/make-image.sh）"
BINARY="$SOURCE/build/zc-desktop"
[ -f "$BINARY" ] || die "找不到系统程序：$BINARY"
for d in system desk zui; do
    [ -d "$SOURCE/$d" ] || die "运行时缺少目录：$SOURCE/$d"
done
[ -f "$SOURCE/system/install/update-system.sh" ] \
    || die "缺少更新安装器：$SOURCE/system/install/update-system.sh"

VERSION="${ZC_UPDATE_VERSION:-}"
if [ -z "$VERSION" ]; then
    VERSION=$(sed -n 's/^project([^)]*VERSION[[:space:]]*\([0-9][0-9.]*\).*/\1/p' \
        "$SOURCE/system/CMakeLists.txt" 2>/dev/null | head -n 1)
fi
[ -n "$VERSION" ] || die "无法确定版本号，可用 ZC_UPDATE_VERSION=x.y.z 指定"

say "准备更新内容（版本 $VERSION / $ARCH）"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

mkdir -p "$STAGE/payload/build"
install -m 0755 "$BINARY" "$STAGE/payload/build/zc-desktop"
cp -a "$SOURCE/system" "$STAGE/payload/system"
cp -a "$SOURCE/desk"   "$STAGE/payload/desk"
cp -a "$SOURCE/zui"    "$STAGE/payload/zui"

# 清掉开发残留：内核源码 / 旧布局的构建目录、Python 缓存、截图
# kernel 有 1.8G，是打包镜像用的内核源码，绝不能进更新包
rm -rf "$STAGE/payload/system/kernel" "$STAGE/payload/system/build"
find "$STAGE/payload" \( -name '__pycache__' -o -name '*.pyc' \) -prune -exec rm -rf {} + 2>/dev/null || true
rm -f "$STAGE/payload/desk/screenshot.png"

PAYLOAD_BYTES=$(du -sb "$STAGE/payload" | awk '{printf "%d", $1}')
BUILT_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)

cat > "$STAGE/manifest.json" <<EOF
{
  "schema": 1,
  "kind": "system-update",
  "product": "Zaiyi CarOS",
  "version": "$VERSION",
  "arch": "$ARCH",
  "built_at": "$BUILT_AT",
  "payload_bytes": $PAYLOAD_BYTES,
  "preserve": ["home", "models", "waydroid", "apps", "media"],
  "notes": "$NOTES"
}
EOF

mkdir -p "$OUT_DIR"
OUT="$OUT_DIR/ZaiyiCarOS-Update-$VERSION-$ARCH.zcupd"
say "压缩更新包"
# 显式列出根成员，保证包内路径是 manifest.json / payload/...（安装器按此解析）
tar -C "$STAGE" -cf - manifest.json payload | zstd -15 -T0 -q -f -o "$OUT"

( cd "$OUT_DIR" && sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256" )

say "完成"
printf '更新包：%s\n' "$OUT"
printf '大小：%s\n' "$(du -h "$OUT" | awk '{print $1}')"
printf '校验：%s\n' "$OUT.sha256"
printf '安装：把 .zcupd 放到 U 盘 Carplay_App 目录，设置 → 关于 → 系统更新\n'
