import Foundation
import AppKit
import CryptoKit

/// 扫描元数据缓存：
/// 以「文件路径 + 修改时间 + 大小」为键，命中时直接复用上次的解析结果，
/// 二次扫描完全不再打开 AVAsset（实测 0.7ms/曲 → 0.01ms/曲）。
///
/// 存放位置（可随时删除，删了只是退化为全量扫描）：
///   ~/Library/Caches/声潮/scan-cache.json
///   ~/Library/Caches/声潮/artwork/<sha256>.dat   （内嵌封面二进制，按内容去重）
final class ScanCache {
    static let shared = ScanCache()

    // MARK: 数据模型

    struct LyricDTO: Codable {
        var t: Double
        var s: String
    }

    struct Entry: Codable {
        var size: Int64
        var mtime: Double
        var title: String
        var artist: String
        var album: String
        var duration: Double
        var bitrate: Int
        var sampleRate: Double
        var bitDepth: Int
        var trackNumber: Int?
        var discNumber: Int?
        var artworkHash: String?
        var lyrics: [LyricDTO]?
    }

    private struct Store: Codable {
        var version: Int
        var entries: [String: Entry]
    }

    // MARK: 状态

    // 3：WAV/AIFF 开始读内嵌标签（碟号/专辑名），旧缓存里的「CD 01」之类必须失效
    private let schemaVersion = 3
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]      // 全量（上次扫描写下的）
    private var fresh: [String: Entry] = [:]        // 本次扫描命中/新写入的
    private var artworkHashes: Set<String> = []     // 本次扫描引用到的封面

    private let fm = FileManager.default
    private let dir: URL
    private let artworkDir: URL

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches")
        dir = base.appendingPathComponent("声潮", isDirectory: true)
        artworkDir = dir.appendingPathComponent("artwork", isDirectory: true)
        try? fm.createDirectory(at: artworkDir, withIntermediateDirectories: true)
    }

    private var storeURL: URL { dir.appendingPathComponent("scan-cache.json") }

    // MARK: 扫描生命周期

    /// 每次扫描开始时调用（载入上次缓存）
    func beginScan() {
        lock.lock()
        fresh.removeAll()
        artworkHashes.removeAll()
        lock.unlock()

        guard let data = try? Data(contentsOf: storeURL),
              let store = try? JSONDecoder().decode(Store.self, from: data),
              store.version == schemaVersion else {
            lock.lock(); entries.removeAll(); lock.unlock()
            return
        }
        lock.lock(); entries = store.entries; lock.unlock()
    }

    /// 每次扫描结束后调用：写回本次用到的条目，并清理无人引用的封面文件
    func finishScan() {
        lock.lock()
        let snapshot = fresh
        let used = artworkHashes
        lock.unlock()

        let store = Store(version: schemaVersion, entries: snapshot)
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: storeURL, options: .atomic)
        }

        // 清理没被任何条目引用的封面文件（例如专辑封面换过、或文件被删）
        if let files = try? fm.contentsOfDirectory(at: artworkDir, includingPropertiesForKeys: nil) {
            for f in files where !used.contains(f.lastPathComponent) {
                try? fm.removeItem(at: f)
            }
        }
    }

    // MARK: 查询 / 记录（扫描期间被并发调用）

    /// 命中返回上次解析结果；mtime/大小不一致则失效
    func hit(path: String, size: Int64, mtime: Double) -> Entry? {
        lock.lock()
        let e = entries[path]
        lock.unlock()
        guard let e, e.size == size, abs(e.mtime - mtime) < 0.5 else { return nil }

        lock.lock(); fresh[path] = e; lock.unlock()
        if let h = e.artworkHash {
            lock.lock(); artworkHashes.insert(h); lock.unlock()
        }
        return e
    }

    /// 未命中解析完后登记
    func record(path: String, size: Int64, mtime: Double, track: AudioTrack,
                artworkData: Data?, lyrics: [LyricsLine]?) {
        var entry = Entry(size: size, mtime: mtime,
                          title: track.title, artist: track.artist, album: track.album,
                          duration: track.duration, bitrate: track.bitrate,
                          sampleRate: track.sampleRate, bitDepth: track.bitDepth,
                          trackNumber: track.trackNumber,
                          discNumber: track.discNumber,
                          artworkHash: artworkData.flatMap { storeArtwork($0) },
                          lyrics: lyrics?.map { LyricDTO(t: $0.time, s: $0.text) })
        if entry.lyrics?.isEmpty == true { entry.lyrics = nil }

        lock.lock(); fresh[path] = entry; lock.unlock()
        if let h = entry.artworkHash {
            lock.lock(); artworkHashes.insert(h); lock.unlock()
        }
    }

    /// 读取缓存的封面二进制（惰性 NSImage，成本极低）
    func artworkImage(hash: String) -> NSImage? {
        let url = artworkDir.appendingPathComponent(hash)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return ArtworkCache.shared.image(from: data)
    }

    // MARK: 缓存管理（设置界面用）

    /// 缓存目录占用（字节）
    func diskUsage() -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        if let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let url as URL in en {
                total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        return total
    }

    /// 清空缓存（下次扫描回退为全量）
    func clearAll() {
        lock.lock()
        entries.removeAll()
        fresh.removeAll()
        artworkHashes.removeAll()
        lock.unlock()
        try? fm.removeItem(at: storeURL)
        try? fm.removeItem(at: artworkDir)
        try? fm.createDirectory(at: artworkDir, withIntermediateDirectories: true)
    }

    // MARK: 内部

    private func storeArtwork(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let url = artworkDir.appendingPathComponent(name)
        if !fm.fileExists(atPath: url.path) {
            try? data.write(to: url, options: .atomic)
        }
        return name
    }
}
