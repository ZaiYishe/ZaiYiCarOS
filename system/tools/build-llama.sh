#!/usr/bin/env bash
#
#  Zaiyi CarOS —— 构建带"运行时指令集派发"的 llama.cpp 推理引擎
#
#  为什么要自建：官方单文件 llama-server 只按构建机的指令集编译（通常 AVX2），
#  在支持 AVX512-VNNI / AVX-VNNI / AMX 的机器上跑不出全部算力。这里用
#  GGML_CPU_ALL_VARIANTS + GGML_BACKEND_DL 一次编出所有 x86 变体，
#  运行时由 ggml 自动挑当前 CPU 最快的那一个（VNNI / AVX512 / AMX 全覆盖）。
#
#  产物：models/llm/bin/<arch>/{llama-server, *.so, lib/, BUILD-INFO.txt}
#  用法：
#      bash system/tools/build-llama.sh                      # 默认固定提交
#      LLAMA_CPP_REF=master bash system/tools/build-llama.sh # 跟上游最新
#      ZC_LLAMA_VULKAN=ON bash system/tools/build-llama.sh   # 需要 Vulkan SDK / glslc
#      ZC_LLAMA_SRC=$HOME/llama.cpp bash system/tools/build-llama.sh
#
#  注意：
#    · 不要打开 GGML_NATIVE，否则会把构建机指令集写死；
#    · 只有 x86 有 ALL_VARIANTS；arm64 上按 NEON/dotprod 正常编译即可；
#    · Vulkan 构建产出的后端 .so 必须跟主程序一起打包，AiService 会带
#      LD_LIBRARY_PATH 兜底，打包脚本会把整个 bin/<arch>/ 拷进镜像。
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJ="$(cd "$HERE/../.." && pwd)"

OUT="${ZC_LLAMA_OUT:-$PROJ/models/llm/bin}"
SRC="${ZC_LLAMA_SRC:-$HOME/llama.cpp}"
BUILD="${ZC_LLAMA_BUILD:-$HOME/llama.cpp-build}"
REF="${LLAMA_CPP_REF:-e3483e4}"          # 与随镜像发布的推理引擎保持同一提交
VULKAN="${ZC_LLAMA_VULKAN:-OFF}"
JOBS="${ZC_LLAMA_JOBS:-$(nproc)}"
ARCH="$(uname -m)"
DEST="$OUT/$ARCH"

say() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m  ! %s\033[0m\n' "$*"; }
die() { printf '\033[1;31m  x %s\033[0m\n' "$*"; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "缺少 $1（apt-get install $2）"; }

need git git
need cmake cmake
need gcc build-essential
need curl curl

# ── 1. 取源码 ─────────────────────────────────────────────────
# 优先 codeload 的 tar 包：GitHub 的 git 协议在部分网络下很慢甚至卡死，
# 而 codeload 可以直接按提交号下源码；不行再退回 git clone。
if [ "$(cat "$SRC/.source-ref" 2>/dev/null || true)" != "$REF" ]; then
    rm -rf "$SRC"
    mkdir -p "$SRC"
    TMP="$(mktemp -d)"
    URL="${ZC_LLAMA_TARBALL_URL:-https://codeload.github.com/ggml-org/llama.cpp/tar.gz/$REF}"
    say "下载源码 $URL"
    if curl -fL --retry 3 --connect-timeout 15 -o "$TMP/src.tgz" "$URL"; then
        tar -xzf "$TMP/src.tgz" -C "$TMP"
        EXTRACTED="$(find "$TMP" -maxdepth 1 -mindepth 1 -type d | head -n1)"
        cp -a "$EXTRACTED/." "$SRC/"
        printf '%s' "$REF" > "$SRC/.source-ref"
    else
        warn "tar 下载失败，改用 git clone"
        rm -rf "$SRC"
        git clone --depth 1 https://github.com/ggml-org/llama.cpp.git "$SRC"
        if ! git -C "$SRC" fetch --depth 1 origin "$REF" 2>/dev/null; then
            warn "取不到 $REF，使用 master"
            REF=master
        fi
        git -C "$SRC" checkout -q --detach FETCH_HEAD
        REF="$(git -C "$SRC" rev-parse --short HEAD)"
        printf '%s' "$REF" > "$SRC/.source-ref"
    fi
    rm -rf "$TMP"
fi

REF_SHA="$REF"
if [ -d "$SRC/.git" ]; then
    REF_SHA="$(git -C "$SRC" rev-parse --short HEAD)"
fi
say "源码提交：$REF_SHA"

# ── 2. 配置（运行期派发，不写死构建机指令集）──────────────────
CMAKE_ARGS=(
    -DCMAKE_BUILD_TYPE=Release
    -DGGML_NATIVE=OFF
    -DGGML_CPU_ALL_VARIANTS=ON
    -DGGML_BACKEND_DL=ON
    -DBUILD_SHARED_LIBS=ON
    -DLLAMA_CURL=OFF
    -DLLAMA_BUILD_TESTS=OFF
    -DLLAMA_BUILD_EXAMPLES=OFF
    -DLLAMA_BUILD_TOOLS=ON          # 新版 llama-server 在 tools/ 下，关掉 tools 会没有这个目标
    -DLLAMA_BUILD_SERVER=ON
    -DCMAKE_INSTALL_RPATH='$ORIGIN;$ORIGIN/lib'
    -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON
    -DGGML_VULKAN="$VULKAN"
)
say "cmake 配置（Vulkan=$VULKAN）"
cmake -S "$SRC" -B "$BUILD" "${CMAKE_ARGS[@]}"

say "编译 llama-server（-j$JOBS）"
cmake --build "$BUILD" --target llama-server -j "$JOBS"

# ── 3. 收集产物：主程序 + 同目录 / 子目录运行库 ───────────────
SERVER="$(find "$BUILD" -maxdepth 3 -type f -name 'llama-server' | head -n1)"
[ -n "$SERVER" ] || die "构建完成但找不到 llama-server"
SERVER_DIR="$(dirname "$SERVER")"

mkdir -p "$DEST"
cp -a "$SERVER" "$DEST/llama-server"

copy_libs() {
    local from="$1"
    [ -d "$from" ] || return 0
    # ggml 只会在"可执行文件目录 / 当前目录"找 libggml-*.so，
    # 所以运行库和 CPU 变体统一平铺到 DEST，不放子目录。
    # 注意不能加 -type f：libllama-common.so.1 这类是符号链接，加了会漏掉，
    # 结果主程序运行时找不到 so.1（只能找到 so.1.0.0）。
    find "$from" -maxdepth 1 \( -name '*.so' -o -name '*.so.*' \) \
        -exec cp -a {} "$DEST/" \;
}
copy_libs "$SERVER_DIR"
copy_libs "$BUILD/bin"
copy_libs "$BUILD/lib"
chmod +x "$DEST/llama-server"

# ── 4. 自检：二进制能跑、能列出设备、带上 VNNI 变体 ────────────
say "自检：--version"
"$DEST/llama-server" --version 2>&1 | head -n 3 || die "llama-server 无法执行"

say "自检：--list-devices"
"$DEST/llama-server" --list-devices 2>&1 | head -n 10 || true

if [ "$ARCH" = "x86_64" ]; then
    VARIANT_LIBS="$(cd "$DEST" && ls libggml-cpu-*.so 2>/dev/null | tr '\n' ' ')"
    VARIANTS="$(cat "$DEST"/*.so* 2>/dev/null \
        | strings 2>/dev/null | grep -oiE 'avx512_vnni|avx_vnni|amx_int8|amx_bf16' \
        | tr '[:upper:]' '[:lower:]' | sort -u | tr '\n' ' ')"
    [ -n "$VARIANT_LIBS" ] && printf '  CPU 变体库：%s\n' "$VARIANT_LIBS"
    if [ -n "$VARIANTS" ]; then
        printf '  指令集变体：%s\n' "$VARIANTS"
    else
        warn "产物里没找到 VNNI/AMX 变体字符串，运行期可能仍在用基线内核"
    fi
fi

{
    echo "llama.cpp commit: $REF_SHA"
    echo "built: $(date -Is) on $(uname -sr)"
    echo "cmake: ${CMAKE_ARGS[*]}"
    echo "artifacts:"
    ls -1 "$DEST" | sed 's/^/  /'
} > "$DEST/BUILD-INFO.txt"

say "完成 → $DEST"
