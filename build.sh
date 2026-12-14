#!/bin/bash
# 烧录工具 · 构建脚本
# 用法: bash src/build.sh [--with-toolchain|--no-toolchain]
#   --with-toolchain  强制要求内置 STM32CubeProgrammer 工具链，系统未安装则报错退出
#   --no-toolchain    跳过内置工具链，产出轻量 app（需用户自行安装 STM32CubeProgrammer）
#   默认              系统已安装则打包内置工具链，未安装则仅警告并继续
# 产物: ../烧录工具.app（含自绘 SVG 图标，ad-hoc 签名，可双击运行）

set -euo pipefail

TOOLCHAIN_MODE="auto"   # auto | require | skip
for arg in "$@"; do
    case "$arg" in
        --with-toolchain) TOOLCHAIN_MODE="require" ;;
        --no-toolchain)   TOOLCHAIN_MODE="skip" ;;
        -h|--help)
            sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "!! 未知参数: ${arg}（可用: --with-toolchain / --no-toolchain）" >&2
            exit 2
            ;;
    esac
done

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$(cd "$SRC_DIR/.." && pwd)"
BUNDLE="$OUT_DIR/烧录工具.app"
BUILD_DIR="$OUT_DIR/build"
BIN="$BUILD_DIR/STLinkFlasher"
SVG="$SRC_DIR/AppIcon.svg"
ICONSET="$BUILD_DIR/AppIcon.iconset"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

# --- 内置工具链（STM32_Programmer_CLI + 运行时依赖） ---
# 清单经可行性验证：7 个可执行/动态库 + 5 个 Qt framework + FlashLoader 目录，约 57 MB
# FlashLoader 是烧写算法目录，必须完整复制，否则 -e/-w 无法工作
TOOLCHAIN_DIR="$BUNDLE/Contents/Resources/toolchain"
TOOLCHAIN_FILES=(
    "STM32_Programmer_CLI"
    "libCubeProgrammer_API.dylib"
    "libFileManager.dylib"
    "libcrypto.3.dylib"
    "libusb-1.0.0.dylib"
    "libSTLinkUSBDriver.dylib"
    "libhsmp11.dylib"
)
TOOLCHAIN_FRAMEWORKS=("QtCore" "QtNetwork" "QtQml" "QtSerialPort" "QtXml")

# 探测系统 STM32CubeProgrammer 的 bin 目录（优先官方默认路径，其次常见布局，最后 /Applications 内查找）
detect_toolchain_bin() {
    local candidates=(
        "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin"
        "/Applications/STMicroelectronics/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin"
        "/Applications/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin"
        "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer.app/Contents/Resources/bin"
        "/usr/local/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin"
    )
    local c
    for c in "${candidates[@]}"; do
        if [ -x "$c/STM32_Programmer_CLI" ]; then
            printf '%s\n' "$c"
            return 0
        fi
    done
    # 兜底：在 /Applications 内受限深度查找（用户可能装到自定义子目录）
    local found
    found="$(find /Applications -maxdepth 6 -type d -name "STM32CubeProgrammer.app" -print -quit 2>/dev/null || true)"
    if [ -n "$found" ] && [ -x "$found/Contents/Resources/bin/STM32_Programmer_CLI" ]; then
        printf '%s\n' "$found/Contents/Resources/bin"
        return 0
    fi
    return 1
}

# 复制精简工具链集合到 $TOOLCHAIN_DIR，保留可执行权限
copy_toolchain() {
    local src="$1"
    rm -rf "$TOOLCHAIN_DIR"
    mkdir -p "$TOOLCHAIN_DIR"

    local missing=0 f fw
    for f in "${TOOLCHAIN_FILES[@]}"; do
        if [ -f "$src/$f" ]; then
            cp -p "$src/$f" "$TOOLCHAIN_DIR/$f"
        else
            echo "   !! 源目录缺少 $f" >&2
            missing=$((missing + 1))
        fi
    done
    for fw in "${TOOLCHAIN_FRAMEWORKS[@]}"; do
        if [ -d "$src/$fw.framework" ]; then
            cp -R -p "$src/$fw.framework" "$TOOLCHAIN_DIR/$fw.framework"
        else
            echo "   !! 源目录缺少 $fw.framework" >&2
            missing=$((missing + 1))
        fi
    done
    if [ -d "$src/FlashLoader" ]; then
        cp -R -p "$src/FlashLoader" "$TOOLCHAIN_DIR/FlashLoader"
    else
        echo "   !! 源目录缺少 FlashLoader（烧写算法依赖）" >&2
        missing=$((missing + 1))
    fi

    chmod +x "$TOOLCHAIN_DIR/STM32_Programmer_CLI"
    return $missing
}

# 逐个 ad-hoc 签名：framework 先签内部二进制再签外层，最后统一 --deep 签 .app
sign_toolchain() {
    local dir="$1"
    local fw inner
    for fw in "${TOOLCHAIN_FRAMEWORKS[@]}"; do
        local fwdir="$dir/$fw.framework"
        [ -d "$fwdir" ] || continue
        inner="$fwdir/Versions/A/$fw"
        if [ -f "$inner" ]; then
            codesign --force --sign - --timestamp=none "$inner" >/dev/null 2>&1 || true
        fi
        if [ -f "$fwdir/$fw" ]; then
            codesign --force --sign - --timestamp=none "$fwdir/$fw" >/dev/null 2>&1 || true
        fi
        # ST 随包的 Qt framework 是精简布局（只有 Versions/A/<name>，无 Info.plist、无顶层软链），
        # codesign 无法把它当作 bundle 签名，此处仅在具备 Info.plist 时补签外层
        if [ -f "$fwdir/Resources/Info.plist" ] || [ -f "$fwdir/Versions/A/Resources/Info.plist" ]; then
            codesign --force --sign - --timestamp=none "$fwdir" >/dev/null 2>&1 || true
        fi
    done
    local f
    for f in "$dir"/*.dylib; do
        [ -f "$f" ] || continue
        codesign --force --sign - --timestamp=none "$f" >/dev/null 2>&1 || true
    done
    codesign --force --sign - --timestamp=none "$dir/STM32_Programmer_CLI" >/dev/null 2>&1 || true
}

echo "[1/7] 编译 Swift 源码（arm64 / macOS 13+）"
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

echo "[2/7] 渲染 SVG 图标并生成 AppIcon.icns"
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

echo "[3/7] 组装 App Bundle"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp -f "$BIN" "$BUNDLE/Contents/MacOS/STLinkFlasher"
cp -f "$SRC_DIR/Info.plist" "$BUNDLE/Contents/Info.plist"
cp -f "$BUILD_DIR/AppIcon.icns" "$BUNDLE/Contents/Resources/AppIcon.icns"
cp -f "$SVG" "$BUNDLE/Contents/Resources/AppIcon.svg"
printf 'APPL????' > "$BUNDLE/Contents/PkgInfo"
chmod +x "$BUNDLE/Contents/MacOS/STLinkFlasher"

echo "[4/7] 打包内置工具链（STM32_Programmer_CLI + 依赖）"
TOOLCHAIN_BUNDLED=0
if [ "$TOOLCHAIN_MODE" = "skip" ]; then
    echo "   已指定 --no-toolchain，跳过内置工具链"
else
    if TC_SRC="$(detect_toolchain_bin)"; then
        echo "   来源: $TC_SRC"
        if copy_toolchain "$TC_SRC"; then
            TC_FILES=$(find "$TOOLCHAIN_DIR" -type f | wc -l | tr -d ' ')
            TC_SIZE=$(du -sh "$TOOLCHAIN_DIR" | awk '{print $1}')
            echo "   内置完成: 文件数=$TC_FILES 体积=$TC_SIZE"
            TOOLCHAIN_BUNDLED=1
        else
            echo "!! 工具链复制不完整（见上方缺失项）" >&2
            if [ "$TOOLCHAIN_MODE" = "require" ]; then
                echo "!! --with-toolchain 要求内置完整工具链，构建中止" >&2
                exit 3
            fi
        fi
    else
        if [ "$TOOLCHAIN_MODE" = "require" ]; then
            echo "!! 未找到系统 STM32CubeProgrammer，但已指定 --with-toolchain，构建中止" >&2
            exit 3
        fi
        echo "   未找到系统 STM32CubeProgrammer，本次构建不含内置工具链"
        echo "   （app 仍可运行，首次启动需用户安装 STM32CubeProgrammer 或指定 STLINK_CLI_PATH）"
    fi
fi

echo "[5/7] ad-hoc 签名（工具链逐项 → app 整体）"
if [ "$TOOLCHAIN_BUNDLED" = "1" ]; then
    sign_toolchain "$TOOLCHAIN_DIR"
    echo "   已对工具链内 framework / dylib / CLI 逐个签名"
fi
codesign --force --deep --sign - "$BUNDLE"

echo "[6/7] 校验签名"
codesign --verify --deep --verbose=2 "$BUNDLE"

echo "[7/7] 校验资源与工具链"
/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$BUNDLE/Contents/Info.plist"
ls -lh "$BUNDLE/Contents/Resources/"
if [ -d "$TOOLCHAIN_DIR" ]; then
    echo "工具链明细:"
    ls -lh "$TOOLCHAIN_DIR"
    echo "工具链总体积: $(du -sh "$TOOLCHAIN_DIR" | awk '{print $1}')  文件数: $(find "$TOOLCHAIN_DIR" -type f | wc -l | tr -d ' ')"
    "$TOOLCHAIN_DIR/STM32_Programmer_CLI" --version 2>&1 | head -3 || true
else
    echo "工具链: 未内置"
fi
echo "App 体积: $(du -sh "$BUNDLE" | awk '{print $1}')"

echo "构建完成: $BUNDLE"
