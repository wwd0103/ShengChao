import Foundation
import Darwin

// MARK: - 信号处理器专用全局缓冲（文件级，信号处理器与 CrashGuard 共用）
// 只在普通线程上下文里分配/更新；信号处理器内只做 async-signal-safe 的 open/write/close/raise

private var gSigPath: UnsafeMutablePointer<CChar>?
private var gSigBuf: UnsafeMutablePointer<CChar>?
private var gSigLen = 0

/// 信号处理器（@convention(c)）：写出预置的上下文缓冲，然后把控制权交还系统，
/// 保证进程仍然按原信号崩溃（系统会照常生成 .ips 报告）
private func crashSignalHandler(_ sig: Int32) {
    if let path = gSigPath, let buf = gSigBuf, gSigLen > 0 {
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        if fd >= 0 {
            _ = write(fd, buf, gSigLen)
            close(fd)
        }
    }
    signal(sig, SIG_DFL)
    raise(sig)
}

/// 崩溃诊断（「平时不写日志，崩溃时落最小现场」）：
///
/// - 启动时写一个极小的 `session.marker`（版本/启动时间/当前阶段），正常退出即删除；
/// - 下次启动若发现 marker 还在 → 上次是**异常结束**（崩溃 / 被系统杀 / 强制退出）→ 落记录；
/// - `NSSetUncaughtExceptionHandler` 捕获 ObjC 异常（例如 NSRangeException —— 2026-09 线上扫描闪退那种）；
/// - 监听 `SIGABRT/SIGSEGV/SIGBUS/SIGILL/SIGFPE`。
///
/// 报告位置：`~/Library/Logs/声潮/crash.txt`（超过 64KB 轮转为 crash.old.txt）
enum CrashGuard {
    // MARK: 路径

    private static let dirPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/声潮")
    static var markerPath: String { dirPath + "/session.marker" }
    static var reportPath: String { dirPath + "/crash.txt" }
    private static var rotatedPath: String { dirPath + "/crash.old.txt" }

    // MARK: 状态（加锁；只被普通线程访问）

    private static let lock = NSLock()
    private static var phase = "启动"
    private static var detail = ""
    private static var startedAt = Date()
    private static var lastMarkerWrite = Date.distantPast
    private static var pendingWrite: DispatchWorkItem?
    private static var installed = false

    // MARK: 生命周期

    static func startSession() {
        ensureDir()
        detectPreviousAbnormalExit()
        lock.lock()
        startedAt = Date()
        phase = "启动"
        detail = ""
        lock.unlock()
        writeMarker(force: true)
        installHandlers()
    }

    /// 正常退出：删掉 marker，下次启动不会误报
    static func markCleanExit() {
        try? FileManager.default.removeItem(atPath: markerPath)
    }

    // MARK: 上下文

    static func setPhase(_ p: String) {
        lock.lock(); phase = p; lock.unlock()
        // 阶段切换很少但极重要（启动→扫描中→空闲），必须立即落盘，
        // 否则会被 2s 节流吞掉，导致 marker 永远停在上一阶段（实测：扫描完成后仍显示"扫描中"）
        writeMarker(force: true)
        refreshSignalBuffer()
    }

    /// 建议写成「文件名 1234/5000」，能定位到具体文件
    static func setDetail(_ d: String) {
        lock.lock(); detail = d; lock.unlock()
        writeMarker(force: false)
        refreshSignalBuffer()
    }

    // MARK: 实现

    private static func ensureDir() {
        try? FileManager.default.createDirectory(atPath: dirPath, withIntermediateDirectories: true)
    }

    private static func appVersion() -> String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
    }

    /// 常驻内存（MB），只在写报告时调用
    private static func residentMB() -> Int {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr -> kern_return_t in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int(info.resident_size / 1_048_576)
    }

    private static func osVersionText() -> String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }

    private static func contextText() -> String {
        lock.lock()
        let p = phase
        let d = detail
        let st = startedAt
        lock.unlock()
        let df = ISO8601DateFormatter()
        let detailText = d.isEmpty ? "-" : d
        return """
        version: \(appVersion())
        started: \(df.string(from: st))
        phase: \(p)
        detail: \(detailText)
        memory: \(residentMB()) MB
        os: \(osVersionText())
        """
    }

    /// marker：正常运行时的唯一写盘（2s 节流；待机时不写）
    private static func writeMarker(force: Bool) {
        let now = Date()
        if !force {
            let elapsed = now.timeIntervalSince(lastMarkerWrite)
            if elapsed < 2.0 {
                // 节流窗口内：安排一次尾部补写，保证「最后一次」进度不会被吞掉
                lock.lock()
                pendingWrite?.cancel()
                let item = DispatchWorkItem { writeMarker(force: true) }
                pendingWrite = item
                lock.unlock()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + (2.0 - elapsed), execute: item)
                return
            }
        }
        lock.lock()
        pendingWrite?.cancel()
        pendingWrite = nil
        lastMarkerWrite = now
        lock.unlock()
        try? contextText().write(toFile: markerPath, atomically: true, encoding: .utf8)
    }

    private static func refreshSignalBuffer() {
        guard installed else { return }
        let body = "\n=== 信号崩溃 \(ISO8601DateFormatter().string(from: Date())) ===\n" + contextText() + "\n"
        let bytes = Array(body.utf8CString)   // 含结尾 \0
        let ptr = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
        bytes.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress { ptr.update(from: base, count: bytes.count) }
        }
        gSigBuf?.deallocate()
        gSigBuf = ptr
        gSigLen = bytes.count - 1
    }

    private static func installHandlers() {
        guard !installed else { return }

        // ObjC 异常（例如 NSRangeException）——普通线程上下文，可以正常用 Swift
        NSSetUncaughtExceptionHandler { exception in
            CrashGuard.appendReport(
                """
                === 未捕获异常 \(ISO8601DateFormatter().string(from: Date())) ===
                name: \(exception.name.rawValue)
                reason: \(exception.reason ?? "-")
                \(CrashGuard.contextText())
                stack:
                \(exception.callStackSymbols.joined(separator: "\n"))
                """
            )
        }

        gSigPath?.deallocate()
        gSigPath = strdup(reportPath)
        installed = true
        refreshSignalBuffer()

        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE] {
            signal(sig, crashSignalHandler)
        }
    }

    /// 追加报告；超过 64KB 先轮转
    fileprivate static func appendReport(_ text: String) {
        ensureDir()
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: reportPath),
           let size = attrs[.size] as? Int, size > 64 * 1024 {
            try? fm.removeItem(atPath: rotatedPath)
            try? fm.moveItem(atPath: reportPath, toPath: rotatedPath)
        }
        if let handle = FileHandle(forWritingAtPath: reportPath) {
            handle.seekToEndOfFile()
            handle.write(Data((text + "\n").utf8))
            try? handle.close()
        } else {
            try? (text + "\n").write(toFile: reportPath, atomically: true, encoding: .utf8)
        }
    }

    private static func detectPreviousAbnormalExit() {
        guard let marker = try? String(contentsOfFile: markerPath, encoding: .utf8),
              !marker.isEmpty else { return }
        appendReport(
            """
            === 上次会话异常结束 \(ISO8601DateFormatter().string(from: Date())) ===
            说明：可能是崩溃 / 被系统杀掉（内存压力 jetsam）/ 强制退出。
            如系统生成了 .ips，可在 ~/Library/Logs/DiagnosticReports 查找。
            上次会话现场：
            \(marker)
            """
        )
        try? FileManager.default.removeItem(atPath: markerPath)
    }
}
