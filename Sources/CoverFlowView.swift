import SwiftUI
import AppKit

/// 封面流（Cover Flow）：横向 3D 封面带，铺满窗口左右
///
/// 交互：
/// - 触控板双指旋转：顺时针 → 封面带向右滚（回到前一张）；逆时针 → 向左滚
/// - 横向滑动 / 滚轮：同样驱动位移
/// - 松手吸附到最近一张，每次跨过一张触发一次触控板震动
struct CoverFlowView: View {
    @ObservedObject var library: AudioLibrary
    var hero: Namespace.ID

    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    /// 当前居中项（浮点，用来做连续位移）
    @State private var position: Double = 0
    /// 最近一次触发过震动/吸附的整数索引
    @State private var lastIntegerIndex: Int = 0
    @State private var snapTask: Task<Void, Never>?
    /// 累积的滚动量（达到阈值才切换一张）
    @State private var accumulated: Double = 0
    /// 单步动画进行中：期间忽略输入，避免连跳
    @State private var stepping = false
    /// 触发一次切换所需的滚动量（单位：张）
    private let stepThreshold: Double = 0.35
    /// 最近一次输入时间 / 平滑后的速度（张/秒）
    @State private var lastAngle: Double = 0
    @State private var angleAccum: Double = 0
    @State private var lastCircleTime: TimeInterval = 0
    @State private var scrollMonitor: Any?
    @State private var lastInputTime: TimeInterval = 0
    @State private var velocity: Double = 0

    /// 灵敏度：每 1° 旋转位移多少张封面
    private let degreesPerCover: Double = 1.0 / 0.55
    /// 顺时针方向符号（若方向反了改成 -1）
    private let clockwiseSign: Double = 1.0

    private var entries: [AlbumEntry] { library.displayEntries }

    var body: some View {
        GeometryReader { geo in
            let W = geo.size.width
            let H = geo.size.height
            let side = min(H * 0.54, W * 0.250)
            let spacing = side * 0.62

            VStack(alignment: .leading, spacing: 0) {
                // 标题行：保持与侧边栏右侧对齐（封面带本身是满幅的）
                VStack(alignment: .leading, spacing: 4) {
                    Text("专辑")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(theme.primaryText)
                    Text("\(library.albums.count) 张专辑 · \(library.tracks.count) 首歌曲")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.tertiaryText)
                }
                .padding(.leading, 240)
                .padding(.top, 6)

                flowStage(W: W, H: H, side: side, spacing: spacing)
            }
        }
    }

    @ViewBuilder
    private func flowStage(W: CGFloat, H: CGFloat, side: CGFloat, spacing: CGFloat) -> some View {
        ZStack {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                // 位移与转角都跟着连续位置走：一开始滑动，左右两侧就立刻开始倾斜转动
                let offset = Double(index) - position
                if abs(offset) <= 3.4 {
                    coverCard(entry: entry, index: index, side: side)
                        .frame(width: side, height: side)
                        .rotation3DEffect(
                            .degrees(-offset * 28),
                            axis: (x: 0, y: 1, z: 0),
                            anchor: .center,
                            perspective: 0.55
                        )
                        .scaleEffect(max(0.62, 1 - abs(offset) * 0.07))
                        .brightness(-min(abs(offset) * 0.075, 0.45))
                        .offset(x: offset * spacing)
                        .zIndex(100 - abs(offset))
                }
            }
            if entries.indices.contains(Int(position.rounded())) {
                let entry = entries[Int(position.rounded())]
                VStack(spacing: 3) {
                    Text(displayName(of: entry))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    Text(displayArtist(of: entry))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.tertiaryText)
                        .lineLimit(1)
                }
                .offset(y: side / 2 + 22)
                .allowsHitTesting(false)
            }
        }
        .frame(width: W, height: H)
        .contentShape(Rectangle())
        .onAppear {
            // 恢复上次停留的位置（进出专辑后不会跳回开头）
            if library.coverFlowPosition > 0.001 {
                position = min(library.coverFlowPosition, Double(max(0, entries.count - 1)))
                lastIntegerIndex = Int(position.rounded())
            }
            installCircleMonitor()
        }
        .onDisappear {
            library.coverFlowPosition = position
            if let m = scrollMonitor { NSEvent.removeMonitor(m) }
            scrollMonitor = nil
        }
        .clipped()
        .offset(y: -52)
    }

    // MARK: 单张封面

    @ViewBuilder
    private func coverCard(entry: AlbumEntry, index: Int, side: CGFloat) -> some View {
        let isCenter = Int(round(position)) == index
        ZStack(alignment: .bottomTrailing) {
            switch entry {
            case .album(let album):
                CoverArtwork(artwork: album.artwork, fallbackName: album.name, size: 60)
                    .aspectRatio(1, contentMode: .fill)
                    .frame(width: side, height: side)
                    .clipped()
                    .overlay(alignment: .leading) {
                        // 专辑名只在居中时显示在封面下方
                    }
            case .folder(_, let members):
                FolderStackThumb(members: members)
            }

            if isCenter {
                Button {
                    playEntry(entry)
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.black.opacity(0.85))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(.white.opacity(0.92)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(12)
                .zIndex(10)
            }
        }
        .frame(width: side, height: side)      // 强制 1:1
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 22, y: 14)
        .contentShape(Rectangle())
        .onTapGesture {
            if isCenter {
                open(entry)
            } else {
                snap(to: Double(index))
            }
        }
        .contextMenu {
            if case .album(let album) = entry {
                Button { library.chooseCustomArtwork(for: album.id) } label: { Label("更换封面…", systemImage: "photo") }
                Button { Task { await library.downloadLyrics(for: album) } } label: { Label("下载歌词", systemImage: "text.quote") }
                Button { library.playAlbum(album) } label: { Label("播放专辑", systemImage: "play.fill") }
            }
        }
    }

    private func displayName(of entry: AlbumEntry) -> String {
        switch entry {
        case .album(let a): return a.name
        case .folder(let f, _): return f.name
        }
    }

    private func displayArtist(of entry: AlbumEntry) -> String {
        switch entry {
        case .album(let a): return a.artist.isEmpty ? "未知艺术家" : a.artist
        case .folder(_, let members): return "\(members.count) 张专辑"
        }
    }

    /// 右下角播放按钮：直接播放这张专辑（专辑夹则播放其中第一张）
    private func playEntry(_ entry: AlbumEntry) {
        switch entry {
        case .album(let a):
            library.playAlbum(a)
        case .folder(_, let members):
            if let first = members.first { library.playAlbum(first) }
        }
    }

    private func open(_ entry: AlbumEntry) {
        switch entry {
        case .album(let album): library.selectedAlbum = album
        case .folder(let folder, _): library.selectedFolder = folder
        }
    }

    // MARK: 吸附与震动

    private func snap(to target: Double) {
        let clamped = max(0, min(Double(entries.count - 1), target))
        withAnimation(.spring(response: 0.42, dampingFraction: 0.78)) {
            position = clamped
        }
        ensureHapticForPosition()
    }

    /// 跨过整张封面时触发一次触控板震动
    private func ensureHapticForPosition() {
        let idx = Int(position.rounded())
        guard idx != lastIntegerIndex else { return }
        lastIntegerIndex = idx
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    // MARK: 输入监听（旋转手势 / 横向滚动）

    /// 双指在触控板上画圈：把滚动事件的向量方向当作"指针角度"，
    /// 角度持续朝同一方向扫过 = 圆周手势。横向滑动角度不变，不会误触发。
    private func installCircleMonitor() {
        if let m = scrollMonitor { NSEvent.removeMonitor(m) }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { event in
            // 播放列表面板打开时，指针在其范围内的滚动交给面板，不影响封面流
            if library.queuePanelOpen, let win = event.window {
                let p = event.locationInWindow
                let topY = win.frame.height - p.y
                let panel = CGRect(x: win.frame.width - 296, y: 56,
                                   width: 296, height: win.frame.height - 56 - 110)
                if panel.contains(CGPoint(x: p.x, y: topY)) { return event }
            }

            let dx = Double(event.scrollingDeltaX)
            let dy = Double(event.scrollingDeltaY)
            guard abs(dx) + abs(dy) > 0.5 else { return event }

            let now = ProcessInfo.processInfo.systemUptime
            // 向量角：屏幕坐标 y 向下，顺时针扫过时角度递增
            let a = atan2(dy, dx)
            if now - lastCircleTime < 0.28 {
                var d = a - lastAngle
                while d > .pi { d -= 2 * .pi }
                while d < -.pi { d += 2 * .pi }
                angleAccum += d
            } else {
                angleAccum = 0
            }
            lastAngle = a
            lastCircleTime = now

            let threshold = 1.1          // ≈ 63° 的圆周行程触发一次
            if abs(angleAccum) >= threshold {
                // 顺时针（角度递增）→ 封面带向右 → 索引减小
                let direction: Double = angleAccum > 0 ? 1 : -1
                angleAccum = 0
                step(by: direction, speed: 0)
                return nil
            }
            return event
        }
    }

    private func apply(delta: Double) {
        // 动画进行中不接受新输入：保证"一次滑动 = 一次完整切换"
        guard !stepping, !entries.isEmpty else { return }

        let now = ProcessInfo.processInfo.systemUptime
        var dt = now - lastInputTime
        if dt > 0.25 || dt <= 0 { velocity = 0; dt = 0.016 }   // 停顿后重新计速
        lastInputTime = now
        // 指数平滑，避免单次抖动主导速度
        velocity = velocity * 0.6 + (delta / dt) * 0.4

        accumulated += delta
        guard abs(accumulated) >= stepThreshold else { return }

        let direction: Double = accumulated > 0 ? 1 : -1
        accumulated = 0
        step(by: direction, speed: abs(velocity))
    }

    /// 单步切换：动画时长与跨越张数都随滑动速度变化，并震动一次
    private func step(by direction: Double, speed rawSpeed: Double) {
        let base = position.rounded()

        // 速度 → 跳几张 / 动画多快
        let skip: Double = rawSpeed > 7 ? 3 : (rawSpeed > 3.5 ? 2 : 1)
        let factor = min(max(rawSpeed / 2.0, 0.7), 3.2)          // 0.7×（慢）… 3.2×（快）
        let response = max(0.16, 0.42 / factor)
        let damping = rawSpeed > 3.5 ? 0.88 : 0.78                // 快滑时少回弹

        let target = max(0, min(Double(entries.count - 1), base + direction * skip))
        guard target != position else { return }

        stepping = true
        withAnimation(.spring(response: response, dampingFraction: damping)) {
            position = target
        }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)

        DispatchQueue.main.asyncAfter(deadline: .now() + response + 0.08) {
            stepping = false
        }
    }
}

// MARK: - 专辑夹缩略（三张堆叠）

struct FolderStackThumb: View {
    let members: [AlbumGroup]

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let arts = Array(members.prefix(3).reversed())
            ZStack {
                ForEach(Array(arts.enumerated()), id: \.offset) { i, album in
                    let layer = arts.count - 1 - i
                    CoverArtwork(artwork: album.artwork, fallbackName: album.name, size: 40)
                        .frame(width: side, height: side)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .offset(x: CGFloat(layer) * side * 0.038,
                                y: CGFloat(layer) * -side * 0.030)
                }
                if members.count > 1 {
                    Text("\(members.count) 张")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(8)
                }
            }
        }
    }
}

// MARK: - 手势捕获视图（AppKit 才能收到双指旋转）

struct FlowGestureCatcher: NSViewRepresentable {
    var onRotate: (CGFloat) -> Void
    var onScrollX: (CGFloat) -> Void
    var onTap: (CGFloat) -> Void      // 传点击处的相对 x（0…1）

    func makeNSView(context: Context) -> GestureCatcherView {
        let v = GestureCatcherView()
        v.onRotate = onRotate
        v.onScrollX = onScrollX
        v.onTap = onTap
        return v
    }

    func updateNSView(_ v: GestureCatcherView, context: Context) {
        v.onRotate = onRotate
        v.onScrollX = onScrollX
        v.onTap = onTap
    }
}

final class GestureCatcherView: NSView {
    var onRotate: ((CGFloat) -> Void)?
    var onScrollX: ((CGFloat) -> Void)?
    var onTap: ((CGFloat) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func rotate(with event: NSEvent) {
        onRotate?(CGFloat(event.rotation))
    }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            onScrollX?(event.scrollingDeltaX)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0 else { return }
        onTap?(p.x / bounds.width)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil      // 不吃任何鼠标事件：按钮/封面照常可点，只作为 first responder 接手势
    }
}
