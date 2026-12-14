import Foundation
import AppKit

/// 设备状态读取 / 刷新的命令行自检。
///
/// 覆盖：
/// 1. 启动自动读取只触发一次；
/// 2. 自动读取与手动刷新撞车时，第二路被串行化闸门拒绝（日志可见），不会并发拉起两个 CLI；
/// 3. 读取日志包含「开始 / 结果 / 耗时」；
/// 4. 失败路径给出具体原因（配合 `--simfail=nostlink|notarget|oldfw|timeout`）。
enum DeviceReadCheck {

    private static func pump(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private static func waitUntil(_ condition: () -> Bool, timeout: Double) -> Bool {
        var waited = 0.0
        while !condition() && waited < timeout {
            pump(0.1)
            waited += 0.1
        }
        return condition()
    }

    static func runAndExit() -> Never {
        let simulated = AppEnvironment.simulatedDetectFailure
        let expectConnected = (simulated == nil)
        let vm = FlasherViewModel()

        var failures: [String] = []

        // 1) 模拟启动：排程自动读取，等待其完成（验证启动即读取，且只读一次）
        vm.startInitialReadIfNeeded()
        pump(0.05)
        let stateBefore = vm.deviceStateText
        print("[refreshcheck] initial stateBeforeRead=\(stateBefore)")
        _ = waitUntil({ vm.isDetecting }, timeout: 5)
        let readStarted = vm.isDetecting
        let finished = waitUntil({ vm.hasReadDevice && !vm.isDetecting }, timeout: 60)
        if !finished { failures.append("read-not-finished") }
        if !readStarted { failures.append("no-auto-read") }

        let firstState = vm.deviceStateText
        let firstError = vm.deviceError ?? ""
        let firstSummary = vm.deviceSummaryText
        print(String(format: "[refreshcheck] firstRead state=%@ duration=%.2fs summary=%@",
                     firstState, vm.lastReadDuration, vm.deviceSummaryText))
        print("[refreshcheck] firstRead error=\(vm.deviceError ?? "none")")
        for entry in vm.logs { print("[refreshcheck] dumplog \(entry.text)") }

        // 2) 并发撞车测试：连打两次手动刷新，第二次必须被串行化闸门拒绝
        pump(0.6)
        let logCountBefore = vm.logs.count
        vm.detectDevice(trigger: "并发测试-A")
        vm.detectDevice(trigger: "并发测试-B")
        let rejected = vm.logs.suffix(from: min(logCountBefore, vm.logs.count)).filter { $0.text.contains("忽略本次重复触发") }.count
        _ = waitUntil({ vm.isDetecting }, timeout: 5)
        _ = waitUntil({ !vm.isDetecting }, timeout: 60)
        let afterConcurrentState = vm.deviceStateText
        print("[refreshcheck] serialization rejectedTriggers=\(rejected) stateAfter=\(afterConcurrentState)")
        if rejected < 1 { failures.append("no-serialization-guard") }
        if expectConnected && afterConcurrentState != "connected" { failures.append("concurrent-run-not-connected") }

        let hasStart = vm.logs.contains { $0.text.hasPrefix("开始读取设备状态") }
        let hasResult = vm.logs.contains { $0.text.contains("设备状态读取成功（耗时") || $0.text.contains("设备状态读取失败（耗时") }
        let retried = vm.logs.contains { $0.text.contains("自动重试一次设备读取") }
        print("[refreshcheck] logs start=\(hasStart) result=\(hasResult) autoRetried=\(retried) total=\(vm.logs.count)")
        if !hasStart { failures.append("missing-start-log") }
        if !hasResult { failures.append("missing-result-log") }

        if expectConnected {
            if firstState != "connected" { failures.append("state-not-connected") }
            if !firstSummary.contains("sn=") || firstSummary.contains("sn=—") {
                failures.append("missing-device-fields")
            }
        } else {
            if firstState != "disconnected" { failures.append("state-not-disconnected") }
            if firstError.isEmpty { failures.append("missing-failure-reason") }
        }

        // 3) 手动刷新一次，确认可重复读取且耗时被记录
        pump(0.6)
        let beforeDuration = vm.lastReadDuration
        vm.detectDevice(trigger: "手动刷新")
        _ = waitUntil({ vm.isDetecting }, timeout: 5)
        _ = waitUntil({ !vm.isDetecting && vm.hasReadDevice }, timeout: 60)
        print(String(format: "[refreshcheck] manualRefresh state=%@ duration=%.2fs before=%.2fs",
                     vm.deviceStateText, vm.lastReadDuration, beforeDuration))
        if vm.lastReadDuration <= 0 { failures.append("missing-duration") }
        if expectConnected && vm.deviceStateText != "connected" { failures.append("manual-refresh-not-connected") }

        // 4) 最近 8 条日志回显，便于人工核对文案
        for entry in vm.logs.suffix(8) {
            print("[refreshcheck] log \(entry.timeText) [\(entry.stage.rawValue)] \(entry.text)")
        }

        if failures.isEmpty {
            print("[refreshcheck] result=OK simfail=\(simulated ?? "none")")
            exit(0)
        } else {
            print("[refreshcheck] result=FAIL reasons=\(failures.joined(separator: ","))")
            exit(2)
        }
    }
}
