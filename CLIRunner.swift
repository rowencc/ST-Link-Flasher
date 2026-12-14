import Foundation

// MARK: - 输出收集与按行分发

final class OutputCollector {
    private var buffer = Data()
    private var collected = ""
    private let lock = NSLock()
    private let onLine: (String) -> Void

    init(onLine: @escaping (String) -> Void) {
        self.onLine = onLine
    }

    var output: String {
        lock.lock()
        defer { lock.unlock() }
        return collected
    }

    func append(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let slice = buffer[buffer.startIndex..<index]
            buffer.removeSubrange(buffer.startIndex...index)
            if let text = String(data: Data(slice), encoding: .utf8), !text.isEmpty {
                lines.append(text)
            }
        }
        for line in lines { collected += line + "\n" }
        lock.unlock()

        emit(lines)
    }

    func flush() {
        lock.lock()
        let rest = buffer
        buffer.removeAll()
        lock.unlock()

        guard !rest.isEmpty, let text = String(data: rest, encoding: .utf8) else { return }
        lock.lock()
        collected += text + "\n"
        lock.unlock()
        emit([text])
    }

    private func emit(_ lines: [String]) {
        for line in lines {
            let cleaned = ANSI.strip(line)
            if !cleaned.trimmingCharacters(in: .whitespaces).isEmpty {
                onLine(cleaned)
            }
        }
    }
}

// MARK: - STM32_Programmer_CLI 进程封装

final class CLIRunner {
    static let cliPath = "/Applications/STMicroelectronics/STM32Cube/STM32CubeProgrammer/STM32CubeProgrammer.app/Contents/Resources/bin/STM32_Programmer_CLI"

    static var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: cliPath)
    }

    private let lock = NSLock()
    private var currentProcess: Process?

    /// 执行 CLI。completion 参数依次为：退出码、启动错误、完整输出。
    func run(arguments: [String],
             timeout: TimeInterval = 0,
             onLine: @escaping (String) -> Void,
             completion: @escaping (Int32, String?, String) -> Void) {

        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.cliPath)
        process.arguments = arguments

        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "en_US.UTF-8"
        environment["LANG"] = "en_US.UTF-8"
        environment["TERM"] = "dumb"
        process.environment = environment

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let collector = OutputCollector(onLine: onLine)

        let handler: (FileHandle) -> Void = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            collector.append(data)
        }
        outPipe.fileHandleForReading.readabilityHandler = handler
        errPipe.fileHandleForReading.readabilityHandler = handler

        process.terminationHandler = { finished in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            collector.flush()
            completion(finished.terminationStatus, nil, collector.output)
        }

        do {
            try process.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            completion(-1, error.localizedDescription, "")
            return
        }

        lock.lock()
        currentProcess = process
        lock.unlock()

        if timeout > 0 {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak process] in
                if let process = process, process.isRunning {
                    process.terminate()
                }
            }
        }
    }

    func cancel() {
        lock.lock()
        let process = currentProcess
        lock.unlock()
        if let process = process, process.isRunning {
            process.terminate()
        }
    }
}
