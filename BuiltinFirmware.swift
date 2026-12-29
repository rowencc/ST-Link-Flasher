import Foundation

// MARK: - 固件来源

/// 固件来源：内置一年限时版 / 内置永久版 / 本地文件。
/// 内置版本随 App 打包（Contents/Resources/firmware/），本地文件沿用原有拖拽/选择流程。
enum FirmwareSource: String, CaseIterable, Identifiable {
    case limited
    case permanent
    case local

    var id: String { rawValue }

    /// 分段控件标题
    var title: String {
        switch self {
        case .limited: return "一年限时版"
        case .permanent: return "永久版"
        case .local: return "本地文件"
        }
    }

    /// 固件卡「固件来源」行文案：明确是内置打包还是外部文件
    var detailText: String {
        switch self {
        case .limited: return "内置 · 一年限时版（随 App 打包）"
        case .permanent: return "内置 · 永久版（随 App 打包）"
        case .local: return "本地文件（拖入或点击选择）"
        }
    }

    /// 固件卡右上角徽标
    var badgeText: String {
        switch self {
        case .limited: return "内置 · 一年限时版"
        case .permanent: return "内置 · 永久版"
        case .local: return "本地文件"
        }
    }

    var isBuiltin: Bool { self != .local }

    /// App 内置资源文件名（Contents/Resources/firmware/ 下）
    var bundledFileName: String? {
        switch self {
        case .limited: return "firmware-limited.hex"
        case .permanent: return "firmware-permanent.hex"
        case .local: return nil
        }
    }

    /// 内置固件版本标签，取自原始固件文件名 `Host+OTG V3_0.hex`；本地文件无内置版本
    var versionText: String {
        switch self {
        case .limited, .permanent: return "Host+OTG V3.0"
        case .local: return ""
        }
    }
}

// MARK: - 内置固件资源

/// 内置固件资源解析：负责把「来源」映射到 App bundle 内的 hex 路径，并在缺失时给出可操作提示。
enum BuiltinFirmware {
    /// App bundle 内固件目录名（Contents/Resources/firmware）
    static let directoryName = "firmware"

    /// 内置固件目录
    static var directoryURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent(directoryName, isDirectory: true)
    }

    /// 内置固件文件路径；文件缺失返回 nil
    static func url(for source: FirmwareSource) -> URL? {
        guard source.isBuiltin,
              let name = source.bundledFileName,
              let dir = directoryURL else { return nil }
        let url = dir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 缺失文案：指出文件应放的位置与替换方式（构建参数注入 / 切换本地文件）
    static func missingMessage(for source: FirmwareSource) -> String {
        let name = source.bundledFileName ?? "-"
        let path = directoryURL?.appendingPathComponent(name).path ?? "Contents/Resources/\(directoryName)/\(name)"
        return "内置固件缺失：\(source.title)（\(name)）。请用 build.sh 的 --firmware-limited / --firmware-permanent 指定固件后重新构建，或切换为「本地文件」。应位于 \(path)"
    }
}
