import Foundation

// MARK: - 通用格式化

enum Format {
    static func bytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }
}

// MARK: - 固件模型

enum FirmwareFormat: String {
    case hex = "HEX"
    case bin = "BIN"
}

struct FirmwareInfo {
    var url: URL
    var format: FirmwareFormat
    var fileSize: Int64
    var startAddress: UInt32
    var endAddress: UInt32
    var dataLength: UInt32
    var recordCount: Int
    var entryAddress: UInt32?
    var warnings: [String]
    /// 固件来源：内置一年限时版 / 内置永久版 / 本地文件
    var source: FirmwareSource = .local

    var fileName: String { url.lastPathComponent }
    var addressRangeText: String {
        String(format: "0x%08X ~ 0x%08X", startAddress, endAddress)
    }
    var dataLengthText: String { Format.bytes(Int64(dataLength)) }
}

struct FirmwareParseError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Intel HEX 解析

struct HexParseResult {
    var start: UInt32
    var end: UInt32
    var dataBytes: Int
    var records: Int
    var entry: UInt32?
}

enum HexParser {

    /// 行首尾需要清理的字符：空白、换行、BOM、零宽字符、不换行空格等不可见字符。
    private static let trimCharacterSet: CharacterSet = {
        var set = CharacterSet.whitespacesAndNewlines
        set.insert(charactersIn: "\u{FEFF}\u{200B}\u{200C}\u{200D}\u{2060}\u{0000}")
        return set
    }()

    /// 统一换行并去除 BOM，只做一次整体规范化，避免逐行重复开销。
    /// 关键点：Swift 中 CRLF("\r\n") 被视为单个 Character，split(separator: "\n") 无法匹配，
    /// 因此必须先按 Unicode 标量把 CRLF / CR 统一成 LF，再按 LF 切分。
    private static func normalizedLines(_ contents: String) -> [Substring] {
        var normalized = String.UnicodeScalarView()
        var previousWasCR = false

        for scalar in contents.unicodeScalars {
            switch scalar.value {
            case 0xFEFF:                    // UTF-8 BOM，丢弃
                previousWasCR = false
            case 0x0D:                      // CR
                normalized.append("\n")
                previousWasCR = true
            case 0x0A:                      // LF
                if !previousWasCR { normalized.append("\n") }
                previousWasCR = false
            case 0x85, 0x2028, 0x2029:      // NEL / 行分隔符 / 段分隔符
                normalized.append("\n")
                previousWasCR = false
            default:
                normalized.append(scalar)
                previousWasCR = false
            }
        }

        return String(normalized).split(separator: "\n", omittingEmptySubsequences: false)
    }

    /// 严格解析 Intel HEX：校验记录格式、长度字段、校验和、地址区域与 EOF。
    static func parse(contents: String) throws -> HexParseResult {
        var baseAddress: UInt32 = 0
        var minAddress: UInt32?
        var maxAddress: UInt32 = 0
        var dataBytes = 0
        var dataRecords = 0
        var entry: UInt32?
        var sawEOF = false

        let lines = normalizedLines(contents)
        var lineNumber = 0

        for rawLine in lines {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: trimCharacterSet)
            if line.isEmpty { continue }

            guard line.hasPrefix(":") else {
                throw FirmwareParseError("第 \(lineNumber) 行不是有效的 Intel HEX 记录（缺少起始冒号）")
            }

            let payload = String(line.dropFirst())
            guard payload.count >= 10, payload.count % 2 == 0 else {
                throw FirmwareParseError("第 \(lineNumber) 行记录长度非法")
            }
            guard let bytes = bytesFromHex(payload) else {
                throw FirmwareParseError("第 \(lineNumber) 行包含非十六进制字符")
            }

            let byteCount = Int(bytes[0])
            guard bytes.count == byteCount + 5 else {
                throw FirmwareParseError("第 \(lineNumber) 行长度字段（\(byteCount)）与实际数据不符")
            }

            let sum = bytes.reduce(0) { ($0 + Int($1)) & 0xFF }
            guard sum == 0 else {
                throw FirmwareParseError("第 \(lineNumber) 行校验和错误，文件可能已损坏")
            }

            let offset = UInt32(bytes[1]) << 8 | UInt32(bytes[2])
            let recordType = bytes[3]

            switch recordType {
            case 0x00:
                guard byteCount > 0 else { continue }
                let address = baseAddress &+ offset
                let length = UInt32(byteCount)
                if minAddress == nil || address < minAddress! { minAddress = address }
                let last = address &+ length &- 1
                if last > maxAddress { maxAddress = last }
                dataBytes += byteCount
                dataRecords += 1

            case 0x01:
                sawEOF = true

            case 0x02:
                guard byteCount == 2 else {
                    throw FirmwareParseError("第 \(lineNumber) 行扩展段地址记录长度非法")
                }
                let segment = UInt32(bytes[4]) << 8 | UInt32(bytes[5])
                baseAddress = segment << 4

            case 0x04:
                guard byteCount == 2 else {
                    throw FirmwareParseError("第 \(lineNumber) 行扩展线性地址记录长度非法")
                }
                let upper = UInt32(bytes[4]) << 8 | UInt32(bytes[5])
                baseAddress = upper << 16

            case 0x03:
                guard byteCount == 4 else {
                    throw FirmwareParseError("第 \(lineNumber) 行起始段地址记录长度非法")
                }
                let cs = UInt32(bytes[4]) << 8 | UInt32(bytes[5])
                let ip = UInt32(bytes[6]) << 8 | UInt32(bytes[7])
                entry = (cs << 4) &+ ip

            case 0x05:
                guard byteCount == 4 else {
                    throw FirmwareParseError("第 \(lineNumber) 行起始线性地址记录长度非法")
                }
                entry = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8 | UInt32(bytes[7])

            default:
                throw FirmwareParseError("第 \(lineNumber) 行包含不支持的记录类型 0x\(String(format: "%02X", recordType))")
            }

            if sawEOF { break }
        }

        guard sawEOF else {
            throw FirmwareParseError("缺少 EOF 记录（:00000001FF），文件可能被截断")
        }
        guard dataRecords > 0, let start = minAddress, dataBytes > 0 else {
            throw FirmwareParseError("未找到有效数据记录，固件内容为空")
        }
        guard start >= 0x08000000, start < 0x10000000 else {
            throw FirmwareParseError(String(format: "起始地址 0x%08X 不在 STM32 片上 Flash 区域（0x08000000 起）", start))
        }

        return HexParseResult(start: start, end: maxAddress, dataBytes: dataBytes, records: dataRecords, entry: entry)
    }

    private static func bytesFromHex(_ text: String) -> [UInt8]? {
        let chars = Array(text)
        guard chars.count % 2 == 0 else { return nil }
        var result: [UInt8] = []
        result.reserveCapacity(chars.count / 2)
        var index = 0
        while index < chars.count {
            guard let high = chars[index].hexDigitValue,
                  let low = chars[index + 1].hexDigitValue else { return nil }
            result.append(UInt8(high << 4 | low))
            index += 2
        }
        return result
    }
}
