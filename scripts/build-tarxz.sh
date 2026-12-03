#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# 把**已经构建好的**插件产物打成可分发归档 `.tar.xz`（LZMA2）。
#
#   ./scripts/build-tarxz.sh [--variants "mono stereo"] [--formats "au vst3 clap"]
#                            [--version X.Y.Z] [--out DIR] [--manifest-dir DIR]
#
# - 输入：<manifest-dir>/artifacts-<variant>.txt（默认 build/；由 scripts/build-variant.sh 写）
# - 产物：<slug>-<version>-macOS-universal.tar.xz（+ 同名 .sha256）
#     里面是：
#       Components/<name>.component   AUv2
#       VST3/<name>.vst3              VST3
#       CLAP/<name>.clap              CLAP
#       install.sh                    三重选项：默认装**当前用户**（免密码）
#       README.txt                    安装 / 排障 / 边界
#
# 和 DMG 的区别：DMG 是"双击就装"的图形壳，tar.xz 是给 CI / 命令行 / 分发镜像用的
# 纯归档（体积更小、可 SHA256 校验、能在任何 macOS 上用 `tar -xJf` 解开）。
#
# 输出：tar.xz 的绝对路径，**stdout 一行**；日志走 stderr。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VARIANTS_STR=""
FORMATS_STR="au vst3 clap"
OUT_DIR=""
MANIFEST_DIR="$ROOT/build"
VERSION_OVERRIDE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --variants) VARIANTS_STR="${2:?--variants 需要参数}"; shift 2 ;;
        --formats)  FORMATS_STR="${2:?--formats 需要参数}";  shift 2 ;;
        --out)      OUT_DIR="${2:?--out 需要参数}";          shift 2 ;;
        --manifest-dir) MANIFEST_DIR="${2:?--manifest-dir 需要参数}"; shift 2 ;;
        --version)  VERSION_OVERRIDE="${2:?--version 需要参数}"; shift 2 ;;
        -h|--help)  sed -n '3,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "未知参数：$1（--help）" >&2; exit 2 ;;
    esac
done

log()  { printf '%s\n' "$*" >&2; }
die()  { printf '✗ %s\n' "$*" >&2; exit 1; }

# shellcheck source=./plugin-env.sh
source "$ROOT/scripts/plugin-env.sh"
# shellcheck source=./lib-payload.sh
source "$ROOT/scripts/lib-payload.sh"

VARIANTS_STR="${VARIANTS_STR:-${BUILD_VARIANTS:-mono stereo}}"
[ -n "$VARIANTS_STR" ] || die "没有变体（--variants 或 manifest 的 [build] variants 都为空）"
for v in $VARIANTS_STR; do
    case "$v" in mono|stereo) ;; *) die "tar.xz 只支持 mono / stereo（收到 ${v}）" ;; esac
done
for f in $FORMATS_STR; do
    case "$f" in au|vst3|clap) ;; *) die "不支持的 payload format：${f}（au|vst3|clap）" ;; esac
done

for tool in tar xz shasum; do
    command -v "$tool" >/dev/null 2>&1 || die "没有 ${tool}（tar/xz/shasum 都是 macOS 自带；异常）"
done
# bsdtar 需要 -J（xz）；GNU tar 需要 --xz。两边的 macOS 都自带 bsdtar。
tar --help 2>&1 | grep -q -- "-J" || die "这个 tar 不支持 -J（xz）；需要 macOS 自带 bsdtar"

VERSION="${VERSION_OVERRIDE:-$(plugin_version "$PLUGIN_DIR")}"
BASENAME="$(release_basename "$PLUGIN_NAME" "$VERSION")"

OUT_DIR="${OUT_DIR:-$ROOT/build/tarxz}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
ARCHIVE="$OUT_DIR/${BASENAME}.tar.xz"

STAGE="$(mktemp -d "$OUT_DIR/stage.XXXXXX")"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT

# ---------------------------------------------------------------- 1. 收集产物
log "==> 收集产物（variants: ${VARIANTS_STR}；formats: ${FORMATS_STR}）"
mkdir -p "$STAGE"
n="$(payload_collect "$STAGE" "$VARIANTS_STR" "$FORMATS_STR" "$MANIFEST_DIR")"
log "    共 ${n} 个 bundle"

# ---------------------------------------------------------------- 2. 安装脚本
# 注意 heredoc 用 'EOF'：$HOME 等要在**用户机器上**展开，不能在这里展开
cat > "$STAGE/install.sh" <<'EOF'
#!/bin/bash
# 安装本归档里的插件。
#
#   ./install.sh             装到**当前用户**（~/Library/Audio/Plug-Ins，免管理员密码）
#   ./install.sh --system    装到**全机**（/Library/Audio/Plug-Ins，需要 sudo）
#   ./install.sh --dry-run   只打印会做什么
set -euo pipefail
cd "$(dirname "$0")"

SYSTEM=0
DRY=0
for a in "$@"; do
    case "$a" in
        --system) SYSTEM=1 ;;
        --dry-run) DRY=1 ;;
        -h|--help) sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "未知参数：$a（--help）" >&2; exit 2 ;;
    esac
done

if [ "$SYSTEM" = "1" ]; then
    DEST="/Library/Audio/Plug-Ins"
    SUDO="sudo"
else
    DEST="$HOME/Library/Audio/Plug-Ins"
    SUDO=""
fi

installed=0
for d in Components VST3 CLAP; do
    src="$d"
    [ -d "$src" ] || continue
    for item in "$src"/*; do
        [ -e "$item" ] || continue
        name="$(basename "$item")"
        target="$DEST/$d/$name"
        if [ "$DRY" = "1" ]; then
            echo "  [dry-run] rm -rf $target && cp -R $item $DEST/$d/"
        else
            $SUDO mkdir -p "$DEST/$d"
            $SUDO rm -rf "$target"
            $SUDO cp -R "$item" "$DEST/$d/"
            echo "  已安装：$target"
        fi
        installed=$((installed + 1))
    done
done

[ "$installed" -gt 0 ] || { echo "✗ 归档里没有可安装的插件" >&2; exit 1; }
[ "$DRY" = "1" ] && exit 0

# 让系统重新扫描 AU（没有权限时忽略；重启宿主/系统也能生效）
killall -9 AudioComponentRegistrar 2>/dev/null || true

echo
echo "完成（${installed} 个 bundle → ${DEST}）。"
echo "请完全退出并重新打开宿主（Logic 等）后再扫描插件。"
EOF
chmod +x "$STAGE/install.sh"

# ---------------------------------------------------------------- 3. README
RESET_LINES=""
for v in $VARIANTS_STR; do
    case "$v" in
        mono)   subtype="$AU_SUBTYPE_MONO" ;;
        stereo) subtype="$AU_SUBTYPE_STEREO" ;;
    esac
    [ -n "$subtype" ] || continue
    RESET_LINES="${RESET_LINES}  plutil -remove \"aufx-${subtype}-${AU_MANUFACTURER}\" ~/Library/Preferences/com.apple.logic10.plist
"
done

cat > "$STAGE/README.txt" <<EOF
${PLUGIN_NAME} ${VERSION}（${PLUGIN_VENDOR}） —— macOS universal（x86_64 + arm64）

归档里有什么
  Components/    AUv2 插件（.component）
  VST3/          VST3 插件（.vst3）
  CLAP/          CLAP 插件（.clap）
  install.sh     安装脚本（默认装当前用户，免管理员密码）
  README.txt     本文件

安装
  ./install.sh                # 当前用户：~/Library/Audio/Plug-Ins（推荐）
  ./install.sh --system       # 全机：/Library/Audio/Plug-Ins（需要 sudo）
  ./install.sh --dry-run      # 只看会做什么

也可以手动把对应目录里的 bundle 拖到：
  ~/Library/Audio/Plug-Ins/Components   （AUv2）
  ~/Library/Audio/Plug-Ins/VST3         （VST3）
  ~/Library/Audio/Plug-Ins/CLAP         （CLAP）

装完请**完全退出**并重新打开宿主。若 Logic 里分类/名字不对（缓存），
先退出 Logic，再执行（终端）：

${RESET_LINES}  killall cfprefsd

已知边界
  - 本包是 **ad-hoc 签名**，没有 Developer ID 与公证；首次打开可能需要在
    “系统设置 → 隐私与安全性”里允许。
  - 想用图形化安装包（安装器 + 密码）请下载同版本的 .pkg；
    想双击装的镜像请下载 .dmg。
  - 同一台机器请勿同时保留旧版与新版的同一个插件身份（宿主可能扫到重复插件）。
EOF

# ---------------------------------------------------------------- 4. 生成 tar.xz
log "==> tar -cJf（LZMA2）"
rm -f "$ARCHIVE"
# COPYFILE_DISABLE=1：不要 AppleDouble（._xxx）垃圾；--no-xattrs：扩展属性不进归档
# （代码签名在 bundle 内部的 _CodeSignature 里，不依赖 xattr）
( cd "$STAGE" && COPYFILE_DISABLE=1 tar --no-xattrs -cJf "$ARCHIVE" . ) >&2 \
    || die "tar 打包失败"

# ---------------------------------------------------------------- 5. 自检
[ -f "$ARCHIVE" ] || die "归档没生成：$ARCHIVE"
tar -tJf "$ARCHIVE" >/dev/null 2>&1 || die "归档校验失败（tar -t 读不出来）：$ARCHIVE"
LISTING="$(tar -tJf "$ARCHIVE")"
missing=0
while IFS= read -r want; do
    case "$LISTING" in
        *"$want"*) ;;
        *) log "    ✗ 归档里缺：$want"; missing=1 ;;
    esac
done <<EOF
$(cd "$STAGE" && find . -maxdepth 2 -mindepth 2 -type d | sed 's|^\./||')
EOF
case "$LISTING" in
    *install.sh*) ;;
    *) log "    ✗ 归档里缺：install.sh"; missing=1 ;;
esac
[ "$missing" = "0" ] || die "归档内容不完整（见上面缺什么）"

SUM="$ARCHIVE.sha256"
( cd "$OUT_DIR" && shasum -a 256 "$(basename "$ARCHIVE")" > "$(basename "$SUM")" ) >&2 \
    || die "sha256 生成失败"

log "    $(du -h "$ARCHIVE" | awk '{print $1}')  ${ARCHIVE}"
log "    $(cat "$SUM")"

printf '%s\n' "$ARCHIVE"
printf '%s\n' "$SUM"
