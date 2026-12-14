#!/bin/bash
# 烧录工具 · 构建脚本
# 用法: bash src/build.sh
# 产物: ../烧录工具.app（含自绘 SVG 图标，ad-hoc 签名，可双击运行）

set -euo pipefail

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$(cd "$SRC_DIR/.." && pwd)"
BUNDLE="$OUT_DIR/烧录工具.app"
BUILD_DIR="$OUT_DIR/build"
BIN="$BUILD_DIR/STLinkFlasher"
SVG="$SRC_DIR/AppIcon.svg"
ICONSET="$BUILD_DIR/AppIcon.iconset"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

echo "[1/6] 编译 Swift 源码（arm64 / macOS 13+）"
mkdir -p "$BUILD_DIR"
swiftc -O -target arm64-apple-macos13.0 \
    -framework SwiftUI -framework AppKit \
    "$SRC_DIR"/*.swift -o "$BIN"

# --- SVG → PNG 渲染器（自动选择可用方案） ---
render_png() {
    local size="$1"
    local out="$2"
    rm -f "$out"
    if command -v rsvg-convert >/dev/null 2>&1; then
        rsvg-convert -w "$size" -h "$size" "$SVG" -o "$out" >/dev/null 2>&1 || true
    fi
    if [ ! -s "$out" ] && python3 -c "import cairosvg" >/dev/null 2>&1; then
        python3 - "$SVG" "$out" "$size" <<'PY' >/dev/null 2>&1 || true
import sys, cairosvg
cairosvg.svg2png(url=sys.argv[1], write_to=sys.argv[2],
                 output_width=int(sys.argv[3]), output_height=int(sys.argv[3]))
PY
    fi
    if [ ! -s "$out" ] && [ -x "$CHROME" ]; then
        "$CHROME" --headless=new --disable-gpu --hide-scrollbars \
            --force-device-scale-factor=1 --default-background-color=00000000 \
            --window-size="$size,$size" --screenshot="$out" \
            "file://$SVG" >/dev/null 2>&1 || true
        [ -s "$out" ] || "$CHROME" --headless --disable-gpu --hide-scrollbars \
            --force-device-scale-factor=1 --default-background-color=00000000 \
            --window-size="$size,$size" --screenshot="$out" \
            "file://$SVG" >/dev/null 2>&1 || true
    fi
    if [ ! -s "$out" ]; then
        local tmpdir="$BUILD_DIR/ql"
        mkdir -p "$tmpdir"
        qlmanage -t -s "$size" -o "$tmpdir" "$SVG" >/dev/null 2>&1 || true
        [ -s "$tmpdir/AppIcon.svg.png" ] && mv -f "$tmpdir/AppIcon.svg.png" "$out"
    fi
    if [ ! -s "$out" ]; then
        echo "!! 图标渲染失败（尺寸 $size），请安装 rsvg-convert 或 cairosvg 后重试" >&2
        return 1
    fi
    sips -s format png "$out" --out "$out" >/dev/null 2>&1 || true
}

echo "[2/6] 渲染 SVG 图标并生成 AppIcon.icns"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
MASTER="$BUILD_DIR/AppIcon-1024.png"
render_png 1024 "$MASTER"
[ -s "$MASTER" ] || { echo "!! 主图标渲染失败" >&2; exit 1; }

# 由 1024 主图等比缩放生成各尺寸（小尺寸直接渲染易受渲染器最小画布限制）
make_size() {
    local size="$1"
    local out="$2"
    if [ "$size" -eq 1024 ]; then
        cp -f "$MASTER" "$out"
    else
        sips -z "$size" "$size" "$MASTER" --out "$out" >/dev/null 2>&1
    fi
    [ -s "$out" ] || { echo "!! 生成图标失败: $out" >&2; exit 1; }
}

make_size 16   "$ICONSET/icon_16x16.png"
make_size 32   "$ICONSET/icon_16x16@2x.png"
make_size 32   "$ICONSET/icon_32x32.png"
make_size 64   "$ICONSET/icon_32x32@2x.png"
make_size 128  "$ICONSET/icon_128x128.png"
make_size 256  "$ICONSET/icon_128x128@2x.png"
make_size 256  "$ICONSET/icon_256x256.png"
make_size 512  "$ICONSET/icon_256x256@2x.png"
make_size 512  "$ICONSET/icon_512x512.png"
make_size 1024 "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$BUILD_DIR/AppIcon.icns"

echo "[3/6] 组装 App Bundle"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp -f "$BIN" "$BUNDLE/Contents/MacOS/STLinkFlasher"
cp -f "$SRC_DIR/Info.plist" "$BUNDLE/Contents/Info.plist"
cp -f "$BUILD_DIR/AppIcon.icns" "$BUNDLE/Contents/Resources/AppIcon.icns"
cp -f "$SVG" "$BUNDLE/Contents/Resources/AppIcon.svg"
printf 'APPL????' > "$BUNDLE/Contents/PkgInfo"
chmod +x "$BUNDLE/Contents/MacOS/STLinkFlasher"

echo "[4/6] ad-hoc 签名"
codesign --force --deep --sign - "$BUNDLE"

echo "[5/6] 校验签名"
codesign --verify --verbose=2 "$BUNDLE" 2>&1 || true

echo "[6/6] 校验图标资源"
/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$BUNDLE/Contents/Info.plist"
ls -lh "$BUNDLE/Contents/Resources/"

echo "构建完成: $BUNDLE"
