import SwiftUI
import AppKit

// MARK: - 命令行参数解析
// 统一支持 `--key=value` 形式：AppKit 会把以「/」开头或纯数字的裸参数当成待打开的文件，
// 从而跳过 SwiftUI 场景建窗（表现为 `reason=no-window`），等号形式整 token 以「--」开头可避免。
enum ArgParser {
    static func value(_ name: String, in args: [String] = CommandLine.arguments) -> String? {
        for arg in args where arg.hasPrefix(name + "=") {
            return String(arg.dropFirst(name.count + 1))
        }
        if let index = args.firstIndex(of: name), args.count > index + 1 {
            return args[index + 1]
        }
        return nil
    }
}

// MARK: - 应用入口

final class AppDelegate: NSObject, NSApplicationDelegate {
    override init() {
        super.init()
        // 尽早解析：用于在窗口出现前预置「已选固件」状态
        if let path = ArgParser.value("--fw") {
            AppEnvironment.preloadedFirmwareURL = URL(fileURLWithPath: path)
        }
        // 自检用：模拟一次设备读取失败，验证失败原因文案（不触碰真实硬件）
        if let kind = ArgParser.value("--simfail") {
            AppEnvironment.simulatedDetectFailure = kind
        }
        // 自检/覆盖默认固件来源：`--builtinsrc=limited|permanent|local`
        if let raw = ArgParser.value("--builtinsrc"), let source = FirmwareSource(rawValue: raw.lowercased()) {
            AppEnvironment.preferredBuiltinSource = source
        }
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 激活策略必须在窗口创建前设定；放在 didFinishLaunching 里切换会干扰 SwiftUI 场景建窗
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.runAndExit()
        }
        if CommandLine.arguments.contains("--refreshcheck") {
            DeviceReadCheck.runAndExit()
        }
        if let path = ArgParser.value("--parsecheck") {
            SelfTest.runParseCheck(path: path)
        }
        if let path = ArgParser.value("--flowcheck") {
            SelfTest.runFlowCheck(path: path)
        }
        if CommandLine.arguments.contains("--fwcheck") {
            SelfTest.runBuiltinFirmwareCheck()
        }
        NSApp.activate(ignoringOtherApps: true)

        // 窗口高度按内容自然高度自适应（`--uicheck` 未带 `--auto` 时保留显式尺寸）
        setupWindowSizing()

        if let index = CommandLine.arguments.firstIndex(of: "--uicheck") {
            // 尺寸用 `--size=1280x820` 传入：裸 token 会被 AppKit 当作待打开的文件，导致窗口不创建
            var requested: CGSize?
            if let raw = ArgParser.value("--size") {
                requested = SelfTest.parseSizeToken(raw)
            }
            // `--auto`：不强制尺寸，验证窗口高度由内容自然高度决定
            if CommandLine.arguments.contains("--auto") {
                requested = nil
            }
            // `--winw<pt>`：启动后把窗口改到指定宽度，用于验证窄屏堆叠后高度重新自适应
            var targetWidth: CGFloat?
            for arg in CommandLine.arguments where arg.hasPrefix("--winw") {
                var raw = String(arg.dropFirst("--winw".count))
                if raw.hasPrefix("=") { raw = String(raw.dropFirst()) }
                if let value = Double(raw) {
                    targetWidth = CGFloat(value)
                }
            }
            var shotPath: String? = ArgParser.value("--shot")
            // 可选：预加载固件，用于验证「已选固件」状态下的界面形态
            if let path = ArgParser.value("--fw") {
                AppEnvironment.preloadedFirmwareURL = URL(fileURLWithPath: path)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                SelfTest.runUICheck(size: requested, shotPath: shotPath, width: targetWidth)
            }
        }

        // 真实启动取证：不带任何命令行调试参数，仅通过环境变量在窗口出现后抓取一次窗口内容快照
        // MARVIS_LAUNCH_SHOT=/abs/path.png
        if let shot = ProcessInfo.processInfo.environment["MARVIS_LAUNCH_SHOT"], !shot.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                SelfTest.captureLaunchEvidence(to: shot)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    // MARK: - 窗口高度自适应（按内容自然高度设定）

    private var sizingEnabled = true
    private var isApplyingSize = false
    private var userAdjustedHeight = false
    private var pendingNaturalHeight: CGFloat?
    /// 首帧保护：自然高度首次应用前隐藏窗口，避免用户看到「默认高度 -> 自然高度」的跳动
    private var firstApplyDone = false
    private var alphaGuardTimer: Timer?
    private var revealWork: DispatchWorkItem?
    private var hiddenWindows = Set<ObjectIdentifier>()

    /// 注册自然高度回调；`--maxscreen <pt>` 可模拟小屏可用高度（自检用）
    private func setupWindowSizing() {
        let args = CommandLine.arguments
        if let raw = ArgParser.value("--maxscreen"), let value = Double(raw) {
            AppEnvironment.simulatedVisibleHeight = CGFloat(value)
        }
        // `--uicheck` 未带 `--auto` 时沿用命令行显式尺寸，保留既有回归基线
        if args.contains("--uicheck") && !args.contains("--auto") {
            sizingEnabled = false
        }
        AppEnvironment.naturalWindowHeightHandler = { [weak self] height in
            self?.applyNaturalWindowHeight(height)
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, let pending = self.pendingNaturalHeight else { return }
            self.applyNaturalWindowHeight(pending)
        }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, !self.isApplyingSize, let window = note.object as? NSWindow else { return }
            // 首帧保护期间（窗口尚未按内容定高）的尺寸变化一律是系统恢复/布局过程，不算用户手动调整
            guard self.firstApplyDone else { return }
            // 只有鼠标按住时的尺寸变化才算用户手动调整；否则是布局/系统引起的自动调整
            guard NSEvent.pressedMouseButtons != 0 else { return }
            if abs(contentHeight(of: window) - AppEnvironment.lastAppliedWindowHeight) > 2 {
                self.userAdjustedHeight = true
            }
        }
        installFirstFrameGuard()
    }

    /// 窗口出现后、首次应用自然高度前把窗口设为透明；应用完成（或超时兜底）后恢复可见。
    private func installFirstFrameGuard() {
        guard sizingEnabled else { return }
        alphaGuardTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.firstApplyDone { timer.invalidate(); return }
            for window in NSApp.windows where window.isVisible && window.contentView != nil {
                if !self.hiddenWindows.contains(ObjectIdentifier(window)) {
                    self.hiddenWindows.insert(ObjectIdentifier(window))
                    window.alphaValue = 0
                }
            }
        }
        // 兜底：即使自然高度始终未上报，也不能让窗口一直不可见
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.revealWindowsAfterFirstApply()
        }
    }

    /// 高度稳定（最后一次应用后 0.3s 内无新应用）再显形，避免用户看到中间态尺寸
    private func scheduleReveal() {
        guard !firstApplyDone else { return }
        revealWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.revealWindowsAfterFirstApply() }
        revealWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func revealWindowsAfterFirstApply() {
        firstApplyDone = true
        revealWork?.cancel()
        revealWork = nil
        alphaGuardTimer?.invalidate()
        alphaGuardTimer = nil
        for window in NSApp.windows where hiddenWindows.contains(ObjectIdentifier(window)) {
            window.alphaValue = 1
        }
        hiddenWindows.removeAll()
    }

    /// 主窗口（WindowGroup 生成的普通窗口）
    private func targetWindow() -> NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.contentView != nil }
    }

    /// 窗口内容区高度（含标题栏占位区域），与 SwiftUI 根视图 bounds 高度一致
    private func contentHeight(of window: NSWindow) -> CGFloat {
        window.contentView?.frame.height ?? window.contentLayoutRect.height
    }

    /// 记录实际落到窗口的内容高度（值变化才追加），供自检输出重适配过程
    private func recordAppliedHeight(_ height: CGFloat) {
        AppEnvironment.lastAppliedWindowHeight = height
        if let last = AppEnvironment.appliedHeightHistory.last, abs(last - height) < 0.5 { return }
        AppEnvironment.appliedHeightHistory.append(height)
    }

    /// 首次把高度落到窗口后结束首帧保护（窗口此时已是最终尺寸，直接显形）
    private func endFirstFrameGuardIfNeeded() {
        scheduleReveal()
    }

    /// 把内容自然高度应用到窗口：下限 = 既有最小内容高度，上限 = 屏幕可用高度 * 85%
    private func applyNaturalWindowHeight(_ natural: CGFloat) {
        guard sizingEnabled else { return }
        guard let window = targetWindow() else {
            // 窗口还没出现：缓存后由 didBecomeKey 补应用
            pendingNaturalHeight = natural
            return
        }
        pendingNaturalHeight = nil

        let visibleHeight = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let maxHeight = AppEnvironment.maxWindowHeight(visibleHeight: visibleHeight)
        let minHeight = min(AppEnvironment.minContentHeight, maxHeight)
        var target = min(max(natural, minHeight), maxHeight)
        target = (target * 2).rounded() / 2  // 对齐 0.5pt 网格

        window.contentMinSize = NSSize(width: 720, height: minHeight)
        let currentHeight = contentHeight(of: window)
        if abs(target - currentHeight) < 0.5 {
            recordAppliedHeight(currentHeight)
            endFirstFrameGuardIfNeeded()
            return
        }
        // 用户手动调过高度且空间已够用：不强行缩小，只在内容变高时扩大
        if userAdjustedHeight && target <= currentHeight {
            recordAppliedHeight(currentHeight)
            endFirstFrameGuardIfNeeded()
            return
        }

        isApplyingSize = true
        let oldFrame = window.frame
        let contentWidth = window.contentView?.frame.width ?? window.frame.width
        window.setContentSize(NSSize(width: contentWidth, height: target))
        // 保持顶边不动：窗口向下生长/收缩，标题栏位置稳定
        var newFrame = window.frame
        newFrame.origin.y = oldFrame.maxY - newFrame.height
        // 兜底：无论放大还是缩小，窗口都必须完整落在屏幕可用区域内
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if newFrame.minY < visible.minY { newFrame.origin.y = visible.minY }
            if newFrame.maxY > visible.maxY { newFrame.origin.y = visible.maxY - newFrame.height }
            if newFrame.minX < visible.minX { newFrame.origin.x = visible.minX }
            if newFrame.maxX > visible.maxX { newFrame.origin.x = visible.maxX - newFrame.width }
        }
        window.setFrame(newFrame, display: true)
        isApplyingSize = false

        recordAppliedHeight(contentHeight(of: window))
        endFirstFrameGuardIfNeeded()
        if ProcessInfo.processInfo.environment["PROBE_DEBUG"] == "1" {
            print(String(format: "[window] natural=%.1f target=%.1f max=%.1f applied=%.1f",
                         natural, target, maxHeight, contentHeight(of: window)))
        }
    }
}

@main
struct STLinkFlasherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("烧录工具") {
            ContentView()
                .frame(minWidth: 720, minHeight: 380)
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1080, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}

// MARK: - 无界面自检（供编译后回归验证 CLI 调用链）

enum SelfTest {
    static func runAndExit() -> Never {
        print("[selftest] CLI path: \(CLIRunner.cliPath)")
        print("[selftest] CLI installed: \(CLIRunner.isInstalled)")
        let toolchain = ToolchainResolver.current(refresh: true)
        print("[selftest] toolchain: \(toolchain.selftestText)")
        print("[selftest] toolchain summary: \(toolchain.summaryText)")
        print("[selftest] database: \(toolchain.database.summaryText)")
        print("[selftest] readyForDevice: \(toolchain.isReadyForDevice)")
        if !toolchain.database.isAvailable {
            print("[selftest] database error: \(ToolchainResolver.databaseMissingHint)")
            print("[selftest] healthy=false (器件数据库缺失，跳过硬件探测)")
            exit(3)
        }

        let runner = CLIRunner()
        let semaphore = DispatchSemaphore(value: 0)
        var exitCode: Int32 = -1
        var output = ""
        var launchError: String?

        runner.run(
            arguments: ["-c", "port=SWD", "freq=4000", "reset=HWrst"],
            timeout: 40,
            onLine: { _ in },
            completion: { code, error, full in
                exitCode = code
                launchError = error
                output = full
                semaphore.signal()
            }
        )

        _ = semaphore.wait(timeout: .now() + 60)

        if let launchError = launchError {
            print("[selftest] launch error: \(launchError)")
        }
        print("[selftest] exit code: \(exitCode)")

        let info = DeviceParser.parse(output)
        print("[selftest] healthy=\(info.isHealthy)")
        print("[selftest] serial=\(info.serial) fw=\(info.firmwareVersion) voltage=\(info.voltage)")
        print("[selftest] deviceId=\(info.deviceId) name=\(info.deviceName) flash=\(info.flashSize)")
        print("[selftest] error=\(info.errorMessage ?? "none")")
        print("[selftest] ---- raw output ----")
        print(ANSI.strip(output))

        exit(info.isHealthy ? 0 : 2)
    }

    /// 固件解析自检：仅验证 HEX 解析链路，不涉及硬件。
    static func runParseCheck(path: String) -> Never {
        do {
            let contents = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
            let parsed = try HexParser.parse(contents: contents)
            print("[parsecheck] start=0x\(String(format: "%08X", parsed.start)) end=0x\(String(format: "%08X", parsed.end)) bytes=\(parsed.dataBytes) records=\(parsed.records) entry=\(parsed.entry.map { String(format: "0x%08X", $0) } ?? "none")")
            exit(0)
        } catch {
            print("[parsecheck] failed: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
            exit(1)
        }
    }

    /// 内置固件自检：分别解析「一年限时版」与「永久版」，确认两版固件都能被识别。
    static func runBuiltinFirmwareCheck() -> Never {
        var failures = 0
        print("[fwcheck] bundle firmware dir: \(BuiltinFirmware.directoryURL?.path ?? "none")")
        for source in FirmwareSource.allCases where source.isBuiltin {
            guard let url = BuiltinFirmware.url(for: source) else {
                print("[fwcheck] \(source.rawValue) MISSING file=\(source.bundledFileName ?? "-")")
                failures += 1
                continue
            }
            do {
                let contents = try String(contentsOf: url, encoding: .utf8)
                let parsed = try HexParser.parse(contents: contents)
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                let size = ((attributes?[.size] as? NSNumber)?.intValue).map(String.init) ?? "0"
                let entry = parsed.entry.map { String(format: "0x%08X", $0) } ?? "none"
                print("[fwcheck] \(source.rawValue) OK file=\(source.bundledFileName ?? "-") size=\(size) start=0x\(String(format: "%08X", parsed.start)) end=0x\(String(format: "%08X", parsed.end)) bytes=\(parsed.dataBytes) records=\(parsed.records) entry=\(entry)")
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                print("[fwcheck] \(source.rawValue) FAIL \(message)")
                failures += 1
            }
        }
        print("[fwcheck] result=\(failures == 0 ? "OK" : "FAIL")")
        exit(failures == 0 ? 0 : 1)
    }

    /// 解析 `1280x820` 这类单 token 尺寸
    static func parseSizeToken(_ token: String) -> CGSize? {
        let parts = token.split(whereSeparator: { $0 == "x" || $0 == "X" || $0 == "*" })
        guard parts.count == 2,
              let w = Double(parts[0]), let h = Double(parts[1]), w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// 界面自检：确认主窗口已创建、SwiftUI 视图已渲染出非零尺寸、无横向溢出、关键按钮存在。
    /// 可选传入目标内容尺寸（如 `--uicheck 1280x820`），先调整窗口再测量。
    /// 可选传入目标宽度（`--winw<pt>`），先改宽再让高度按新内容自适应。
    /// 真实启动取证：输出窗口尺寸、设备状态与窗口内容快照（不依赖调试参数）
    static func captureLaunchEvidence(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let root = window.contentView else {
            print("[launch] no-window")
            exit(4)
        }
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        let b = window.frame
        print(String(format: "[launch] window frame=(%.0f,%.0f,%.0f,%.0f) content=(%.0f,%.0f)",
                     b.origin.x, b.origin.y, b.width, b.height, window.contentLayoutRect.width, window.contentLayoutRect.height))
        print("[launch] device state=\(AppEnvironment.lastDeviceStateText) summary=\(AppEnvironment.lastDeviceSummary)")
        if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
                print("[launch] snapshot=\(path)")
            }
        }
        if ProcessInfo.processInfo.environment["MARVIS_LAUNCH_EXIT"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
        }
    }

    static func runUICheck(size: CGSize?, shotPath: String? = nil, width: CGFloat? = nil) {
        var ticks = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { t in
            ticks += 1
            let all = NSApp.windows
            print("[uicheck] poll=\(ticks) windows=\(all.count) visible=\(all.filter { $0.isVisible }.count) policy=\(NSApp.activationPolicy().rawValue) active=\(NSApp.isActive)")
            if let window = all.first(where: { $0.isVisible && $0.contentView != nil }) {
                t.invalidate()
                if CommandLine.arguments.contains("--dark") {
                    window.appearance = NSAppearance(named: .darkAqua)
                } else if CommandLine.arguments.contains("--light") {
                    window.appearance = NSAppearance(named: .aqua)
                }
                if let size = size {
                    window.setContentSize(size)
                }
                if let width = width {
                    // 只改宽度，高度交给内容自适应；稍后测量，给布局重算留时间
                    let current = window.contentView?.frame.height ?? window.contentLayoutRect.height
                    window.setContentSize(NSSize(width: width, height: current))
                    if let screen = window.screen ?? NSScreen.main {
                        var frame = window.frame
                        if frame.maxX > screen.visibleFrame.maxX {
                            frame.origin.x = screen.visibleFrame.maxX - frame.width
                            window.setFrame(frame, display: true)
                        }
                    }
                }
                // `--fwlate=<秒>`：窗口已显示后再加载固件，验证内容变高时窗口高度重新自适应
                if let raw = ArgParser.value("--fwlate"), let delay = Double(raw),
                   let path = ArgParser.value("--fw") {
                    let url = URL(fileURLWithPath: path)
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        NotificationCenter.default.post(name: AppEnvironment.loadFirmwareNotification, object: url)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    measureWhenDeviceReady(window: window, requested: size, shotPath: shotPath)
                }
            } else if ticks >= 30 {
                t.invalidate()
                print("[uicheck] result=FAIL reason=no-window")
                exit(3)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    /// 等启动阶段的自动设备读取结束（默认最多 25 s）再测量布局，
    /// 避免测到「读取中」的中间态高度；`--nowaitdevice` 可跳过等待。
    private static func measureWhenDeviceReady(window: NSWindow, requested: CGSize?, shotPath: String?) -> Never {
        let skipWait = CommandLine.arguments.contains("--nowaitdevice")
        var waited = 0.0
        let limit = skipWait ? 0.0 : 25.0
        while !AppEnvironment.deviceReadDone && waited < limit {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            waited += 0.2
        }
        print(String(format: "[uicheck] deviceWait waited=%.1f done=%@", waited, AppEnvironment.deviceReadDone ? "yes" : "no"))
        measure(window: window, requested: requested, shotPath: shotPath)
    }

    private static func measure(window: NSWindow, requested: CGSize?, shotPath: String? = nil) -> Never {
        guard let root = window.contentView else {
            print("[uicheck] result=FAIL reason=no-content-view")
            exit(3)
        }
        // 让自适应布局充分迭代（左栏硬件卡溢出会分帧抬高两栏统一高度），再读取探针，避免读到中间帧。
        // 固定次数不够：最后一帧 body 重算后布局还要再跑一轮，探针才会拿到终值。
        // 这里改为「连续 4 轮关键探针不动」才认为稳定，最多 60 轮。
        var stableRounds = 0
        var lastKey: String = ""
        for _ in 0..<60 {
            root.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            let d = LayoutProbe.shared.frame("deviceCard")?.maxY ?? -1
            let l = LayoutProbe.shared.frame("logCard")?.maxY ?? -1
            let r = LayoutProbe.shared.frame("rightColumn")?.maxY ?? -1
            let key = String(format: "%.1f|%.1f|%.1f", d, l, r)
            let alignedNow = abs(d - l) < 1.0 && d > 1
            stableRounds = (key == lastKey && alignedNow) ? stableRounds + 1 : 0
            lastKey = key
            if stableRounds >= 4 { break }
        }
        let bounds = root.bounds.size
        let deepCount = countSubviews(root)
        print("[uicheck] title=\(window.title) frame=\(window.frame) contentSize=\(bounds) subviews=\(deepCount) canBecomeKey=\(window.canBecomeKey) contentMinSize=\(window.contentMinSize) minSize=\(window.minSize)")

        var ok = true
        let autoMode = CommandLine.arguments.contains("--auto")
        let naturalHeight = AppEnvironment.lastNaturalContentHeight
        let screenVisible = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let screenMax = AppEnvironment.maxWindowHeight(visibleHeight: screenVisible)
        let clampedByScreen = naturalHeight > 1 && naturalHeight > screenMax + 0.5
        // 窗口必须完整落在屏幕可用区域内，且高度不超过 85% 上限
        var screenInside = "unknown"
        if let screen = window.screen ?? NSScreen.main {
            let vf = screen.visibleFrame
            let f = window.frame
            let inside = f.minY >= vf.minY - 0.5 && f.maxY <= vf.maxY + 0.5
                && f.minX >= vf.minX - 0.5 && f.maxX <= vf.maxX + 0.5
            screenInside = inside ? "yes" : "no"
            print(String(format: "[uicheck] screenFit visibleH=%.1f frameY=%.1f..%.1f inside=%@",
                         vf.height, f.minY, f.maxY, screenInside))
            if !inside { ok = false }
        }
        if autoMode {
            let diff = abs(naturalHeight - bounds.height)
            print(String(format: "[uicheck] naturalHeight content=%.1f windowContentH=%.1f diff=%.1f applied=%.1f screenMax=%.1f clamped=%@",
                         naturalHeight, bounds.height, diff, AppEnvironment.lastAppliedWindowHeight,
                         screenMax, clampedByScreen ? "yes" : "no"))
            let history = AppEnvironment.appliedHeightHistory.map { String(format: "%.1f", $0) }.joined(separator: "->")
            print("[uicheck] appliedHistory=[\(history)]")
            if naturalHeight < 1 {
                print("[uicheck] fail=natural-height-unreported")
                ok = false
            } else if clampedByScreen {
                // 被屏幕上限夹取：窗口高度应等于上限，允许内容滚动
                // 屏幕可用高度可能小于窗口最小内容高度，此时窗口只能停在最小高度
                let expectedClamped = max(screenMax, AppEnvironment.minContentHeight)
                if abs(bounds.height - expectedClamped) > 3 {
                    print("[uicheck] fail=clamped-height-mismatch")
                    ok = false
                }
            } else if diff > 3 {
                print("[uicheck] fail=window-height-not-natural")
                ok = false
            }
        }
        if let requested = requested {
            let matches = abs(bounds.width - requested.width) <= 2 && abs(bounds.height - requested.height) <= 2
            print("[uicheck] requested=\(requested) applied=\(matches)")
            if !matches { ok = false }
        }
        if bounds.width < 600 || bounds.height < 400 || deepCount <= 5 { ok = false }

        // 顶层滚动视图禁止横向溢出
        let scrollViews = collectScrollViews(root)
        let topLevel = scrollViews.filter { sv in
            !scrollViews.contains(where: { other in other !== sv && sv.isDescendant(of: other) })
        }
        for sv in topLevel {
            let docWidth = sv.documentView?.frame.width ?? 0
            let viewport = sv.contentSize
            let fits = docWidth <= viewport.width + 1
            print(String(format: "[uicheck] topScroll docW=%.1f viewportW=%.1f hOverflow=%@",
                         docWidth, viewport.width, fits ? "no" : "yes"))
            if !fits { ok = false }
        }

        // 滚动内容总高度（确认所有信息可通过滚动到达）
        if let sv = topLevel.max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) {
            let docHeight = sv.documentView?.frame.height ?? 0
            let viewportHeight = sv.contentSize.height
            let fits = docHeight <= viewportHeight + 1
            print(String(format: "[uicheck] scrollContent docH=%.1f viewportH=%.1f fits=%@",
                         docHeight, viewportHeight, fits ? "yes" : "no"))
            // 窗口高度由内容决定时（未被屏幕上限夹取）不应出现纵向滚动
            if autoMode && !clampedByScreen && !fits {
                print("[uicheck] fail=scroll-required-in-natural-height")
                ok = false
            }
        }

        // MARK: 标题栏固定可见性 / 内容顶部对齐 / 固件区状态

        var reasons: [String] = []
        let headerFrame = LayoutProbe.shared.frame("header")
        let viewportFrame = LayoutProbe.shared.frame("viewport")
        let contentFrame = LayoutProbe.shared.frame("content")

        if let header = headerFrame {
            let insideTop = header.minY >= -0.5
            let insideBottom = header.maxY <= bounds.height + 0.5
            let tallEnough = header.height >= 40
            print(String(format: "[uicheck] header x=%.1f y=%.1f w=%.1f h=%.1f insideTop=%@ insideBottom=%@ tallEnough=%@",
                         header.minX, header.minY, header.width, header.height,
                         insideTop ? "yes" : "no", insideBottom ? "yes" : "no", tallEnough ? "yes" : "no"))
            if !insideTop { reasons.append("header-above-window") }
            if !insideBottom { reasons.append("header-below-window") }
            if !tallEnough { reasons.append("header-compressed") }
        } else {
            print("[uicheck] header=unmeasured")
            reasons.append("header-unmeasured")
        }

        if let header = headerFrame, let viewport = viewportFrame {
            let headerOutsideScroll = header.maxY <= viewport.minY + 1.0
            print(String(format: "[uicheck] headerOutsideScroll=%@ viewportY=%.1f headerMaxY=%.1f",
                         headerOutsideScroll ? "yes" : "no", viewport.minY, header.maxY))
            if !headerOutsideScroll { reasons.append("header-inside-scroll") }
        }

        if let contentFrame = contentFrame, let viewport = viewportFrame {
            let topGap = contentFrame.minY - viewport.minY
            let topAligned = topGap <= 16.0 && topGap >= -0.5
            print(String(format: "[uicheck] contentTop y=%.1f gapToViewport=%.1f topAligned=%@",
                         contentFrame.minY, topGap, topAligned ? "yes" : "no"))
            if !topAligned { reasons.append("content-not-top-aligned") }
        }

        print("[uicheck] device state=\(AppEnvironment.lastDeviceStateText) summary=\(AppEnvironment.lastDeviceSummary)")
        print("[uicheck] toolchain \(AppEnvironment.lastToolchainText)")
        if CommandLine.arguments.contains("--requiredevice") && AppEnvironment.lastDeviceStateText != "connected" {
            reasons.append("device-not-connected")
        }

        let dropZoneVisible = LayoutProbe.shared.isVisible("dropzone")
        let firmwareInfoVisible = LayoutProbe.shared.isVisible("firmwareInfo")
        let sourcePickerVisible = LayoutProbe.shared.isVisible("firmwareSourcePicker")
        print("[uicheck] firmwareState dropzone=\(dropZoneVisible ? "visible" : "hidden") info=\(firmwareInfoVisible ? "visible" : "hidden") sourcePicker=\(sourcePickerVisible ? "visible" : "hidden")")
        print("[uicheck] firmwareSource \(AppEnvironment.lastFirmwareSourceText)")
        if !sourcePickerVisible { reasons.append("firmware-source-picker-missing") }
        if firmwareInfoVisible && dropZoneVisible { reasons.append("duplicate-firmware-entry") }
        // 默认一年限时版内置固件会随启动自动载入，因此「是否已有固件」以实际载入状态为准
        let hasFirmware = AppEnvironment.firmwareLoaded || AppEnvironment.preloadedFirmwareURL != nil
        if hasFirmware {
            if dropZoneVisible { reasons.append("dropzone-shown-with-firmware") }
            if !firmwareInfoVisible { reasons.append("firmware-info-missing") }
        } else if !dropZoneVisible {
            reasons.append("dropzone-missing-when-empty")
        }
        // `--expectsrc=<limited|permanent|local>`：校验实际生效的固件来源
        if let expect = ArgParser.value("--expectsrc") {
            let actual = AppEnvironment.lastFirmwareSourceText
            if !actual.hasPrefix("source=\(expect.lowercased())") {
                reasons.append("firmware-source-mismatch(\(expect))")
            }
        }

        // MARK: 双栏等高 / 操作区位于右栏且在日志上方
        if let left = LayoutProbe.shared.frame("leftColumn"),
           let right = LayoutProbe.shared.frame("rightColumn"),
           let action = LayoutProbe.shared.frame("actionArea"),
           let log = LayoutProbe.shared.frame("logCard") {
            let topDiff = abs(left.minY - right.minY)
            let bottomDiff = abs(left.maxY - right.maxY)
            let aligned = topDiff <= 2.0 && bottomDiff <= 2.0
            print(String(format: "[uicheck] columns leftY=%.1f..%.1f rightY=%.1f..%.1f leftBottomY=%.1f rightBottomY=%.1f topDiff=%.1f bottomDiff=%.1f aligned=%@",
                         left.minY, left.maxY, right.minY, right.maxY, left.maxY, right.maxY,
                         topDiff, bottomDiff, aligned ? "yes" : "no"))
            if !aligned { reasons.append("columns-not-aligned") }

            let ratio = right.width > 0 ? left.width / right.width : 0
            let balanced = ratio >= 0.9 && ratio <= 1.1
            print(String(format: "[uicheck] columnWidth leftW=%.1f rightW=%.1f ratio=%.2f balanced=%@",
                         left.width, right.width, ratio, balanced ? "yes" : "no"))
            if !balanced { reasons.append("columns-width-unbalanced") }

            let actionInRight = action.minX >= right.minX - 1 && action.maxX <= right.maxX + 1 && action.minY >= right.minY - 1
            let actionAboveLog = action.maxY <= log.minY + 1
            print(String(format: "[uicheck] actionInRight=%@ actionAboveLog=%@ actionY=%.1f..%.1f logY=%.1f..%.1f",
                         actionInRight ? "yes" : "no", actionAboveLog ? "yes" : "no",
                         action.minY, action.maxY, log.minY, log.maxY))
            if !actionInRight { reasons.append("action-not-in-right-column") }
            if !actionAboveLog { reasons.append("action-not-above-log") }

            // 左栏最后一张卡（硬件状态）必须与右栏最后一张卡（运行日志）等底，
            // 卡片背景不得在中途结束留下空白。
            if let dev = LayoutProbe.shared.frame("deviceCard") {
                let lastTopDiff = abs(dev.minY - log.minY)
                let lastBottomDiff = abs(dev.maxY - log.maxY)
                let lastAligned = lastBottomDiff <= 2.0
                print(String(format: "[uicheck] lastCard leftY=%.1f..%.1f rightY=%.1f..%.1f leftBottomY=%.1f rightBottomY=%.1f topDiff=%.1f bottomDiff=%.1f aligned=%@",
                             dev.minY, dev.maxY, log.minY, log.maxY, dev.maxY, log.maxY,
                             lastTopDiff, lastBottomDiff, lastAligned ? "yes" : "no"))
                if !lastAligned { reasons.append("last-card-bottom-not-aligned") }
            } else {
                reasons.append("device-card-probe-missing")
            }
        } else {
            print("[uicheck] columns=narrow-stacked")
        }

        for reason in reasons {
            print("[uicheck] fail=\(reason)")
        }
        if !reasons.isEmpty { ok = false }

        // `--scrollbottom`：把顶层滚动视图滚到内容末尾，验证滚动可达且底部两栏仍齐平
        if CommandLine.arguments.contains("--scrollbottom"), let sv = topLevel.first, let doc = sv.documentView {
            let maxOffset = max(0, doc.frame.height - sv.contentSize.height)
            sv.contentView.scroll(to: NSPoint(x: 0, y: maxOffset))
            sv.reflectScrolledClipView(sv.contentView)
            root.layoutSubtreeIfNeeded()
            root.displayIfNeeded()
            let offset = sv.contentView.bounds.origin.y
            print(String(format: "[uicheck] scrollBottom offset=%.1f maxOffset=%.1f reached=%@",
                         offset, maxOffset, abs(offset - maxOffset) <= 1 ? "yes" : "no"))
            if let dev = LayoutProbe.shared.frame("deviceCard"), let log = LayoutProbe.shared.frame("logCard") {
                print(String(format: "[uicheck] scrollBottomCard bottomDiff=%.1f aligned=%@",
                             abs(dev.maxY - log.maxY), abs(dev.maxY - log.maxY) <= 2 ? "yes" : "no"))
            }
        }

        // 输出窗口内容快照，便于视觉复核
        if let shotPath = shotPath {
            if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
                root.cacheDisplay(in: root.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    do {
                        try data.write(to: URL(fileURLWithPath: shotPath))
                        print("[uicheck] snapshot=\(shotPath)")
                    } catch {
                        print("[uicheck] snapshot failed: \(error.localizedDescription)")
                    }
                }
            }
        }

        print("[uicheck] result=\(ok ? "OK" : "FAIL")")
        exit(ok ? 0 : 3)
    }

    private static func countSubviews(_ view: NSView?) -> Int {
        guard let view = view else { return 0 }
        return view.subviews.reduce(1) { $0 + countSubviews($1) }
    }

    private static func collectScrollViews(_ view: NSView) -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let sv = view as? NSScrollView { result.append(sv) }
        for sub in view.subviews { result.append(contentsOf: collectScrollViews(sub)) }
        return result
    }

    /// 端到端流程自检：加载固件 → 探测硬件 → 输出 firmware / device / canFlash
    static func runFlowCheck(path: String) {
        let vm = FlasherViewModel()

        func pump(_ seconds: TimeInterval) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
        }

        vm.loadFirmware(url: URL(fileURLWithPath: path))
        var waited = 0.0
        while vm.firmwareLoading && waited < 30 {
            pump(0.1); waited += 0.1
        }
        if let fw = vm.firmware {
            print("[flowcheck] firmware=\(fw.fileName) fmt=\(fw.format) start=0x\(String(format: "%08X", fw.startAddress)) end=0x\(String(format: "%08X", fw.endAddress)) bytes=\(fw.dataLength) records=\(fw.recordCount)")
        } else {
            print("[flowcheck] firmware=nil error=\(vm.firmwareError ?? "none")")
        }

        vm.detectDevice()
        waited = 0.0
        while (vm.isDetecting || vm.device == nil) && waited < 45 {
            pump(0.1); waited += 0.1
        }
        if let d = vm.device {
            print("[flowcheck] device serial=\(d.serial) fw=\(d.firmwareVersion) mcu=\(d.deviceName) flash=\(d.flashSize) healthy=\(d.isHealthy)")
        } else {
            print("[flowcheck] device=nil error=\(vm.deviceError ?? "none")")
        }

        print("[flowcheck] healthy=\(vm.device?.isHealthy ?? false) canFlash=\(vm.canFlash)")
        exit(vm.canFlash ? 0 : 2)
    }
}
