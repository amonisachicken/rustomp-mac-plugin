#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# **payload 收集的公共实现**：供 build-dmg.sh / build-pkg.sh / build-tarxz.sh 共用。
#
#   source scripts/lib-payload.sh
#   n="$(payload_collect "$STAGE" "mono stereo" "au vst3 clap" "$ROOT/build")"
#
# 输入：`<manifest-dir>/artifacts-<variant>.txt`（由 scripts/build-variant.sh 写，
#       每行一个绝对路径：.component / .vst3 / .clap）
# 输出：`$STAGE/{Components,VST3,CLAP}/<bundle>`，stdout 打印收集到的个数。
#
# 为什么要抽出来：DMG / pkg / tar.xz 三种"分发包"的 payload 规则必须**逐字节一致**，
# 否则同一个插件在三种包里会装出不同内容（历史上 DMG 与安装脚本就曾各写一套）。
set -euo pipefail

_lp_log() { printf '%s\n' "$*" >&2; }
_lp_die() { printf '✗ %s\n' "$*" >&2; exit 1; }

# payload_collect <stage_dir> <variant 列表串> <format 列表串> <manifest_dir>
payload_collect() {
    local stage="$1" variants="$2" formats="$3" manifest_dir="$4"
    local found=0 v p base kind dest man
    for v in $variants; do
        man="$manifest_dir/artifacts-${v}.txt"
        [ -f "$man" ] || _lp_die "缺产物清单：$man（先构建变体 ${v}：./scripts/build-variant.sh ${v}）"
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            base="$(basename "$p")"
            case "$base" in
                *.component) kind=au;   dest="$stage/Components/$base" ;;
                *.vst3)      kind=vst3; dest="$stage/VST3/$base" ;;
                *.clap)      kind=clap; dest="$stage/CLAP/$base" ;;
                *) continue ;;
            esac
            case " $formats " in
                *" $kind "*) ;;
                *) continue ;;
            esac
            [ -e "$p" ] || _lp_die "清单里的产物不存在：$p"
            mkdir -p "$(dirname "$dest")"
            # -R 保留 bundle 里的可执行位；签名在 bundle 内部，不需要额外步骤
            rm -rf "$dest"
            cp -R "$p" "$dest"
            _lp_log "    + $(basename "$(dirname "$dest")")/$base"
            found=$((found + 1))
        done < "$man"
    done
    [ "$found" -gt 0 ] || _lp_die "没有可打包的产物（检查 --variants / --formats 与构建清单）"
    printf '%s\n' "$found"
}

# plugin_version <plugin_dir>：插件版本（发布名里用）。
# 依次找 `[workspace.package] version`、`[package] version`；都读不到就退回 0.1.0。
plugin_version() {
    python3 - "$1/Cargo.toml" <<'PY'
import re, sys
try:
    text = open(sys.argv[1], encoding="utf-8").read()
except OSError:
    print("0.1.0"); raise SystemExit
for sect in ("workspace.package", "package"):
    m = re.search(rf"^\[{re.escape(sect)}\][\s\S]*?^version\s*=\s*\"([^\"]+)\"",
                  text, re.M)
    if m:
        print(m.group(1)); raise SystemExit
print("0.1.0")
PY
}

# 发布名里的 slug：插件名去掉空格（"Sparklin Tube Boost" → "SparklinTubeBoost"）。
plugin_slug() { printf '%s' "$1" | tr -d '[:space:]'; }

# 分发归档/安装包的文件名骨架：<slug>-<version>-macOS-universal
release_basename() { printf '%s-%s-macOS-universal' "$(plugin_slug "$1")" "$2"; }
