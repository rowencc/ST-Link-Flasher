import SwiftUI
import UniformTypeIdentifiers

// MARK: - 通用小部件

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

struct StatusPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(color.opacity(0.12)))
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 标签 + 数值行：数值区可伸缩，长文本按需截断，绝不撑破父容器。
struct InfoRow: View {
    let label: String
    let value: String
    var mono: Bool = true
    var maxLines: Int = 2
    var middleTruncate: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 78, alignment: .leading)
                .layoutPriority(1)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 12, weight: .medium, design: mono ? .monospaced : .default))
                .textSelection(.enabled)
                .lineLimit(maxLines)
                .truncationMode(middleTruncate ? .middle : .tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .help(value)
        }
    }
}

/// 自适应网格中的单个字段瓦片（标签在上、数值在下，单行中段省略）。
struct FieldTile: View {
    let label: String
    let value: String

    private var display: String { value.isEmpty ? "—" : value }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(display)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .help(display)
    }
}

// MARK: - 布局测量

/// 记录左栏实测高度，供右栏日志区拉伸到同高使用
final class ColumnMetrics: ObservableObject {
    /// 左栏（固件包+硬件状态）内容自然高度
    @Published var leftColumnHeight: CGFloat = 0
    /// 操作区自然高度
    @Published var actionHeight: CGFloat = 180
    /// 日志卡不被拉伸时的自然高度
    @Published var logIdealHeight: CGFloat = 210
    /// 标题栏实测高度（窗口自适应用）
    @Published var headerHeight: CGFloat = 0
    /// 滚动内容文档实测高度（含上下内边距，窗口自适应用）
    @Published var documentHeight: CGFloat = 0
    /// 最近一次上报给窗口的内容自然高度
    @Published var reportedNaturalHeight: CGFloat = 0
    /// 窗口顶部安全区高度
    @Published var topInset: CGFloat = 0
    /// 待执行的窗口高度应用任务（防抖用，非 UI 状态，不参与刷新）
    var pendingSizeWork: DispatchWorkItem?
}

/// 只在固定高度场景锁定自然高度；弹性场景必须原样传递父级提议高度。
struct NaturalHeightLock: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.fixedSize(horizontal: false, vertical: true)
        } else {
            content
        }
    }
}

struct ActionHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        // 取最新一次布局的实测高度（而不是历史最大值）：
        // 操作区在不同固件状态下的高度会变化，保留最大值会让日志卡高度算小、底部留白。
        let next = nextValue()
        if next > 0 { value = next }
    }
}

struct LogIdealHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// 标题栏自然高度：窗口自适应高度 = 标题栏 + Divider + 内容文档高
struct HeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// 滚动内容文档高度（含内边距）：内容不被窗口高度拉伸时的自然总高。
/// 宽屏下取两栏统一高度（由内容决定，与窗口高度无关），窄屏下取堆叠自然高。
struct ContentDocumentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// 窗口顶部安全区高度（标题栏占位区域）：自然总高必须把它计入，
/// 否则算出的窗口高度会刚好差一个安全区高度、导致内容仍需滚动。
struct TopInsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

/// 左栏几何：硬件卡底边与左栏底边的全局 Y，用于检测「内容放不下、溢出栏底」的真实溢出量
struct LeftMeasure: Equatable {
    var deviceBottomY: CGFloat = 0
    var columnBottomY: CGFloat = 0
}

struct LeftMeasureKey: PreferenceKey {
    static var defaultValue = LeftMeasure()
    static func reduce(value: inout LeftMeasure, nextValue: () -> LeftMeasure) {
        let next = nextValue()
        value = LeftMeasure(
            deviceBottomY: max(value.deviceBottomY, next.deviceBottomY),
            columnBottomY: max(value.columnBottomY, next.columnBottomY)
        )
    }
}

// MARK: - 主界面

struct ContentView: View {
    @StateObject private var vm = FlasherViewModel()

    /// 宽屏时左栏实测高度，用于让右栏（日志弹性区）拉伸到同高，实现左右底边对齐
    @StateObject private var metrics = ColumnMetrics()

    /// 日志区最小高度，保证小窗口下依然可读
    private let logBodyMinHeight: CGFloat = 150
    /// 日志区最大高度，避免弹性区抢占其他区域后导致内容被压扁
    private let logBodyMaxHeight: CGFloat = 340

    var body: some View {
        // 标题栏放在 ScrollView 之外：始终保持完整可见、不参与压缩、不被滚动带走
        VStack(spacing: 0) {
            header
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(2)
                .background(ProbeReader(key: "header"))
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: HeaderHeightKey.self, value: proxy.size.height)
                    }
                )
            Divider()
            GeometryReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    content(availableWidth: proxy.size.width)
                        .padding(14)
                        .frame(width: proxy.size.width, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(ProbeReader(key: "content"))
                        .background(
                            GeometryReader { docProxy in
                                Color.clear.preference(key: ContentDocumentHeightKey.self, value: docProxy.size.height)
                            }
                        )
                }
                .background(ProbeReader(key: "viewport"))
            }
        }
        // 只保底宽度；高度不再设置下限，避免窗口变矮时整体被顶出窗口
        .frame(minWidth: 720)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(
            GeometryReader { rootProxy in
                Color.clear.preference(key: TopInsetKey.self, value: rootProxy.safeAreaInsets.top)
            }
        )
        .onPreferenceChange(TopInsetKey.self) { inset in
            DispatchQueue.main.async {
                if abs(inset - metrics.topInset) > 0.01 { metrics.topInset = inset }
                reportNaturalHeightIfNeeded()
            }
        }
        .onPreferenceChange(HeaderHeightKey.self) { height in
            DispatchQueue.main.async {
                if abs(height - metrics.headerHeight) > 0.01 { metrics.headerHeight = height }
                reportNaturalHeightIfNeeded()
            }
        }
        .onPreferenceChange(ContentDocumentHeightKey.self) { height in
            DispatchQueue.main.async {
                if abs(height - metrics.documentHeight) > 0.01 { metrics.documentHeight = height }
                reportNaturalHeightIfNeeded()
            }
        }
        .onAppear {
            if let url = AppEnvironment.preloadedFirmwareURL {
                // `--fw` 自检指定本地固件：切到「本地文件」来源后加载
                vm.loadFirmware(url: url)
            } else {
                // 默认载入内置「一年限时版」固件并完成解析识别
                vm.loadDefaultFirmware()
            }
            // 启动即自动读取一次设备状态：延后一帧调度，避免首帧状态未就绪就拿到空结果定型
            vm.startInitialReadIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: AppEnvironment.loadFirmwareNotification)) { note in
            // 自检用：窗口已显示后再加载固件，验证内容变高时窗口高度重新自适应
            if let url = note.object as? URL { vm.loadFirmware(url: url) }
        }
        .sheet(isPresented: $vm.showSummary) {
            if let summary = vm.summary {
                SummaryView(summary: summary) { vm.showSummary = false }
            }
        }
    }

    // MARK: 窗口高度自适应

    /// 内容自然总高 = 标题栏 + Divider + 滚动内容文档高（含上下内边距）
    /// 宽屏取两栏统一高度、窄屏取堆叠高度，两者都由内容决定、与窗口高度无关，
    /// 因此窗口按此高度设置后不会与布局互相驱动（设置前后测得值不变）。
    private func reportNaturalHeightIfNeeded() {
        let headerHeight = metrics.headerHeight
        let documentHeight = metrics.documentHeight
        let topInset = metrics.topInset
        guard headerHeight > 1, documentHeight > 1 else { return }
        // 顶部安全区（标题栏占位）+ 标题栏 + Divider + 滚动内容文档高（含上下内边距）
        let total = ((topInset + headerHeight + 1 + documentHeight) * 2).rounded(.up) / 2
        guard abs(total - metrics.reportedNaturalHeight) > 0.5 else { return }
        metrics.reportedNaturalHeight = total
        AppEnvironment.lastNaturalContentHeight = total
        if ProcessInfo.processInfo.environment["PROBE_DEBUG"] == "1" {
            print(String(format: "[natural] topInset=%.1f header=%.1f doc=%.1f total=%.1f",
                         topInset, headerHeight, documentHeight, total))
        }
        // 防抖：布局稳定过程会连续给出多个中间值，合并成一次应用，避免窗口逐帧跳动
        metrics.pendingSizeWork?.cancel()
        let work = DispatchWorkItem { AppEnvironment.naturalWindowHeightHandler?(total) }
        metrics.pendingSizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    // MARK: 响应式容器

    /// 宽屏两栏的统一高度：取「左栏内容高度」与「右栏操作区+日志最小高度」的较大者，
    /// 右栏日志在该高度内弹性填满，从而两栏顶边、底边严格对齐。
    private var wideColumnHeight: CGFloat? {
        let rightMin = metrics.actionHeight + 12 + metrics.logIdealHeight
        let target = max(metrics.leftColumnHeight, rightMin)
        return target > 1 ? target : nil
    }

    @ViewBuilder
    private func content(availableWidth: CGFloat) -> some View {
        if availableWidth >= 860 {
            // 宽屏幕：左栏=固件包+硬件状态；右栏=操作区+运行日志
            HStack(alignment: .top, spacing: 16) {
                leftColumn
                    .frame(height: wideColumnHeight, alignment: .top)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    // 这里量到的是外层固定高度框的底边（真正的栏底），用于和硬件卡底边比较得出溢出量
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: LeftMeasureKey.self,
                                value: LeftMeasure(deviceBottomY: 0, columnBottomY: proxy.frame(in: .global).maxY)
                            )
                        }
                    )
                    .background(ProbeReader(key: "leftColumn"))

                rightColumn(columnHeight: wideColumnHeight ?? 0)
                    .frame(height: wideColumnHeight, alignment: .top)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .background(ProbeReader(key: "rightColumn"))
            }
            .fixedSize(horizontal: false, vertical: true)
            .onPreferenceChange(LeftMeasureKey.self) { measure in
                // 硬件卡被给足高度时，其底边与栏底重合（溢出=0），高度保持不变；
                // 只有内容放不下、硬件卡真正溢出栏底时，才按溢出量抬高两栏统一高度，
                // 使硬件卡恰好放下且背景铺满到底边。
                let overflow = measure.deviceBottomY - measure.columnBottomY
                let current = max(metrics.leftColumnHeight, metrics.actionHeight + 12 + metrics.logIdealHeight)
                if overflow > 0.5 {
                    let target = current + overflow
                    if target > metrics.leftColumnHeight + 0.5 {
                        metrics.leftColumnHeight = target
                    }
                }
            }
            .onPreferenceChange(ActionHeightKey.self) { height in
                if ProcessInfo.processInfo.environment["PROBE_DEBUG"] == "1" {
                    print(String(format: "[pref] actionH=%.1f current=%.1f", height, metrics.actionHeight))
                }
                if abs(height - metrics.actionHeight) > 0.5 {
                    metrics.actionHeight = height
                }
            }
            .onPreferenceChange(LogIdealHeightKey.self) { height in
                if abs(height - metrics.logIdealHeight) > 0.5 {
                    metrics.logIdealHeight = height
                }
            }
        } else {
            // 窄屏幕：纵向堆叠，固件→硬件→操作区→日志，整体可滚动
            VStack(alignment: .leading, spacing: 12) {
                firmwareCard
                deviceCard()
                actionArea
                logCard(expandable: false, probeKey: "logCard")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 左栏：固件包信息在上、硬件状态在下；硬件状态卡弹性拉伸填满剩余高度，
    /// 使卡片背景/边框一直延伸到底边，与右栏日志卡严格等底。
    /// 左栏需要的真实高度 = 固件卡高 + 间距 + 硬件卡实际渲染高；硬件卡内容多于可用空间时会溢出，
    /// 该溢出由 LeftMeasureKey 回报并抬高两栏统一高度，直到硬件卡恰好放下。
    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: 12) {
            firmwareCard
            deviceCard(expandable: true, probeKey: "deviceCard")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 右栏：操作区在上、运行日志在下；日志弹性拉伸填满右栏剩余高度
    /// 栏高由调用方直接传入（就是双栏统一高度），日志卡据此精确铺到栏底，
    /// 不再依赖 GeometryReader 的提议高度——那一路会少算间距，导致卡底比栏底低一截。
    private func rightColumn(columnHeight: CGFloat) -> some View {
        // 日志卡高度在函数体开头一次算定：放在 modifier 里内联求值会被布局阶段多次触发，
        // 读到不一致的操作区高度，导致卡底比栏底少一截。
        let logHeight = max(logBodyMinHeight + 46, columnHeight - metrics.actionHeight - 12)
        let _ = (ProcessInfo.processInfo.environment["PROBE_DEBUG"] == "1")
            ? print(String(format: "[rc] col=%.1f action=%.1f logH=%.1f",
                           columnHeight, metrics.actionHeight, logHeight))
            : ()
        return VStack(alignment: .leading, spacing: 12) {
            // 注意：这里不能加 fixedSize(vertical:)，否则 VStack 会按「理想高度」给操作区预留槽位
            // （实测比渲染高度多 24pt），日志卡再按剩余空间算就会少 24pt、卡底留白。
            actionArea
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(height: metrics.actionHeight > 1 ? metrics.actionHeight : nil)
                .background(ProbeReader(key: "actionArea"))
            // 日志卡高度 = 栏高 - 操作区实测高 - 间距。显式给高度，
            // 才能保证卡底严格等于栏底（外部 VStack 不会把剩余高度分给弹性子视图）。
            // 日志卡高度 = 栏高 - 操作区实测高 - 间距，卡底必然落在栏底。
            logCard(expandable: true, probeKey: "logCard")
                .frame(height: logHeight, alignment: .topLeading)
        }
        // 右栏同样纵向填满：日志卡吃掉剩余高度，卡片背景一直铺到栏底
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            // 隐藏影子：测量操作区「不被拉伸」时的自然高度。
            // 显示层用了实测高度做固定框，若继续用量到的框高反馈会自锁（永远是首帧值），
            // 多出来的高度就无处可去、只能留在操作区卡内；量自然高度才能把余量让给日志卡。
            actionArea
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: ActionHeightKey.self, value: proxy.size.height)
                    }
                )
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            // 隐藏影子：测量日志卡「不被拉伸」时的自然高度，作为右栏最小高度依据
            logCard(expandable: false, probeKey: nil)
                .fixedSize(horizontal: false, vertical: true)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: LogIdealHeightKey.self, value: proxy.size.height)
                    }
                )
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .font(.system(size: 24))
                .foregroundStyle(Color.accentColor)
                .layoutPriority(1)

            ViewThatFits(in: .horizontal) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("烧录工具")
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                    Text("STM32CubeProgrammer CLI · SWD 4000 kHz · Under Reset")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text("烧录工具")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
            .layoutPriority(1)

            Spacer(minLength: 6)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if !CLIRunner.isInstalled {
                        StatusPill(text: "未安装 STM32CubeProgrammer", color: .red)
                    }
                    connectionPill
                }
                connectionPill
            }
            .layoutPriority(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var connectionPill: some View {
        Group {
            switch vm.deviceState {
            case .connected:
                StatusPill(text: "已连接 \(vm.device?.deviceName ?? "")", color: .green)
            case .reading:
                StatusPill(text: "正在读取设备状态…", color: .orange)
            case .notRead:
                // 未读取 ≠ 未连接：启动瞬间不再误报「未连接硬件」
                StatusPill(text: "设备状态待读取", color: .secondary)
            case .disconnected:
                StatusPill(text: "未连接硬件", color: .red)
            }
        }
    }

    // MARK: 固件卡片

    private var firmwareCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                sectionTitle("固件包", icon: "shippingbox")
                Spacer(minLength: 4)
                StatusPill(text: vm.firmwareSource.badgeText, color: firmwareSourceColor)
                    .background(ProbeReader(key: "firmwareSourceBadge"))
            }

            firmwareSourcePicker

            Text(vm.firmwareSourceHint)
                .font(.system(size: 11))
                .foregroundStyle(vm.canChangeFirmwareSource ? Color.secondary : Color.orange)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            // 已选固件后不再显示拖拽/点击选择区：更换入口收敛到右下角「更换固件」按钮
            if vm.firmware == nil {
                dropZone
                    .background(ProbeReader(key: "dropzone"))
            }

            if let firmware = vm.firmware {
                VStack(spacing: 7) {
                    InfoRow(label: "固件来源", value: firmware.source.title, mono: false)
                    InfoRow(label: "版本", value: firmware.source.versionText.isEmpty ? "本地文件" : firmware.source.versionText)
                    InfoRow(label: "文件名", value: firmware.fileName, mono: false, maxLines: 2)
                    InfoRow(label: "存放路径", value: firmware.url.deletingLastPathComponent().path,
                            maxLines: 1, middleTruncate: true)
                    InfoRow(label: "文件大小", value: Format.bytes(firmware.fileSize))
                    InfoRow(label: "格式", value: firmware.format.rawValue)
                    InfoRow(label: "地址范围", value: firmware.addressRangeText, maxLines: 1, middleTruncate: true)
                    InfoRow(label: "数据长度", value: firmware.dataLengthText)
                    if let entry = firmware.entryAddress {
                        InfoRow(label: "入口地址", value: String(format: "0x%08X", entry))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(ProbeReader(key: "firmwareInfo"))

                if !firmware.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(firmware.warnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Label("固件识别通过", systemImage: "checkmark.seal.fill")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.green)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button(vm.firmwareSource.isBuiltin ? "重新载入" : "更换固件") { vm.reloadCurrentFirmware() }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                        .disabled(!vm.canChangeFirmwareSource)
                }
            }

            if let error = vm.firmwareError {
                Label(error, systemImage: "xmark.octagon.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if vm.firmwareLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在解析固件…").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .card()
        .fixedSize(horizontal: false, vertical: true)
    }

    private var firmwareSourceColor: Color {
        switch vm.firmwareSource {
        case .limited: return .orange
        case .permanent: return .green
        case .local: return .blue
        }
    }

    /// 固件来源选择：一年限时版 / 永久版 / 本地文件。烧录或探测进行中整组禁用。
    private var firmwareSourcePicker: some View {
        Picker("固件来源", selection: Binding(get: { vm.firmwareSource },
                                           set: { vm.selectSource($0) })) {
            ForEach(FirmwareSource.allCases) { source in
                Text(source.title).tag(source)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
        .disabled(!vm.canChangeFirmwareSource)
        .help(vm.canChangeFirmwareSource ? "选择固件来源：内置一年限时版 / 内置永久版 / 本地文件"
                                        : vm.firmwareSourceHint)
        .background(ProbeReader(key: "firmwareSourcePicker"))
    }

    private var dropZone: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                .foregroundStyle(vm.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.5))
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(vm.isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                )

            VStack(spacing: 5) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 20))
                    .foregroundStyle(vm.isDropTargeted ? Color.accentColor : Color.secondary)
                Text(vm.isDropTargeted ? "松开以载入固件" : "拖入 .hex / .bin 固件")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Button("或点击选择文件") { vm.chooseFile() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                    .disabled(vm.isFlashing)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .frame(height: 96)
        .contentShape(Rectangle())
        .onDrop(of: [UTType.fileURL], isTargeted: $vm.isDropTargeted) { providers in
            handleDrop(providers)
        }
        .onTapGesture { vm.chooseFile() }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return false }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            var resolved: URL?
            if let data = item as? Data {
                resolved = URL(dataRepresentation: data, relativeTo: nil)
            } else if let url = item as? URL {
                resolved = url
            } else if let string = item as? String {
                resolved = URL(string: string)
            }
            guard let url = resolved else { return }
            DispatchQueue.main.async {
                vm.loadFirmware(url: url.standardizedFileURL)
            }
        }
        return true
    }

    // MARK: 硬件卡片

    private var hardwareFields: [(String, String)] {
        guard let device = vm.device else { return [] }
        return [
            ("ST-LINK SN", device.serial),
            ("固件版本", device.firmwareVersion),
            ("目标电压", device.voltage),
            ("MCU 型号", device.deviceName),
            ("Device ID", device.deviceId),
            ("Flash 容量", device.flashSize),
            ("CPU", device.cpu)
        ]
    }

    /// 硬件状态卡。expandable=true 时卡片纵向弹性拉伸填满剩余高度，
    /// 内容仍保持顶部对齐（不纵向居中、不稀疏撑开）：
    /// 卡片背景与边框随外层 frame 延伸到栏底。
    private func deviceCard(expandable: Bool = false, probeKey: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    sectionTitle("硬件状态", icon: "cpu")
                    Spacer(minLength: 4)
                    detectButton
                }
                VStack(alignment: .leading, spacing: 6) {
                    sectionTitle("硬件状态", icon: "cpu")
                    detectButton
                }
            }

            toolchainRow

            if !hardwareFields.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150, maximum: 280), spacing: 8, alignment: .leading)],
                    alignment: .leading,
                    spacing: 8
                ) {
                    ForEach(hardwareFields, id: \.0) { field in
                        FieldTile(label: field.0, value: field.1)
                    }
                }
            } else if vm.isDetecting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取 ST-LINK 与目标芯片信息…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if vm.deviceState == .notRead {
                Text("正在准备自动读取设备状态…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("未读取到可用硬件，请检查 ST-LINK 与目标板连接后点击右上角「刷新设备状态」重试。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = vm.deviceError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let device = vm.device, device.isHealthy {
                Label("硬件状态正常", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if vm.firmware?.format == .bin {
                binAddressEditor
            }

            if expandable {
                // 用可收缩 Spacer 收尾：拉伸多余高度集中到卡片底部，
                // 上方信息网格保持紧凑顶部对齐，不被纵向摊开。
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(maxHeight: expandable ? .infinity : nil, alignment: .topLeading)
        .card()
        .fixedSize(horizontal: false, vertical: !expandable)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: LeftMeasureKey.self,
                    value: LeftMeasure(deviceBottomY: proxy.frame(in: .global).maxY, columnBottomY: 0)
                )
            }
        )
        .background(
            Group {
                if let probeKey = probeKey {
                    ProbeReader(key: probeKey)
                }
            }
        )
    }

    /// 工具链状态：正常时一行灰字（如「工具链：内置 v2.23.0」），缺失时给出下载入口与重新检测
    private var toolchainRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: vm.toolchainAvailable ? "shippingbox.fill" : "shippingbox")
                    .font(.system(size: 11))
                    .foregroundStyle(vm.toolchainAvailable ? Color.secondary : Color.red)
                Text(vm.toolchain.summaryText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(vm.toolchainAvailable ? Color.secondary : Color.red)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(vm.toolchain.detailText)
                if vm.toolchainAvailable {
                    Text(vm.toolchain.path ?? "")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if vm.toolchainAvailable {
                    // 器件数据库（Data_Base）状态：CLI 存在但数据库缺失时明确标红，避免误以为是硬件问题
                    Text(vm.databaseSummaryText)
                        .font(.system(size: 10))
                        .foregroundStyle(vm.databaseAvailable ? Color.secondary : Color.red)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(vm.databaseAvailable ? (vm.toolchain.database.path ?? "") : ToolchainResolver.databaseMissingHint)
                }
                Spacer(minLength: 4)
                Button {
                    vm.refreshToolchain()
                } label: {
                    HStack(spacing: 3) {
                        if vm.toolchainChecking {
                            ProgressView().controlSize(.mini)
                        }
                        Text("重新检测")
                            .font(.system(size: 10))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.borderless)
                .disabled(vm.toolchainChecking)
            }

            if !vm.toolchainAvailable {
                HStack(alignment: .top, spacing: 8) {
                    Button("下载官方 STM32CubeProgrammer") {
                        vm.openToolchainDownloadPage()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Text("安装后点击「重新检测」。ST-LINK 在 macOS 使用系统原生 USB 驱动，无需安装驱动；也可用环境变量 STLINK_CLI_PATH 指定自定义路径。")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(vm.toolchainAvailable ? Color.secondary.opacity(0.08) : Color.red.opacity(0.08))
        )
    }

    private var detectButton: some View {
        Button {
            vm.detectDevice(trigger: "手动刷新")
        } label: {
            HStack(spacing: 4) {
                if vm.isDetecting {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
                Text(vm.isDetecting ? "读取中…" : (vm.hasReadDevice ? "刷新设备状态" : "读取设备状态"))
                    .lineLimit(1)
            }
            .font(.system(size: 11))
        }
        .buttonStyle(.borderless)
        .disabled(vm.isDetecting || vm.isFlashing)
        .help("重新读取 ST-LINK 与目标芯片信息，并刷新卡片内全部字段")
    }

    private var binAddressEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    binAddressLabel
                    binAddressField
                    binAddressApply
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 6) {
                    binAddressLabel
                    HStack(spacing: 8) {
                        binAddressField
                        binAddressApply
                    }
                }
            }
            Text("BIN 固件不含地址信息，需填写烧写起始地址（STM32 片内 Flash 默认 0x08000000）。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var binAddressLabel: some View {
        Text("起始地址")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    private var binAddressField: some View {
        TextField("0x08000000", text: $vm.binAddressText)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12, design: .monospaced))
            .frame(minWidth: 110, idealWidth: 140, maxWidth: 170)
            .disabled(vm.isFlashing)
            .onSubmit { vm.revalidateBin() }
    }

    private var binAddressApply: some View {
        Button("应用") { vm.revalidateBin() }
            .font(.system(size: 11))
            .disabled(vm.isFlashing)
    }

    // MARK: 状态 + 操作

    private var actionArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("阶段")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                StageTag(stage: vm.stage)
                Spacer(minLength: 4)
                Text(String(format: "%.0f%%", vm.progress * 100))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            ProgressView(value: vm.progress)
                .progressViewStyle(.linear)

            Text(vm.stageDetail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                vm.flash()
            } label: {
                HStack(spacing: 8) {
                    if vm.isFlashing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "bolt.fill")
                    }
                    Text(vm.isFlashing ? "烧录中…" : "开始烧录")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!vm.canFlash)

            if !vm.canFlash && !vm.isFlashing {
                Text(vm.disabledReason)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: 日志

    private func logCard(expandable: Bool, probeKey: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                sectionTitle("运行日志", icon: "terminal")
                Spacer(minLength: 4)
                Button {
                    vm.copyLogs()
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .buttonStyle(.borderless)
                Button {
                    vm.clearLogs()
                } label: {
                    Label("清空", systemImage: "trash")
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .buttonStyle(.borderless)
            }

            LogView(entries: vm.logs)
                .frame(maxWidth: .infinity,
                       minHeight: logBodyMinHeight,
                       idealHeight: logBodyMinHeight,
                       maxHeight: expandable ? .infinity : logBodyMaxHeight)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(maxHeight: expandable ? .infinity : nil, alignment: .topLeading)
        .card()
        // 弹性态（expandable）时绝不能用 fixedSize：即便 vertical 传 false，
        // 卡片的背景高度也会停在理想高度，导致卡底比栏底少一截、下方露出空白。
        .modifier(NaturalHeightLock(enabled: !expandable))
        .background(
            Group {
                if let probeKey = probeKey {
                    ProbeReader(key: probeKey)
                }
            }
        )
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 阶段标签

struct StageTag: View {
    let stage: FlashStage

    private var color: Color {
        switch stage {
        case .idle: return .secondary
        case .detecting, .erasing, .writing, .verifying, .resetting: return .orange
        case .done: return .green
        case .failed: return .red
        }
    }

    var body: some View {
        Text(stage.rawValue)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(color.opacity(0.14)))
            .foregroundStyle(color)
            .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 日志视图

struct LogView: View {
    let entries: [LogEntry]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if entries.isEmpty {
                        Text("日志将在此实时输出…")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 6)
                    }
                    ForEach(entries) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Text(entry.timeText)
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .leading)
                            Text("[\(entry.stage.rawValue)]")
                                .foregroundStyle(entry.isError ? Color.red.opacity(0.8) : Color.accentColor.opacity(0.8))
                                .frame(width: 42, alignment: .leading)
                            Text(entry.text)
                                .foregroundStyle(entry.isError ? Color.red : Color.primary)
                                .textSelection(.enabled)
                                .lineLimit(4)
                                .truncationMode(.middle)
                                .frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(entry.text)
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .id(entry.id)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .onChange(of: entries.count) { _ in
                if let last = entries.last {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }
}

// MARK: - 完成摘要

struct SummaryView: View {
    let summary: FlashSummary
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: summary.success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(summary.success ? Color.green : Color.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary.success ? "烧录完成" : "烧录失败")
                        .font(.system(size: 16, weight: .semibold))
                    Text(summary.success ? "目标芯片已复位运行" : "请查看日志与下方失败原因")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            VStack(spacing: 10) {
                InfoRow(label: "目标型号", value: summary.deviceName)
                InfoRow(label: "起始地址", value: summary.startAddress)
                InfoRow(label: "地址范围", value: summary.addressRange, maxLines: 1, middleTruncate: true)
                InfoRow(label: "写入大小", value: summary.dataSize)
                InfoRow(label: "校验结果", value: summary.verification, mono: false)
                InfoRow(label: "总耗时", value: summary.duration)
                if !summary.success {
                    InfoRow(label: "失败阶段", value: summary.failureStage ?? "—", mono: false)
                    InfoRow(label: "失败原因", value: summary.failureReason ?? "—", mono: false, maxLines: 4)
                }
            }

            HStack {
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 380, idealWidth: 460, maxWidth: 560)
    }
}
