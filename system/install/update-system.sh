#!/usr/bin/env bash
# update-system.sh —— Zaiyi CarOS 系统更新安装器（保留全部用户数据）
#
# 与 install-system.sh 的分工：
#   install-system.sh 是首次开机把系统层落到 /opt/zcarplay；
#   本脚本在系统已经运行时做增量更新，只替换运行时目录，绝不触碰用户数据：
#
#     · 不覆盖/不删除 用户 home（设置、桌面布局、ZUI 用户应用与数据）
#     · 不覆盖/不删除 /var/lib/waydroid（安卓用户数据、已装 APK、安卓设置）
#     · 不覆盖/不删除 /opt/zcarplay/models（离线模型与运行时）
#     · 不重跑首次安装的 machine-id 生成、缓存清理、waydroid init
#
# 用法：
#   bash update-system.sh --check <更新包.zcupd>   只读检查，打印 META 行
#   bash update-system.sh <更新包.zcupd>           安装并打印 PHASE 行
#   bash update-system.sh --rollback               回滚到最近一次更新备份
#
# 更新包由 system/make-update.sh 生成，是 tar.zst：
#   manifest.json
#   payload/build/zc-desktop
#   payload/system/...
#   payload/desk/...
#   payload/zui/...
#
# 输出协议（Host.cpp 解析）：
#   PHASE <阶段键> <百分比> <说明>
#   META <键> <值>
#   ERR <错误原因>
#
# 可覆盖的环境变量（便于测试）：
#   ZC_INSTALL_ROOT / ZC_INSTALL_MARKER / ZC_RELEASE_FILE
set -u

ROOT="${ZC_INSTALL_ROOT:-/opt/zcarplay}"
MARKER="${ZC_INSTALL_MARKER:-/var/lib/zcarplay/installed}"
RELEASE_FILE="${ZC_RELEASE_FILE:-/etc/zcarplay-release}"
BACKUP_ROOT="$ROOT/.update-backup"
# 只允许替换这些运行时目录；models、vm、用户 home、Waydroid 数据永远不在其中
WHITELIST=(build system desk zui)

phase() { printf 'PHASE %s %s %s\n' "$1" "$2" "$3"; }
meta()  { printf 'META %s %s\n' "$1" "$2"; }
fail()  { printf 'ERR %s\n' "$1"; exit 1; }

# 从单行 JSON 中取字符串 / 数字字段（更新包 manifest 由本仓库生成，字段格式固定）
json_str() {
    sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$2" | head -n 1
}
json_num() {
    sed -n 's/.*"'"$1"'"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$2" | head -n 1
}

host_arch() {
    case "$(uname -m)" in
        x86_64|amd64)  echo x86_64 ;;
        aarch64|arm64) echo aarch64 ;;
        *)             uname -m ;;
    esac
}

# 从某个备份目录恢复（失败回滚用，只恢复确实备份过的目录）
restore_from() {
    local backup="$1" d
    for d in "${WHITELIST[@]}"; do
        [ -d "$backup/$d" ] || continue
        rm -rf "${ROOT:?}/$d"
        mv "$backup/$d" "$ROOT/$d" || true
    done
}

# ── 只读检查：供设置页展示版本 / 架构 / 大小 ─────────────────
if [ "${1:-}" = "--check" ]; then
    PKG="${2:-}"
    [ -n "$PKG" ] || fail "缺少更新包路径"
    [ -f "$PKG" ] || fail "找不到更新包：$PKG"
    command -v zstd >/dev/null 2>&1 || fail "系统缺少 zstd"
    command -v tar  >/dev/null 2>&1 || fail "系统缺少 tar"

    MANIFEST=$(mktemp) || fail "无法创建临时文件"
    LIST=$(mktemp) || { rm -f "$MANIFEST"; fail "无法创建临时文件"; }
    trap 'rm -f "$MANIFEST" "$LIST"' EXIT

    zstd -dc "$PKG" 2>/dev/null | tar -xOf - manifest.json > "$MANIFEST" 2>/dev/null \
        || fail "更新包损坏或缺少 manifest.json"

    VERSION=$(json_str version "$MANIFEST")
    PKG_ARCH=$(json_str arch "$MANIFEST")
    PRODUCT=$(json_str product "$MANIFEST")
    BUILT_AT=$(json_str built_at "$MANIFEST")
    NOTES=$(json_str notes "$MANIFEST")
    PAYLOAD_BYTES=$(json_num payload_bytes "$MANIFEST")
    [ -n "$VERSION" ] || fail "更新包缺少版本号"
    [ -n "$PKG_ARCH" ] || fail "更新包缺少架构信息"

    # 列一遍归档：既能确认结构，也让 zstd 校验解压后的 CRC
    zstd -dc "$PKG" 2>/dev/null | tar -tf - > "$LIST" 2>/dev/null \
        || fail "更新包完整性校验失败"
    grep -qx 'payload/build/zc-desktop' "$LIST" \
        || fail "更新包缺少系统程序 payload/build/zc-desktop"
    grep -qx 'payload/system/install/update-system.sh' "$LIST" \
        || fail "更新包缺少更新安装器"

    COMPATIBLE=1
    [ "$PKG_ARCH" = "$(host_arch)" ] || COMPATIBLE=0

    CURRENT_VERSION=""
    if [ -f "$MARKER" ]; then
        CURRENT_VERSION=$(sed -n 's/^version=//p' "$MARKER" | head -n 1)
    fi
    if [ -z "$CURRENT_VERSION" ] && [ -f "$RELEASE_FILE" ]; then
        CURRENT_VERSION=$(sed -n 's/^VERSION=//p' "$RELEASE_FILE" | head -n 1)
    fi

    meta version "$VERSION"
    meta arch "$PKG_ARCH"
    meta product "$PRODUCT"
    meta builtAt "$BUILT_AT"
    meta notes "$NOTES"
    meta payloadBytes "${PAYLOAD_BYTES:-0}"
    meta sizeBytes "$(stat -c %s "$PKG" 2>/dev/null || echo 0)"
    meta compatible "$COMPATIBLE"
    meta currentVersion "$CURRENT_VERSION"
    meta ok 1
    exit 0
fi

# ── 回滚到最近一次更新备份 ──────────────────────────────────
if [ "${1:-}" = "--rollback" ]; then
    [ "$(id -u)" = "0" ] || fail "回滚需要 root 权限"
    BACKUP=$(ls -1dt "$BACKUP_ROOT"/* 2>/dev/null | head -n 1 || true)
    [ -n "$BACKUP" ] && [ -d "$BACKUP" ] || fail "没有可回滚的备份"

    phase rollback 10 "恢复上一版本系统文件"
    restore_from "$BACKUP"
    sync
    phase rollback 90 "已恢复"
    printf 'PHASE done 100 已回滚到上一版本，请重启系统\n'
    exit 0
fi

# ── 安装更新 ────────────────────────────────────────────────
PKG="${1:-}"
[ -n "$PKG" ] || fail "用法：update-system.sh <更新包.zcupd>"
[ "$(id -u)" = "0" ] || fail "系统更新需要 root 权限"
command -v zstd >/dev/null 2>&1 || fail "系统缺少 zstd"
command -v tar  >/dev/null 2>&1 || fail "系统缺少 tar"
[ -f "$PKG" ] || fail "找不到更新包：$PKG"
[ -d "$ROOT" ] || fail "系统目录不存在：$ROOT"

phase precheck 2 "检查更新包"
MANIFEST=$(mktemp) || fail "无法创建临时文件"
trap 'rm -f "$MANIFEST"' EXIT
zstd -dc "$PKG" 2>/dev/null | tar -xOf - manifest.json > "$MANIFEST" 2>/dev/null \
    || fail "更新包损坏或缺少 manifest.json"

VERSION=$(json_str version "$MANIFEST")
PKG_ARCH=$(json_str arch "$MANIFEST")
PAYLOAD_BYTES=$(json_num payload_bytes "$MANIFEST")
[ -n "$VERSION" ] || fail "更新包缺少版本号"
[ -n "$PKG_ARCH" ] || fail "更新包缺少架构信息"
[ "$PKG_ARCH" = "$(host_arch)" ] \
    || fail "更新包架构不匹配（包 $PKG_ARCH / 本机 $(host_arch)）"

# 空间：解压体积 + 现有运行时备份 + 64MB 余量
CURRENT_BYTES=$(du -sb "$ROOT/build" "$ROOT/system" "$ROOT/desk" "$ROOT/zui" 2>/dev/null \
    | awk '{s += $1} END {printf "%d", s + 0}')
NEED_KB=$(( (PAYLOAD_BYTES + CURRENT_BYTES + 64 * 1024 * 1024) / 1024 ))
FREE_KB=$(df -Pk "$ROOT" | awk 'NR == 2 {print $4}')
[ -n "$FREE_KB" ] || FREE_KB=0
[ "$FREE_KB" -ge "$NEED_KB" ] \
    || fail "存储空间不足：需要约 $((NEED_KB / 1024))MB，可用 $((FREE_KB / 1024))MB"
phase precheck 8 "更新包已就绪（版本 $VERSION）"

phase verify 12 "校验更新包完整性"
zstd -t "$PKG" >/dev/null 2>&1 || fail "更新包损坏（zstd 校验失败）"
if [ -f "$PKG.sha256" ]; then
    EXPECTED=$(awk 'NR == 1 {print $1}' "$PKG.sha256")
    ACTUAL=$(sha256sum "$PKG" | awk '{print $1}')
    [ "$ACTUAL" = "$EXPECTED" ] || fail "更新包校验失败（sha256 不匹配）"
fi
phase verify 24 "校验通过"

phase extract 28 "解压系统文件"
STAGING="$ROOT/.update-staging"
rm -rf "$STAGING"
mkdir -p "$STAGING" || fail "无法创建更新暂存目录"
zstd -dc "$PKG" | tar -xf - -C "$STAGING" 2>/dev/null || {
    rm -rf "$STAGING"
    fail "解压系统文件失败"
}
[ -f "$STAGING/payload/build/zc-desktop" ] || [ -x "$STAGING/payload/build/zc-desktop" ] || {
    rm -rf "$STAGING"
    fail "更新包缺少系统程序"
}
phase extract 55 "解压完成"

phase swap 60 "备份当前系统"
mkdir -p "$BACKUP_ROOT" || fail "无法创建备份目录"
# 只保留最近一份旧备份，再创建本次备份（避免多代备份占满磁盘）
ls -1dt "$BACKUP_ROOT"/* 2>/dev/null | tail -n +2 | xargs -r rm -rf 2>/dev/null || true
BACKUP="$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP" || fail "无法创建备份目录"

phase swap 66 "替换系统文件"
# system 放最后：运行中的本脚本文件属于旧 system，移动后 inode 仍然有效
for d in desk zui build system; do
    [ -e "$STAGING/payload/$d" ] || continue
    if [ -e "$ROOT/$d" ]; then
        mv "$ROOT/$d" "$BACKUP/$d" || {
            restore_from "$BACKUP"
            fail "备份 $d 失败，已回滚"
        }
    fi
    mv "$STAGING/payload/$d" "$ROOT/$d" || {
        restore_from "$BACKUP"
        fail "替换 $d 失败，已回滚"
    }
done
rm -rf "$STAGING"
phase swap 74 "系统文件已替换"

phase finalize 78 "刷新系统服务"
if [ -f "$ROOT/system/install/install-runtime.sh" ]; then
    bash "$ROOT/system/install/install-runtime.sh" >/dev/null 2>&1 \
        || printf 'WARN 运行期服务刷新失败，重启后会自动恢复\n' >&2
fi

phase finalize 88 "写入版本信息"
mkdir -p "$(dirname "$MARKER")" 2>/dev/null || true
INSTALLED_AT=$(sed -n 's/^installed_at=//p' "$MARKER" 2>/dev/null | head -n 1)
printf 'version=%s\ninstalled_at=%s\nupdated_at=%s\n' \
    "$VERSION" "${INSTALLED_AT:-$(date -Iseconds)}" "$(date -Iseconds)" \
    > "$MARKER" 2>/dev/null || true
if [ -f "$RELEASE_FILE" ]; then
    sed -i "s/^VERSION=.*/VERSION=$VERSION/" "$RELEASE_FILE" 2>/dev/null || true
    sed -i '/^UPDATED_AT=/d' "$RELEASE_FILE" 2>/dev/null || true
    printf 'UPDATED_AT=%s\n' "$(date -Iseconds)" >> "$RELEASE_FILE" 2>/dev/null || true
else
    printf 'NAME="Zaiyi CarOS"\nVERSION=%s\nUPDATED_AT=%s\n' \
        "$VERSION" "$(date -Iseconds)" > "$RELEASE_FILE" 2>/dev/null || true
fi
sync
phase finalize 96 "更新完成"
printf 'PHASE done 100 更新完成，请重启桌面\n'
exit 0
