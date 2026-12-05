#!/bin/bash
# install-system.sh —— Zaiyi CarOS 首次开机系统安装
#
# 出厂镜像里体积大的系统文件以压缩层（payload）的形式放在
# /var/lib/zcarplay/payload，本脚本负责把它们落盘到系统目录。
# 装完写标记文件，之后每次开机都直接进桌面，不再走这里。
#
# 与界面之间只有一种通信协议（stdout，一行一条）：
#     PHASE <阶段键> <百分比 0~100> <给人看的说明>
#     ERR <错误原因>                      （随后以非 0 退出）
# 退出码 0 表示安装完成。
#
# 阶段：precheck（预检）→ verify（校验）→ extract（解压落盘）
#       → uniquify（唯一化）→ finalize（收尾）

set -u

MARKER="${ZC_INSTALL_MARKER:-/var/lib/zcarplay/installed}"
PAYLOAD_DIR="${ZC_PAYLOAD_DIR:-/var/lib/zcarplay/payload}"
ROOT="${ZC_INSTALL_ROOT:-/opt/zcarplay}"

phase() { printf 'PHASE %s %s %s\n' "$1" "$2" "$3"; }
fail()  { printf 'ERR %s\n' "$1"; exit 1; }

# ── S1 预检 ────────────────────────────────────────────────
phase precheck 2 "检查安装介质"
[ -d "$PAYLOAD_DIR" ] || fail "找不到安装介质：$PAYLOAD_DIR"
MANIFEST="$PAYLOAD_DIR/manifest.json"
[ -f "$MANIFEST" ] || fail "安装介质缺少 manifest.json"
command -v zstd >/dev/null 2>&1 || fail "缺少解压工具 zstd"
command -v tar  >/dev/null 2>&1 || fail "缺少解压工具 tar"

ARCHIVE="$PAYLOAD_DIR/models.tar.zst"
[ -f "$ARCHIVE" ] || fail "安装层缺失：$ARCHIVE"

mkdir -p "$ROOT" || fail "无法创建系统目录：$ROOT"

# 落盘空间：按压缩包体积的三倍估算（压缩比 + 临时目录）
src_bytes=$(stat -c %s "$ARCHIVE")
need_kb=$(( src_bytes * 3 / 1024 ))
free_kb=$(df -Pk "$ROOT" | awk 'NR==2 {print $4}')
[ "${free_kb:-0}" -ge "$need_kb" ] \
    || fail "磁盘空间不足（需要 $((need_kb / 1024))MB，可用 $((free_kb / 1024))MB）"
phase precheck 6 "安装介质已就绪"

# ── S2 校验 ────────────────────────────────────────────────
# 介质从出厂到装机中间可能被拷贝、截断，落盘前必须验一遍。
phase verify 10 "校验安装介质完整性"
expected=$(sed -n 's/.*"sha256"[[:space:]]*:[[:space:]]*"\([0-9a-fA-F]\{64\}\)".*/\1/p' \
           "$MANIFEST" | head -n1)
[ -n "$expected" ] || fail "manifest.json 里没有校验信息"
phase verify 16 "计算校验值"
actual=$(sha256sum "$ARCHIVE" | awk '{print $1}')
[ "$actual" = "$expected" ] || fail "安装介质校验失败（文件可能已损坏）"
phase verify 32 "校验通过"

# ── S3 解压落盘 ────────────────────────────────────────────
phase extract 36 "解压系统文件"
STAGING="$ROOT/.install-staging"
rm -rf "$STAGING"
mkdir -p "$STAGING" || fail "无法创建临时目录"
zstd -dc "$ARCHIVE" | tar -xf - -C "$STAGING" || fail "解压失败"
phase extract 62 "解压完成，正在落盘"

# 同一块盘内的 mv 是原子的：要么旧文件还在，要么新文件完整到位
rm -rf "$ROOT/models"
mv "$STAGING/models" "$ROOT/models" || fail "落盘失败"
rmdir "$STAGING" 2>/dev/null || true
phase extract 76 "系统文件已就位"

# ── S4 唯一化 ──────────────────────────────────────────────
# 同一份镜像装到不同机器上不能是同一台"机器"：
# 重新生成 machine-id，清掉构建时残留的用户缓存。
phase uniquify 80 "初始化本机标识"
if command -v systemd-machine-id-setup >/dev/null 2>&1; then
    rm -f /etc/machine-id
    systemd-machine-id-setup >/dev/null 2>&1 || true
fi
rm -f /etc/ssh/ssh_host_* 2>/dev/null
rm -rf /root/.config/ZCarPlay /root/.cache /root/.local/share/ZCarPlay
phase uniquify 90 "本机标识已初始化"

# ── S5 收尾 ────────────────────────────────────────────────
phase finalize 94 "写入安装标记"
mkdir -p "$(dirname "$MARKER")"
version=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$MANIFEST" | head -n1)
printf 'version=%s\ninstalled_at=%s\n' "${version:-unknown}" "$(date -Iseconds)" \
    > "$MARKER" || fail "无法写入安装标记"
sync
phase finalize 99 "完成"
printf 'PHASE done 100 安装完成\n'
exit 0
