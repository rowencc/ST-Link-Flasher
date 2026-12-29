import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers

// MARK: - 阶段定义

enum FlashStage: String {
    case idle = "待机"
    case detecting = "探测"
    case erasing = "擦除"
    case writing = "写入"
    case verifying = "校验"
    case resetting = "复位"
    case done = "完成"
    case failed = "失败"

    var rank: Int {
        switch self {
        case .idle: return 0
        case .detecting: return 1
        case .erasing: return 2
        case .writing: return 3
        case .verifying: return 4
        case .resetting: return 5
        case .done: return 6
        case .failed: return 7
        }
    }
}

// MARK: - 日志与结果摘要

struct LogEntry: Identifiable {
    let id = UUID()
    let date: Date
    let stage: FlashStage
    let text: String
    let isError: Bool

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var timeText: String { LogEntry.formatter.string(from: date) }
}

struct FlashSummary {
    var success: Bool
    var deviceName: String
    var dataSize: String
    var startAddress: String
    var addressRange: String
    var verification: String
    var duration: String
    var failureStage: String?
    var failureReason: String?
}

// MARK: - 主视图模型

final class FlasherViewModel: ObservableObject {

    // 固件
    @Published var firmware: FirmwareInfo?
    @Published var firmwareError: String?
    @Published var firmwareLoading = false
    @Published var binSourceURL: URL?
    @Published var binAddressText = "0x08000000"
    /// 当前选中的固件来源：默认「一年限时版」（内置），可切永久版或本地文件
    @Published var firmwareSource: FirmwareSource = .limited

    // 硬件
    @Published var device: DeviceInfo?
    @Published var deviceError: String?
    @Published var isDetecting = false
    /// 是否已完成过至少一次设备状态读取：用于区分「未读取」与「读取失败」两种状态
    @Published var hasReadDevice = false
    /// 最近一次设备状态读取耗时（秒）
    @Published var lastReadDuration: Double = 0

    // 烧录
    @Published var isFlashing = false
    @Published var stage: FlashStage = .idle
    @Published var stageDetail = "等待固件与硬件检测"
    @Published var progress: Double = 0
    @Published var logs: [LogEntry] = []
    @Published var summary: FlashSummary?
    @Published var showSummary = false
    @Published var isDropTargeted = false

    // 工具链（STM32_Programmer_CLI + 依赖）
    /// 当前解析到的工具链状态：来源（内置/系统/PATH/自定义/未找到）、版本、路径
    @Published var toolchain: ToolchainStatus = ToolchainResolver.current()
    /// 「重新检测」进行中
    @Published var toolchainChecking = false

    private let runner = CLIRunner()
    private var flashFailureStage: String?
    private var flashFailureReason: String?
    /// 探测串行化闸门：isDetecting 之外再加一道，防止自动读取与手动刷新在同一帧内并发触发
    private var detectInFlight = false
    /// 启动自动读取是否已排程，避免视图重复 onAppear 时重复探测
    private var didScheduleInitialRead = false
    /// 烧录前若状态未读取，先自动读取一次，成功后继续烧录
    private var pendingFlashAfterDetect = false

    init() {
        // 启动时把解析结果同步给自检/探针（uicheck 会打印这一项）
        AppEnvironment.lastToolchainText = toolchain.selftestText
    }

    // MARK: 工具链

    /// UI 摘要：`工具链：内置 v2.23.0` / `未检测到工具链`
    var toolchainSummaryText: String { toolchain.summaryText }
    var toolchainAvailable: Bool { toolchain.isAvailable }
    /// 器件数据库（Data_Base）状态文案：CLI 可用但数据库缺失时单独提示
    var databaseSummaryText: String { toolchain.database.summaryText }
    var databaseAvailable: Bool { toolchain.database.isAvailable }
    /// 只有 CLI 与器件数据库都就绪，才允许读取芯片与烧写
    var toolchainReadyForDevice: Bool { toolchain.isReadyForDevice }
    var toolchainDownloadURL: URL { URL(string: ToolchainResolver.downloadPage)! }

    /// 「重新检测」：强制重新探测 自定义 / 内置 / 系统 / PATH
    func refreshToolchain() {
        guard !toolchainChecking else { return }
        toolchainChecking = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let status = ToolchainResolver.current(refresh: true)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.toolchainChecking = false
                self.toolchain = status
                AppEnvironment.lastToolchainText = status.selftestText
                self.appendLog("工具链重新检测：\(status.detailText)", stage: .idle, isError: !status.isAvailable)
                // 缺失后重新检测到可用工具链：顺带刷新一次设备状态，避免停留在「无工具链」失败态
                if status.isAvailable, self.deviceState == .disconnected, !self.isFlashing, !self.isDetecting {
                    self.detectDevice(trigger: "工具链就绪后刷新")
                }
            }
        }
    }

    /// 打开官方下载页。仅打开浏览器，不做静默下载、不静默安装、不调用任何安装器。
    func openToolchainDownloadPage() {
        NSWorkspace.shared.open(toolchainDownloadURL)
        appendLog("已在浏览器打开 STM32CubeProgrammer 官方下载页，安装完成后点击「重新检测」", stage: .idle)
    }

    // MARK: 派生状态

    /// 设备四态：未读取 / 读取中 / 已连接 / 未连接。
    /// 只有真实探测过且失败才进入 disconnected，启动瞬间绝不再显示「未连接硬件」。
    enum DeviceReadState {
        case notRead
        case reading
        case connected
        case disconnected
    }

    var deviceState: DeviceReadState {
        if isDetecting { return .reading }
        if !hasReadDevice { return .notRead }
        if let device = device, device.isHealthy { return .connected }
        return .disconnected
    }

    /// 供自检/日志输出的状态字符串
    var deviceStateText: String {
        switch deviceState {
        case .notRead: return "notRead"
        case .reading: return "reading"
        case .connected: return "connected"
        case .disconnected: return "disconnected"
        }
    }

    /// 供自检输出的字段摘要
    var deviceSummaryText: String {
        guard let d = device else { return "none" }
        return "sn=\(d.serial) fw=\(d.firmwareVersion) volt=\(d.voltage) mcu=\(d.deviceName) id=\(d.deviceId) flash=\(d.flashSize) cpu=\(d.cpu) healthy=\(d.isHealthy) reason=\(d.errorMessage ?? "-")"
    }

    var canFlash: Bool {
        guard firmware != nil, !isFlashing, !isDetecting, !firmwareLoading else { return false }
        // 器件数据库缺失时禁止烧写：CLI 无法识别目标芯片，烧写必然失败或落到错误型号
        guard toolchain.database.isAvailable else { return false }
        switch deviceState {
        case .connected:
            return true
        case .notRead:
            // 尚未读取：允许点击，真正的判定发生在点下去之后（先自动读取一次再决定是否烧录）
            return true
        case .reading, .disconnected:
            return false
        }
    }

    var disabledReason: String {
        if !toolchain.isAvailable {
            return "未检测到工具链：请点击「下载官方 STM32CubeProgrammer」安装，或在环境变量 STLINK_CLI_PATH 指定自定义路径后点击「重新检测」"
        }
        if !toolchain.database.isAvailable {
            return ToolchainResolver.databaseMissingHint
        }
        if firmware == nil {
            if firmwareError != nil { return "请先修正固件识别问题" }
            if firmwareSource.isBuiltin { return "内置\(firmwareSource.title)固件未载入：请重新选择固件来源" }
            return "请先拖入或选择固件文件"
        }
        switch deviceState {
        case .reading:
            return "正在读取设备状态…"
        case .notRead:
            return "点击「开始烧录」会先自动读取一次设备状态"
        case .disconnected:
            return "设备未连接，请检查 ST-LINK 与目标板连接后点击「刷新设备状态」重试"
        case .connected:
            return ""
        }
    }

    // MARK: 日志

    func appendLog(_ text: String, stage: FlashStage? = nil, isError: Bool = false) {
        let entry = LogEntry(date: Date(), stage: stage ?? self.stage, text: text, isError: isError)
        logs.append(entry)
        if logs.count > 4000 {
            logs.removeFirst(logs.count - 4000)
        }
    }

    func clearLogs() {
        logs.removeAll()
    }

    func copyLogs() {
        let text = logs.map { "\($0.timeText) [\($0.stage.rawValue)] \($0.text)" }.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: 固件选择

    func chooseFile() {
        guard !isFlashing else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 STM32 固件（.hex / .bin）"
        panel.prompt = "选择"
        var types: [UTType] = []
        if let hex = UTType(filenameExtension: "hex") { types.append(hex) }
        if let bin = UTType(filenameExtension: "bin") { types.append(bin) }
        panel.allowedContentTypes = types.isEmpty ? [.data] : types
        if panel.runModal() == .OK, let url = panel.url {
            loadFirmware(url: url)
        }
    }

    // MARK: 固件来源（内置一年限时版 / 内置永久版 / 本地文件）

    /// 固件来源是否可切换：烧录或探测进行中一律禁止，避免写到一半换版本
    var canChangeFirmwareSource: Bool { !isFlashing && !isDetecting && !firmwareLoading }

    /// 固件来源区域的提示文案（含锁定原因）
    var firmwareSourceHint: String {
        if isFlashing { return "烧录进行中，固件来源已锁定" }
        if isDetecting { return "正在探测硬件，固件来源已锁定" }
        if firmwareLoading { return "正在解析固件，请稍候" }
        switch firmwareSource {
        case .limited, .permanent:
            return "内置固件随 App 打包，选中后自动解析识别，无需外部文件"
        case .local:
            return "拖入或点击选择本地 .hex / .bin 固件"
        }
    }

    /// 固件状态摘要：来源、内置/本地、版本、文件名与地址信息（供日志与自检输出）
    var firmwareSourceSummaryText: String {
        guard let firmware = firmware else {
            let origin = firmwareSource.isBuiltin ? "内置" : "本地"
            let version = firmwareSource.versionText.isEmpty ? "none" : firmwareSource.versionText
            return "source=\(firmwareSource.rawValue) origin=\(origin) version=\(version) loaded=no file=none"
        }
        let origin = firmware.source.isBuiltin ? "内置" : "本地"
        let version = firmware.source.versionText.isEmpty ? "local" : firmware.source.versionText
        return "source=\(firmware.source.rawValue) origin=\(origin) version=\(version) loaded=yes file=\(firmware.fileName) start=\(String(format: "0x%08X", firmware.startAddress)) end=\(String(format: "0x%08X", firmware.endAddress)) bytes=\(firmware.dataLength) records=\(firmware.recordCount)"
    }

    /// 把固件来源状态同步给自检/探针
    private func syncFirmwareEnvironment() {
        AppEnvironment.firmwareLoaded = (firmware != nil)
        AppEnvironment.lastFirmwareSourceText = firmwareSourceSummaryText
    }

    /// 切换固件来源：清空旧固件 → 内置版本自动载入并重新解析，本地文件等待用户选择
    func selectSource(_ source: FirmwareSource) {
        guard source != firmwareSource else {
            // 再次点选同一内置版本，视为「重新载入」，方便固件被替换后刷新
            if source.isBuiltin { loadBuiltinFirmware(source) }
            return
        }
        guard canChangeFirmwareSource else {
            appendLog("烧录或探测进行中，暂不能切换固件来源",
                      stage: isFlashing ? .writing : .detecting, isError: true)
            return
        }
        firmwareSource = source
        clearFirmware()
        if source.isBuiltin {
            appendLog("已切换固件来源：\(source.title)（内置）", stage: .idle)
            loadBuiltinFirmware(source)
        } else {
            appendLog("已切换固件来源：本地文件，请拖入或选择固件", stage: .idle)
            stageDetail = "等待选择本地固件"
            syncFirmwareEnvironment()
        }
    }

    /// 载入内置固件并完成解析识别
    func loadBuiltinFirmware(_ source: FirmwareSource) {
        guard source.isBuiltin else { return }
        guard !isFlashing else {
            appendLog("烧录进行中，暂不能更换固件", stage: .writing, isError: true)
            return
        }
        guard !isDetecting, !firmwareLoading else {
            appendLog("正在探测或解析固件中，暂不能重新载入固件", stage: .detecting, isError: true)
            return
        }
        firmwareSource = source
        guard let url = BuiltinFirmware.url(for: source) else {
            let message = BuiltinFirmware.missingMessage(for: source)
            firmware = nil
            firmwareError = message
            binSourceURL = nil
            stage = .idle
            progress = 0
            stageDetail = "内置固件缺失"
            appendLog(message, stage: .idle, isError: true)
            syncFirmwareEnvironment()
            return
        }
        loadFirmware(url: url, origin: source)
    }

    /// 启动时载入默认来源（一年限时版）；`--fw` 预置本地固件或 `--builtinsrc` 自检覆盖时跳过
    func loadDefaultFirmware() {
        guard AppEnvironment.preloadedFirmwareURL == nil else { return }
        let source = AppEnvironment.preferredBuiltinSource ?? .limited
        if source.isBuiltin {
            loadBuiltinFirmware(source)
        } else {
            firmwareSource = .local
            clearFirmware()
        }
    }

    /// 重新载入当前来源：内置版本重新解析，本地文件重新打开选择面板
    func reloadCurrentFirmware() {
        if firmwareSource.isBuiltin {
            loadBuiltinFirmware(firmwareSource)
        } else {
            chooseFile()
        }
    }

    func loadFirmware(url: URL, origin: FirmwareSource = .local) {
        guard !isFlashing else {
            appendLog("烧录进行中，暂不能更换固件", stage: .writing, isError: true)
            return
        }
        let ext = url.pathExtension.lowercased()
        guard ext == "hex" || ext == "bin" else {
            firmwareSource = origin
            binSourceURL = nil
            firmware = nil
            firmwareError = "不支持的文件格式（.\(ext)），仅支持 .hex 与 .bin"
            appendLog("文件格式不支持：\(url.lastPathComponent)", stage: .idle, isError: true)
            syncFirmwareEnvironment()
            return
        }

        firmwareSource = origin
        binSourceURL = (ext == "bin") ? url : nil
        firmware = nil
        firmwareError = nil
        stage = .idle
        progress = 0
        syncFirmwareEnvironment()

        if ext == "bin" {
            recognizeBin(url: url, addressText: binAddressText, source: origin)
        } else {
            recognizeHex(url: url, source: origin)
        }
    }

    func clearFirmware() {
        firmware = nil
        firmwareError = nil
        binSourceURL = nil
        stage = .idle
        progress = 0
        stageDetail = "等待固件与硬件检测"
        syncFirmwareEnvironment()
    }

    func revalidateBin() {
        guard firmware == nil || firmware?.format == .bin, let url = binSourceURL else { return }
        recognizeBin(url: url, addressText: binAddressText, autoDetect: device == nil, source: firmwareSource)
    }

    private func recognizeHex(url: URL, source: FirmwareSource) {
        firmwareLoading = true
        stageDetail = "正在解析 HEX 固件…"
        let origin = source.isBuiltin ? "内置 \(source.title)" : "本地文件"
        appendLog("开始识别固件（\(origin)）：\(url.lastPathComponent)", stage: .idle)

        DispatchQueue.global(qos: .userInitiated).async {
            var info: FirmwareInfo?
            var message: String?

            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                guard fileSize > 0 else {
                    throw FirmwareParseError("文件为空，无法识别固件")
                }
                let contents = try String(contentsOf: url, encoding: .utf8)
                let parsed = try HexParser.parse(contents: contents)

                var warnings: [String] = []
                if parsed.dataBytes > 4 * 1024 * 1024 {
                    warnings.append("数据长度超过 4 MB，超出多数 STM32 片内 Flash 容量")
                }
                info = FirmwareInfo(url: url,
                                    format: .hex,
                                    fileSize: fileSize,
                                    startAddress: parsed.start,
                                    endAddress: parsed.end,
                                    dataLength: UInt32(clamping: parsed.dataBytes),
                                    recordCount: parsed.records,
                                    entryAddress: parsed.entry,
                                    warnings: warnings,
                                    source: source)
            } catch {
                message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }

            DispatchQueue.main.async {
                self.firmwareLoading = false
                if let info = info {
                    self.firmware = info
                    self.firmwareError = nil
                    self.stageDetail = "固件识别通过，等待硬件检测"
                    self.appendLog("固件来源：\(info.source.detailText)", stage: .idle)
                    self.appendLog("固件识别通过：\(info.format.rawValue) · \(info.addressRangeText) · 数据 \(info.dataLengthText) · \(info.recordCount) 条记录", stage: .idle)
                    for warning in info.warnings {
                        self.appendLog("提示：\(warning)", stage: .idle)
                    }
                    self.syncFirmwareEnvironment()
                    self.detectDevice()
                } else {
                    self.firmware = nil
                    self.firmwareError = message ?? "固件解析失败"
                    self.stageDetail = "固件识别失败"
                    self.appendLog("固件识别失败：\(message ?? "未知原因")", stage: .idle, isError: true)
                    self.syncFirmwareEnvironment()
                }
            }
        }
    }

    private func recognizeBin(url: URL, addressText: String, autoDetect: Bool = true, source: FirmwareSource = .local) {
        firmwareLoading = true
        defer { firmwareLoading = false }

        guard let address = Self.parseAddress(addressText) else {
            firmware = nil
            firmwareError = "起始地址无效：\(addressText)，示例 0x08000000"
            appendLog("起始地址无效：\(addressText)", stage: .idle, isError: true)
            syncFirmwareEnvironment()
            return
        }
        guard address >= 0x08000000, address < 0x10000000 else {
            firmware = nil
            firmwareError = String(format: "起始地址 0x%08X 不在 STM32 片上 Flash 区域（0x08000000 起）", address)
            appendLog(String(format: "起始地址 0x%08X 不在 STM32 片上 Flash 区域", address), stage: .idle, isError: true)
            syncFirmwareEnvironment()
            return
        }

        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard fileSize > 0 else {
            firmware = nil
            firmwareError = "文件为空，无法识别固件"
            appendLog("文件为空：\(url.lastPathComponent)", stage: .idle, isError: true)
            syncFirmwareEnvironment()
            return
        }

        let length = UInt32(clamping: Int(fileSize))
        let endAddress = address &+ length &- 1
        let info = FirmwareInfo(url: url,
                                format: .bin,
                                fileSize: fileSize,
                                startAddress: address,
                                endAddress: endAddress,
                                dataLength: length,
                                recordCount: 0,
                                entryAddress: nil,
                                warnings: [],
                                source: source)
        firmware = info
        firmwareError = nil
        stageDetail = "固件识别通过，等待硬件检测"
        appendLog("固件来源：\(info.source.detailText)", stage: .idle)
        appendLog("固件识别通过：BIN · \(info.addressRangeText) · 数据 \(info.dataLengthText)", stage: .idle)
        syncFirmwareEnvironment()
        if autoDetect { detectDevice() }
    }

    static func parseAddress(_ text: String) -> UInt32? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "")
            .lowercased()
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("0x") {
            value = String(value.dropFirst(2))
            guard !value.isEmpty else { return nil }
            return UInt32(value, radix: 16)
        }
        if value.count >= 8, value.allSatisfy({ $0.isHexDigit }) {
            return UInt32(value, radix: 16)
        }
        return UInt32(value)
    }

    // MARK: 硬件探测

    /// 启动即自动读取：只在「尚未读取过」时触发一次，延后一帧以避开首帧空结果
    func startInitialReadIfNeeded() {
        guard !hasReadDevice, !isDetecting, !didScheduleInitialRead else { return }
        didScheduleInitialRead = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            // 二次校验：延迟期间若用户已手动读取成功，就不再重复探测
            guard !self.hasReadDevice, !self.isDetecting, !self.detectInFlight else { return }
            self.detectDevice(trigger: "启动自动读取")
        }
    }

    /// 读取/刷新设备状态。`trigger` 只用于日志区分来源（启动自动读取 / 手动刷新 / 烧录前自动读取）。
    /// `retryAllowed`：遇到 USB 通信类瞬时错误（如插拔后首次握手未就绪）时允许自动重试一次。
    func detectDevice(trigger: String = "手动刷新", retryAllowed: Bool = true) {
        guard !isFlashing else {
            appendLog("烧录进行中，暂不读取设备状态（\(trigger)）", stage: .detecting, isError: true)
            return
        }
        // 串行化：按钮禁用是第一道闸门，这里再兜一道，避免自动读取与手动刷新撞车导致多次 CLI 抢占 ST-LINK
        guard !isDetecting, !detectInFlight else {
            appendLog("已有设备状态读取正在进行，忽略本次重复触发（\(trigger)）", stage: .detecting)
            return
        }
        guard CLIRunner.isInstalled else {
            hasReadDevice = true
            detectInFlight = false
            device = nil
            deviceError = "未找到 STM32_Programmer_CLI：\(CLIRunner.cliPath)"
            stageDetail = "未能读取设备状态"
            appendLog("未找到 STM32_Programmer_CLI，请确认 STM32CubeProgrammer 已安装", stage: .detecting, isError: true)
            AppEnvironment.deviceReadDone = true
            AppEnvironment.lastDeviceStateText = deviceStateText
            AppEnvironment.lastDeviceSummary = deviceSummaryText
            return
        }
        // 器件数据库（Data_Base）缺失：CLI 只能连上探针，无法识别目标 MCU，直接明确报错，不去跑必然失败的探测
        guard toolchain.database.isAvailable else {
            hasReadDevice = true
            detectInFlight = false
            device = nil
            deviceError = ToolchainResolver.databaseMissingHint
            stageDetail = "器件数据库缺失，无法识别目标芯片"
            appendLog("读取设备状态已中止：\(ToolchainResolver.databaseMissingHint)", stage: .detecting, isError: true)
            AppEnvironment.deviceReadDone = true
            AppEnvironment.lastDeviceStateText = deviceStateText
            AppEnvironment.lastDeviceSummary = deviceSummaryText
            return
        }

        detectInFlight = true
        isDetecting = true
        device = nil
        deviceError = nil
        stage = .detecting
        progress = 0.06
        stageDetail = "正在读取 ST-LINK 与目标芯片信息（SWD 4000 kHz / Under Reset）…"
        appendLog("开始读取设备状态（\(trigger)）：-c port=SWD freq=4000 reset=HWrst", stage: .detecting)

        let startedAt = Date()

        let finish: (Int32, String?, String) -> Void = { [weak self] code, launchError, output in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.detectInFlight = false
                self.stage = .idle
                self.progress = 0
                let elapsedValue = Date().timeIntervalSince(startedAt)
                self.lastReadDuration = elapsedValue
                let elapsed = String(format: "%.1f", elapsedValue)

                // 失败原因（launch 失败 / 解析出的具体原因）先算出来，用于判断是否属于可重试的瞬时错误
                var failureReason: String? = nil
                if let launchError = launchError {
                    failureReason = "无法启动 CLI：\(launchError)"
                } else {
                    let info = DeviceParser.parse(output)
                    if info.isHealthy {
                        self.device = info
                        self.deviceError = nil
                        self.hasReadDevice = true
                        self.stageDetail = "硬件状态正常，可以开始烧录"
                        self.appendLog("设备状态读取成功（耗时 \(elapsed) s）：\(info.deviceName) · Device ID \(info.deviceId) · Flash \(info.flashSize) · 电压 \(info.voltage) · CPU \(info.cpu)", stage: .detecting)
                    } else {
                        failureReason = info.errorMessage ?? "未能读取目标芯片信息（CLI 退出码 \(code)）"
                    }
                }

                if let reason = failureReason {
                    // USB 通信类瞬时错误（上一次 CLI 句柄尚未释放 / 刚插拔）：不落失败态，自动重试一次
                    let transient = reason.contains("超时") || reason.contains("libusb") || reason.contains("通信")
                        || reason.contains("独占") || reason.contains("exclusive")
                    if transient && retryAllowed {
                        self.isDetecting = false
                        self.stageDetail = "正在读取 ST-LINK 与目标芯片信息（调试器句柄未就绪，自动重试中）…"
                        self.appendLog("调试器暂不可用（\(reason)），0.4 s 后自动重试一次设备读取", stage: .detecting)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                            self?.detectDevice(trigger: trigger + "（自动重试）", retryAllowed: false)
                        }
                        return
                    }
                    self.device = nil
                    self.deviceError = reason
                    self.hasReadDevice = true
                    self.stageDetail = "设备状态读取失败，请检查连接"
                    self.appendLog("设备状态读取失败（耗时 \(elapsed) s）：\(reason)", stage: .detecting, isError: true)
                }
                self.isDetecting = false
                AppEnvironment.deviceReadDone = true
                AppEnvironment.lastDeviceStateText = self.deviceStateText
                AppEnvironment.lastDeviceSummary = self.deviceSummaryText
                self.resumePendingFlashIfNeeded()
            }
        }

        if let simulated = AppEnvironment.simulatedDetectFailure {
            // 自检用：不触碰真实硬件，直接喂入与真实 CLI 等价的失败输出，验证失败文案是否具体
            let canned: String
            switch simulated {
            case "nostlink":
                canned = "Error: No ST-LINK detected. Please connect the ST-LINK."
            case "notarget":
                canned = "ST-LINK SN     : 210046000B0000364334534E\nST-LINK FW     : V2J48S7\nError: No STM32 target found, please check the connections."
            case "oldfw":
                canned = "ST-LINK SN     : 210046000B0000364334534E\nError: Old ST-LINK firmware version. Upgrade ST-LINK firmware."
            default:
                canned = "Error: libusb_transfer_data failed: LIBUSB_ERROR_TIMEOUT (libusb timed out)"
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { finish(1, nil, canned) }
            return
        }

        let probeArguments = ["-c", "port=SWD", "freq=4000", "reset=HWrst"]
        runner.run(arguments: probeArguments, timeout: 45, onLine: { [weak self] line in
            DispatchQueue.main.async { self?.appendLog(line, stage: .detecting) }
        }, completion: { code, launchError, output in
            finish(code, launchError, output)
        })
    }

    /// 烧录前自动读取结束后：成功则继续烧录，失败则中止并给出具体原因
    private func resumePendingFlashIfNeeded() {
        guard pendingFlashAfterDetect else { return }
        pendingFlashAfterDetect = false
        if deviceState == .connected {
            appendLog("设备状态已确认，继续开始烧录", stage: .erasing)
            flash()
        } else {
            appendLog("烧录已中止：\(deviceError ?? "设备未连接")", stage: .failed, isError: true)
            stageDetail = "烧录已中止：设备未连接"
        }
    }

    // MARK: 烧录

    func flash() {
        // 前置校验：未找到工具链时禁止开始烧写，并给出明确原因
        guard toolchain.isAvailable else {
            stageDetail = "未检测到工具链，无法烧写"
            appendLog("烧录未开始：\(toolchain.summaryText)。请点击「下载官方 STM32CubeProgrammer」安装后重新检测，或用 STLINK_CLI_PATH 指定自定义路径", stage: .idle, isError: true)
            return
        }
        // 前置校验：器件数据库缺失时禁止烧写（CLI 无法识别目标芯片，不做静默降级）
        guard toolchain.database.isAvailable else {
            stageDetail = "器件数据库缺失，无法烧写"
            appendLog("烧录未开始：\(ToolchainResolver.databaseMissingHint)", stage: .idle, isError: true)
            return
        }
        guard firmware != nil, !isFlashing, !isDetecting, !firmwareLoading else { return }

        // 状态未读取：先自动读取一次，再按读取结果决定是否真正开始烧录
        if deviceState == .notRead {
            pendingFlashAfterDetect = true
            appendLog("开始烧录前先自动读取一次设备状态", stage: .detecting)
            detectDevice(trigger: "烧录前自动读取")
            return
        }
        guard canFlash, let firmware = firmware else {
            if deviceState == .disconnected {
                appendLog("烧录未开始：\(deviceError ?? "设备未连接")", stage: .failed, isError: true)
            }
            return
        }

        isFlashing = true
        stage = .erasing
        progress = 0.12
        stageDetail = "开始烧录：擦除全部 Flash…"
        flashFailureStage = nil
        flashFailureReason = nil

        var arguments = ["-c", "port=SWD", "freq=4000", "reset=HWrst", "-e", "all", "-w", firmware.url.path]
        if firmware.format == .bin {
            arguments.append(String(format: "0x%08X", firmware.startAddress))
        }
        arguments.append(contentsOf: ["-v", "-rst"])

        appendLog("烧录固件来源：\(firmware.source.detailText)\(firmware.source.versionText.isEmpty ? "" : " · 版本 \(firmware.source.versionText)")", stage: .erasing)
        appendLog("执行：STM32_Programmer_CLI \(arguments.joined(separator: " "))", stage: .erasing)
        appendLog("注意：-e all 将擦除目标芯片全部 Flash，原固件会被覆盖", stage: .erasing)

        let startedAt = Date()
        runner.run(
            arguments: arguments,
            timeout: 0,
            onLine: { [weak self] line in
                DispatchQueue.main.async {
                    self?.handleFlashLine(line)
                }
            },
            completion: { [weak self] code, launchError, output in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.finishFlash(exitCode: code,
                                     launchError: launchError,
                                     output: output,
                                     startedAt: startedAt,
                                     firmware: firmware)
                }
            }
        )
    }

    private func handleFlashLine(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        updateStageByKeyword(trimmed)
        if let percent = Self.percentValue(trimmed) {
            applyPercent(percent)
        }

        let isProgressBar = trimmed.contains("%") && (trimmed.contains("[") || trimmed.contains("="))
        if isProgressBar { return }

        let isError = Self.isErrorLine(trimmed)
        if isError {
            flashFailureReason = trimmed
            if flashFailureStage == nil { flashFailureStage = stage.rawValue }
        }
        appendLog(trimmed, stage: stage, isError: isError)
    }

    private func updateStageByKeyword(_ line: String) {
        let lower = line.lowercased()
        if lower.contains("erasing") || lower.contains("mass erase") {
            advance(to: .erasing, base: 0.12, detail: "擦除 Flash…")
        } else if lower.contains("download in progress") || lower.contains("file download") {
            advance(to: .writing, base: 0.35, detail: "写入固件…")
        } else if lower.contains("verifying") || lower.contains("read progress") {
            advance(to: .verifying, base: 0.82, detail: "校验写入内容…")
        } else if lower.contains("verified successfully") {
            advance(to: .resetting, base: 0.96, detail: "校验通过，正在复位目标芯片…")
        }
    }

    private func advance(to newStage: FlashStage, base: Double, detail: String) {
        if newStage.rank >= stage.rank {
            stage = newStage
            progress = max(progress, base)
            stageDetail = detail
        }
    }

    private func applyPercent(_ value: Double) {
        switch stage {
        case .erasing:
            progress = max(progress, 0.12 + 0.20 * value)
        case .writing:
            progress = max(progress, 0.35 + 0.45 * value)
        case .verifying:
            progress = max(progress, 0.82 + 0.13 * value)
        default:
            break
        }
    }

    private func finishFlash(exitCode: Int32, launchError: String?, output: String, startedAt: Date, firmware: FirmwareInfo) {
        isFlashing = false
        let duration = Date().timeIntervalSince(startedAt)
        let lower = output.lowercased()
        let verified = lower.contains("verified successfully") || lower.contains("verification success") || lower.contains("download verified")
        let success = launchError == nil && exitCode == 0 && verified

        if success {
            stage = .done
            progress = 1
            stageDetail = "烧录完成，目标芯片已复位运行"
            appendLog("烧录完成：校验通过，目标芯片已复位运行，耗时 \(String(format: "%.1f", duration)) s", stage: .done)
        } else {
            stage = .failed
            let failedStage = flashFailureStage ?? "写入"
            stageDetail = "烧录失败：\(failedStage) 阶段"
            let reason = flashFailureReason ?? launchError ?? "CLI 退出码 \(exitCode)"
            appendLog("烧录失败：\(reason)", stage: .failed, isError: true)
        }

        summary = FlashSummary(
            success: success,
            deviceName: device?.deviceName ?? "—",
            dataSize: firmware.dataLengthText,
            startAddress: String(format: "0x%08X", firmware.startAddress),
            addressRange: firmware.addressRangeText,
            verification: success ? "校验通过（Download verified successfully）" : "未通过",
            duration: String(format: "%.1f s", duration),
            failureStage: success ? nil : (flashFailureStage ?? "写入"),
            failureReason: success ? nil : (flashFailureReason ?? launchError ?? "CLI 退出码 \(exitCode)")
        )
        showSummary = true
    }

    // MARK: 文本解析辅助

    private static let percentRegex = try? NSRegularExpression(pattern: "([0-9]{1,3})\\s*%", options: [])

    private static func percentValue(_ line: String) -> Double? {
        guard let regex = percentRegex else { return nil }
        let range = NSRange(line.startIndex..., in: line)
        guard let match = regex.firstMatch(in: line, range: range), match.numberOfRanges > 1,
              let valueRange = Range(match.range(at: 1), in: line),
              let value = Double(line[valueRange]) else { return nil }
        return min(max(value, 0), 100) / 100
    }

    private static func isErrorLine(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.hasPrefix("error") || lower.contains("error:") || lower.contains("failed") || lower.contains("unable to")
    }
}
