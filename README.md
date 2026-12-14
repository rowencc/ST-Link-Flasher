# ST-Link-Flasher

**ST-Link 烧写工具 macOS 版**

通过 ST-LINK V2 对 STM32 烧写 HEX / BIN 固件的 macOS 图形化工具。全部烧写动作由本机已安装的 STM32CubeProgrammer 命令行 `STM32_Programmer_CLI` 完成，本程序负责固件解析校验、设备状态读取、流程编排与日志呈现。

---

## 简介

本工具是一个 SwiftUI 单窗口应用，面向日常嵌入式调试场景：拖入 `.hex` / `.bin` 固件后自动解析并校验地址范围，读取 ST-LINK 与目标芯片状态，一键完成擦除、写入、校验与复位，并把 CLI 原始输出实时回显为可读日志。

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

## 环境要求

| 项目 | 要求 |
| --- | --- |
| 操作系统 | macOS 13.0 及以上（`LSMinimumSystemVersion = 13.0`） |
| 架构 | arm64（`build.sh` 固定 `-target arm64-apple-macos13.0`） |
| 编译工具 | Xcode Command Line Tools 中的 `swiftc`（SwiftUI / AppKit 框架随系统提供） |
| 运行时依赖 | STM32CubeProgrammer，且 CLI 必须位于下方固定路径 |

程序使用的 CLI 路径为硬编码常量（`CLIRunner.cliPath`），不做注册表式查找：

```
/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin/STM32_Programmer_CLI
```

启动探测前用 `FileManager.default.isExecutableFile(atPath:)` 检查该路径是否可执行，不可执行则提示「未找到 STM32_Programmer_CLI，请确认 STM32CubeProgrammer 已安装」。ST-LINK 驱动由 STM32CubeProgrammer 安装包提供。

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

脚本行为（`set -euo pipefail`）：

1. `SRC_DIR` = 脚本所在目录，`OUT_DIR` = 其父目录，`BUILD_DIR = $OUT_DIR/build`，产物 bundle 为 `$OUT_DIR/烧录工具.app`，二进制为 `$BUILD_DIR/STLinkFlasher`。
2. 编译：`swiftc -O -target arm64-apple-macos13.0 -framework SwiftUI -framework AppKit "$SRC_DIR"/*.swift -o "$BIN"`。
3. 图标：将 `AppIcon.svg` 渲染为 PNG，渲染器按优先级依次尝试 `rsvg-convert` → Python `cairosvg` → Google Chrome headless → `qlmanage`；再用 `sips` 生成各尺寸 iconset，最后由 `iconutil -c icns` 合成 `AppIcon.icns`。
4. 打包：复制二进制、`Info.plist`、`AppIcon.icns`、`AppIcon.svg` 进 bundle，写入 `PkgInfo`（`APPL????`），并 `chmod +x`。
5. 签名与校验：`codesign --force --deep --sign - "$BUNDLE"` 做 ad-hoc 签名，随后 `codesign --verify --verbose=2 "$BUNDLE"` 校验。

最终产物：`<仓库父目录>/烧录工具.app`，可双击直接运行（ad-hoc 签名，换机分发后可能需要重新签名）。`build/` 目录与 `*.app`、`*.png`、`*.icns` 均被 `.gitignore` 排除，不入库。

## 使用流程

1. **打开**：双击 `烧录工具.app`。窗口按内容自然高度出现，同时自动探测一次设备。
2. **拖入固件**：把 `.hex` / `.bin` 拖到拖放区（或点击「或点击选择文件」）。BIN 文件需在下方输入框填写起始地址，默认 `0x08000000`。
3. **识别**：固件卡显示文件名、格式、大小、起始地址、结束地址、数据长度、记录条数；解析失败时显示具体错误原因。
4. **读取硬件**：确认硬件状态卡显示 ST-LINK 序列号、固件版本、目标电压、MCU 型号、Flash 容量与 CPU 内核；如状态异常可点刷新重试。
5. **烧录**：设备健康且固件有效时烧录按钮可用，点击后依次执行擦除、写入、校验、复位，进度与日志实时更新。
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
| `--selftest` | 无界面自检：打印 CLI 路径、是否安装、探测输出与 `DeviceParser` 解析结果（探测超时 40 秒） | 设备健康 0，否则 2 |
| `--refreshcheck` | 设备读取链路无界面回归：首读、串行化、日志、手动刷新与失败注入 | 通过 0，失败 2 |
| `--parsecheck=<path>` | 单独解析指定固件并输出结果 | 成功 0，异常 1 |
| `--flowcheck=<path>` | 加载固件 → 探测设备 → 判定 `canFlash`（非日志回放） | `canFlash` 为真 0，否则 2 |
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
- `MARVIS_LAUNCH_EXIT`、`PROBE_DEBUG`：调试辅助开关。

## 目录结构

```
ST-Link-Flasher/
├── App.swift              应用入口、窗口高度自适应、命令行参数解析与自检实现
├── ContentView.swift      主界面：固件卡、硬件状态卡、操作区、日志卡与拖放区
├── FlasherViewModel.swift 状态机核心：固件识别、设备探测、烧写流程、日志与阶段推进
├── Firmware.swift         HEX / BIN 解析与校验（FirmwareInfo、HexParser、FirmwareParseError）
├── Device.swift           设备字段解析（ANSI 清理、键值映射、健康判定、失败原因归类）
├── CLIRunner.swift        STM32_Programmer_CLI 进程封装（Pipe 双通道、按行回调、超时与取消）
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
- STM32CubeProgrammer 的 CLI 路径为硬编码，非默认安装位置无法识别。
- 采用 ad-hoc 签名（`--sign -`），分发给其他机器后可能需要重新签名才能绕过 Gatekeeper。
- 一次只在单窗口内操作单个固件、单块目标板，不提供批量化或命令行烧写模式。

**故障排查**

| 现象 | 处理方向 |
| --- | --- |
| 提示「未找到 STM32_Programmer_CLI」 | 安装 STM32CubeProgrammer，或确认 CLI 位于固定路径且具备可执行权限 |
| 提示未检测到 ST-LINK | 检查 USB 连接与线缆；确认 ST-LINK 未被其他调试软件独占 |
| 提示未检测到 STM32 目标芯片 | 检查 SWD 接线（SWDIO / SWCLK / GND / 3.3V），确认目标板已上电 |
| 提示 ST-LINK 固件过旧 | 用 STM32CubeProgrammer 升级 ST-LINK 固件后重试 |
| 提示被其他进程独占 / libusb 通信错误 | 关闭其他占用调试器的 IDE 或工具，重新插拔后刷新 |
| HEX 解析报「缺少 EOF 记录」 | 固件被截断，重新导出完整 HEX |
| 解析报「起始地址不在 STM32 片上 Flash 区域」 | 确认固件链接地址，或为 BIN 填写正确的起始地址 |
| 烧写后校验未通过 | 查看日志中的 CLI 原始输出，确认 Flash 写保护、供电稳定性与固件完整性 |
| 窗口高度异常 | 手动调整过高度后程序不再自动压缩；可重启应用恢复自适应 |

## License

未指定许可证。源码中未声明任何许可证，仓库亦未附带 `LICENSE` 文件；如需开源发布，建议补充明确的许可证（如 MIT、Apache-2.0 或 GPL-3.0）并在本段说明选择与适用范围。在补充之前，默认保留全部权利。
