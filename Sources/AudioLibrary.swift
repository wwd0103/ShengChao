import Foundation
import AVFoundation
import CoreMedia
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import AudioToolbox

// MARK: - 数据模型

/// 曲目拖拽载荷：与专辑合并拖拽的纯文本区分开
enum TrackDragPayload {
    static let prefix = "sctrack:"
    static func make(_ id: UUID) -> String { prefix + id.uuidString }
    static func id(from payload: String) -> UUID? {
        guard payload.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(payload.dropFirst(prefix.count)))
    }
}

struct AudioTrack: Identifiable {
    let id: UUID
    let url: URL
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let artwork: NSImage?
    let bitrate: Int
    let sampleRate: Double
    let bitDepth: Int
    let startOffset: Double
    let lyrics: [LyricsLine]?
    let dynamicCoverURL: URL?
    let trackNumber: Int?
    /// 多碟专辑的碟号（CD 01 / Disc 2）；单碟为 nil
    let discNumber: Int?

    init(id: UUID = UUID(), url: URL, title: String, artist: String, album: String,
         duration: Double, artwork: NSImage?, bitrate: Int, sampleRate: Double = 0,
         bitDepth: Int = 0, startOffset: Double = 0, lyrics: [LyricsLine]? = nil,
         dynamicCoverURL: URL? = nil, trackNumber: Int? = nil, discNumber: Int? = nil) {
        self.id = id
        self.url = url
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artwork = artwork
        self.bitrate = bitrate
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.startOffset = startOffset
        self.lyrics = lyrics
        self.dynamicCoverURL = dynamicCoverURL
        self.trackNumber = trackNumber
        self.discNumber = discNumber
    }

    /// 采样率显示文本，如 "44.1 kHz"、"96 kHz"
    var sampleRateText: String? {
        guard sampleRate > 0 else { return nil }
        let kHz = sampleRate / 1000.0
        if abs(kHz.rounded() - kHz) < 0.001 {
            return "\(Int(kHz.rounded())) kHz"
        }
        return String(format: "%.1f kHz", kHz)
    }

    /// 位深显示文本，如 "16 bit"、"24 bit"
    var bitDepthText: String? {
        guard bitDepth > 0 else { return nil }
        return "\(bitDepth) bit"
    }
}

struct AlbumGroup: Identifiable {
    let id: UUID
    let name: String
    let artist: String
    let artwork: NSImage?
    let tracks: [AudioTrack]
    let folderURL: URL?
    let dynamicCoverURL: URL?

    init(id: UUID = UUID(), name: String, artist: String, artwork: NSImage?,
         tracks: [AudioTrack], folderURL: URL? = nil, dynamicCoverURL: URL? = nil) {
        self.id = id
        self.name = name
        self.artist = artist
        self.artwork = artwork
        self.tracks = tracks
        self.folderURL = folderURL
        self.dynamicCoverURL = dynamicCoverURL
    }
}

// MARK: - 播放列表

struct Playlist: Identifiable, Codable {
    var id: UUID = UUID()
    var name: String
    var trackKeys: [String]
}

// MARK: - 音频库（扫描 + 播放）

/// UserDefaults 键：扫描歌曲并发数手动覆盖（0 = 自动；1~12 手动档）
let scanConcurrencyPrefKey = "scanConcurrency"

/// 循环模式
enum RepeatMode: Int {
    case off = 0      // 不循环：播到队列末尾停止
    case all = 1      // 列表循环
    case one = 2      // 单曲循环
}

@MainActor
final class AudioLibrary: ObservableObject {
    static let shared = AudioLibrary()
    @Published var albums: [AlbumGroup] = []
    /// 专辑夹（用户拖动合并出来的分组）
    @Published var albumFolders: [AlbumFolder] = []
    @Published var tracks: [AudioTrack] = []
    @Published var currentTrack: AudioTrack?

    /// 当前专辑的配色（从封面提取，切歌时 1.2s 过渡）
    @Published var albumPalette: AlbumPalette = .neutral
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var isScanning = false
    @Published var statusMessage = ""
    @Published var warnings: [String] = []
    @Published var selectedAlbum: AlbumGroup?
    /// 当前打开的专辑夹（主界面进入夹内视图）
    @Published var selectedFolder: AlbumFolder?
    /// 播放列表浮层是否打开
    @Published var queuePanelOpen = false
    /// 是否正在拖动播放列表里的曲目（主界面据此停掉自己的边缘自动滚动）
    @Published var isQueueDragActive = false
    /// 正在拖动的队列曲目（拖到面板外松手 = 从队列移除）
    @Published var queueDragTrackID: UUID?
    /// 主网格的滚动位置（进入专辑/专辑夹前记下，回来后恢复）
    var mainGridScrollY: CGFloat = 0
    /// 封面流当前居中的那一张（进出专辑后恢复位置）
    var coverFlowPosition: Double = 0
    /// 歌曲页搜索：文本与「是否吸附到顶栏」状态（吸顶栏在根视图渲染，才能对齐窗口中心）
    @Published var songSearchText = ""
    @Published var songSearchPinned = false
    /// 被点击的专辑夹卡片在屏幕上的位置（展开动画的起点）
    var folderSourceFrame: CGRect = .zero
    /// 专辑夹展开/收拢时在根视图上绘制的「飞行封面」
    @Published var albumFlight: AlbumFlight?
    @Published var liveBitrate: Int?
    @Published var lyricsDownloading = false
    @Published var lyricsDownloadAlbumID: UUID?
    /// 当前专辑添加歌词的进度（0…1），用于封面底部的进度条
    @Published var lyricsProgress: Double = 0
    @Published var volume: Double = 0.6 {
        didSet { applyGain() }
    }
    /// 交叉淡入淡出开关与时长（秒）
    @Published var crossfadeEnabled = true {
        didSet { UserDefaults.standard.set(crossfadeEnabled, forKey: "crossfadeEnabled") }
    }
    var crossfadeSeconds: Double = 1.6
    /// 当前淡入淡出的增益系数（0…1），实际音量 = volume × fadeGain
    private var fadeGain: Float = 1
    private var fadeTask: Task<Void, Never>?
    private var fadingOut = false
    private var preloadedURL: URL?
    @Published var playQueue: [AudioTrack] = []
    @Published var activeSidebar = "歌曲"  // 当前侧边栏上下文（决定上下切歌的队列来源）
    @Published var recentTracks: [AudioTrack] = []
    @Published var favoriteKeys: Set<String> = []
    @Published var playlists: [Playlist] = []
    @Published var selectedPlaylist: Playlist?

    /// 循环模式（关/列表循环/单曲循环）——持久化
    @Published var repeatMode: RepeatMode = .off {
        didSet { UserDefaults.standard.set(repeatMode.rawValue, forKey: "repeatMode") }
    }
    /// 随机播放——持久化
    @Published var isShuffled = false {
        didSet {
            UserDefaults.standard.set(isShuffled, forKey: "shuffleEnabled")
            rebuildShuffleOrder(current: currentTrack)
        }
    }
    /// 随机播放的曲序（存 playQueue 下标；队列变化时重建）
    private var shuffleOrder: [Int] = []

    /// 歌词时间轴微调（秒）：正数 = 歌词提前显示。持久化。
    @Published var lyricOffset: Double = 0 {
        didSet { UserDefaults.standard.set(lyricOffset, forKey: "lyricOffset") }
    }

    init() {
        if let saved = UserDefaults.standard.array(forKey: "favoriteTracks") as? [String] {
            favoriteKeys = Set(saved)
        }
        if let data = UserDefaults.standard.data(forKey: "playlists"),
           let decoded = try? JSONDecoder().decode([Playlist].self, from: data) {
            playlists = decoded
        }
        repeatMode = RepeatMode(rawValue: UserDefaults.standard.integer(forKey: "repeatMode")) ?? .off
        isShuffled = UserDefaults.standard.bool(forKey: "shuffleEnabled")
        if let v = UserDefaults.standard.object(forKey: "crossfadeEnabled") as? Bool {
            crossfadeEnabled = v
        }
        lyricOffset = UserDefaults.standard.double(forKey: "lyricOffset")
        setupEngine()
        loadAlbumFolders()
        // 注意：这里不能调用任何会再访问 AudioLibrary.shared 的方法
        // （单例初始化期间递归访问 shared 会触发 dispatch_once 递归锁 → SIGTRAP）
        // NowPlayingController 的命令注册放在 AppDelegate.applicationDidFinishLaunching 里
    }

    deinit {
        if let configChangeObserver {
            NotificationCenter.default.removeObserver(configChangeObserver)
        }
    }

    // MARK: - 播放引擎（AVAudioEngine 直连播放节点 → 主混音器）

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    /// 引擎配置变化（音频设备切换）通知观察者
    private var configChangeObserver: NSObjectProtocol?
    /// 配置变化处理节流时间戳（同一变化可能连发多个通知）
    private var lastConfigChangeHandled: TimeInterval = 0

    private func applyGain() {
        playerNode.volume = Float(volume) * fadeGain
    }

    /// 从当前增益渐变到目标值（总时长 duration 秒，20 步）
    private func rampGain(to target: Float, over duration: Double) {
        fadeTask?.cancel()
        let from = fadeGain
        guard duration > 0.01 else {
            fadeGain = target
            applyGain()
            return
        }
        let steps = max(2, Int(duration / 0.05))
        fadeTask = Task { @MainActor in
            for i in 1...steps {
                if Task.isCancelled { return }
                let t = Float(i) / Float(steps)
                self.fadeGain = from + (target - from) * t
                self.applyGain()
                try? await Task.sleep(nanoseconds: UInt64(duration / Double(steps) * 1_000_000_000))
            }
            self.fadeGain = target
            self.applyGain()
        }
    }

    /// 下一首（只读预览，不改变播放状态）
    private func peekNextTrack() -> AudioTrack? {
        guard !playQueue.isEmpty, let current = currentTrack else { return nil }
        if isShuffled {
            guard let idx = playQueue.firstIndex(where: { $0.id == current.id }),
                  let pos = shufflePosition(for: idx) else { return nil }
            if pos + 1 < shuffleOrder.count { return playQueue[shuffleOrder[pos + 1]] }
            if repeatMode != .off, let first = shuffleOrder.first { return playQueue[first] }
            return nil
        }
        guard let idx = playQueue.firstIndex(where: { $0.id == current.id }) else { return nil }
        if idx + 1 < playQueue.count { return playQueue[idx + 1] }
        if repeatMode == .all, let first = playQueue.first { return first }
        return nil
    }

    /// 快结束时的处理：预加载下一首 + 淡出当前曲目
    private func handleTailPlayback() {
        guard crossfadeEnabled, let track = currentTrack, track.duration > 0 else { return }
        let remaining = track.duration - currentTime
        guard remaining > 0 else { return }

        // 预加载：提前打开下一首的文件句柄（复用缓存，切歌瞬间不再付出打开成本）
        if remaining <= 8, let next = peekNextTrack(), next.url != track.url {
            if preloadedURL != next.url {
                preloadedURL = next.url
                _ = try? audioFile(for: next.url)
            }
        }

        // 淡出：最后 crossfadeSeconds 秒音量线性降到 0
        if remaining <= crossfadeSeconds, !fadingOut, repeatMode != .one {
            fadingOut = true
            rampGain(to: 0, over: remaining)
        }
    }

    private func setupEngine() {
        // 监听音频输出设备切换（扬声器 ↔ 音箱）：输出格式变化后已调度 buffer 失配，
        // 需从当前进度按新格式重新调度。
        // object 绑定本引擎：AVAudioEngineConfigurationChange 的 object 是 engine，
        // 避免收到系统里其他 app 引擎的配置变化通知（误触发导致播放中断/爆音）。
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.handleEngineConfigChange()
            }
        }

        engine.attach(playerNode)
        _ = engine.mainMixerNode
        // 第一阶段：无输入源的图先启动，让输出格式按当前设备协商完成
        engine.prepare()
        try? engine.start()
        let outFormat = engine.outputNode.outputFormat(forBus: 0)
        // 停止后按设备格式显式连接（format: nil 会锁定旧格式，设备切换后失配）
        engine.stop()
        engine.connect(playerNode, to: engine.mainMixerNode, format: outFormat)
        engine.prepare()
        try? engine.start()
        engineReady = true
        // 若启动瞬间用户已点播放，引擎就绪后自动补播
        if let pending = pendingTrack {
            pendingTrack = nil
            play(pending)
        }
    }

    /// 音频输出设备切换（扬声器 ↔ 音箱）后：playerNode 连接格式仍锁定旧设备采样率，
    /// 需重建连接（按新设备格式显式 connect），再从当前进度重新调度恢复播放。
    @MainActor
    private func handleEngineConfigChange() {
        guard engineReady else { return }
        // 节流：一次设备切换可能连发多个通知，0.5s 内只处理一次
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastConfigChangeHandled < 0.5 { return }
        lastConfigChangeHandled = now

        // 关键：先使旧的播完回调失效——engine/playerNode 停止会触发已调度
        // buffer 的 completion（误判"播完"→ 自动切到下一首），必须抢先更新令牌；
        // 且可能有旧回调先于本函数排队执行，令牌之外用切换标志兜底
        scheduleToken = UUID()
        isDeviceSwitching = true
        defer { isDeviceSwitching = false }

        let track = currentTrack
        let wasPlaying = playerNode.isPlaying
        let resumeTime = currentTime
        let savedVolume = playerNode.volume

        // 停引擎 → 重建播放节点连接（输出格式按新设备重新协商）
        if engine.isRunning { engine.stop() }
        playerNode.stop()
        engine.detach(playerNode)
        engine.attach(playerNode)
        // 第一阶段：无输入源的图先启动，拿新设备输出格式
        engine.prepare()
        do {
            try engine.start()
        } catch {
            warnings = ["音频设备切换失败：\(error.localizedDescription)"]
            return
        }
        let outFormat = engine.outputNode.outputFormat(forBus: 0)
        // 停止后按新设备格式显式连接（format: nil 会沿用旧格式 → 播放失配）
        engine.stop()
        engine.connect(playerNode, to: engine.mainMixerNode, format: outFormat)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            warnings = ["音频设备切换失败：\(error.localizedDescription)"]
            return
        }

        guard let track else { return }
        // 从当前进度重新调度（scheduleSegment 用重建后的 playerNode 输出格式）
        do {
            let file = try audioFile(for: track.url)
            let sampleRate = file.processingFormat.sampleRate
            let clamped = max(0, min(resumeTime, max(track.duration, 0)))
            playerNode.stop()
            let startFrame = AVAudioFramePosition((track.startOffset + clamped) * sampleRate)
            // 与 seek 一致：frameCount 用分轨剩余帧数（CUE 分轨不越界）
            let remaining = AVAudioFramePosition((track.duration - clamped) * sampleRate)
            let frameCount = AVAudioFramePosition(max(0, min(remaining, file.length - startFrame)))

            let token = UUID()
            scheduleToken = token
            scheduleSegment(file: file, startFrame: startFrame,
                            frameCount: frameCount) { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.scheduleToken == token else { return }
                    self.advanceOrStop()
                }
            }
            playerNode.volume = savedVolume
            scheduleStartTime = clamped
            currentTime = clamped
            if wasPlaying {
                playerNode.play()
                isPlaying = true
            }
        } catch {
            warnings = ["设备切换后无法继续播放：\(track.title)"]
        }
    }

    /// 引擎初始化完成标志
    private var engineReady = false
    /// 引擎就绪前用户请求播放的曲目
    private var pendingTrack: AudioTrack?
    /// 设备切换进行中：禁止播完回调切歌（stop/engine 停止会触发 completion，
    /// 且可能有旧回调先于切换处理排队执行——令牌之外的第二道防线）
    private var isDeviceSwitching = false

    private var progressTimer: Timer?
    private var bitrateProfile: [(time: Double, bitrate: Double)] = []
    private var profileTask: Task<Void, Never>?
    /// 当前 schedule 令牌：切歌/seek 时递增，防止旧播完回调误触发
    private var scheduleToken = UUID()

    // 当前 macOS 原生可解码的格式
    private static let supportedExtensions: Set<String> = [
        "flac", "m4a", "alac", "wav", "wave", "aiff", "aif", "aifc", "caf",
        "mp3", "aac", "m4b", "m4r", "mp2"
    ]

    // 完整音频格式清单（含暂不支持的，用于"遗漏检查"）
    private static let allAudioExtensions: Set<String> = [
        "flac", "m4a", "alac", "wav", "wave", "aiff", "aif", "aifc", "caf",
        "mp3", "aac", "m4b", "m4r", "mp2",
        "ape", "wv", "dsf", "dff", "tta", "tak", "shn",
        "ogg", "oga", "opus", "wma", "mpc", "mka", "amr", "3gp", "webm", "aax"
    ]

    // MARK: - 扫描

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "扫描此文件夹"
        panel.message = "选择包含无损音乐的文件夹"
        panel.directoryURL = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
        if panel.runModal() == .OK, let url = panel.url {
            scan(roots: [url])
        }
    }

    /// 后台扫描结果（主线程一次性应用）
    private struct ScanResult {
        var albums: [AlbumGroup] = []
        var tracks: [AudioTrack] = []
        var warnings: [String] = []
        var statusMessage = ""
    }

    /// 扫描并发数：用户手动覆盖（设置里 1~12 滑杆）优先；
    /// 未手动设置时按物理内存默认：8GB→6、16GB→8、16GB以上→12。
    /// （实测超 CPU 核数的并发收益递减，档位由用户按设备选择）
    static var metadataConcurrency: Int {
        let saved = UserDefaults.standard.integer(forKey: scanConcurrencyPrefKey)
        if saved >= 1, saved <= 12 { return saved }
        return Self.memoryBasedConcurrency
    }

    private static var memoryBasedConcurrency: Int {
        let gb = UInt64(1024 * 1024 * 1024)
        let mem = ProcessInfo.processInfo.physicalMemory
        if mem > 16 * gb { return 12 }
        if mem >= 16 * gb { return 8 }
        return 6
    }

    func scan(roots: [URL]) {
        guard !isScanning else { return }
        isScanning = true
        warnings = []
        statusMessage = "正在扫描…"
        CrashGuard.setPhase("扫描中")
        CrashGuard.setDetail(roots.first?.lastPathComponent ?? "-")
        // performScan 是非隔离 async，在主线程 Task 里 await 它时实际执行在全局
        // 并发执行器（后台线程）——目录枚举/元数据/封面查找等重活都不占主线程；
        // 进度与结果经 DispatchQueue.main 回主线程更新
        Task { [weak self] in
            guard let self else { return }
            let result = await AudioLibrary.performScan(roots: roots) { [weak self] text in
                CrashGuard.setDetail(text)   // 崩溃现场：记录到具体进度/文件
                DispatchQueue.main.async {
                    self?.statusMessage = text
                }
            }
            DispatchQueue.main.async {
                self.applyScanResult(result)
            }
        }
    }

    private func applyScanResult(_ r: ScanResult) {
        mainGridScrollY = 0
        albums = r.albums
        tracks = r.tracks
        playQueue = r.tracks
        selectedAlbum = nil
        selectedFolder = nil
        warnings = r.warnings
        statusMessage = r.statusMessage
        isScanning = false
        CrashGuard.setPhase("空闲")
        CrashGuard.setDetail("")
        // 专辑夹：丢掉已经不存在的专辑键（U 盘拔掉、专辑删除后自动清理）
        pruneAlbumFolders()
        // 封面缩略图预热：避免第一次滚动专辑网格时现场解码大图导致卡顿
        CoverThumbPrefetch.start(albums: albums)
        // 3D 封面：后台预生成缺失的深度图（点开大封面时直接命中缓存）
        DepthPrefetch.start(albums: albums)
    }

    /// 全量扫描（后台执行）
    private static nonisolated func performScan(
        roots: [URL],
        progress: @escaping @Sendable (String) -> Void
    ) async -> ScanResult {
        var result = ScanResult()
        // 载入上次的元数据缓存（命中则跳过 AVAsset 解析）
        ScanCache.shared.beginScan()

        // 1. 收集音频文件 + CUE 文件
        var audioFiles: [URL] = []
        var cueFiles: [URL] = []
        for root in roots {
            audioFiles.append(contentsOf: Self.collectFiles(in: root, extensions: Self.allAudioExtensions))
            cueFiles.append(contentsOf: Self.collectFiles(in: root, extensions: ["cue"]))
        }
        audioFiles = Array(Set(audioFiles.map { $0.standardizedFileURL }))

        // 每个目录的封面/动态封面只查一次（原实现对每首歌重复遍历目录 + 解码图片，
        // CUE 分轨目录更会放大 N 倍；这里用缓存去重）
        var folderAssetCache: [String: (artwork: NSImage?, dynamic: URL?)] = [:]
        func folderAssets(for dir: URL) async -> (artwork: NSImage?, dynamic: URL?) {
            // 用 dir.path 做 key：standardizedFileURL 要解析符号链接，每曲调一次实测多花 0.2s/540 首
            let key = dir.path
            if let hit = folderAssetCache[key] { return hit }
            var art = Self.findFolderArtwork(in: dir)
            let dyn = Self.findFolderDynamicCover(in: dir)
            // 只有动态封面、没有静态图的专辑（如 Speak Now / Red）：取视频首帧当封面
            if art == nil, let dyn, let frame = await Self.videoFirstFrame(dyn) {
                art = frame
            }
            let pair = (art, dyn)
            folderAssetCache[key] = pair
            return pair
        }

        // 2. 解析 CUE，把整轨文件展开成分轨曲目
        var cueTracks: [AudioTrack] = []
        var cueHandledAudio: Set<URL> = []
        for cueURL in cueFiles {
            guard let sheet = CueParser.parse(fileURL: cueURL) else { continue }
            let dir = cueURL.deletingLastPathComponent()
            let audioURL = dir.appendingPathComponent(sheet.audioFileName)
            guard FileManager.default.fileExists(atPath: audioURL.path),
                  let full = await Self.loadTrack(url: audioURL) else { continue }

            cueHandledAudio.insert(audioURL.standardizedFileURL)
            let totalDuration = full.duration
            let assets = await folderAssets(for: dir)
            let artwork = full.artwork ?? assets.artwork
            let dynamicCover = assets.dynamic
            let bitrate = full.bitrate
            let albumName = sheet.albumTitle.isEmpty ? dir.lastPathComponent : sheet.albumTitle
            let albumArtist = sheet.albumArtist

            for (i, t) in sheet.tracks.enumerated() {
                let start = max(0, t.startTime)
                let end = i + 1 < sheet.tracks.count
                    ? max(start, sheet.tracks[i + 1].startTime)
                    : totalDuration
                let dur = max(0, end - start)
                let title = t.title.isEmpty ? "Track \(i + 1)" : t.title
                let artist = t.performer.isEmpty
                    ? (albumArtist.isEmpty ? "未知艺术家" : albumArtist)
                    : t.performer
                // 整轨歌词按本曲区间 [start, end) 过滤：只保留属于当前分轨的歌词行
                // （时间戳保持绝对时间，与 currentLyricIndex 的 currentTime+startOffset 定位一致）
                let trackLyrics = (full.lyrics ?? []).filter {
                    $0.time >= start - 0.01 && $0.time < end
                }
                cueTracks.append(AudioTrack(url: audioURL, title: title, artist: artist,
                                            album: albumName, duration: dur,
                                            artwork: artwork, bitrate: bitrate,
                                            sampleRate: full.sampleRate, bitDepth: full.bitDepth,
                                            startOffset: start, lyrics: trackLyrics,
                                            dynamicCoverURL: dynamicCover,
                                            trackNumber: i + 1))
            }
        }

        // 3. 分轨文件（非 CUE 整轨）并发读元数据
        let standaloneFiles = audioFiles.filter { !cueHandledAudio.contains($0) }
        let standaloneResults = await Self.loadTracksConcurrently(
            standaloneFiles,
            concurrency: Self.metadataConcurrency,
            onProgress: { done in
                if done % 64 == 0 || done == standaloneFiles.count {
                    progress("正在读取歌曲信息：\(done)/\(standaloneFiles.count)")
                }
            })
        var allTracks = standaloneResults.compactMap { $0 } + cueTracks

        // 4. 文件夹封面兜底（内嵌封面缺失时，读文件夹里的图）+ 动态封面（cover.mp4）
        var patchedTracks: [AudioTrack] = []
        patchedTracks.reserveCapacity(allTracks.count)
        for track in allTracks {
            let dir = track.url.deletingLastPathComponent()
            let assets = await folderAssets(for: dir)
            let dyn = track.dynamicCoverURL ?? assets.dynamic
            if track.artwork != nil && dyn != nil {
                patchedTracks.append(AudioTrack(id: track.id, url: track.url, title: track.title,
                                                artist: track.artist, album: track.album,
                                                duration: track.duration, artwork: track.artwork,
                                                bitrate: track.bitrate, sampleRate: track.sampleRate,
                                                bitDepth: track.bitDepth, startOffset: track.startOffset,
                                                lyrics: track.lyrics, dynamicCoverURL: dyn,
                                                trackNumber: track.trackNumber))
            } else if track.artwork == nil, let art = assets.artwork {
                patchedTracks.append(AudioTrack(id: track.id, url: track.url, title: track.title,
                                                artist: track.artist, album: track.album,
                                                duration: track.duration, artwork: art,
                                                bitrate: track.bitrate, sampleRate: track.sampleRate,
                                                bitDepth: track.bitDepth, startOffset: track.startOffset,
                                                lyrics: track.lyrics, dynamicCoverURL: dyn,
                                                trackNumber: track.trackNumber))
            } else {
                patchedTracks.append(track)
            }
        }
        allTracks = patchedTracks

        // 5. 分组 + 排序
        let grouped = Dictionary(grouping: allTracks) { $0.album.isEmpty ? "未知专辑" : $0.album }
        let sortedAlbums = grouped.map { (name, groupTracks) -> AlbumGroup in
            let sortedTracks = Self.sortedByTrackOrder(groupTracks)
            let artwork = sortedTracks.first(where: { $0.artwork != nil })?.artwork
            let dynamicCover = sortedTracks.first(where: { $0.dynamicCoverURL != nil })?.dynamicCoverURL
            let artist = sortedTracks.first?.artist ?? "未知艺术家"
            let folderURL = sortedTracks.first?.url.deletingLastPathComponent()
            return AlbumGroup(name: name, artist: artist, artwork: artwork,
                              tracks: sortedTracks, folderURL: folderURL,
                              dynamicCoverURL: dynamicCover)
        }.sorted { $0.name < $1.name }

        result.albums = sortedAlbums
        // 曲序只算一次（trackOrder 内含正则；原写法在排序比较里反复编译正则，540 首要 45ms）
        var orderCache: [UUID: Int] = [:]
        orderCache.reserveCapacity(allTracks.count)
        for t in allTracks where orderCache[t.id] == nil { orderCache[t.id] = Self.trackOrder(t) }
        result.tracks = allTracks.sorted { a, b in
            if a.album != b.album { return a.album < b.album }
            let na = orderCache[a.id] ?? 0
            let nb = orderCache[b.id] ?? 0
            if na != nb { return na < nb }
            return a.title < b.title
        }

        // 6. 汇总 + 遗漏检查
        result.statusMessage = "扫描完成：\(allTracks.count) 首 · \(sortedAlbums.count) 张专辑"
        if result.warnings.isEmpty {
            result.warnings.append("✅ 未发现遗漏，全部音乐已入库（含 CUE 分轨）")
        }
        // 写回元数据缓存（下次扫描命中缓存，不再打开 AVAsset）
        ScanCache.shared.finishScan()
        return result
    }

    // MARK: - 文件收集

    /// 曲目顺序比较：CUE startOffset（绝对定位）> trackNumber（内嵌标签）>
    /// 文件名前缀数字（如 "01. xxx"、"3-xxx"）> 标题字典序兜底
    /// 曲目排序（预先算好曲序，避免在排序比较里反复编译正则）
    /// 文件夹名是碟目录时返回碟号：CD 01 / Disc 2 / CD3 / 第1碟
    private static nonisolated func discNumber(fromFolderName name: String) -> Int? {
        guard let m = name.range(of: #"^\s*(?i:cd|disc|disk|第)?\s*0*(\d{1,2})\s*(?i:碟|cd|disc|disk)?\s*$"#,
                                 options: .regularExpression) else { return nil }
        let s = name[m]
        let digits = s.filter { $0.isNumber }
        guard !digits.isEmpty, let n = Int(digits), n > 0, n <= 99 else { return nil }
        // 必须是「看起来像碟」的名字，避免把 "1"、"2005" 这类目录当碟
        let lower = s.lowercased()
        let looksLikeDisc = lower.contains("cd") || lower.contains("disc") || lower.contains("disk") || lower.contains("碟")
        return looksLikeDisc ? n : nil
    }

    /// 碟目录的父目录名去掉版本标签，作为专辑名（"Eagles - Legacy  [24B-96kHz][Q_自购]_wav(1)" → "Eagles - Legacy"）
    private static nonisolated func cleanDiscParentName(_ name: String) -> String {
        var s = name
        s = s.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"_+.*$"#, with: "", options: .regularExpression)   // 去掉 _自购 / _wav 之类
        s = s.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static nonisolated func sortedByTrackOrder(_ tracks: [AudioTrack]) -> [AudioTrack] {
        var orders: [UUID: Int] = [:]
        orders.reserveCapacity(tracks.count)
        for t in tracks where orders[t.id] == nil { orders[t.id] = trackOrder(t) }
        return tracks.sorted { a, b in
            if a.startOffset != b.startOffset { return a.startOffset < b.startOffset }
            let da = a.discNumber ?? 1
            let db = b.discNumber ?? 1
            if da != db { return da < db }          // 多碟专辑：先按碟号（CD 01 → CD 11）
            let na = orders[a.id] ?? 0
            let nb = orders[b.id] ?? 0
            if na != nb { return na < nb }
            return a.title < b.title
        }
    }

    private static nonisolated func trackOrder(_ track: AudioTrack) -> Int {
        if let n = track.trackNumber { return n }
        let name = track.url.deletingPathExtension().lastPathComponent
        if let m = name.range(of: #"^\s*(\d+)"#, options: .regularExpression),
           let n = Int(name[m]) { return n }
        return Int.max
    }

    private static nonisolated func collectFiles(in directory: URL, extensions: Set<String>) -> [URL] {
        var result: [URL] = []
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(at: directory,
                                                              includingPropertiesForKeys: keys,
                                                              options: [.skipsHiddenFiles]) else {
            return []
        }
        for case let url as URL in enumerator {
            guard extensions.contains(url.pathExtension.lowercased()) else { continue }
            if let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true {
                result.append(url)
            }
        }
        return result
    }

    // 文件夹里的封面图（同目录 + 子目录如"封面"/"cover"/"Artwork"）
    static nonisolated func findFolderArtwork(in dir: URL) -> NSImage? {
        // 1. 同目录
        if let img = artworkInDir(dir) { return img }

        // 2. 子目录（优先名字含封面/cover/artwork 的子目录）
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dir,
                                                        includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return nil }
        // 只用枚举时预取的 isDirectoryKey 过滤，**不要**对每个条目再 fileExists（
        // 一个 60 首的专辑目录里有 60 个文件，逐个 stat 实测要 12ms/专辑）
        let subdirs = entries.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
        let keywords = ["封面", "cover", "artwork", "covers", "封套", "art", "图片", "front"]
        let sorted = subdirs.sorted { a, b in
            let ka = keywords.contains { a.lastPathComponent.lowercased().contains($0.lowercased()) }
            let kb = keywords.contains { b.lastPathComponent.lowercased().contains($0.lowercased()) }
            if ka != kb { return ka }
            return a.path < b.path
        }
        for sub in sorted {
            if let img = artworkInDir(sub) { return img }
        }
        return nil
    }

    private static nonisolated func artworkInDir(_ dir: URL) -> NSImage? {
        let preferred = ["cover", "folder", "front", "album", "artwork"]
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        let images = items.filter {
            let fileName = $0.lastPathComponent
            guard !fileName.hasPrefix(".") else { return false }   // 跳过 ._cover.jpg（AppleDouble）与隐藏文件
            let ext = $0.pathExtension.lowercased()
            let name = $0.deletingPathExtension().lastPathComponent.lowercased()
            return ["jpg", "jpeg", "png", "webp", "heic"].contains(ext)
                && !name.hasPrefix("cover3d_depth")  // 排除 3D 深度缓存（黑白深度图不能当封面）
        }
        for name in preferred {
            if let match = images.first(where: {
                $0.deletingPathExtension().lastPathComponent.lowercased() == name
            }), let img = NSImage(contentsOf: match) {
                return img
            }
        }
        for img in images {
            if let image = NSImage(contentsOf: img) { return image }
        }
        return nil
    }

    // 文件夹里的动态封面（cover.mp4，同目录 + 子目录如"封面"/"cover"/"Artwork"）
    private static nonisolated func findFolderDynamicCover(in dir: URL) -> URL? {
        // 1. 同目录
        if let v = dynamicCoverInDir(dir) { return v }

        // 2. 子目录（优先名字含封面/cover/artwork 的子目录）
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dir,
                                                        includingPropertiesForKeys: [.isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return nil }
        // 同 findFolderArtwork：用预取的 isDirectoryKey，别对每个条目 fileExists
        let subdirs = entries.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
        let keywords = ["封面", "cover", "artwork", "covers", "封套", "art", "图片", "front"]
        let sorted = subdirs.sorted { a, b in
            let ka = keywords.contains { a.lastPathComponent.lowercased().contains($0.lowercased()) }
            let kb = keywords.contains { b.lastPathComponent.lowercased().contains($0.lowercased()) }
            if ka != kb { return ka }
            return a.path < b.path
        }
        for sub in sorted {
            if let v = dynamicCoverInDir(sub) { return v }
        }
        return nil
    }

    /// 取视频首帧当静态封面（0.1s 处，避开开头的黑帧）
    static nonisolated func videoFirstFrame(_ url: URL) async -> NSImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)
        guard let cg = try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    private static nonisolated func dynamicCoverInDir(_ dir: URL) -> URL? {
        let preferred = ["cover", "folder", "front", "album", "artwork"]
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
            return nil
        }
        // 外接盘（exFAT）每个文件都有 4KB 的 ._xxx AppleDouble 副本，名字排序在前，
        // 不过滤会被当成动态封面读进来（AVPlayer 打不开 → 动态封面显示不出来）
        let videos = items.filter {
            !$0.lastPathComponent.hasPrefix(".")
                && ["mp4", "m4v", "mov"].contains($0.pathExtension.lowercased())
        }
        for name in preferred {
            if let match = videos.first(where: {
                $0.deletingPathExtension().lastPathComponent.lowercased() == name
            }) {
                return match
            }
        }
        return videos.first
    }

    // MARK: - 并发元数据读取

    private static nonisolated func loadTracksConcurrently(
        _ files: [URL],
        concurrency: Int,
        onProgress: ((Int) -> Void)? = nil
    ) async -> [AudioTrack?] {
        guard !files.isEmpty else { return [] }
        var results: [AudioTrack?] = []
        await withTaskGroup(of: AudioTrack?.self) { group in
            let limit = max(1, min(concurrency, files.count))
            var iterator = files.makeIterator()
            var inFlight = 0
            func addNext() {
                while inFlight < limit, let url = iterator.next() {
                    inFlight += 1
                    group.addTask { await loadTrack(url: url) }
                }
            }
            addNext()
            for await track in group {
                inFlight -= 1
                results.append(track)
                onProgress?(results.count)
                addNext()
            }
        }
        return results
    }

    // MARK: - 从文件名/文件夹名推断元数据（无内嵌 tag 时兜底）

    private static nonisolated func cleanTitle(_ filename: String) -> String {
        var t = (filename as NSString).deletingPathExtension
        if let range = t.range(of: #"^\s*\d+\s*[.\-––]\s*"#, options: .regularExpression) {
            t = String(t[range.upperBound...])
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static nonisolated func inferAlbumArtist(from folderName: String) -> (artist: String, album: String) {
        var name = folderName

        // 去掉开头年份/序号前缀，如 "[2005]"、"2005 "、"2005-"
        if let r = name.range(of: #"^[\[(]?\d{4}[\])]?\s*[-—––]?\s*"#, options: .regularExpression) {
            let stripped = String(name[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !stripped.isEmpty { name = stripped }
        }

        // 去掉结尾的方括号/圆括号标签（可能多个）
        var changed = true
        while changed {
            changed = false
            if let r = name.range(of: #"\s*\[[^\]]*\]\s*$"#, options: .regularExpression) {
                name = String(name[..<r.lowerBound]); changed = true
            }
            if let r = name.range(of: #"\s*\([^)]*\)\s*$"#, options: .regularExpression) {
                name = String(name[..<r.lowerBound]); changed = true
            }
        }

        name = name.trimmingCharacters(in: .whitespaces)

        // 《专辑》模式
        if let start = name.firstIndex(of: "《"), let end = name.firstIndex(of: "》"), start < end {
            let artist = String(name[..<start]).trimmingCharacters(in: .whitespaces)
            let album = String(name[name.index(after: start)..<end])
            return (artist, album)
        }
        // "艺术家 - 专辑" 模式
        if let dash = name.firstIndex(of: "-") {
            let artist = String(name[..<dash]).trimmingCharacters(in: .whitespaces)
            let album = String(name[name.index(after: dash)...]).trimmingCharacters(in: .whitespaces)
            return (artist, album)
        }
        // 只有专辑名
        return ("", name)
    }

    private static nonisolated func loadTrack(url: URL) async -> AudioTrack? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fileSize = values?.fileSize ?? 0
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        // 传入的 url 已在收集阶段 standardizedFileURL 过，直接取 path 即可
        // （每曲再调 standardizedFileURL 要解析一次符号链接，实测 540 首多花 0.21s）
        let cachePath = url.path

        // ① 缓存命中：文件没改动就直接复用上次解析结果（二次扫描不再打开 AVAsset）
        //    命中时也不必再做文件名/文件夹名推断（省掉两条正则）
        if mtime > 0,
           let hit = ScanCache.shared.hit(path: cachePath, size: Int64(fileSize), mtime: mtime) {
            var lyrics: [LyricsLine]? = hit.lyrics?.map { LyricsLine(time: $0.t, text: $0.s) }
            // 同名 .lrc 可能新增/改动（音频文件本身没变）：侧车文件检查很便宜，命中时也复查
            if let sidecar = LyricsParser.loadLyrics(for: url) { lyrics = sidecar }
            return AudioTrack(url: url, title: hit.title, artist: hit.artist, album: hit.album,
                              duration: hit.duration,
                              artwork: hit.artworkHash.flatMap { ScanCache.shared.artworkImage(hash: $0) },
                              bitrate: hit.bitrate, sampleRate: hit.sampleRate,
                              bitDepth: hit.bitDepth, lyrics: lyrics,
                              trackNumber: hit.trackNumber, discNumber: hit.discNumber)
        }

        // 默认从文件名/文件夹名推断（无内嵌 tag 时兜底）
        let folderName = url.deletingLastPathComponent().lastPathComponent
        let inferred = inferAlbumArtist(from: folderName)
        var title = cleanTitle(url.lastPathComponent)
        var artist = inferred.artist.isEmpty ? "未知艺术家" : inferred.artist
        var album = inferred.album.isEmpty ? folderName : inferred.album
        var artwork: NSImage?
        var artworkData: Data?
        var trackNumber: Int?
        var discNumber: Int?
        var duration: Double = 0
        var sampleRate: Double = 0
        var bitDepth: Int = 0

        // ① WAV/AIFF 等 PCM 容器：AudioToolbox 直接读时长/采样率/位深
        //    （实测 0.37ms/首 → 0.02ms/首；这类格式极少内嵌 tag/歌词）
        //    万一读不出时长，退回下面的 AVAsset 路径
        let ext = url.pathExtension.lowercased()
        let isPCM = ["wav", "wave", "aif", "aiff", "aifc"].contains(ext)
        var usedFastPath = false
        if isPCM, let info = Self.readAudioFileInfo(url: url), info.duration > 0 {
            duration = info.duration
            sampleRate = info.sampleRate
            bitDepth = info.bitDepth
            usedFastPath = true
            // 只读尾部几 KB 的元数据区（ID3v2 / LIST INFO），不碰音频数据。
            // WAV 里的标签很常见（如 Eagles - Legacy 的 11 张 CD），
            // 不读的话专辑名会退回文件夹名「CD 01」，一张专辑被拆成 11 张。
            if let tags = PCMMetadata.read(url: url) {
                if let v = tags.title, !v.isEmpty { title = v }
                if let v = tags.artist, !v.isEmpty { artist = v }
                if let v = tags.album, !v.isEmpty { album = v }
                if let v = tags.track { trackNumber = v }
                if let v = tags.disc { discNumber = v }
                if let data = tags.artwork, !data.isEmpty,
                   let img = ArtworkCache.shared.image(from: data) {
                    artworkData = data
                    artwork = img
                }
            }
        }

        // ② 其余格式：AVURLAsset 读元数据
        var loadedMetadata: [AVMetadataItem] = []
        if !usedFastPath {
            let asset = AVURLAsset(url: url)
            // duration 与 metadata 并发取（实测顺序取 0.58ms/曲 → 并发 0.28ms/曲）
            async let durLoad = asset.load(.duration)
            async let metaLoad = asset.load(.metadata)
            var cmTime: CMTime?
            do { cmTime = try await durLoad } catch { }
            let metadata = (try? await metaLoad) ?? []
            loadedMetadata = metadata
            guard let cm = cmTime else { return nil } // 读不到时长，不是有效音频
            duration = cm.seconds.isFinite ? cm.seconds : 0

            // 内嵌 tag 优先覆盖（用全量 metadata：部分 FLAC 的 vorbis 注释/封面
            // 在 commonMetadata 过滤后读不到，全量里 commonKey 映射仍然正确）
            for item in metadata {
                switch item.commonKey {
                case .commonKeyTitle:
                    if let v = try? await item.load(.stringValue), !v.isEmpty { title = v }
                case .commonKeyArtist:
                    if let v = try? await item.load(.stringValue), !v.isEmpty { artist = v }
                case .commonKeyAlbumName:
                    if let v = try? await item.load(.stringValue), !v.isEmpty { album = v }
                case .commonKeyArtwork:
                    // 同一专辑 N 首歌通常内嵌同一份封面 → 按内容哈希共享，省内存与重复解码
                    if let data = try? await item.load(.dataValue), !data.isEmpty {
                        artworkData = data
                        if let img = ArtworkCache.shared.image(from: data) { artwork = img }
                    }
                default:
                    // 曲目号：FLAC vorbis 的 TRACKNUMBER / ID3 TRCK（可能是 "5/12" 格式）
                    if let key = item.key as? String,
                       ["TRACKNUMBER", "TRCK"].contains(key.uppercased()),
                       let v = try? await item.load(.stringValue) {
                        let num = v.split(separator: "/").first.map(String.init) ?? v
                        trackNumber = Int(num.trimmingCharacters(in: .whitespaces))
                    }
                    break
                }
            }

            let fmt = Self.readAudioFormat(url: url)
            sampleRate = fmt.sampleRate
            bitDepth = fmt.bitDepth
        }

        // 无标签的多碟目录兜底：父目录是「CD 01 / Disc 2 / CD1」时，
        // 专辑名用它的上一级目录名，碟号取那个数字
        if discNumber == nil,
           let disc = Self.discNumber(fromFolderName: folderName) {
            discNumber = disc
            if inferred.album == folderName {   // 说明专辑名还是文件夹名，没用标签
                let parent = url.deletingLastPathComponent().deletingLastPathComponent()
                let parentName = parent.lastPathComponent
                if !parentName.isEmpty {
                    album = Self.cleanDiscParentName(parentName)
                }
            }
        }

        let bitrate = duration > 0 ? Int(Double(fileSize) * 8.0 / duration / 1000.0) : 0

        // 外部同名 .lrc 优先；否则用「已经读过的 metadata」解析内嵌歌词
        // （以前为歌词再开一个 AVURLAsset 重读一遍 metadata，实测端到端慢 14%）
        var lyrics = LyricsParser.loadLyrics(for: url)
        if lyrics == nil, !usedFastPath {
            lyrics = await LyricsParser.loadEmbeddedLyrics(from: loadedMetadata, duration: duration)
        }

        let track = AudioTrack(url: url, title: title, artist: artist, album: album,
                               duration: duration, artwork: artwork, bitrate: bitrate,
                               sampleRate: sampleRate, bitDepth: bitDepth,
                               lyrics: lyrics, trackNumber: trackNumber, discNumber: discNumber)
        // 登记缓存（下次扫描同一文件直接命中）
        if mtime > 0 {
            ScanCache.shared.record(path: cachePath, size: Int64(fileSize), mtime: mtime,
                                    track: track, artworkData: artworkData, lyrics: lyrics)
        }
        return track
    }

    /// 把一份侧车歌词切成「属于这一首」的行。
    /// CUE 整轨的 .lrc 是整张专辑的，必须按 [startOffset, startOffset+duration) 切；
    /// 若切不出任何行，**不能**把整份塞给它（否则第 1 首会把全专辑歌词显示出来）——
    /// 只有这份歌词本身不超过本曲时长（说明它本来就是单曲歌词）时才整份采用。
    private static nonisolated func slicedLyrics(_ fresh: [LyricsLine], for track: AudioTrack) -> [LyricsLine] {
        let filtered = fresh.filter {
            $0.time >= track.startOffset - 0.01 && $0.time < track.startOffset + track.duration
        }
        if !filtered.isEmpty { return filtered }
        let lrcEnd = fresh.map(\.time).max() ?? 0
        let looksLikeSingleTrack = track.startOffset <= 0.01 && lrcEnd <= track.duration + 30
        return looksLikeSingleTrack ? fresh : []
    }

    /// WAV/AIFF 等 PCM 容器：一次 AudioFile 打开就拿到时长/采样率/位深
    /// （实测 0.37ms/首 → 0.02ms/首，约为 AVAsset 路径的 1/18）
    private static nonisolated func readAudioFileInfo(
        url: URL
    ) -> (duration: Double, sampleRate: Double, bitDepth: Int)? {
        var audioFile: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFile) == noErr,
              let file = audioFile else { return nil }
        defer { AudioFileClose(file) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &asbd) == noErr,
              asbd.mSampleRate > 0 else { return nil }

        var byteCount: UInt64 = 0
        size = UInt32(MemoryLayout<UInt64>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyAudioDataByteCount, &size, &byteCount) == noErr,
              byteCount > 0, asbd.mBytesPerFrame > 0 else { return nil }

        let frames = Double(byteCount) / Double(asbd.mBytesPerFrame)
        let duration = frames / asbd.mSampleRate
        guard duration > 0, duration.isFinite else { return nil }
        return (duration, asbd.mSampleRate, Int(asbd.mBitsPerChannel))
    }

    /// 读取文件的采样率（Hz）与位深（bit）
    private static nonisolated func readAudioFormat(url: URL) -> (sampleRate: Double, bitDepth: Int) {
        var audioFile: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFile) == noErr,
              let file = audioFile else {
            return (0, 0)
        }
        defer { AudioFileClose(file) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &asbd) == noErr else {
            return (0, 0)
        }

        let sampleRate = asbd.mSampleRate
        var bitDepth = Int(asbd.mBitsPerChannel)

        // 无损压缩格式（FLAC / ALAC）的位深在 magic cookie 里，mBitsPerChannel 恒为 0
        if asbd.mFormatID == kAudioFormatFLAC {
            if let bd = Self.flacBitDepth(url: url) { bitDepth = bd }
        } else if asbd.mFormatID == kAudioFormatAppleLossless {
            if let bd = Self.alacBitDepth(file: file) { bitDepth = bd }
        }
        return (sampleRate, bitDepth)
    }

    /// 从 FLAC 文件头解析 STREAMINFO 得到位深
    private static nonisolated func flacBitDepth(url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // "fLaC" 魔数
        guard let magic = try? handle.read(upToCount: 4),
              [UInt8](magic) == [0x66, 0x4c, 0x61, 0x43] else { return nil }
        while true {
            guard let headerData = try? handle.read(upToCount: 4), headerData.count == 4 else { return nil }
            let header = [UInt8](headerData)
            let isLast = (header[0] & 0x80) != 0
            let type = Int(header[0] & 0x7f)
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            if type == 0 {
                guard let data = try? handle.read(upToCount: length), data.count >= 18 else { return nil }
                let b = [UInt8](data)
                // bits per sample: 5 位，跨 byte 12 / 13
                let bitsPerSample = Int(((b[12] & 0x01) << 4) | (b[13] >> 4))
                return bitsPerSample + 1
            }
            if isLast { return nil }
            _ = try? handle.read(upToCount: length)
        }
    }

    /// 从 ALAC magic cookie 解析位深
    private static nonisolated func alacBitDepth(file: AudioFileID) -> Int? {
        var size: UInt32 = 0
        var writable: UInt32 = 0
        guard AudioFileGetPropertyInfo(file, kAudioFilePropertyMagicCookieData, &size, &writable) == noErr,
              size > 5 else { return nil }
        var cookie = [UInt8](repeating: 0, count: Int(size))
        guard AudioFileGetProperty(file, kAudioFilePropertyMagicCookieData, &size, &cookie) == noErr else {
            return nil
        }
        return Int(cookie[5])
    }

    // MARK: - 播放

    /// 将文件的一段（含格式转换）调度到播放节点。
    /// 源文件可能是任意采样率/声道（如单声道 FLAC、96kHz WAV），
    /// 统一经 AVAudioConverter 转为播放节点输出格式后再 scheduleBuffer，
    /// 避免 scheduleSegment 对声道/采样率不匹配崩溃。
    private func scheduleSegment(file: AVAudioFile,
                                 startFrame: AVAudioFramePosition,
                                 frameCount: AVAudioFramePosition,
                                 completion: @escaping () -> Void) {
        let srcFormat = file.processingFormat
        let dstFormat = playerNode.outputFormat(forBus: 0)
        let needsConversion = srcFormat != dstFormat

        // 定位到起始帧
        file.framePosition = startFrame
        let remainingFrames = min(frameCount, file.length - startFrame)

        guard remainingFrames > 0 else {
            completion()
            return
        }

        let capacity: AVAudioFrameCount = 16384
        var scheduled = AVAudioFramePosition(0)

        if !needsConversion {
            // 格式相同：直接分块读取调度（最后一块挂播完回调）
            var lastBuf: AVAudioPCMBuffer?
            while scheduled < remainingFrames {
                let toRead = AVAudioFrameCount(min(Int(capacity), Int(remainingFrames - scheduled)))
                guard let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: toRead) else {
                    completion()
                    return
                }
                do {
                    try file.read(into: srcBuf, frameCount: toRead)
                } catch {
                    completion()
                    return
                }
                guard srcBuf.frameLength > 0 else { break }
                scheduled += AVAudioFramePosition(srcBuf.frameLength)
                if let prev = lastBuf {
                    playerNode.scheduleBuffer(prev, at: nil, options: [], completionHandler: nil)
                }
                lastBuf = srcBuf
            }
            if let lastBuf {
                playerNode.scheduleBuffer(lastBuf, at: nil, options: [],
                                          completionHandler: completion)
            } else {
                completion()
            }
            return
        }

        // 需要格式转换：AVAudioConverter 逐块转换调度
        guard let converter = AVAudioConverter(from: srcFormat, to: dstFormat) else {
            completion()
            return
        }
        var finished = false
        var completionAttached = false
        while !finished {
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: capacity) else {
                completion()
                return
            }
            outBuf.frameLength = 0
            var convErr: NSError?
            let status = converter.convert(to: outBuf, error: &convErr) { _, outStatus in
                let toRead = AVAudioFrameCount(min(Int(capacity), Int(remainingFrames - scheduled)))
                guard toRead > 0,
                      let srcBuf = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: toRead) else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try file.read(into: srcBuf, frameCount: toRead)
                } catch {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                scheduled += AVAudioFramePosition(srcBuf.frameLength)
                guard srcBuf.frameLength > 0 else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outStatus.pointee = .haveData
                return srcBuf
            }
            if status == .error || convErr != nil {
                if !completionAttached { completion() }
                return
            }
            if outBuf.frameLength > 0 {
                if status == .endOfStream {
                    playerNode.scheduleBuffer(outBuf, at: nil, options: [], completionHandler: completion)
                    completionAttached = true
                } else {
                    playerNode.scheduleBuffer(outBuf, at: nil, options: [], completionHandler: nil)
                }
            }
            // .inputRanDry：输入耗尽但 converter 内部缓冲可能未 flush 完，继续循环
            if status == .endOfStream {
                finished = true
            }
        }
        // 最后一段音频可能以 .haveData/.inputRanDry 输出（.endOfStream 返回空）→
        // 播完回调未挂上：补一个 0 帧 buffer 排在队列末尾挂回调，
        // 最后一段播完的瞬间触发（不会提前切歌）
        if !completionAttached {
            if let tail = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: 1) {
                tail.frameLength = 0
                playerNode.scheduleBuffer(tail, at: nil, options: [], completionHandler: completion)
            } else {
                completion()
            }
        }
    }

    func play(_ track: AudioTrack) {
        // 歌词兜底：缓存为空或缺失时实时读取外部 .lrc（如刚用「添加歌词」下载的场景；
        // CUE 分轨按 [start, end) 区间过滤，区间内无歌词则不显示）
        let effectiveTrack: AudioTrack
        if (track.lyrics?.isEmpty ?? true), let fresh = LyricsParser.loadLyrics(for: track.url) {
            let use = Self.slicedLyrics(fresh, for: track)
            effectiveTrack = AudioTrack(id: track.id, url: track.url, title: track.title,
                                        artist: track.artist, album: track.album,
                                        duration: track.duration, artwork: track.artwork,
                                        bitrate: track.bitrate, sampleRate: track.sampleRate,
                                        bitDepth: track.bitDepth, startOffset: track.startOffset,
                                        lyrics: use, dynamicCoverURL: track.dynamicCoverURL,
                                        trackNumber: track.trackNumber)
        } else {
            effectiveTrack = track
        }

        // 引擎未就绪时暂存，就绪后自动播放
        guard engineReady else {
            pendingTrack = effectiveTrack
            return
        }
        // 记录最近播放（去重、插到最前、限 50 首）
        recentTracks.removeAll { $0.id == effectiveTrack.id }
        recentTracks.insert(effectiveTrack, at: 0)
        if recentTracks.count > 50 {
            recentTracks = Array(recentTracks.prefix(50))
        }

        do {
            playerNode.stop()
            let file = try audioFile(for: effectiveTrack.url)
            let srcFormat = file.processingFormat
            let sampleRate = srcFormat.sampleRate

            // CUE 整轨：从 startOffset 处开始，播本轨时长
            let startFrame = AVAudioFramePosition(effectiveTrack.startOffset * sampleRate)
            let trackFrames = AVAudioFramePosition(effectiveTrack.duration * sampleRate)
            let frameCount = AVAudioFramePosition(max(0, min(trackFrames, file.length - startFrame)))

            let token = UUID()
            scheduleToken = token
            scheduleSegment(file: file, startFrame: startFrame,
                            frameCount: frameCount) { [weak self] in
                // 播完回调（音频线程）→ 主线程处理，且校验令牌避免误触发
                DispatchQueue.main.async {
                    guard let self, self.scheduleToken == token else { return }
                    self.advanceOrStop()
                }
            }
            // 新曲目：先静音再淡入（交叉淡入淡出的"渐入"半段）
            fadeTask?.cancel()
            fadingOut = false
            preloadedURL = nil
            fadeGain = crossfadeEnabled ? 0 : 1
            applyGain()
            playerNode.play()
            if crossfadeEnabled { rampGain(to: 1, over: 0.45) }

            currentTrack = effectiveTrack
            isPlaying = true
            currentTime = 0
            scheduleStartTime = 0
            liveBitrate = effectiveTrack.bitrate
            refreshAlbumPalette(for: effectiveTrack)
            startProfileParsing(for: effectiveTrack)
            startProgressTimer()
            NowPlayingController.shared.sync()   // 同步给系统（媒体键/控制中心/锁屏）
        } catch {
            warnings = ["无法播放：\(effectiveTrack.title)（该格式暂不支持）"]
        }
    }

    func togglePlay() {
        guard currentTrack != nil else { return }
        if playerNode.isPlaying {
            playerNode.pause()
            isPlaying = false
            stopProgressTimer()
        } else {
            playerNode.play()
            isPlaying = true
            startProgressTimer()
        }
        NowPlayingController.shared.sync()
    }

    func seek(to time: Double) {
        guard let track = currentTrack else { return }
        let clamped = max(0, min(time, max(track.duration, 0)))
        let wasPlaying = playerNode.isPlaying
        fadeTask?.cancel()
        fadingOut = false
        fadeGain = 1
        applyGain()
        do {
            let file = try audioFile(for: track.url)
            let sampleRate = file.processingFormat.sampleRate
            playerNode.stop()
            let startFrame = AVAudioFramePosition((track.startOffset + clamped) * sampleRate)
            // 关键：frameCount 用「分轨剩余帧数」而非分轨总帧数——
            // 否则 seek 到分轨后半段后会越过分轨末尾（CUE 分轨进度条错乱、切歌时机错误）
            let remaining = AVAudioFramePosition((track.duration - clamped) * sampleRate)
            let frameCount = AVAudioFramePosition(max(0, min(remaining, file.length - startFrame)))

            let token = UUID()
            scheduleToken = token
            scheduleSegment(file: file, startFrame: startFrame,
                            frameCount: frameCount) { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.scheduleToken == token else { return }
                    self.advanceOrStop()
                }
            }
            playerNode.volume = Float(volume)
            playerNode.play()
            currentTime = clamped
            scheduleStartTime = clamped
            // 保持原播放状态：seek 前暂停则 seek 后仍暂停（位置已更新）
            if !wasPlaying {
                playerNode.pause()
                isPlaying = false
            } else if !isPlaying {
                isPlaying = true
                startProgressTimer()
            }
            NowPlayingController.shared.sync()
        } catch {
            warnings = ["无法定位：\(track.title)"]
        }
    }

    /// 播放整个专辑夹（夹内所有专辑按顺序拼成队列）
    func playFolder(folder: AlbumFolder) {
        // 夹内专辑按名称排序（与夹内视图一致）
        let order = Dictionary(albumFolders.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })[folder.id]?.albumKeys ?? folder.albumKeys
        let keyed = Dictionary(albums.map { (Self.albumKey($0), $0) }, uniquingKeysWith: { a, _ in a })
        let members = order.compactMap { keyed[$0] }.sorted { $0.name < $1.name }
        let all = members.flatMap { $0.tracks }
        guard let first = all.first else { return }
        playQueue = all
        rebuildShuffleOrder(current: first)
        play(first)
    }

    func playAlbum(_ album: AlbumGroup, startingTrack: AudioTrack? = nil) {
        playQueue = album.tracks
        rebuildShuffleOrder(current: startingTrack ?? album.tracks.first)
        let first = startingTrack ?? album.tracks.first
        if let t = first { play(t) }
    }

    func playTrack(_ track: AudioTrack) {
        // 按当前侧边栏决定切歌队列：
        // 歌曲 → 全部歌曲列表顺序；播放列表 → 当前播放列表顺序；
        // 收藏 → 收藏列表顺序；其他（专辑等）→ 所属专辑顺序
        switch activeSidebar {
        case "歌曲":
            playQueue = tracks
        case "播放列表":
            if let pl = selectedPlaylist {
                playQueue = tracks(in: pl)
            } else {
                playQueue = [track]
            }
        case "收藏":
            playQueue = favoriteTracks.isEmpty ? [track] : favoriteTracks
        default:
            if let album = albums.first(where: { $0.tracks.contains(where: { $0.id == track.id }) }) {
                playQueue = album.tracks
            } else {
                playQueue = [track]
            }
        }
        rebuildShuffleOrder(current: track)
        play(track)
    }

    // MARK: - 循环 / 随机

    /// 把队列里已有的曲目移动到新的显示位置（播放列表里上下拖动排序）
    func moveQueueTrack(_ id: UUID, toDisplayIndex target: Int) {
        var order = effectiveQueue
        guard let from = order.firstIndex(where: { $0.id == id }) else { return }
        guard from != target else { return }
        let moved = order.remove(at: from)
        let dest = max(0, min(target, order.count))
        order.insert(moved, at: dest)
        applyManualQueueOrder(order)
    }

    /// 把任意曲目插入队列（target 为 nil 时追加到末尾）；已在队列里则视为移动
    func insertIntoQueue(_ id: UUID, atDisplayIndex target: Int?) {
        if effectiveQueue.contains(where: { $0.id == id }) {
            moveQueueTrack(id, toDisplayIndex: target ?? max(0, effectiveQueue.count - 1))
            return
        }
        guard let t = tracks.first(where: { $0.id == id }) else { return }
        var order = effectiveQueue
        let dest = max(0, min(target ?? order.count, order.count))
        order.insert(t, at: dest)
        applyManualQueueOrder(order)
    }

    /// 把某首曲目从队列里移除（拖到队列外面）
    func removeFromQueue(_ id: UUID) {
        guard let idx = playQueue.firstIndex(where: { $0.id == id }) else { return }
        playQueue.remove(at: idx)
        rebuildShuffleOrder(current: currentTrack)
    }

    /// 手动排好的顺序即播放顺序：写入 playQueue；若处于随机模式则退出随机
    private func applyManualQueueOrder(_ order: [AudioTrack]) {
        playQueue = order
        if isShuffled { isShuffled = false }
        rebuildShuffleOrder(current: currentTrack)
    }

    /// 实际播放顺序（随机播放时按洗好的曲序）
    var effectiveQueue: [AudioTrack] {
        guard !playQueue.isEmpty else { return [] }
        if isShuffled, shuffleOrder.count == playQueue.count {
            return shuffleOrder.compactMap { $0 >= 0 && $0 < playQueue.count ? playQueue[$0] : nil }
        }
        return playQueue
    }

    /// 重建随机曲序：把 playQueue 下标洗牌，并让当前曲目排在首位（避免切歌后立刻重复）
    private func rebuildShuffleOrder(current: AudioTrack?) {
        guard isShuffled, !playQueue.isEmpty else {
            shuffleOrder = []
            return
        }
        var idxs = Array(playQueue.indices)
        idxs.shuffle()
        if let cur = current,
           let curIdx = playQueue.firstIndex(where: { $0.id == cur.id }),
           let pos = idxs.firstIndex(of: curIdx) {
            idxs.remove(at: pos)
            idxs.insert(curIdx, at: 0)
        }
        shuffleOrder = idxs
    }

    /// 当前曲目在随机曲序里的位置；队列/曲序不同步时重建
    private func shufflePosition(for idx: Int) -> Int? {
        if shuffleOrder.count != playQueue.count {
            rebuildShuffleOrder(current: currentTrack)
        }
        return shuffleOrder.firstIndex(of: idx)
    }

    func next() {
        guard !playQueue.isEmpty else { return }
        guard let current = currentTrack,
              let idx = playQueue.firstIndex(where: { $0.id == current.id }) else {
            play(playQueue[0]); return
        }

        if isShuffled {
            guard let pos = shufflePosition(for: idx) else { play(playQueue[idx]); return }
            if pos + 1 < shuffleOrder.count {
                play(playQueue[shuffleOrder[pos + 1]])
            } else if repeatMode != .off {
                // 一轮放完：重新洗牌再来一轮
                rebuildShuffleOrder(current: nil)
                if let first = shuffleOrder.first { play(playQueue[first]) }
            } else {
                isPlaying = false
                stopProgressTimer()
            }
            return
        }

        if idx + 1 < playQueue.count {
            play(playQueue[idx + 1])
        } else if repeatMode == .all, !playQueue.isEmpty {
            play(playQueue[0])
        }
    }

    func previous() {
        guard !playQueue.isEmpty else { return }
        guard let current = currentTrack,
              let idx = playQueue.firstIndex(where: { $0.id == current.id }) else {
            play(playQueue[0]); return
        }

        if isShuffled {
            guard let pos = shufflePosition(for: idx) else { play(playQueue[idx]); return }
            if pos > 0 {
                play(playQueue[shuffleOrder[pos - 1]])
            } else if repeatMode != .off, let last = shuffleOrder.last {
                play(playQueue[last])
            }
            return
        }

        if idx > 0 {
            play(playQueue[idx - 1])
        } else if repeatMode == .all, let last = playQueue.last {
            play(last)
        }
    }

    func hasNext() -> Bool {
        guard !playQueue.isEmpty,
              let current = currentTrack,
              let idx = playQueue.firstIndex(where: { $0.id == current.id }) else { return false }
        if isShuffled {
            if repeatMode != .off { return playQueue.count > 1 }
            guard let pos = shufflePosition(for: idx) else { return false }
            return pos + 1 < shuffleOrder.count
        }
        if idx + 1 < playQueue.count { return true }
        return repeatMode == .all && playQueue.count > 1
    }

    private func advanceOrStop() {
        // 设备切换期间禁止切歌（切换处理会重新调度当前歌曲）
        guard !isDeviceSwitching else { return }
        // 单曲循环：从头重播当前曲
        if repeatMode == .one, currentTrack != nil {
            seek(to: 0)
            if !isPlaying { togglePlay() }
            return
        }
        if hasNext() {
            next()
        } else {
            isPlaying = false
            stopProgressTimer()
            NowPlayingController.shared.sync()
        }
    }

    /// 本次 schedule 在轨道内的起始秒（seek 后为 seek 位置；progressTimer 用它换算）
    private var scheduleStartTime: Double = 0

    /// 专辑提色令牌（连点切歌时丢弃过期的提色结果）
    private var paletteToken = 0

    /// 当前曲目的 AVAudioFile 缓存：拖动进度 / 点歌词跳转时不重复打开文件
    /// （实测 536MB WAV：冷开 12ms，复用 0.1ms）
    private var cachedFile: (url: URL, file: AVAudioFile)?

    private func audioFile(for url: URL) throws -> AVAudioFile {
        if let cached = cachedFile, cached.url == url { return cached.file }
        let file = try AVAudioFile(forReading: url)
        cachedFile = (url, file)
        return file
    }

    // MARK: - 专辑配色

    /// 设置里关掉专辑色彩时，全部退回中性白
    private var isAlbumColorEnabled: Bool {
        let key = "albumColorEnabled"
        return UserDefaults.standard.object(forKey: key) == nil
            ? true
            : UserDefaults.standard.bool(forKey: key)
    }

    /// 设置界面切换「专辑色彩」时调用（立即生效，不用等切歌）
    func applyAlbumColorSetting(enabled: Bool) {
        paletteToken += 1
        if enabled {
            refreshAlbumPalette(for: currentTrack)
        } else {
            withAnimation(.easeInOut(duration: 1.2)) { albumPalette = .neutral }
        }
    }

    /// 切歌时更新专辑色场：命中缓存立即生效，否则后台提色，1.2s 过渡。
    private func refreshAlbumPalette(for track: AudioTrack?) {
        paletteToken += 1
        let token = paletteToken
        guard isAlbumColorEnabled else {
            withAnimation(.easeInOut(duration: 1.2)) { albumPalette = .neutral }
            return
        }
        guard let image = track?.artwork else {
            withAnimation(.easeInOut(duration: 1.2)) { albumPalette = .neutral }
            return
        }
        if let cached = AlbumPaletteStore.shared.cached(for: image) {
            withAnimation(.easeInOut(duration: 1.2)) { albumPalette = cached }
            return
        }
        // 提色在后台做（要解码封面），完成后再回主线程，且校验令牌防止连点切歌串色
        DispatchQueue.global(qos: .utility).async { [weak self, image] in
            let palette = AlbumColorExtractor.palette(from: image)
            DispatchQueue.main.async {
                guard let self, self.paletteToken == token else { return }
                AlbumPaletteStore.shared.store(palette, for: image)
                withAnimation(.easeInOut(duration: 1.2)) { self.albumPalette = palette }
            }
        }
    }

    // MARK: - 进度

    /// 采样级平滑播放时间：直接读播放器的渲染时间，不做 @Published 刷新。
    /// 供逐字歌词等逐帧动画取用（progressTimer 是 0.5s 一次，太粗，用它做动画会一顿一顿）。
    func smoothPlaybackTime() -> Double {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return currentTime
        }
        let seconds = Double(playerTime.sampleTime) / playerTime.sampleRate
        return scheduleStartTime + max(0, seconds)
    }

    private func startProgressTimer() {
        stopProgressTimer()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // AVAudioPlayerNode 的播放位置：playerTime(forNodeTime:) 相对 schedule 起点
                if let nodeTime = self.playerNode.lastRenderTime,
                   let playerTime = self.playerNode.playerTime(forNodeTime: nodeTime) {
                    let seconds = Double(playerTime.sampleTime) / playerTime.sampleRate
                    // 进度 = 本次 schedule 起始位置 + 已播时长（seek 后不跳回 0）
                    self.currentTime = self.scheduleStartTime + max(0, seconds)
                    let offset = self.currentTrack?.startOffset ?? 0
                    let absolute = offset + self.currentTime

                    if !self.bitrateProfile.isEmpty {
                        self.liveBitrate = Self.bitrate(at: absolute, in: self.bitrateProfile)
                    }
                }

                // 临近结束：预加载下一首 + 淡出
                self.handleTailPlayback()

                // 播放被中断（如音频设备问题）：恢复主线程状态
                if !self.playerNode.isPlaying && self.isPlaying {
                    self.isPlaying = false
                }
            }
        }
    }

    private func stopProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    // MARK: - 实时码率

    private func startProfileParsing(for track: AudioTrack) {
        bitrateProfile = []
        profileTask?.cancel()
        let url = track.url
        profileTask = Task.detached(priority: .utility) {
            let profile = await Self.buildBitrateProfile(url: url)
            await MainActor.run {
                self.bitrateProfile = profile
            }
        }
    }

    private static nonisolated func buildBitrateProfile(url: URL) async -> [(time: Double, bitrate: Double)] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        guard reader.startReading() else { return [] }

        var profile: [(time: Double, bitrate: Double)] = []
        while let buffer = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            let duration = CMSampleBufferGetDuration(buffer).seconds
            let byteCount = CMSampleBufferGetTotalSampleSize(buffer)
            guard duration > 0, byteCount > 0, pts.isFinite, duration.isFinite else { continue }
            let bitrate = Double(byteCount) * 8.0 / duration / 1000.0
            profile.append((pts, bitrate))
        }
        return profile
    }

    private static nonisolated func bitrate(at time: Double, in profile: [(time: Double, bitrate: Double)]) -> Int {
        var low = 0
        var high = profile.count - 1
        var answer = 0
        while low <= high {
            let mid = (low + high) / 2
            if profile[mid].time <= time {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return Int(profile[answer].bitrate)
    }

    // MARK: - 右键选封面

    func chooseCustomArtwork(for albumID: UUID) {
        guard let album = albums.first(where: { $0.id == albumID }) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "设为封面"
        panel.message = "从专辑文件夹选择一张图作为封面"
        if let folder = album.folderURL {
            panel.directoryURL = folder
        }
        if panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) {
            setCustomArtwork(for: albumID, image: img)
        }
    }

    private func setCustomArtwork(for albumID: UUID, image: NSImage) {
        albums = albums.map { album in
            guard album.id == albumID else { return album }
            return AlbumGroup(id: album.id, name: album.name, artist: album.artist,
                              artwork: image, tracks: album.tracks, folderURL: album.folderURL)
        }
        if selectedAlbum?.id == albumID {
            selectedAlbum = albums.first(where: { $0.id == albumID })
        }
    }

    // MARK: - 自动补齐歌词（lrclib.net）

    /// 为专辑中缺少 .lrc 的曲目从 lrclib.net 下载歌词，保存到音频文件同名 .lrc。
    /// 分轨专辑逐首查询；CUE 整轨专辑按专辑名查询整轨歌词。
    func downloadLyrics(for album: AlbumGroup) async {
        guard !lyricsDownloading else { return }
        lyricsDownloading = true
        lyricsDownloadAlbumID = album.id
        lyricsProgress = 0
        defer {
            lyricsDownloading = false
            lyricsDownloadAlbumID = nil
            lyricsProgress = 0
        }

        // 按唯一音频文件分组（CUE 分轨共享同一 url）
        let files = Dictionary(grouping: album.tracks) { $0.url.standardizedFileURL }
        var downloaded = 0
        var skipped = 0
        var failed: [String] = []

        let totalFiles = max(1, files.count)
        var processedFiles = 0
        for (url, tracks) in files {
            defer {
                processedFiles += 1
                lyricsProgress = Double(processedFiles) / Double(totalFiles)
            }
            let lrcURL = url.deletingPathExtension().appendingPathExtension("lrc")
            if FileManager.default.fileExists(atPath: lrcURL.path) {
                skipped += 1
                continue
            }

            let isCUEWhole = tracks.count > 1
            let lrcText: String?
            if isCUEWhole {
                lrcText = await Self.searchWholeAlbum(albumName: album.name,
                                                      artistName: album.artist,
                                                      tracks: tracks)
            } else if let t = tracks.first {
                lrcText = await Self.searchTrack(albumName: t.album, artistName: t.artist,
                                                 trackName: t.title, duration: t.duration)
            } else {
                lrcText = nil
            }

            // 每首之间留 0.25s 间隔（lrclib 对突发请求很敏感）
            try? await Task.sleep(nanoseconds: 250_000_000)

            guard let text = lrcText, !text.isEmpty else {
                failed.append(url.lastPathComponent)
                continue
            }
            do {
                try text.write(to: lrcURL, atomically: true, encoding: .utf8)
                downloaded += 1
            } catch {
                failed.append(url.lastPathComponent)
            }
        }

        // 刷新正在播放的歌词（若属于该专辑；CUE 分轨按 [start, end) 过滤）
        if let cur = currentTrack,
           files.keys.contains(cur.url.standardizedFileURL),
           let fresh = LyricsParser.loadLyrics(for: cur.url) {
            let filtered = Self.slicedLyrics(fresh, for: cur)
            currentTrack = AudioTrack(id: cur.id, url: cur.url, title: cur.title,
                                      artist: cur.artist, album: cur.album,
                                      duration: cur.duration, artwork: cur.artwork,
                                      bitrate: cur.bitrate, sampleRate: cur.sampleRate,
                                      bitDepth: cur.bitDepth, startOffset: cur.startOffset,
                                      lyrics: filtered.isEmpty ? fresh : filtered,
                                      dynamicCoverURL: cur.dynamicCoverURL,
                                      trackNumber: cur.trackNumber)
        }

        var msg = "《\(album.name)》添加歌词：成功 \(downloaded) 首"
        if skipped > 0 { msg += "，已有 \(skipped) 首" }
        if !failed.isEmpty { msg += "，失败 \(failed.count) 首" }
        statusMessage = msg
    }

    /// 全库补齐缺失歌词：逐专辑串行调用 `downloadLyrics(for:)`（遵守 lrclib 速率，不并发轰炸）
    func downloadAllMissingLyrics() async {
        guard !lyricsDownloading else { return }
        let targets = albums.filter { album in
            album.tracks.contains { ($0.lyrics?.isEmpty ?? true) }
        }
        guard !targets.isEmpty else {
            statusMessage = "所有曲目都已有歌词"
            return
        }
        for (i, album) in targets.enumerated() {
            if Task.isCancelled { break }
            statusMessage = "补齐歌词：\(i + 1)/\(targets.count)（《\(album.name)》）"
            await downloadLyrics(for: album)
        }
        statusMessage = "补齐歌词完成：处理 \(targets.count) 张专辑"
    }

    /// 清洗专辑名用于搜索：去 [xxx]/(xxx)/（xxx）括号版本标注与常见版本词
    private static nonisolated func cleanAlbumName(_ name: String) -> String {
        var s = name
        s = s.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"（[^）]*）"#, with: "", options: .regularExpression)
        let words = ["台湾首版", "香港首版", "首版", "限量版", "典藏版", "豪华版", "台版", "港版",
                     "Deluxe", "Remastered", "Expanded", "Special Edition", "Bonus Track"]
        for w in words {
            s = s.replacingOccurrences(of: w, with: "", options: .caseInsensitive)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    /// 单曲查询：专辑+艺术家+曲名精确匹配，无结果时用关键词兜底搜索
    private static nonisolated func searchTrack(albumName: String, artistName: String,
                                                trackName: String, duration: Double) async -> String? {
        let cleanAlbum = Self.cleanAlbumName(albumName)
        var comps = URLComponents(string: "https://lrclib.net/api/search")!
        comps.queryItems = [
            URLQueryItem(name: "track_name", value: trackName),
            URLQueryItem(name: "album_name", value: cleanAlbum),
            URLQueryItem(name: "duration", value: String(Int(duration.rounded()))),
        ]
        if !artistName.isEmpty, artistName != "未知艺术家" {
            comps.queryItems?.append(URLQueryItem(name: "artist_name", value: artistName))
        }
        if let hits = await Self.fetchHits(url: comps.url!), !hits.isEmpty,
           let lrc = Self.bestHit(hits, duration: duration) {
            return lrc
        }
        // 兜底：关键词搜索（专辑名匹配不上时仍能找到）
        var q = trackName
        if !artistName.isEmpty, artistName != "未知艺术家" {
            q = "\(artistName) \(trackName)"
        }
        var comps2 = URLComponents(string: "https://lrclib.net/api/search")!
        comps2.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let hits2 = await Self.fetchHits(url: comps2.url!) else { return nil }
        return Self.bestHit(hits2, duration: duration)
    }

    /// CUE 整轨查询：q 搜索清洗后的专辑名，把每首分轨歌词按 startOffset 平移拼接成整轨 .lrc
    private static nonisolated func searchWholeAlbum(albumName: String, artistName: String,
                                                     tracks: [AudioTrack]) async -> String? {
        let cleanAlbum = Self.cleanAlbumName(albumName)
        var comps = URLComponents(string: "https://lrclib.net/api/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: cleanAlbum)]
        guard let hits = await Self.fetchHits(url: comps.url!), !hits.isEmpty else { return nil }

        let wholeDuration = tracks.map { $0.startOffset + $0.duration }.max() ?? 0
        // 1. 直接命中整轨：仅当存在时长与整轨接近（±30s 内）的同步歌词才视为整轨
        let wholeCandidates = hits.filter { $0.syncedLyrics != nil && !$0.instrumental }
        if let whole = wholeCandidates.min(by: {
            abs(($0.duration ?? 0) - wholeDuration) < abs(($1.duration ?? 0) - wholeDuration)
        }), let d = whole.duration, abs(d - wholeDuration) <= 30 {
            return whole.syncedLyrics
        }

        // 2. 逐曲拼接：每首分轨匹配歌词，时间戳 + startOffset 平移
        var out: [(time: Double, text: String)] = []
        for track in tracks.sorted(by: { $0.startOffset < $1.startOffset }) {
            guard let hit = Self.bestMatch(for: track, in: hits),
                  let synced = hit.syncedLyrics else { continue }
            for line in synced.components(separatedBy: .newlines) {
                guard let m = Self.lrcLineTime(line) else { continue }
                out.append((time: m.time + track.startOffset, text: m.text))
            }
        }
        guard !out.isEmpty else { return nil }
        out.sort { $0.time < $1.time }
        return out.map { String(format: "[%02d:%05.2f]", Int($0.time / 60), $0.time.truncatingRemainder(dividingBy: 60)) + $0.text }
            .joined(separator: "\n")
    }

    /// 分轨标题与 lrclib 命中归一化匹配（忽略大小写/空格/括号/序号/全半角逗号，繁→简）
    private static nonisolated func bestMatch(for track: AudioTrack, in hits: [LRCLibHit]) -> LRCLibHit? {
        let norm: (String) -> String = { s in
            var t = s.lowercased()
            t = t.replacingOccurrences(of: #"^\s*\d+[\.\、\-\s]+"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"[\(\)\[\]（）【】\-_,，.·、'\"“”]+"#, with: "", options: .regularExpression)
            return t.filter { !$0.isWhitespace }
        }
        let target = norm(track.title)
        let candidates = hits.filter { $0.syncedLyrics != nil && !$0.instrumental }
        // 1. 精确（归一化后相等）
        if let hit = candidates.first(where: { norm($0.trackName) == target }) {
            return hit
        }
        // 2. 包含匹配，取时长最接近的
        let contains = candidates.filter {
            let n = norm($0.trackName)
            return n.contains(target) || target.contains(n)
        }
        if let hit = contains.min(by: {
            abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration)
        }) {
            return hit
        }
        // 3. 时长兜底：标题对不上（如繁简差异）时按时长（±15s）选，
        //    且必须与目标标题有共同汉字（防同专辑近似时长歌曲错配）
        let targetChars = Set(target)
        return candidates
            .filter {
                abs(($0.duration ?? 0) - track.duration) < 15 &&
                !Set(norm($0.trackName)).intersection(targetChars).isEmpty
            }
            .min { abs(($0.duration ?? 0) - track.duration) < abs(($1.duration ?? 0) - track.duration) }
    }

    /// 解析 LRC 行 "[mm:ss.xx]文本"，返回时间（秒）与文本
    private static nonisolated func lrcLineTime(_ line: String) -> (time: Double, text: String)? {
        guard let m = line.range(of: #"\[(\d+):(\d+(?:\.\d+)?)\](.*)"#, options: .regularExpression) else { return nil }
        let full = String(line[m])
        guard let colon = full.firstIndex(of: ":") else { return nil }
        let mm = full[full.index(full.startIndex, offsetBy: 1)..<colon]
        guard let close = full.firstIndex(of: "]") else { return nil }
        let ss = full[full.index(after: colon)..<close]
        guard let mInt = Int(mm), let sDouble = Double(ss) else { return nil }
        return (time: Double(mInt) * 60 + sDouble, text: String(full[full.index(after: close)...]))
    }

    /// 从命中中选同步歌词 + 时长最接近的
    private static nonisolated func bestHit(_ hits: [LRCLibHit], duration: Double) -> String? {
        hits.filter { $0.syncedLyrics != nil && !$0.instrumental }
            .min { a, b in
                abs((a.duration ?? 0) - duration) < abs((b.duration ?? 0) - duration)
            }?.syncedLyrics
    }

    private struct LRCLibHit: Decodable {
        let trackName: String
        let artistName: String
        let albumName: String
        let duration: Double?
        let instrumental: Bool
        let syncedLyrics: String?
    }

    /// lrclib 高峰期会大量返回 503（{"name":"ServerOverloaded"}）与 429，
    /// 单次请求成功率只有三成左右 —— 必须退避重试，否则整张专辑「添加歌词」会大面积失败。
    private static nonisolated func fetchHits(url: URL) async -> [LRCLibHit]? {
        let maxAttempts = 7
        for attempt in 0..<maxAttempts {
            var req = URLRequest(url: url)
            req.timeoutInterval = 15
            req.setValue("ShengChao/1.1 (LiquidGlassPlayer)", forHTTPHeaderField: "User-Agent")
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse else { return nil }
                if http.statusCode == 200 {
                    return (try? JSONDecoder().decode([LRCLibHit].self, from: data)) ?? []
                }
                // 404/其他 4xx：请求本身没结果，重试也没用
                if !(http.statusCode == 429 || (500...599).contains(http.statusCode)) {
                    return http.statusCode == 404 ? [] : nil
                }
            } catch {
                // 网络错误同样重试
            }
            guard attempt + 1 < maxAttempts else { break }
            // 0.5s 起递增、封顶 2.5s 的退避
            let backoff = min(2.5, (Double(attempt) + 1) * 0.5)
            try? await Task.sleep(nanoseconds: UInt64(backoff * 1_000_000_000))
        }
        return nil
    }

    func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - 收藏

    func favoriteKey(for track: AudioTrack) -> String {
        "\(track.url.standardizedFileURL.path)|\(track.startOffset)"
    }

    func isFavorite(_ track: AudioTrack) -> Bool {
        favoriteKeys.contains(favoriteKey(for: track))
    }

    func toggleFavorite(_ track: AudioTrack) {
        let key = favoriteKey(for: track)
        if favoriteKeys.contains(key) {
            favoriteKeys.remove(key)
        } else {
            favoriteKeys.insert(key)
        }
        UserDefaults.standard.set(Array(favoriteKeys), forKey: "favoriteTracks")
    }

    var favoriteTracks: [AudioTrack] {
        tracks.filter { favoriteKeys.contains(favoriteKey(for: $0)) }
    }

    // MARK: - 播放列表

    func createPlaylist(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        playlists.append(Playlist(name: trimmed, trackKeys: []))
        savePlaylists()
    }

    func deletePlaylist(_ playlist: Playlist) {
        playlists.removeAll { $0.id == playlist.id }
        if selectedPlaylist?.id == playlist.id {
            selectedPlaylist = nil
        }
        savePlaylists()
    }

    func addToPlaylist(_ track: AudioTrack, _ playlist: Playlist) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        let key = favoriteKey(for: track)
        if !playlists[idx].trackKeys.contains(key) {
            playlists[idx].trackKeys.append(key)
            savePlaylists()
        }
    }

    func removeFromPlaylist(_ track: AudioTrack, _ playlist: Playlist) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlist.id }) else { return }
        let key = favoriteKey(for: track)
        playlists[idx].trackKeys.removeAll { $0 == key }
        savePlaylists()
    }

    func isInPlaylist(_ track: AudioTrack, _ playlist: Playlist) -> Bool {
        playlist.trackKeys.contains(favoriteKey(for: track))
    }

    func tracks(in playlist: Playlist) -> [AudioTrack] {
        let keys = Set(playlist.trackKeys)
        return tracks.filter { keys.contains(favoriteKey(for: $0)) }
    }

    private func savePlaylists() {
        if let data = try? JSONEncoder().encode(playlists) {
            UserDefaults.standard.set(data, forKey: "playlists")
        }
    }
}

/// 专辑夹展开动画：每张封面从起点矩形插值到终点矩形（同一个视图，全程不换对象）
struct AlbumFlightItem: Identifiable {
    let id: String          // 专辑稳定键
    let artwork: NSImage?
    let name: String
    var from: CGRect
    var to: CGRect?
    /// 起点 / 终点的倾角（图标里那一叠是斜的，飞到网格时回正）
    var fromRotation: Double = 0
    var toRotation: Double = 0
}

struct AlbumFlight: Identifiable {
    let id = UUID()
    var folderID: UUID
    var items: [AlbumFlightItem]
    var flying: Bool = false
}
