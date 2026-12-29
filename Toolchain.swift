import Foundation

// MARK: - 工具链来源

/// STM32_Programmer_CLI 的来源分类。优先级：自定义 > 内置 > 系统安装 > PATH > 未找到
enum ToolchainSource: String {
    case custom = "自定义"
    case bundled = "内置"
    case system = "系统"
    case path = "PATH"
    case missing = "未找到"

    var isAvailable: Bool { self != .missing }
}

// MARK: - 器件数据库（Data_Base）状态

/// STM32_Programmer_CLI 依赖的器件数据库（Data_Base）。
/// CLI 固定按 `<CLI 目录>/../Data_Base` 查找器件定义 XML；缺失时只能连上 ST-LINK 探针读出 SN / 电压，
/// 但会报 `Unable to list supported devices` 与 `Cannot identify the device`，即读不到目标 MCU。
struct DeviceDatabaseStatus {
    var path: String?
    /// 命中的器件定义 XML 数量（`STM32_Prog_DB_*.xml`）
    var fileCount: Int = 0
    /// 目录存在但没有任何器件定义 XML 的情况，单独标记便于排障
    var directoryFoundButEmpty: Bool = false

    var isAvailable: Bool { path != nil && fileCount > 0 }

    /// UI 摘要：`器件数据库：已就绪（N 个器件定义）` / `器件数据库缺失`
    var summaryText: String {
        if isAvailable { return "器件数据库：已就绪（\(fileCount) 个器件定义）" }
        if directoryFoundButEmpty { return "器件数据库缺失：目录存在但无器件定义 XML" }
        return "器件数据库缺失"
    }

    /// 自检输出用
    var selftestText: String {
        "db=\(isAvailable ? "ok" : "missing") files=\(fileCount) path=\(path ?? "none")"
    }
}

// MARK: - 工具链状态

struct ToolchainStatus {
    var source: ToolchainSource = .missing
    var path: String?
    var version: String?
    /// 解析过程中探测过的候选路径（便于排障与自检输出）
    var searched: [String] = []
    /// 器件数据库（Data_Base）状态：CLI 可用但没有数据库时依然读不到目标 MCU
    var database = DeviceDatabaseStatus()

    var isAvailable: Bool { source.isAvailable && path != nil }

    /// CLI 可用且器件数据库就绪：只有满足该条件才允许读取芯片与烧写
    var isReadyForDevice: Bool { isAvailable && database.isAvailable }

    var versionText: String {
        guard let version = version, !version.isEmpty else { return "版本未知" }
        return "v\(version)"
    }

    /// UI 摘要文案：`工具链：内置 v2.23.0` / `未检测到工具链`
    var summaryText: String {
        isAvailable ? "工具链：\(source.rawValue) \(versionText)" : "未检测到工具链"
    }

    /// 详细文案：附带实际路径，用于悬停提示与日志
    var detailText: String {
        guard isAvailable else { return "未检测到工具链（已探测内置 / 系统安装 / PATH / 自定义路径）" }
        return "\(summaryText) · \(database.summaryText) · \(path ?? "")"
    }

    /// 自检输出用
    var selftestText: String {
        "source=\(source.rawValue) version=\(version ?? "unknown") path=\(path ?? "none") \(database.selftestText)"
    }
}

// MARK: - 路径解析

/// 解析 STM32_Programmer_CLI 的实际路径。
/// 解析顺序：自定义（环境变量 / UserDefaults）→ 内置 Bundle → 系统安装 → PATH → 未找到。
enum ToolchainResolver {

    static let executableName = "STM32_Programmer_CLI"
    /// 高级用户覆盖项（环境变量），优先级最高
    static let envKey = "STLINK_CLI_PATH"
    /// 高级用户覆盖项（UserDefaults，可由 defaults write 写入）
    static let defaultsKey = "STLINKCustomCLIPath"
    /// 官方下载页（缺失工具链时引导用户手动安装，不做静默下载/静默安装）
    static let downloadPage = "https://www.st.com/en/development-tools/stm32cubeprog.html"

    // MARK: 器件数据库

    /// CLI 查找器件数据库的目录名：固定为 CLI 目录的上一级同级目录
    static let databaseDirName = "Data_Base"
    /// 高级用户覆盖项：直接指定 Data_Base 目录
    static let databaseEnvKey = "STLINK_DATABASE_PATH"
    static let databaseDefaultsKey = "STLINKDatabasePath"
    /// 器件定义 XML 命名前缀
    static let databaseXMLPrefix = "STM32_Prog_DB_"

    /// 器件数据库缺失时对用户的统一说明（明确报错，不做静默降级）
    static var databaseMissingHint: String {
        "器件数据库缺失：未找到 \(databaseDirName) 目录或其中没有 \(databaseXMLPrefix)*.xml 器件定义，无法识别目标芯片。"
            + "请使用完整构建（--with-database）重新打包，或用环境变量 \(databaseEnvKey) 指定 \(databaseDirName) 目录后点击「重新检测」"
    }

    /// 统计目录内的器件定义 XML 数量
    private static func countDatabaseXML(in directory: String) -> Int {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory, isDirectory: &isDir), isDir.boolValue else { return 0 }
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return 0 }
        return entries.filter {
            $0.hasPrefix(databaseXMLPrefix) && $0.hasSuffix(".xml") && !$0.hasSuffix(".xml.xsd")
        }.count
    }

    /// 解析给定 CLI 对应的器件数据库状态。
    /// 查找顺序：环境变量 / UserDefaults 指定的目录 → `<CLI 目录>/../Data_Base`（与 CLI 的查找规则保持一致）。
    static func databaseStatus(forCLIPath cliPath: String) -> DeviceDatabaseStatus {
        var candidates: [String] = []

        var override = ProcessInfo.processInfo.environment[databaseEnvKey]
        if override == nil || override?.isEmpty == true {
            override = UserDefaults.standard.string(forKey: databaseDefaultsKey)
        }
        if let value = override, !value.isEmpty {
            let expanded = (value as NSString).expandingTildeInPath
            candidates.append(expanded)
            // 允许直接给到数据库根目录的上一级
            candidates.append((expanded as NSString).appendingPathComponent(databaseDirName))
        }

        let cliDir = (cliPath as NSString).deletingLastPathComponent
        candidates.append(((cliDir as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent(databaseDirName))

        var sawDirectory = false
        for candidate in candidates {
            let normalized = (candidate as NSString).standardizingPath
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: normalized, isDirectory: &isDir), isDir.boolValue else { continue }
            sawDirectory = true
            let count = countDatabaseXML(in: normalized)
            if count > 0 {
                return DeviceDatabaseStatus(path: normalized, fileCount: count, directoryFoundButEmpty: false)
            }
        }

        return DeviceDatabaseStatus(path: nil, fileCount: 0, directoryFoundButEmpty: sawDirectory)
    }

    /// 派生状态：为已解析到的 CLI 附带器件数据库信息
    private static func status(source: ToolchainSource, path: String, searched: [String]) -> ToolchainStatus {
        var result = ToolchainStatus(source: source, path: path, version: nil)
        result.version = version(at: path)
        result.searched = searched
        result.database = databaseStatus(forCLIPath: path)
        return result
    }

    private static let lock = NSLock()
    private static var cache: ToolchainStatus?

    /// 读取工具链状态；`refresh` 为 true 时强制重新探测（「重新检测」按钮）。
    static func current(refresh: Bool = false) -> ToolchainStatus {
        lock.lock()
        defer { lock.unlock() }
        if !refresh, let cache = cache { return cache }
        let status = resolve()
        cache = status
        return status
    }

    /// 仅取可用路径，供 CLIRunner 使用
    static var executablePath: String? { current().path }

    // MARK: 候选位置

    /// app 内置工具链路径
    static var bundledPath: String? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let candidate = resources
            .appendingPathComponent("toolchain")
            .appendingPathComponent(executableName)
            .path
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }

    /// 自定义覆盖路径：环境变量优先于 UserDefaults；允许直接给 CLI 文件或给 bin 目录
    static var customPath: String? {
        var raw = ProcessInfo.processInfo.environment[envKey]
        if raw == nil || raw?.isEmpty == true {
            raw = UserDefaults.standard.string(forKey: defaultsKey)
        }
        guard var value = raw, !value.isEmpty else { return nil }
        value = (value as NSString).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: value, isDirectory: &isDirectory) else { return nil }
        let candidate = isDirectory.boolValue
            ? (value as NSString).appendingPathComponent(executableName)
            : value
        return FileManager.default.isExecutableFile(atPath: candidate) ? candidate : nil
    }

    /// 系统安装位置（常见布局 + /Applications 内有限深度扫描）
    static func systemPaths() -> [String] {
        var candidates: [String] = [
            "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin/\(executableName)",
            "/Applications/STMicroelectronics/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin/\(executableName)",
            "/Applications/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin/\(executableName)",
            "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer.app/Contents/Resources/bin/\(executableName)",
            "/usr/local/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin/\(executableName)"
        ]

        // 有限深度扫描 /Applications，兼容用户把 STM32CubeProgrammer.app 放在子目录中的情况
        let fm = FileManager.default
        var queue: [(String, Int)] = [("/Applications", 0)]
        while let (dir, depth) = queue.first {
            queue.removeFirst()
            guard depth < 3 else { continue }
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries {
                let full = (dir as NSString).appendingPathComponent(entry)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue else { continue }
                if entry.hasSuffix(".app") {
                    if entry == "STM32CubeProgrammer.app" {
                        candidates.append((full as NSString).appendingPathComponent("Contents/Resources/bin/\(executableName)"))
                    }
                    continue
                }
                // 跳过包内部与无关目录
                if entry.hasSuffix(".framework") || entry.hasSuffix(".bundle") { continue }
                queue.append((full, depth + 1))
            }
        }
        return candidates
    }

    /// PATH 环境变量中查找
    static func pathLookup() -> String? {
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in pathEnv.split(separator: ":") {
            let candidate = (String(dir) as NSString).appendingPathComponent(executableName)
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    // MARK: 主解析

    private static func resolve() -> ToolchainStatus {
        var searched: [String] = []

        if let custom = customPath {
            return status(source: .custom, path: custom, searched: [custom])
        }

        if let bundled = bundledPath {
            return status(source: .bundled, path: bundled, searched: [bundled])
        }

        let systemCandidates = systemPaths()
        searched.append(contentsOf: systemCandidates)
        for candidate in systemCandidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return status(source: .system, path: candidate, searched: searched)
        }

        if let found = pathLookup() {
            return status(source: .path, path: found, searched: searched + [found])
        }

        return ToolchainStatus(source: .missing, path: nil, version: nil, searched: searched)
    }

    // MARK: 版本探测

    /// 运行 `--version` 解析版本号，如 `STM32CubeProgrammer v2.23.0` → `2.23.0`。失败返回 nil。
    static func version(at path: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "en_US.UTF-8"
        environment["LANG"] = "en_US.UTF-8"
        environment["TERM"] = "dumb"
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return nil
        }

        // 最多等待 8 秒，避免异常情况下卡住 UI
        let deadline = Date().addingTimeInterval(8)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        return parseVersion(from: text)
    }

    /// 从 `--version` 输出中提取三段式版本号
    static func parseVersion(from text: String) -> String? {
        let pattern = "v?([0-9]+\\.[0-9]+\\.[0-9]+)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1,
              let versionRange = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[versionRange])
    }
}
