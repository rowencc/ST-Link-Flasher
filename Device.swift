import Foundation

// MARK: - 硬件信息模型

struct DeviceInfo {
    var serial: String = "—"
    var firmwareVersion: String = "—"
    var voltage: String = "—"
    var deviceId: String = "—"
    var deviceName: String = "—"
    var flashSize: String = "—"
    var flashSizeBytes: Int64?
    var cpu: String = "—"
    var connectMode: String = "—"
    var isHealthy: Bool = false
    var errorMessage: String?
    var rawOutput: String = ""
}

// MARK: - CLI 输出解析

enum DeviceParser {

    static func parse(_ raw: String) -> DeviceInfo {
        var info = DeviceInfo()
        info.rawOutput = raw

        // CLI 输出带 ANSI 颜色控制序列，必须先剥离再解析字段
        let plain = ANSI.strip(raw)

        for rawLine in plain.split(separator: "\n") {
            let line = ANSI.strip(String(rawLine))
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).uppercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }

            switch key {
            case "ST-LINK SN", "STLINK SN", "SN":
                info.serial = value
            case "ST-LINK FW", "ST-LINK FW VERSION", "FW VERSION":
                info.firmwareVersion = value
            case "VOLTAGE":
                info.voltage = value
            case "DEVICE ID":
                info.deviceId = value
            case "DEVICE NAME":
                info.deviceName = value
            // CLI v2.x 输出该字段名为 "NVM size"，部分版本/芯片会写成 "Flash size"，
            // 统一归一化后再比较，避免因字段名差异误判为"未读取到 Flash 容量"
            case "FLASH SIZE", "NVM SIZE", "NVM SIZE (KB)", "FLASH SIZE (KB)", "FLASH", "NVM":
                if info.flashSizeBytes == nil {
                    info.flashSize = value
                    info.flashSizeBytes = parseFlashBytes(value)
                }
            case "DEVICE CPU":
                info.cpu = value
            case "CONNECT MODE":
                info.connectMode = value
            default:
                break
            }
        }

        var reasons: [String] = []
        let lower = plain.lowercased()

        if lower.contains("no stm32 target found") {
            reasons.append("未检测到 STM32 目标芯片（No STM32 target found），请检查 SWD 接线、目标板供电与复位引脚")
        }
        if lower.contains("unable to get core id") {
            reasons.append("无法获取内核 ID（Unable to get core ID），SWD 已建立但目标 MCU 无响应，请检查供电、复位状态或调试接口是否被禁用")
        }
        if lower.contains("no st-link") || lower.contains("st-link not found")
            || lower.contains("no debug probe") || lower.contains("stlink not found")
            || lower.contains("no st-link detected") || lower.contains("st-link is not connected") {
            reasons.append("未检测到 ST-LINK 调试器（USB 未枚举或调试器未插入），请检查 USB 线缆与端口")
        }
        if lower.contains("old st-link firmware version")
            || (lower.contains("st-link") && lower.contains("firmware") && lower.contains("old")) {
            reasons.append("ST-LINK 固件版本过旧（Old ST-LINK firmware version），请先用 STM32CubeProgrammer 升级 ST-LINK 固件")
        }
        if lower.contains("another process has device opened")
            || lower.contains("exclusive access") || lower.contains("dev_connect_err") {
            reasons.append("ST-LINK 正被其他进程独占（another process has device opened for exclusive access），请关闭 STM32CubeProgrammer / STM32CubeIDE / ST-LINK Utility 等占用调试器的程序后重试")
        } else if lower.contains("timed out") || lower.contains("timeout")
            || lower.contains("libusb") || lower.contains("usb communication error") {
            reasons.append("探测超时（CLI 与 ST-LINK 通信超时 / libusb timed out），请重新插拔调试器后重试")
        }

        if info.deviceId == "—" && reasons.isEmpty {
            reasons.append("未能从 CLI 输出中读取到 Device ID，无法确认目标芯片")
        }
        if info.flashSizeBytes == nil && reasons.isEmpty {
            reasons.append("未能读取目标 Flash 容量，无法确认芯片型号与容量匹配")
        }

        info.isHealthy = reasons.isEmpty
        info.errorMessage = reasons.isEmpty ? nil : reasons.joined(separator: "；")
        return info
    }

    static func parseFlashBytes(_ text: String) -> Int64? {
        let digits = text.prefix { $0.isNumber }
        guard let value = Int64(digits) else { return nil }
        let upper = text.uppercased()
        if upper.contains("MB") { return value * 1024 * 1024 }
        if upper.contains("KB") { return value * 1024 }
        if upper.contains("BYTE") { return value }
        return value * 1024
    }
}

// MARK: - ANSI 控制字符清理

enum ANSI {
    private static let csiPattern = try? NSRegularExpression(pattern: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]", options: [])
    private static let oscPattern = try? NSRegularExpression(pattern: "\u{001B}\\][^\u{0007}\u{001B}]*(\u{0007}|\u{001B}\\\\)", options: [])

    static func strip(_ text: String) -> String {
        var result = text
        if let csi = csiPattern {
            result = csi.stringByReplacingMatches(in: result,
                                                  range: NSRange(result.startIndex..., in: result),
                                                  withTemplate: "")
        }
        if let osc = oscPattern {
            result = osc.stringByReplacingMatches(in: result,
                                                  range: NSRange(result.startIndex..., in: result),
                                                  withTemplate: "")
        }
        result = result.replacingOccurrences(of: "\u{001B}", with: "")
        result = result.replacingOccurrences(of: "\t", with: "    ")
        return result.trimmingCharacters(in: .whitespaces)
    }
}
