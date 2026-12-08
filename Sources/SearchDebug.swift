import Foundation

/// 临时诊断：歌曲页滚动偏移（确认吸顶逻辑是否被触发）
enum SearchDebug {
    private static let url = URL(fileURLWithPath: "/tmp/shengchao_search.log")
    private static let queue = DispatchQueue(label: "shengchao.searchdebug")
    private static var last = Date.distantPast

    static func log(_ message: String) {
        let now = Date()
        guard now.timeIntervalSince(last) > 0.2 else { return }
        last = now
        queue.async {
            let line = "\(Date().formatted(date: .omitted, time: .standard))  \(message)\n"
            guard let data = line.data(using: .utf8) else { return }
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
            else { try? data.write(to: url) }
        }
    }
}
