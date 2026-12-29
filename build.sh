#!/bin/bash
# 烧录工具 · 构建脚本
# 用法: bash src/build.sh [选项]
#   --with-toolchain / --no-toolchain   强制内置 / 跳过内置 STM32CubeProgrammer 工具链（默认 auto）
#   --with-database / --no-database     强制要求 / 跳过内置器件数据库 Data_Base（默认 auto：找到就打包）
#   --database=<dir>                    指定 Data_Base 目录（默认从系统 STM32CubeProgrammer 安装中探测）
#   --with-firmware / --no-firmware     强制要求 / 跳过内置固件（默认 auto：找到就打包，缺失仅警告）
#   --firmware-limited=<hex>            指定一年限时版固件路径（默认取交接目录中的限时版 hex）
#   --firmware-permanent=<hex>          指定永久版固件路径（默认取交接目录中的永久版 hex）
#   说明: 两份 hex 不入库，仅在构建时从本地路径注入到 App 的 Contents/Resources/firmware/
# 产物: ../烧录工具.app（含自绘 SVG 图标与内置固件，ad-hoc 签名，可双击运行）

set -euo pipefail

TOOLCHAIN_MODE="auto"   # auto | require | skip
DATABASE_MODE="auto"    # auto | require | skip
FIRMWARE_MODE="auto"    # auto | require | skip
# 器件数据库（Data_Base）默认来源；可用环境变量 DATABASE_DIR 或 --database=<dir> 覆盖
DATABASE_SRC="${DATABASE_DIR:-}"

# 内置固件默认来源（交接目录）；可用环境变量或命令行参数覆盖，也可直接改这里
DEFAULT_LIMITED_HEX="/Users/rowen/Desktop/Works/交接文档/测试岗交接/侦测版最新版本hex/第三版/侦测板hex-限时/Host+OTG V3_0.hex"
DEFAULT_PERMANENT_HEX="/Users/rowen/Desktop/Works/交接文档/测试岗交接/侦测版最新版本hex/第三版/侦测版hex-永久/Host+OTG V3_0.hex"
FIRMWARE_LIMITED="${FIRMWARE_LIMITED:-$DEFAULT_LIMITED_HEX}"
FIRMWARE_PERMANENT="${FIRMWARE_PERMANENT:-$DEFAULT_PERMANENT_HEX}"

while [ $# -gt 0 ]; do
    arg="$1"
    case "$arg" in
        --with-toolchain) TOOLCHAIN_MODE="require" ;;
        --no-toolchain)   TOOLCHAIN_MODE="skip" ;;
        --with-database)  DATABASE_MODE="require" ;;
        --no-database)    DATABASE_MODE="skip" ;;
        --database=*)     DATABASE_SRC="${arg#*=}" ;;
        --database)       DATABASE_SRC="${2:-}" ;;
        --with-firmware)  FIRMWARE_MODE="require" ;;
        --no-firmware)    FIRMWARE_MODE="skip" ;;
        --firmware-limited=*)   FIRMWARE_LIMITED="${arg#*=}" ;;
        --firmware-permanent=*) FIRMWARE_PERMANENT="${arg#*=}" ;;
        --firmware-limited)     FIRMWARE_LIMITED="${2:-}" ;;
        --firmware-permanent)   FIRMWARE_PERMANENT="${2:-}" ;;
        -h|--help)
            sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *)
            echo "!! 未知参数: ${arg}（可用: --with-toolchain / --no-toolchain / --with-database / --no-database / --database=<dir> / --with-firmware / --no-firmware / --firmware-limited=<hex> / --firmware-permanent=<hex>）" >&2
            exit 2
            ;;
    esac
    shift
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

# --- 内置固件（一年限时版 / 永久版） ---
# 两份 hex 均不入库（见 .gitignore），构建时从本地路径注入
# App 内文件名固定，程序按 FirmwareSource.bundledFileName 读取
FIRMWARE_DIR="$BUNDLE/Contents/Resources/firmware"
FIRMWARE_LIMITED_NAME="firmware-limited.hex"
FIRMWARE_PERMANENT_NAME="firmware-permanent.hex"

# 复制单份固件，返回 0 成功 / 1 缺失
copy_one_firmware() {
    local kind="$1" src="$2" name="$3"
    if [ -f "$src" ]; then
        cp -f "$src" "$FIRMWARE_DIR/$name"
        echo "   $name ← $src"
        return 0
    fi
    echo "   !! 未找到 $kind 固件: $src" >&2
    return 1
}

# 复制两份内置固件到 $FIRMWARE_DIR，返回缺失数量
copy_firmware() {
    rm -rf "$FIRMWARE_DIR"
    mkdir -p "$FIRMWARE_DIR"
    local missing=0
    copy_one_firmware "一年限时版" "$FIRMWARE_LIMITED" "$FIRMWARE_LIMITED_NAME" || missing=$((missing + 1))
    copy_one_firmware "永久版" "$FIRMWARE_PERMANENT" "$FIRMWARE_PERMANENT_NAME" || missing=$((missing + 1))
    return $missing
}

# --- 内置器件数据库（Data_Base） ---
# STM32_Programmer_CLI 固定按 <CLI 目录>/../Data_Base 查找器件定义 XML（STM32_Prog_DB_0x*.xml）。
# 只有 toolchain 没有 Data_Base 时，CLI 能连上 ST-LINK 读出 SN/FW/电压，但会报
# "Unable to list supported devices" / "Cannot identify the device"，即读不到目标 MCU。
# 因此把 Data_Base 放到与 toolchain 同级的 Contents/Resources/Data_Base（约 5.1 MB）。
DATABASE_DEST="$BUNDLE/Contents/Resources/Data_Base"
DATABASE_XML_PREFIX="STM32_Prog_DB_"

# 统计 Data_Base 目录内的器件定义 XML 数量
count_database_xml() {
    local dir="$1"
    [ -d "$dir" ] || { echo 0; return 0; }
    find "$dir" -maxdepth 1 -type f -name "${DATABASE_XML_PREFIX}*.xml" 2>/dev/null | wc -l | tr -d ' '
}

# 探测系统 STM32CubeProgrammer 安装中的 Data_Base（与 bin 目录同级）
detect_database_dir() {
    if [ -n "$DATABASE_SRC" ] && [ -d "$DATABASE_SRC" ]; then
        printf '%s\n' "$DATABASE_SRC"
        return 0
    fi
    local bin_dir candidate
    bin_dir="$(detect_toolchain_bin 2>/dev/null || true)"
    if [ -n "$bin_dir" ]; then
        candidate="$(cd "$bin_dir/.." && pwd)/Data_Base"
        if [ -d "$candidate" ] && [ "$(count_database_xml "$candidate")" -gt 0 ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    fi
    for candidate in \
        "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/Data_Base" \
        "/Applications/STMicroelectronics/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/Data_Base" \
        "/Applications/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/Data_Base" \
        "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer.app/Contents/Resources/Data_Base"; do
        if [ -d "$candidate" ] && [ "$(count_database_xml "$candidate")" -gt 0 ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    local found
    found="$(find /Applications -maxdepth 7 -type d -name "Data_Base" -path "*STM32CubeProgrammer.app*" -print -quit 2>/dev/null || true)"
    if [ -n "$found" ] && [ "$(count_database_xml "$found")" -gt 0 ]; then
        printf '%s\n' "$found"
        return 0
    fi
    return 1
}

# 复制 Data_Base 到 $DATABASE_DEST（保持与 toolchain 同级，CLI 才能找到）
copy_database() {
    local src="$1"
    rm -rf "$DATABASE_DEST"
    mkdir -p "$DATABASE_DEST"
    # 只复制器件定义相关文件，跳过 macOS 元数据
    ( cd "$src" && COPYFILE_DISABLE=1 cp -R -p . "$DATABASE_DEST" ) >/dev/null 2>&1 || true
    find "$DATABASE_DEST" -name ".DS_Store" -delete 2>/dev/null || true
    count_database_xml "$DATABASE_DEST"
}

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

echo "[1/9] 编译 Swift 源码（arm64 / macOS 13+）"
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

echo "[2/9] 渲染 SVG 图标并生成 AppIcon.icns"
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

echo "[3/9] 组装 App Bundle"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp -f "$BIN" "$BUNDLE/Contents/MacOS/STLinkFlasher"
cp -f "$SRC_DIR/Info.plist" "$BUNDLE/Contents/Info.plist"
cp -f "$BUILD_DIR/AppIcon.icns" "$BUNDLE/Contents/Resources/AppIcon.icns"
cp -f "$SVG" "$BUNDLE/Contents/Resources/AppIcon.svg"
printf 'APPL????' > "$BUNDLE/Contents/PkgInfo"
chmod +x "$BUNDLE/Contents/MacOS/STLinkFlasher"

echo "[4/9] 打包内置固件（一年限时版 / 永久版）"
FIRMWARE_BUNDLED=0
if [ "$FIRMWARE_MODE" = "skip" ]; then
    echo "   已指定 --no-firmware，跳过内置固件"
else
    if copy_firmware; then
        echo "   内置完成: $(ls -1 "$FIRMWARE_DIR" | tr '\n' ' ')"
        FIRMWARE_BUNDLED=1
    else
        echo "!! 内置固件不完整（见上方缺失项）：app 内该版本将提示「内置固件缺失」，仍可切换本地文件烧录" >&2
        if [ "$FIRMWARE_MODE" = "require" ]; then
            echo "!! --with-firmware 要求内置完整固件，构建中止" >&2
            exit 4
        fi
    fi
fi

echo "[5/9] 打包内置工具链（STM32_Programmer_CLI + 依赖）"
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

echo "[6/9] 打包内置器件数据库（Data_Base，与 toolchain 同级）"
DATABASE_BUNDLED=0
DATABASE_XML_COUNT=0
if [ "$DATABASE_MODE" = "skip" ]; then
    echo "   已指定 --no-database，跳过内置器件数据库"
    echo "   !! 缺少 Data_Base 时工具将无法识别目标 MCU（自检会明确报「器件数据库缺失」并禁止烧写）" >&2
else
    if DB_SRC="$(detect_database_dir)"; then
        echo "   来源: $DB_SRC"
        DATABASE_XML_COUNT="$(copy_database "$DB_SRC")"
        if [ "$DATABASE_XML_COUNT" -gt 0 ]; then
            DB_FILES=$(find "$DATABASE_DEST" -type f | wc -l | tr -d ' ')
            DB_SIZE=$(du -sh "$DATABASE_DEST" | awk '{print $1}')
            echo "   内置完成: 文件数=$DB_FILES 器件XML=$DATABASE_XML_COUNT 体积=$DB_SIZE"
            DATABASE_BUNDLED=1
        else
            echo "!! Data_Base 复制后未找到任何 ${DATABASE_XML_PREFIX}*.xml（来源: $DB_SRC）" >&2
            if [ "$DATABASE_MODE" = "require" ]; then
                echo "!! --with-database 要求内置有效器件数据库，构建中止" >&2
                exit 3
            fi
        fi
    else
        if [ "$DATABASE_MODE" = "require" ]; then
            echo "!! 未找到系统 STM32CubeProgrammer 的 Data_Base，但已指定 --with-database，构建中止" >&2
            exit 3
        fi
        echo "   !! 未找到 Data_Base，本次构建不含内置器件数据库" >&2
        echo "   !! 后果：CLI 能连上 ST-LINK，但会报 Unable to list supported devices / Cannot identify the device，读不到目标 MCU" >&2
        echo "   !! 处理：安装 STM32CubeProgrammer 后重新构建，或用 --database=<dir> 指定 Data_Base 目录" >&2
        if [ "$TOOLCHAIN_BUNDLED" = "1" ]; then
            echo "!! 已内置工具链却缺少器件数据库，产物不可用于识别芯片；如非有意，请补上 Data_Base 后重试" >&2
        fi
    fi
fi

echo "[7/9] ad-hoc 签名（工具链逐项 → app 整体）"
if [ "$TOOLCHAIN_BUNDLED" = "1" ]; then
    sign_toolchain "$TOOLCHAIN_DIR"
    echo "   已对工具链内 framework / dylib / CLI 逐个签名"
fi
codesign --force --deep --sign - "$BUNDLE"

echo "[8/9] 校验签名"
codesign --verify --deep --verbose=2 "$BUNDLE"

echo "[9/9] 校验资源、内置固件、工具链与器件数据库"
/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$BUNDLE/Contents/Info.plist"
ls -lh "$BUNDLE/Contents/Resources/"
if [ -d "$FIRMWARE_DIR" ]; then
    echo "内置固件明细:"
    ls -lh "$FIRMWARE_DIR"
    echo "内置固件自检:"
    "$BUNDLE/Contents/MacOS/STLinkFlasher" --fwcheck || echo "!! 内置固件自检未通过（不会中止构建，请检查上面输出）" >&2
else
    echo "内置固件: 未打包"
fi
if [ -d "$TOOLCHAIN_DIR" ]; then
    echo "工具链明细:"
    ls -lh "$TOOLCHAIN_DIR"
    echo "工具链总体积: $(du -sh "$TOOLCHAIN_DIR" | awk '{print $1}')  文件数: $(find "$TOOLCHAIN_DIR" -type f | wc -l | tr -d ' ')"
    "$TOOLCHAIN_DIR/STM32_Programmer_CLI" --version 2>&1 | head -3 || true
else
    echo "工具链: 未内置"
fi
if [ -d "$DATABASE_DEST" ]; then
    echo "器件数据库明细:"
    ls -lh "$DATABASE_DEST" | head -20
    echo "器件数据库总体积: $(du -sh "$DATABASE_DEST" | awk '{print $1}')  文件数: $(find "$DATABASE_DEST" -type f | wc -l | tr -d ' ')  器件XML: $(count_database_xml "$DATABASE_DEST")"
else
    echo "器件数据库: 未内置（工具将无法识别目标 MCU）"
fi
echo "App 体积: $(du -sh "$BUNDLE" | awk '{print $1}')"

echo "构建完成: $BUNDLE"
