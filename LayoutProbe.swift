import SwiftUI
import CoreGraphics

/// 自检用的运行期预置项
enum AppEnvironment {
    /// `--fw <path>` 预加载固件，用于验证「已选固件」状态
    static var preloadedFirmwareURL: URL?

    // MARK: - 窗口高度自适应

    /// 内容自然高度变化回调：ContentView 测得自然高度后上报，窗口据此重设内容高度
    static var naturalWindowHeightHandler: ((CGFloat) -> Void)?
    /// 最近一次上报的内容自然高度（标题栏 + Divider + 滚动内容文档高）
    static var lastNaturalContentHeight: CGFloat = 0
    /// 最近一次实际应用到窗口的内容高度（已做屏幕上限夹取）
    static var lastAppliedWindowHeight: CGFloat = 0
    /// 自检用：模拟可用屏幕高度（`--maxscreen <pt>`），nil 表示用真实屏幕
    static var simulatedVisibleHeight: CGFloat?
    /// 自检用：运行期加载固件的通知（模拟用户在窗口出现后选择固件，验证高度重新自适应）
    static let loadFirmwareNotification = Notification.Name("TianbingLoadFirmware")
    /// 窗口内容高度应用历史（按时间顺序，值变化才记录），用于证明运行期重新适配
    static var appliedHeightHistory: [CGFloat] = []
    /// 屏幕可用高度上限占比
    static let screenHeightRatio: CGFloat = 0.85
    /// 窗口内容高度下限（既有最小内容尺寸）
    static let minContentHeight: CGFloat = 412
    // MARK: - 设备状态读取（自检/探针）

    /// `--simfail=<kind>`：自检用，不触碰真实硬件，直接喂入一段 CLI 失败输出以验证失败文案
    /// 取值：nostlink / notarget / oldfw / timeout
    static var simulatedDetectFailure: String?
    /// 是否已完成过至少一次设备状态读取（uicheck 等待自动读取结束用）
    static var deviceReadDone = false
    /// 最近一次设备状态（notRead / reading / connected / disconnected），供 uicheck 输出
    static var lastDeviceStateText = "notRead"
    /// 最近一次读取到的字段摘要，供 uicheck 输出
    static var lastDeviceSummary = "none"

    // MARK: - 工具链（自检/探针）

    /// 最近一次解析到的工具链状态摘要：`source=内置 version=2.23.0 path=...`，供 uicheck/launch 输出
    static var lastToolchainText = "source=未找到 version=unknown path=none"

    // MARK: - 固件来源（自检/探针）

    /// `--builtinsrc=<limited|permanent|local>`：自检用，覆盖启动时默认选中的固件来源
    static var preferredBuiltinSource: FirmwareSource?
    /// 当前是否已载入固件（内置默认固件也计入），供 uicheck 判断固件卡形态
    static var firmwareLoaded = false
    /// 最近一次固件状态摘要：`source=limited origin=内置 version=... file=... start=...`，供 uicheck/launch 输出
    static var lastFirmwareSourceText = "source=limited origin=内置 loaded=no file=none"

    /// 计算窗口高度上限（可用高度 * 0.85，模拟值优先）
    static func maxWindowHeight(visibleHeight: CGFloat) -> CGFloat {
        let visible = simulatedVisibleHeight ?? visibleHeight
        return (visible * screenHeightRatio * 2).rounded(.down) / 2
    }
}

/// 布局探针：把关键区域的全局坐标记录下来，供 `--uicheck` 自检读取。
/// 仅用于自动化验证，不参与任何业务逻辑。
/// 采用引用计数：SwiftUI 重复创建同名视图时，旧实例的 onDisappear 不会把新实例状态清掉。
final class LayoutProbe {
    static let shared = LayoutProbe()

    private var frames: [String: CGRect] = [:]
    private var refCount: [String: Int] = [:]

    private let debugEnabled = ProcessInfo.processInfo.environment["PROBE_DEBUG"] == "1"

    private init() {}

    func register(_ key: String) {
        refCount[key, default: 0] += 1
        if debugEnabled { print("[probe] appear key=\(key) count=\(refCount[key] ?? 0)") }
    }

    func unregister(_ key: String) {
        let next = max(0, (refCount[key] ?? 0) - 1)
        refCount[key] = next
        if next == 0 { frames[key] = nil }
        if debugEnabled { print("[probe] disappear key=\(key) count=\(next)") }
    }

    func setFrame(_ key: String, _ rect: CGRect) {
        if debugEnabled { print("[probe] set key=\(key) maxY=\(rect.maxY) h=\(rect.height)") }
        frames[key] = rect
    }

    func frame(_ key: String) -> CGRect? {
        guard isVisible(key) else { return nil }
        return frames[key]
    }

    func isVisible(_ key: String) -> Bool {
        (refCount[key] ?? 0) > 0
    }
}

/// 读取自身几何信息并写入 LayoutProbe
struct ProbeReader: View {
    let key: String

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            Color.clear
                .onAppear {
                    LayoutProbe.shared.register(key)
                    LayoutProbe.shared.setFrame(key, frame)
                }
                .onDisappear {
                    LayoutProbe.shared.unregister(key)
                }
                // 用 task(id:) 而不是 onChange：视图被复用时 geometry 可能在新实例 onAppear 之前就已确定，
                // 只靠 onChange 会漏掉最终帧，导致探针读到过期尺寸。
                .task(id: frame) {
                    LayoutProbe.shared.setFrame(key, frame)
                }
        }
    }
}
