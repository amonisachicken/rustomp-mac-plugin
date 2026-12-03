#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# 把**已经构建好的**插件产物打成 macOS 安装包（`.pkg`，双击 → 安装器 → 输密码）。
#
#   ./scripts/build-pkg.sh [--variants "mono stereo"] [--formats "au vst3 clap"]
#                          [--version X.Y.Z] [--out DIR] [--manifest-dir DIR] [--identifier ID]
#
# - 输入：<manifest-dir>/artifacts-<variant>.txt（默认 build/；由 scripts/build-variant.sh 写）
# - 产物：<slug>-<version>-macOS-universal.pkg
#     安装位置是**系统级** /Library/Audio/Plug-Ins/{Components,VST3,CLAP}
#     （安装器需要管理员密码；想免密码请用 `--format dmg` 或 `--format tarxz`）
#
# 为什么系统级：`pkgbuild --install-location` 必须是**绝对路径**，写不进 `$HOME`。
# 商业插件安装包都是这个路子；我们另外保留 DMG / tar.xz 两条"用户级"通道。
#
# 输出：pkg 的绝对路径，**stdout 一行**；日志走 stderr。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VARIANTS_STR=""
FORMATS_STR="au vst3 clap"
OUT_DIR=""
MANIFEST_DIR="$ROOT/build"
VERSION_OVERRIDE=""
IDENTIFIER_OVERRIDE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --variants) VARIANTS_STR="${2:?--variants 需要参数}"; shift 2 ;;
        --formats)  FORMATS_STR="${2:?--formats 需要参数}";  shift 2 ;;
        --out)      OUT_DIR="${2:?--out 需要参数}";          shift 2 ;;
        --manifest-dir) MANIFEST_DIR="${2:?--manifest-dir 需要参数}"; shift 2 ;;
        --version)  VERSION_OVERRIDE="${2:?--version 需要参数}"; shift 2 ;;
        --identifier) IDENTIFIER_OVERRIDE="${2:?--identifier 需要参数}"; shift 2 ;;
        -h|--help)  sed -n '3,18p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
    case "$v" in mono|stereo) ;; *) die "pkg 只支持 mono / stereo（收到 ${v}）" ;; esac
done
for f in $FORMATS_STR; do
    case "$f" in au|vst3|clap) ;; *) die "不支持的 payload format：${f}（au|vst3|clap）" ;; esac
done

for tool in pkgbuild productbuild pkgutil; do
    command -v "$tool" >/dev/null 2>&1 || die "没有 ${tool}（macOS 系统自带；pkg 需要它）"
done

VERSION="${VERSION_OVERRIDE:-$(plugin_version "$PLUGIN_DIR")}"
BASENAME="$(release_basename "$PLUGIN_NAME" "$VERSION")"
PKG_ID="${IDENTIFIER_OVERRIDE:-${AU_BUNDLE_ID:-com.example.${PLUGIN_PACKAGE}}}"

OUT_DIR="${OUT_DIR:-$ROOT/build/pkg}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
PKG="$OUT_DIR/${BASENAME}.pkg"

STAGE="$(mktemp -d "$OUT_DIR/stage.XXXXXX")"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT

# ---------------------------------------------------------------- 1. 收集产物
log "==> 收集产物（variants: ${VARIANTS_STR}；formats: ${FORMATS_STR}）"
PAYLOAD="$STAGE/payload"
mkdir -p "$PAYLOAD"
# 系统级安装点：pkgbuild 的 --install-location 是 /，所以 root 里要带完整路径
INSTALL_ROOT="$PAYLOAD/Library/Audio/Plug-Ins"
mkdir -p "$INSTALL_ROOT"
n="$(payload_collect "$INSTALL_ROOT" "$VARIANTS_STR" "$FORMATS_STR" "$MANIFEST_DIR")"
log "    共 ${n} 个 bundle → ${INSTALL_ROOT#"$PAYLOAD"}"

# ---------------------------------------------------------------- 2. component pkg
log "==> pkgbuild（identifier=${PKG_ID}）"
COMPONENT_PKG="$STAGE/component.pkg"
pkgbuild --quiet \
    --root "$PAYLOAD" \
    --identifier "$PKG_ID" \
    --version "$VERSION" \
    --install-location "/" \
    --ownership recommended \
    "$COMPONENT_PKG" >&2 \
    || die "pkgbuild 失败"

# ---------------------------------------------------------------- 3. 欢迎/说明 + 发行版描述
RES="$STAGE/resources"
mkdir -p "$RES"
cat > "$RES/welcome.html" <<EOF
<!DOCTYPE html><html><head><meta charset="utf-8"></head><body>
<h2>${PLUGIN_NAME}</h2>
<p>${PLUGIN_VENDOR} 出品的音频插件，安装后可在 AUv2 / VST3 / CLAP 宿主中使用。</p>
<p>插件会被安装到 <code>/Library/Audio/Plug-Ins/</code>（全机可用，安装时需要管理员密码）。</p>
</body></html>
EOF
cat > "$RES/readme.html" <<EOF
<!DOCTYPE html><html><head><meta charset="utf-8"></head><body>
<h3>安装内容</h3>
<ul>
  <li>AUv2 → <code>/Library/Audio/Plug-Ins/Components/</code></li>
  <li>VST3 → <code>/Library/Audio/Plug-Ins/VST3/</code></li>
  <li>CLAP → <code>/Library/Audio/Plug-Ins/CLAP/</code></li>
</ul>
<h3>安装之后</h3>
<p>完全退出宿主（Logic / Reaper / Ableton 等）再重新打开，让它重新扫描插件。</p>
<p>若 Logic 里分类或名字不对（旧缓存），先退出 Logic，再删掉它的 AU 缓存条目：</p>
<pre>plutil -remove "aufx-&lt;subtype&gt;-${AU_MANUFACTURER}" ~/Library/Preferences/com.apple.logic10.plist
killall cfprefsd</pre>
<h3>已知边界</h3>
<ul>
  <li>本包是 <b>ad-hoc 签名</b>：没有 Developer ID 与公证，首次装载可能要在
      “系统设置 → 隐私与安全性”里放行。</li>
  <li>想<b>免管理员、只装当前用户</b>：请用 <code>.dmg</code> 或 <code>.tar.xz</code> 分发包。</li>
  <li>同一台机器不要同时保留新旧两个同身份插件（宿主可能扫到重复）。</li>
</ul>
</body></html>
EOF

cat > "$STAGE/distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="1">
  <title>${PLUGIN_NAME} ${VERSION}</title>
  <organization>${PKG_ID}</organization>
  <options customize="never" require-scripts="false" hostArchitectures="x86_64,arm64"/>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <welcome file="welcome.html" mime-type="text/html"/>
  <readme file="readme.html" mime-type="text/html"/>
  <pkg-ref id="${PKG_ID}"/>
  <choices-outline><line choice="default"><line choice="${PKG_ID}"/></line></choices-outline>
  <!-- 必须照 productbuild 的 synthesize 子命令生成的形状：默认 choice 留空，另起一个
       visible="false" 的 choice 装 pkg-ref。把 pkg-ref 塞进 default 里会【静默】
       产出一个没有 payload 的 pkg（实测只有 2 KB）。 -->
  <choice id="default"/>
  <choice id="${PKG_ID}" visible="false">
    <pkg-ref id="${PKG_ID}"/>
  </choice>
  <pkg-ref id="${PKG_ID}" version="${VERSION}" onConclusion="none">component.pkg</pkg-ref>
</installer-gui-script>
EOF

# ---------------------------------------------------------------- 4. productbuild
log "==> productbuild"
rm -f "$PKG"
productbuild --quiet \
    --distribution "$STAGE/distribution.xml" \
    --resources "$RES" \
    --package-path "$STAGE" \
    "$PKG" >&2 \
    || die "productbuild 失败"

# ---------------------------------------------------------------- 5. 签名（可选）
if [ -n "${MACOS_INSTALLER_IDENTITY:-}" ]; then
    log "==> productsign（${MACOS_INSTALLER_IDENTITY}）"
    SIGNED="$STAGE/signed.pkg"
    productsign --sign "$MACOS_INSTALLER_IDENTITY" "$PKG" "$SIGNED" >&2 \
        || die "productsign 失败（证书名对吗？security find-identity -p basic -v 看）"
    mv "$SIGNED" "$PKG"
else
    log "    （未设置 MACOS_INSTALLER_IDENTITY：产出未签名 pkg）"
fi

# ---------------------------------------------------------------- 6. 自检
[ -f "$PKG" ] || die "pkg 没生成：$PKG"
LISTING="$(pkgutil --payload-files "$PKG" 2>/dev/null || true)"
[ -n "$LISTING" ] || die "pkg 读不出 payload（pkgutil --payload-files 失败）"
missing=0
while IFS= read -r want; do
    case "$LISTING" in
        *"$want"*) ;;
        *) log "    ✗ payload 里缺：$want"; missing=1 ;;
    esac
done <<EOF
$(cd "$INSTALL_ROOT" && find . -maxdepth 2 -mindepth 2 -type d | sed 's|^\./||')
EOF
[ "$missing" = "0" ] || die "pkg 内容不完整（见上面缺什么）"

# 再解一层：确认 payload 真的能落到 /Library/Audio/Plug-Ins/<Dir>/<bundle>（不是空壳 pkg）。
# 注意**不能按名字数 bundle**：AUv2 的 `.component` 里嵌着一个 `.clap`（clap-wrapper 的设计），
# 按 `-name "*.clap"` 数会多出两个。这里逐条比对"期望的相对路径是否存在"。
FULL="$STAGE/expanded"
if pkgutil --expand-full "$PKG" "$FULL" >/dev/null 2>&1; then
    EXPANDED_PAYLOAD="$(find "$FULL" -maxdepth 4 -type d -name Payload -path "*/component.pkg/*" | head -1)"
    [ -n "$EXPANDED_PAYLOAD" ] || die "pkg 里找不到 component.pkg/Payload —— 空壳 pkg（distribution.xml 结构写错了？）"
    # payload 里带着安装点前缀（Library/Audio/Plug-Ins/…），从 INSTALL_ROOT 推出来，
    # 不硬编码 macOS 的插件目录结构
    REL_PREFIX="${INSTALL_ROOT#"$PAYLOAD"/}"
    EXPANDED_ROOT="$EXPANDED_PAYLOAD/$REL_PREFIX"
    [ -d "$EXPANDED_ROOT" ] || die "pkg 里没有 ${REL_PREFIX} —— 安装点不对"
    miss=0
    while IFS= read -r rel; do
        [ -e "$EXPANDED_ROOT/$rel" ] || { log "    ✗ payload 里缺：$rel"; miss=1; }
    done < <(cd "$INSTALL_ROOT" && find . -mindepth 2 -maxdepth 2 | sed 's|^\./||')
    [ "$miss" = "0" ] || die "pkg 的 payload 与构建产物不一致（见上面缺什么）"
    log "    payload 自检：${n} 个 bundle 落在 /Library/Audio/Plug-Ins/ ✓"
else
    log "    （pkgutil --expand-full 不可用，跳过 payload 解包自检）"
fi

log "    $(du -h "$PKG" | awk '{print $1}')  ${PKG}"
pkgutil --check-signature "$PKG" 2>/dev/null | sed -n '1,2p' | sed 's/^/    /' >&2 || true

printf '%s\n' "$PKG"
