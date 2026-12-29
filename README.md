# ST-Link-Flasher

**ST-Link 烧写工具 macOS 版**

通过 ST-LINK V2 对 STM32 烧写 HEX / BIN 固件的 macOS 图形化工具。全部烧写动作由本机已安装的 STM32CubeProgrammer 命令行 `STM32_Programmer_CLI` 完成，本程序负责固件解析校验、设备状态读取、流程编排与日志呈现。

---

## 简介

本工具是一个 SwiftUI 单窗口应用，面向日常嵌入式调试场景：默认载入内置「一年限时版」固件，也可切到「永久版」或拖入自己的 `.hex` / `.bin`，自动解析并校验地址范围，读取 ST-LINK 与目标芯片状态，一键完成擦除、写入、校验与复位，并把 CLI 原始输出实时回显为可读日志。

## 功能特性

- **固件导入**：支持拖拽文件到窗口，也支持「或点击选择文件」与「更换固件」按钮（`NSOpenPanel`）。仅接受 `.hex` 与 `.bin`，其他扩展名直接拒绝并提示。
- **固件识别**：HEX 逐行解析并汇总起始地址、结束地址、数据字节数、记录条数；BIN 使用界面填写的起始地址（默认 `0x08000000`）。
- **固件校验**：HEX 校验记录格式、长度字段、校验和、地址区域与 EOF 完整性；数据长度超过 4 MB 时给出「超出多数 STM32 片内 Flash 容量」告警，并以 warn 级日志提示。
- **设备状态读取与刷新**：启动后自动探测一次，读取 ST-LINK 序列号、固件版本、目标电压、Device ID、MCU 型号、Flash 容量、CPU 内核与连接模式；支持手动刷新。
- **失败原因分类**：区分未检测到 ST-LINK、未检测到 STM32 目标芯片、无法获取内核 ID、ST-LINK 固件过旧、被其他进程独占、探测超时、libusb 通信错误等场景，并给出对应文案。
- **瞬时错误重试**：探测遇到超时、libusb、通信、独占等瞬时错误时，0.4 秒后自动重试一次，期间保持「读取中」状态，避免误报未连接。
- **烧写与校验**：一键执行 `-e all` 全片擦除、`-w` 写入、`-v` 校验、`-rst` 复位；烧写阶段按 擦除 → 写入 → 校验 → 复位 单调推进，仅当输出含校验成功关键词且进程退出码为 0 时判定成功。
- **实时日志**：CLI 的 stdout / stderr 双通道按行聚合，带时间戳、按阶段着色，错误行标红，可一键清空。
- **窗口高度自适应**：窗口高度跟随内容自然高度，上限为屏幕可用高度的 85%，最小内容高度 412pt；用户手动调整过高度后不再自动压缩；首次应用前隐藏窗口以避免高度跳动。
- **宽屏 / 窄屏布局**：可用宽度 ≥ 860pt 时左右两栏（左：固件卡 + 硬件状态卡，右：操作区 + 日志卡），否则竖向堆叠；双栏自动等高，日志区在剩余空间内弹性填充。
- **内置工具链**：app 自带 STM32CubeProgrammer CLI 与器件数据库 `Data_Base`，开箱即用；界面显示工具链来源与版本、数据库就绪状态，缺失时提供「下载官方 STM32CubeProgrammer」与「重新检测」入口，工具链或数据库任一缺失都禁止开始烧写。
- **器件数据库校验**：启动与「重新检测」时统计 `Data_Base` 下的 `STM32_Prog_DB_*.xml` 数量，缺失或为空时硬件状态卡显示「器件数据库缺失」并以红字提示原因，避免把数据库问题误判成 ST-LINK / 接线故障。
- **内置固件版本选择**：固件卡顶部提供「一年限时版 / 永久版 / 本地文件」三段式来源选择，默认选中「一年限时版」。两个内置版本随 app 打包，选中即自动载入并完成解析识别，无需准备外部文件；切换版本会立即清空旧固件并重新解析，烧录与探测进行中则锁定不可切换。固件卡显示「固件来源」与「版本」（`Host+OTG V3.0`），运行日志同步记录所用来源。原有的拖拽 / 选择本地固件流程完全保留。

## 内置固件（一年限时版 / 永久版）

app 内置两份产品固件，开箱即可烧录，不必再从交接目录翻找 hex：

| 来源 | 界面标签 | bundle 内文件 | 说明 |
| --- | --- | --- | --- |
| `.limited`（默认） | 一年限时版 | `Contents/Resources/firmware/firmware-limited.hex` | 一年限时系统固件 |
| `.permanent` | 永久版 | `Contents/Resources/firmware/firmware-permanent.hex` | 永久版系统固件 |
| `.local` | 本地文件 | 用户自行拖入 / 选择 | 原有流程，支持 `.hex` / `.bin` |

内置固件解析结果（`--fwcheck` 实测，两版 hex 数据结构一致，仅内容不同）：

```
[fwcheck] limited   OK file=firmware-limited.hex   size=47788 start=0x08000000 end=0x0800424B bytes=16972 records=1061 entry=0x080000ED
[fwcheck] permanent OK file=firmware-permanent.hex size=47788 start=0x08000000 end=0x0800424B bytes=16972 records=1061 entry=0x080000ED
[fwcheck] result=OK
```

交互与状态规则：

- **默认来源**：启动即载入「一年限时版」并完成解析识别（固件卡直接显示固件信息，不再显示拖放区）。若启动时带 `--fw=<path>`，则按本地文件载入，不覆盖用户显式指定的固件。
- **切换来源**：固件卡的来源选择器切换后，先清空旧固件与旧的解析状态，再载入目标来源并重新解析；切到「本地文件」时清空固件并回到拖放区等待用户拖入或选择。
- **禁止切换**：烧录中（`isFlashing`）、探测中（`isDetecting`）、固件解析中（`firmwareLoading`）选择器禁用，日志会提示「烧录 / 读取过程中不可切换固件来源」。
- **烧录取用**：烧录始终使用当前所选固件，CLI 参数中的 `-w` 指向 bundle 内 hex 或用户本地文件的真实路径。
- **来源可见**：固件卡右上角显示来源徽章，信息区有「固件来源」「版本」两行；日志在识别与烧录开始时各写一条来源记录，例如 `烧录固件来源：内置 一年限时版 · 版本 Host+OTG V3.0`。
- **内置缺失兜底**：若构建时未内置（或只内置了一份），选中缺失版本会提示「内置固件缺失」并给出 `build.sh --firmware-limited / --firmware-permanent` 的修复方式，此时仍可切到「本地文件」正常烧录。

**固件不入库**：两份 hex 属产品固件，`.gitignore` 已排除 `firmware/`、`firmware-limited.hex`、`firmware-permanent.hex`、`*.hex`。`build.sh` 在构建时从本地路径复制注入，默认取当前交接目录：

```
~/Desktop/Works/交接文档/测试岗交接/侦测版最新版本hex/第三版/侦测板hex-限时/Host+OTG V3_0.hex
~/Desktop/Works/交接文档/测试岗交接/侦测版最新版本hex/第三版/侦测版hex-永久/Host+OTG V3_0.hex
```

路径可用参数或环境变量覆盖（见下方构建参数表），换机器或换版本时无需改脚本。

## 环境要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | macOS 13.0 及以上（`LSMinimumSystemVersion = 13.0`） |
| 架构 | arm64（`build.sh` 固定 `-target arm64-apple-macos13.0`） |
| 编译工具 | Xcode Command Line Tools 中的 `swiftc`（SwiftUI / AppKit 框架随系统提供） |
| 运行时依赖 | 无（app 已内置 STM32CubeProgrammer CLI 工具链，开箱即用） |

## 内置工具链与环境要求

app 自带完整的 STM32CubeProgrammer 命令行工具链，**新机器上装好 app 即可直接使用**，无需另行安装 STM32CubeProgrammer。

- 内置位置：`烧录工具.app/Contents/Resources/toolchain/`
- 内置内容：`STM32_Programmer_CLI` + `libCubeProgrammer_API.dylib`、`libFileManager.dylib`、`libcrypto.3.dylib`、`libusb-1.0.0.dylib`、`libSTLinkUSBDriver.dylib`、`libhsmp11.dylib`、`QtCore/QtNetwork/QtQml/QtSerialPort/QtXml` 五个 framework，以及完整 `FlashLoader` 目录（烧写算法依赖，必须完整保留）
- 体积：工具链约 56 MB / 118 个文件，器件数据库约 5.1 MB / 104 个 XML，app 整体约 65 MB
- 版本：`STM32CubeProgrammer v2.23.0`

### 器件数据库（Data_Base）必须与工具链同级

`STM32_Programmer_CLI` 固定按 **`<CLI 所在目录>/../Data_Base`** 查找器件定义 XML（`STM32_Prog_DB_0x*.xml`）。只打包 `toolchain/` 而不打包 `Data_Base` 时，CLI 仍能连上 ST-LINK 读出 `ST-LINK SN` / `ST-LINK FW` / 电压，但会报：

```text
Error: Unable to list supported devices
Error: Cannot identify the device
```

界面表现就是「ST-LINK 已连接、但读不到目标 MCU」。因此 app 把数据库放在与 `toolchain` **同级**的位置：

- 内置位置：`烧录工具.app/Contents/Resources/Data_Base/`
- 内容：约 5.1 MB、104 个器件定义 XML（`STM32_Prog_DB_0x*.xml` 等）
- 来源：本机 STM32CubeProgrammer 安装的 `STM32CubeProgrammer.app/Contents/Resources/Data_Base`
- 构建参数：默认 `auto`（找到就打，找不到仅告警）；`--with-database` 强制要求（缺失则退出码 3）；`--no-database` 跳过；`--database=<dir>` 或环境变量 `DATABASE_DIR` 指定来源目录

数据库查找顺序（`Toolchain.swift` 的 `ToolchainResolver.databaseStatus(forCLIPath:)`，与 CLI 自身规则一致）：

| 优先级 | 来源 | 判定方式 |
| --- | --- | --- |
| 1 | 自定义 | 环境变量 `STLINK_DATABASE_PATH` 或 UserDefaults `STLINKDatabasePath`，可指向 `Data_Base` 目录或其父目录 |
| 2 | 同级目录 | `<CLI 所在目录>/../Data_Base`（内置即为 `Contents/Resources/Data_Base`） |
| 3 | 缺失 | 以上均无有效 XML → 界面显示「器件数据库缺失」，禁止读取芯片与烧写 |

**不静默降级**：数据库缺失时，`canFlash` 返回 false、硬件状态卡显示「器件数据库缺失」、读取设备前直接提示「器件数据库缺失：未找到 Data_Base 目录或其中没有 `STM32_Prog_DB_*.xml` 器件定义，无法识别目标芯片」，`--selftest` 以退出码 3 结束并打印 `database error`，避免把数据库问题误判成硬件故障。

CLI 来源解析优先级（`Toolchain.swift` 中的 `ToolchainResolver`，结果会缓存，点「重新检测」会强制刷新）：

| 优先级 | 来源 | 判定方式 |
| --- | --- | --- |
| 1 | 自定义 | 环境变量 `STLINK_CLI_PATH` 或 UserDefaults `STLINKCustomCLIPath`，可指向可执行文件或所在目录 |
| 2 | 内置 | `Bundle.main.resourceURL/toolchain/STM32_Programmer_CLI` |
| 3 | 系统 | `/Applications` 下 STM32CubeProgrammer.app 内的 CLI（含常见变体路径扫描） |
| 4 | PATH | 在 `PATH` 各目录中查找 `STM32_Programmer_CLI` |
| 5 | 未找到 | 以上均不可用 → 界面显示「未检测到工具链」 |

界面展示：硬件状态卡首行显示 `工具链：内置 v2.23.0`（含来源、版本、路径，右侧有「重新检测」）；该状态同时输出到 `--selftest` / `--uicheck` 的 `toolchain` 行，便于排障。

**二进制不入库**：STM32CubeProgrammer 属 ST 专有软件，`.gitignore` 已排除 `toolchain/`、`STM32_Programmer_CLI`、`*.dylib`、`*.framework/`、`FlashLoader/`，以及器件数据库 `Data_Base/`、`STM32_Prog_DB_*.xml`。仓库只保留构建脚本，`build.sh` 在构建时从本机 `/Applications` 下的 STM32CubeProgrammer 复制工具链与数据库。

**许可提醒**：内置工具链来自 STMicroelectronics STM32CubeProgrammer，其使用与再分发受 ST 许可协议约束（随安装包的 `SLA0044` 等条款）。本仓库不收录任何 ST 二进制，自行打包并分发给第三方前请确认符合 ST 的许可条款。

**驱动说明**：ST-LINK 在 macOS 上通过系统原生 USB 驱动工作，**无需安装任何驱动**。app 不提供、也不会伪造「驱动安装」功能。

## 工具链缺失时怎么办

若 app 构建时未内置工具链（例如用 `bash build.sh --no-toolchain` 构建），且系统、PATH 中也没有 CLI：

1. 界面硬件状态卡会显示红色「未检测到工具链」，烧写按钮禁用并提示原因（不会静默联网下载、不会静默调用安装器）。
2. 点「下载官方 STM32CubeProgrammer」打开官方页面 <https://www.st.com/en/development-tools/stm32cubeprog.html>，下载并安装官方安装包。
3. 安装完成后回到 app 点「重新检测」，工具链来源会变为「系统」。
4. 也可直接指定自定义路径（优先级最高）：

```bash
# 方式一：环境变量（可指到 bin 目录，也可指到可执行文件）
export STLINK_CLI_PATH="/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin"

# 方式二：写入 UserDefaults，持久生效
defaults write com.rowen.stlink.flasher STLINKCustomCLIPath \
  "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin"
```

5. 设置后重启 app（或点「重新检测」），来源显示为「自定义」，即可正常烧写。

若工具链存在但器件数据库缺失（用 `--no-database` 构建，或内置目录被裁剪），硬件状态卡会显示红色「器件数据库缺失」，读取与烧写同样被禁止。此时不需要重装 STM32CubeProgrammer，可用以下任一方式恢复：

```bash
# 方式一：重新构建时打包数据库（默认 auto 即会从本机 STM32CubeProgrammer 复制）
bash build.sh --with-database

# 方式二：运行时借用系统安装里的 Data_Base
export STLINK_DATABASE_PATH="/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/Data_Base"
```

## 构建方式

构建脚本为仓库内的 `build.sh`，**依赖目录层级**：脚本以自身所在目录为 `SRC_DIR`，其父目录为输出目录。因此必须从仓库父目录调用：

```bash
# 在仓库的父目录执行（即 src 的上一级）
bash src/build.sh
```

若仓库被 clone 为 `ST-Link-Flasher`，则：

```bash
cd <仓库父目录>
bash ST-Link-Flasher/build.sh
```

构建参数（可选）：

| 参数 | 行为 |
| --- | --- |
| 无参数（默认 auto） | 本机装有 STM32CubeProgrammer 则打包内置工具链；未装则仅输出警告「未找到系统 STM32CubeProgrammer，本次构建不含内置工具链」，继续产出轻量 app |
| `--with-toolchain` | 强制要求内置工具链，本机未安装则报错退出（退出码 3），避免误产出不含工具链的包 |
| `--no-toolchain` | 跳过内置工具链，产出约 3 MB 的轻量 app（运行时依赖用户自装或自定义路径） |
| `--with-database` | 强制要求内置器件数据库 `Data_Base`，未找到或缺 XML 则报错退出（退出码 3） |
| `--no-database` | 跳过内置器件数据库（此时 app 无法识别目标 MCU，自检会明确报「器件数据库缺失」） |
| `--database=<dir>` | 指定 `Data_Base` 目录（默认从本机 STM32CubeProgrammer 安装中探测） |
| `--with-firmware` | 强制要求内置两版固件，任一 hex 缺失则报错退出（退出码 4） |
| `--no-firmware` | 跳过内置固件，产出不含固件的 app（来源选择器只剩「本地文件」可用） |
| `--firmware-limited=<hex>` | 指定「一年限时版」固件源文件路径 |
| `--firmware-permanent=<hex>` | 指定「永久版」固件源文件路径 |

也可以用环境变量覆盖固件路径：`FIRMWARE_LIMITED=/path/a.hex FIRMWARE_PERMANENT=/path/b.hex bash src/build.sh`（参数优先级高于环境变量）。未指定时默认取本机交接目录下的两份 `Host+OTG V3_0.hex`；默认路径不存在时按 auto 处理，仅告警并继续产出不含该版本的 app。

脚本行为（`set -euo pipefail`）：

1. `SRC_DIR` = 脚本所在目录，`OUT_DIR` = 其父目录，`BUILD_DIR = $OUT_DIR/build`，产物 bundle 为 `$OUT_DIR/烧录工具.app`，二进制为 `$BUILD_DIR/STLinkFlasher`。
2. 编译：`swiftc -O -target arm64-apple-macos13.0 -framework SwiftUI -framework AppKit "$SRC_DIR"/*.swift -o "$BIN"`。
3. 图标：将 `AppIcon.svg` 渲染为 PNG，渲染器按优先级依次尝试 `rsvg-convert` → Python `cairosvg` → Google Chrome headless → `qlmanage`；再用 `sips` 生成各尺寸 iconset，最后由 `iconutil -c icns` 合成 `AppIcon.icns`。
4. 打包：复制二进制、`Info.plist`、`AppIcon.icns`、`AppIcon.svg` 进 bundle，写入 `PkgInfo`（`APPL????`），并 `chmod +x`。
5. 内置固件：把两份 hex 复制为 `Contents/Resources/firmware/firmware-limited.hex` 与 `firmware-permanent.hex`，打印目录明细并调用 `--fwcheck` 自检两版均可解析（自检失败只告警，不中止构建）。
6. 内置工具链：探测本机 STM32CubeProgrammer 的 `bin` 目录（优先官方默认路径，其次常见位置，最后在 `/Applications` 内按 `STM32CubeProgrammer.app` 兜底搜索），复制前述精简集合到 `Contents/Resources/toolchain/`，保留可执行权限，并打印文件数与体积。
7. 内置器件数据库：按 `--database=` 显式目录 → 工具链 `bin` 的 `../Data_Base` → `/Applications` 下 STM32CubeProgrammer 安装的 `Contents/Resources/Data_Base` 顺序探测，复制到 `Contents/Resources/Data_Base/`（与 `toolchain` 同级，满足 CLI 的 `<CLI 目录>/../Data_Base` 规则），清除 `.DS_Store` 并打印文件数、器件 XML 数与体积；无有效 XML 时按 `--with-database` 中止构建，`auto` 下告警并提示「产物不可用于识别芯片」。
8. ad-hoc 签名：先对工具链内每个 dylib / framework 内部二进制 / CLI 逐个 `codesign --force --sign -`，再对 `.app` 整体 `--deep` 签名。（ST 随包的 Qt framework 是精简布局，只有 `Versions/A/<name>`，没有 `Info.plist`，因此只签内部二进制，不把 framework 目录当作 bundle 签名。）
9. 校验：`codesign --verify --deep --verbose=2` 必须通过；随后打印图标、内置固件明细与自检结果、工具链明细、工具链体积与文件数、器件数据库明细与器件 XML 数，并直接运行内置 CLI 的 `--version` 验证可执行。

最终产物：`<仓库父目录>/烧录工具.app`，可双击直接运行（ad-hoc 签名，换机分发后可能需要重新签名）。`build/` 目录与 `*.app`、`*.png`、`*.icns` 均被 `.gitignore` 排除，不入库。

## 使用流程

1. **打开**：双击 `烧录工具.app`。窗口按内容自然高度出现，自动载入内置「一年限时版」固件并完成识别，同时自动探测一次设备。
2. **选择固件来源**：固件卡顶部三段式选择器切换「一年限时版 / 永久版 / 本地文件」。选择内置版本会自动载入并解析；选「本地文件」后把 `.hex` / `.bin` 拖到拖放区（或点击「或点击选择文件」），BIN 文件需在下方输入框填写起始地址，默认 `0x08000000`。
3. **识别**：固件卡显示固件来源、版本、文件名、格式、大小、起始地址、结束地址、数据长度、记录条数；解析失败时显示具体错误原因。
4. **读取硬件**：确认硬件状态卡显示 ST-LINK 序列号、固件版本、目标电压、MCU 型号、Flash 容量与 CPU 内核；如状态异常可点刷新重试。
5. **烧录**：设备健康且固件有效时烧录按钮可用，点击后依次执行擦除、写入、校验、复位，进度与日志实时更新，日志首行记录本次烧录所用固件来源与版本。
6. **完成提示**：校验通过后提示「校验通过（Download verified successfully）」并复位目标芯片；任何一步失败会在日志中标红并保留 CLI 原始输出。

## HEX / BIN 解析与校验规则

### HEX（Intel HEX，严格模式）

- **文本归一化**：丢弃 BOM；CR 统一转 LF，CRLF 不重复追加；`NEL`、`U+2028`、`U+2029` 归一为 LF；并清理制表符、不换行空格、零宽字符等不可见字符，避免复制粘贴带入的脏字符导致解析失败。
- **行格式**：每行必须以 `:` 开头。
- **长度字段**：长度字段必须为合法的十六进制、且值 ≥ 10 并为偶数。
- **字符数一致**：`bytes.count` 必须等于 `byteCount + 5`（长度 + 地址 + 类型 + 校验和）。
- **校验和**：该行所有字节按 `& 0xFF` 累加必须等于 0，否则报校验和错误。
- **记录类型**：支持 `0x00` 数据、`0x01` EOF、`0x02` 扩展段地址、`0x04` 扩展线性地址、`0x03` 起始段地址（entry）、`0x05` 起始线性地址（entry）；遇到未知类型直接报错。
- **完整性**：必须存在数据记录，且必须存在 EOF 记录（`:00000001FF`），否则提示文件可能被截断。
- **地址区域**：解析得到的起始地址必须满足 `0x08000000 ≤ start < 0x10000000`，否则判定不在 STM32 片上 Flash 区域。

### BIN

- 无地址信息，起始地址取自界面输入（默认 `0x08000000`）。
- 地址文本支持 `0x` 前缀十六进制、8 位十六进制推定与十进制。
- 起始地址同样必须落在 `0x08000000 ≤ addr < 0x10000000`。
- 数据长度等于文件字节数，结束地址由起始地址 + 长度推算。

### 烧写命令实参

```
-c port=SWD freq=4000 reset=HWrst -e all -w <固件路径> [BIN 起始地址] -v -rst
```

- 探测命令：`-c port=SWD freq=4000 reset=HWrst`，应用内探测超时 45 秒（`--selftest` 路径为 40 秒）。
- BIN 固件额外追加格式化后的 `0x%08X` 起始地址。
- 烧写阶段不设主动超时（`timeout: 0`），由用户取消或进程自行结束。

## 命令行自检参数

以下参数均为 `App.swift` 中真实存在的入口（`ArgParser` 同时支持 `--key=value` 与 `--key value` 两种写法；对裸尺寸 token，建议使用等号形式，否则可能被 AppKit 当作待打开文件）。

| 参数 | 作用 | 退出码 |
| --- | --- | --- |
| `--selftest` | 无界面自检：打印 CLI 路径、是否安装、工具链来源/版本与数据库状态（`toolchain` / `database` / `readyForDevice` 行）、探测输出与 `DeviceParser` 解析结果（探测超时 40 秒） | 设备健康 0；器件数据库缺失 3（不探测硬件）；其他失败 2 |
| `--refreshcheck` | 设备读取链路无界面回归：首读、串行化、日志、手动刷新与失败注入 | 通过 0，失败 2 |
| `--parsecheck=<path>` | 单独解析指定固件并输出结果 | 成功 0，异常 1 |
| `--flowcheck=<path>` | 加载固件 → 探测设备 → 判定 `canFlash`（非日志回放） | `canFlash` 为真 0，否则 2 |
| `--fwcheck` | 内置固件自检：解析 bundle 内两版 hex，输出来源、文件、体积、地址范围、字节数、记录数与 entry | 两版均通过 0，任一缺失/失败 1 |
| `--builtinsrc=limited\|permanent\|local` | 配合 `--uicheck`：覆盖默认固件来源，验证切换后的载入与解析 | — |
| `--expectsrc=limited\|permanent\|local` | 配合 `--uicheck`：要求实际生效的固件来源与预期一致，否则计入失败项 | — |
| `--uicheck` | 界面布局自检（启动 2 秒后测量窗口、表头位置、双栏等高与列宽比例等） | 通过 0，失败 3 |
| `--size=<WxH>` | 配合 `--uicheck` 指定窗口尺寸，例如 `--size=1280x820` | — |
| `--auto` | 配合 `--uicheck`：不强制尺寸，验证高度由内容自然高度决定 | — |
| `--winw<pt>` / `--winw=<pt>` | 启动后把窗口改到指定宽度，验证窄屏堆叠后高度重新自适应 | — |
| `--shot=<path>` | 将窗口内容快照导出为 PNG，便于视觉复核 | — |
| `--fw=<path>` | 启动前预加载固件，验证「已选固件」界面形态 | — |
| `--fwlate=<秒>` | 窗口显示后再延迟加载固件，验证内容变高时窗口高度重新自适应 | — |
| `--maxscreen=<pt>` | 模拟较小屏幕的可用高度，验证 85% 上限与压缩逻辑 | — |
| `--nowaitdevice` | 配合 `--uicheck`：不等待设备读取完成，直接测量 | — |
| `--requiredevice` | 配合 `--uicheck`：要求设备状态为 `connected`，否则计入失败项 `device-not-connected` | — |
| `--scrollbottom` | 配合 `--uicheck`：把滚动视图滚到内容末尾，验证滚动可达且底部两栏仍齐平 | — |
| `--dark` / `--light` | 配合 `--uicheck`：强制深色 / 浅色外观后再截图 | — |
| `--simfail=nostlink\|notarget\|oldfw\|timeout` | 自检用失败注入，直接喂入构造的 CLI 失败输出，不触碰真实硬件 | — |

环境变量：

- `MARVIS_LAUNCH_SHOT=/abs/path.png`：真实启动（不带调试参数）时，窗口出现 3 秒后抓取一次窗口快照，用于取证。
- `STLINK_CLI_PATH`：自定义 CLI 路径（可指向可执行文件或所在目录），优先级高于内置。
- `STLINK_DATABASE_PATH`：自定义 `Data_Base` 目录（可指向 `Data_Base` 本身或其父目录），优先级高于 `<CLI>/../Data_Base`。
- `MARVIS_LAUNCH_EXIT`、`PROBE_DEBUG`：调试辅助开关。

## 目录结构

```
ST-Link-Flasher/
├── App.swift              应用入口、窗口高度自适应、命令行参数解析与自检实现
├── ContentView.swift      主界面：固件卡、硬件状态卡、操作区、日志卡与拖放区
├── FlasherViewModel.swift 状态机核心：固件识别、设备探测、烧写流程、日志与阶段推进
├── Firmware.swift         HEX / BIN 解析与校验（FirmwareInfo、HexParser、FirmwareParseError）
├── BuiltinFirmware.swift  内置固件来源枚举与 bundle 内 hex 路径解析（FirmwareSource、BuiltinFirmware）
├── Device.swift           设备字段解析（ANSI 清理、键值映射、健康判定、失败原因归类）
├── CLIRunner.swift        STM32_Programmer_CLI 进程封装（Pipe 双通道、按行回调、超时与取消）
├── Toolchain.swift        工具链与器件数据库解析：自定义 → 内置 → 系统 → PATH，含 Data_Base 判定与缓存
├── DeviceReadCheck.swift  设备读取链路无界面回归（--refreshcheck）
├── LayoutProbe.swift      布局探针与自检环境变量（最小高度、85% 上限、模拟失败注入）
├── Info.plist             Bundle 配置（ID、显示名、版本、最低系统、图标、分类）
├── AppIcon.svg            矢量图标源文件，构建时渲染为 icns
├── build.sh               编译、图标渲染、打包与 ad-hoc 签名脚本
└── .gitignore             排除 build/、*.app、*.png、*.icns 等构建产物
```

Bundle 配置（`Info.plist`）：`CFBundleIdentifier = com.rowen.stlink.flasher`，`CFBundleExecutable = STLinkFlasher`，版本 `1.0.0`（build `1`），分类 `public.app-category.developer-tools`，开发区域 `zh_CN`。

## 已知限制与故障排查

**已知限制**

- 仅支持 arm64，未提供 Intel 或通用二进制构建。
- 仅支持 STM32 片上 Flash 区域（`0x08000000` 起），不支持外部存储器或 QSPI 地址空间。
- CLI 路径按「自定义 → 内置 → 系统 → PATH」解析，内置工具链仅覆盖精简集合（不含 STM32CubeProgrammer 的 GUI、Java 相关与 Stereo/其他芯片支持文件）；如遇特殊芯片或新版本需求，需用 `STLINK_CLI_PATH` 指向本机完整安装。器件数据库按 `STLINK_DATABASE_PATH` → `<CLI>/../Data_Base` 解析，数据库缺失时无法识别任何目标芯片。
- 采用 ad-hoc 签名（`--sign -`），分发给其他机器后可能需要重新签名才能绕过 Gatekeeper。
- 一次只在单窗口内操作单个固件、单块目标板，不提供批量化或命令行烧写模式。
- 内置固件固定为打包时的两份 hex，app 内不支持在线更新；换版本需重新构建（`build.sh --firmware-limited=... --firmware-permanent=...`）。

**故障排查**

| 现象 | 处理方向 |
| --- | --- |
| 提示「未找到 STM32_Programmer_CLI」 | 安装 STM32CubeProgrammer，或确认 CLI 位于固定路径且具备可执行权限 |
| 切换「一年限时版 / 永久版」提示「内置固件缺失」 | 构建时未注入该版本 hex：用 `bash build.sh --with-firmware --firmware-limited=<hex> --firmware-permanent=<hex>` 重新构建；或用 `--fwcheck` 确认 bundle 内容 |
| 固件来源选择器变灰无法切换 | 正在烧录、探测或解析固件，等待完成后再切换 |
| 提示未检测到 ST-LINK | 检查 USB 连接与线缆；确认 ST-LINK 未被其他调试软件独占 |
| 界面显示「器件数据库缺失」 | 构建时未打包 `Data_Base`：用 `bash build.sh --with-database` 重新构建（自动从本机 STM32CubeProgrammer 复制），或用 `--database=<dir>` / `STLINK_DATABASE_PATH` 指定目录后点「重新检测」 |
| ST-LINK 已连接但读不到 MCU（`Unable to list supported devices` / `Cannot identify the device`） | 先看硬件状态卡的数据库状态：缺失即为根源，按上一条处理；确认 `Contents/Resources/Data_Base` 下存在 `STM32_Prog_DB_*.xml` |
| 提示未检测到 STM32 目标芯片 | 数据库已就绪时再检查 SWD 接线（SWDIO / SWCLK / GND / 3.3V），确认目标板已上电 |
| 提示 ST-LINK 固件过旧 | 用 STM32CubeProgrammer 升级 ST-LINK 固件后重试 |
| 提示被其他进程独占 / libusb 通信错误 | 关闭其他占用调试器的 IDE 或工具，重新插拔后刷新 |
| HEX 解析报「缺少 EOF 记录」 | 固件被截断，重新导出完整 HEX |
| 解析报「起始地址不在 STM32 片上 Flash 区域」 | 确认固件链接地址，或为 BIN 填写正确的起始地址 |
| 烧写后校验未通过 | 查看日志中的 CLI 原始输出，确认 Flash 写保护、供电稳定性与固件完整性 |
| 窗口高度异常 | 手动调整过高度后程序不再自动压缩；可重启应用恢复自适应 |

## License

未指定许可证。源码中未声明任何许可证，仓库亦未附带 `LICENSE` 文件；如需开源发布，建议补充明确的许可证（如 MIT、Apache-2.0 或 GPL-3.0）并在本段说明选择与适用范围。在补充之前，默认保留全部权利。
