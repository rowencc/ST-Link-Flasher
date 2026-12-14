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

// MARK: - 工具链状态

struct ToolchainStatus {
    var source: ToolchainSource = .missing
    var path: String?
    var version: String?
    /// 解析过程中探测过的候选路径（便于排障与自检输出）
    var searched: [String] = []

    var isAvailable: Bool { source.isAvailable && path != nil }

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
        isAvailable ? "\(summaryText) · \(path ?? "")" : "未检测到工具链（已探测内置 / 系统安装 / PATH / 自定义路径）"
    }

    /// 自检输出用
    var selftestText: String {
        "source=\(source.rawValue) version=\(version ?? "unknown") path=\(path ?? "none")"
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
            var status = ToolchainStatus(source: .custom, path: custom, version: nil)
            status.version = version(at: custom)
            status.searched = [custom]
            return status
        }

        if let bundled = bundledPath {
            var status = ToolchainStatus(source: .bundled, path: bundled, version: nil)
            status.version = version(at: bundled)
            status.searched = [bundled]
            return status
        }

        let systemCandidates = systemPaths()
        searched.append(contentsOf: systemCandidates)
        for candidate in systemCandidates where FileManager.default.isExecutableFile(atPath: candidate) {
            var status = ToolchainStatus(source: .system, path: candidate, version: nil)
            status.version = version(at: candidate)
            status.searched = searched
            return status
        }

        if let found = pathLookup() {
            var status = ToolchainStatus(source: .path, path: found, version: nil)
            status.version = version(at: found)
            status.searched = searched + [found]
            return status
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
