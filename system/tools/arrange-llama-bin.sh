#!/usr/bin/env bash
#
#  Zaiyi CarOS —— 推理引擎产物归位（make-image.sh / make-vm.sh 共用）
#
#  运行期 AiService 在 models/llm/bin/<arch>/llama-server 找推理引擎。
#  新版 llama.cpp 用 GGML_CPU_ALL_VARIANTS + GGML_BACKEND_DL 构建时会拆出
#  同目录运行库（libggml-cpu-*.so 等 CPU 变体、Vulkan 后端），必须跟主程序
#  一起归位，只搬单个 llama-server 会导致启动时 dlopen 失败。
#
#  兼容三种仓库状态：
#    1) 已是新布局：bin/<arch>/llama-server 存在 → 只补执行权限
#    2) 旧布局单文件：bin/llama-server → 按 ELF 头判断架构后挪进 bin/<arch>/
#    3) 单文件 + 同目录 *.so / lib/ → 一起挪进去
#
#  用法：source tools/arrange-llama-bin.sh
#        arrange_llama_bin <llm/bin 目录> <目标架构 x86_64|aarch64> [quiet]

arrange_llama_bin() {
    local dir="$1" target="${2:-$(uname -m)}" quiet="${3:-}"
    local log=echo
    [ -n "$quiet" ] && log=:
    [ -d "$dir" ] || return 0

    if [ -f "$dir/llama-server" ]; then
        local hex arch="" f
        hex="$(od -An -j18 -N2 -tx1 "$dir/llama-server" | tr -d ' \n')"
        case "$hex" in
            3e00) arch=x86_64 ;;
            b700) arch=aarch64 ;;
        esac
        if [ -z "$arch" ]; then
            $log "  ! llama-server 不是可识别的 ELF，保留原位"
        else
            mkdir -p "$dir/$arch"
            mv "$dir/llama-server" "$dir/$arch/llama-server"
            # 动态后端 / 运行库（CPU 变体、Vulkan 后端等）
            for f in "$dir"/*.so "$dir"/*.so.*; do
                [ -e "$f" ] || continue
                mv "$f" "$dir/$arch/"
            done
            if [ -d "$dir/lib" ] && [ ! -d "$dir/$arch/lib" ]; then
                mv "$dir/lib" "$dir/$arch/lib"
            fi
            $log "  llama-server($arch) → bin/$arch/"
            [ "$arch" = "$target" ] || \
                $log "  ! 注意：llama-server 是 $arch 版，目标架构 $target 的本机 AI 将不可用"
        fi
    fi

    # 已有新布局时也统一补权限（解压 / 拷贝可能丢执行位或读权限）
    for f in "$dir"/*/llama-server; do
        [ -e "$f" ] || continue
        chmod +x "$f" 2>/dev/null || true
    done
    for d in "$dir"/*/lib; do
        [ -d "$d" ] || continue
        chmod -R a+rX "$d" 2>/dev/null || true
    done
    return 0
}
