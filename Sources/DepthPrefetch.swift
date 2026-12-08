import Foundation
import AppKit

/// 3D 封面深度图预生成：
/// 扫描完成后，在后台串行给「还没有深度缓存」的专辑预跑 ONNX 推理并落盘，
/// 这样用户点开 3D 封面时直接命中缓存，不用现场等推理。
///
/// 纪律：
/// - 只在「3D 封面已开启」时运行；节能模式开启时立即停止
/// - 串行 + 每张 0.4s 节流，避免和播放/UI 抢 CPU/GPU
/// - 已经在跑就不重复启动；单张失败只跳过
enum DepthPrefetch {
    /// 主线程隔离的运行标志（避免在 async 上下文里用 NSLock）
    @MainActor private static var running = false

    /// 扫描结果应用后调用（主线程）
    @MainActor
    static func start(albums: [AlbumGroup]) {
        guard UserDefaults.standard.bool(forKey: "cover3DEnabled") else { return }
        // 设置里的开关（默认开）
        if let v = UserDefaults.standard.object(forKey: "depthPrefetchEnabled") as? Bool, v == false { return }
        guard !UserDefaults.standard.bool(forKey: "energySaving") else { return }
        guard !running else { return }

        let folders = albums.compactMap { $0.folderURL }
        guard !folders.isEmpty else { return }

        running = true
        Task.detached(priority: .utility) {
            defer {
                Task { @MainActor in DepthPrefetch.running = false }
            }
            for folder in folders {
                if Task.isCancelled { break }
                // 节能模式 / 用户中途关掉 3D → 立刻停
                if UserDefaults.standard.bool(forKey: "energySaving") { break }
                if !UserDefaults.standard.bool(forKey: "cover3DEnabled") { break }
                // 已有缓存 → 跳过
                if DepthEngine.shared.loadCachedDepth(forAlbumFolder: folder) != nil { continue }
                guard let art = AudioLibrary.findFolderArtwork(in: folder),
                      let cg = art.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                if let depth = DepthEngine.shared.depthImage(from: cg) {
                    DepthEngine.shared.saveDepthCache(depth, forAlbumFolder: folder)
                }
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
        }
    }
}
