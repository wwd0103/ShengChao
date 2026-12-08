import AppKit
import CryptoKit

/// 内嵌封面去重缓存：
/// 同一张专辑的多首歌通常内嵌同一份封面二进制，以前每首歌都各自 `NSImage(data:)`
/// 造一份（内存 ×N，日后 N 次解码 N 次）。
/// 这里按内容哈希共享同一个 NSImage —— 内存只留一份，解码也只发生一次。
///
/// 注意：`NSImage(data:)` 是惰性解码，这里**不**强制降采样，
/// 避免把解码成本提前塞进扫描（实测扫描期解码会显著拖慢）。
final class ArtworkCache {
    static let shared = ArtworkCache()

    private let lock = NSLock()
    private var images: [String: NSImage] = [:]
    private var order: [String] = []
    /// 上限：防止极端曲库把内存吃满（1 张 512px≈1MB，1500 张≈1.5GB 上限）
    private let limit = 1500

    func image(from data: Data) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let key = Self.key(for: data)

        lock.lock()
        if let hit = images[key] { lock.unlock(); return hit }
        lock.unlock()

        guard let image = NSImage(data: data) else { return nil }

        lock.lock()
        if images[key] == nil {
            if order.count >= limit, !order.isEmpty {
                images.removeValue(forKey: order.removeFirst())
            }
            images[key] = image
            order.append(key)
        }
        let result = images[key] ?? image
        lock.unlock()
        return result
    }

    private static func key(for data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return "\(data.count):" + digest.map { String(format: "%02x", $0) }.joined()
    }
}
