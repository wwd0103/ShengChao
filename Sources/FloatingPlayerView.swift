import SwiftUI
import AppKit

// MARK: - 主窗口显隐（用 NSWindow，比 dismissWindow 更可靠）

enum WindowManager {
    /// 悬浮窗打开时的即时隐藏：**同步**执行，不排到下一轮 runloop。
    /// 否则同一次事务里的 3D 封面首帧渲染/深度加载会把排队的 orderOut 往后挤，
    /// 表现为「打开悬浮窗时主界面慢一拍才消失」。（必须在主线程调用）
    static func hideMainWindowNow() {
        for window in NSApplication.shared.windows {
            if window.title == "悬浮窗" || window.level == .floating { continue }
            window.orderOut(nil)
        }
    }

    /// 悬浮窗关闭时恢复主窗口：同样**同步**执行（与同步隐藏配对，保证时序确定）。
    static func showMainWindowNow() {
        for window in NSApplication.shared.windows {
            if window.title == "悬浮窗" || window.level == .floating { continue }
            window.makeKeyAndOrderFront(nil)
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// 悬浮窗是否仍然可见（关闭路径的复核依据）
    static func isFloatingWindowVisible() -> Bool {
        NSApplication.shared.windows.contains { $0.title == "悬浮窗" && $0.isVisible }
    }
}

// MARK: - 窗口配置（透明背景 + 无标题栏 + 可拖动）

final class FloatingWindowConfiguratorView: NSView {
    var onAttach: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = self.window else { return }
        // 立即配置：透明属性必须在窗口首帧合成前生效，
        // 否则玻璃首帧按「不透明窗口」合成、磨砂背景采不到 → 首次打开看起来没有模糊（二次打开才正常）
        onAttach?(window)
        // 再延迟复核一次：改动 styleMask 会触发 SwiftUI 重建窗口（实测 configure 期间视图 detach→attach），
        // 重建后需确保窗口配置仍然生效
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            self.onAttach?(window)
        }
    }
}

struct FloatingWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> FloatingWindowConfiguratorView {
        let view = FloatingWindowConfiguratorView()
        view.onAttach = { window in
            Self.configure(window)
        }
        return view
    }

    func updateNSView(_ nsView: FloatingWindowConfiguratorView, context: Context) {}

    static func configure(_ window: NSWindow) {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // 禁止窗口恢复：悬浮窗不应在下次启动时被自动重开（否则表现为「一启动就出现悬浮窗」）
        window.isRestorable = false
        // 拖动由 SwiftUI 手势自己实现（见 windowDragGesture），
        // 关掉系统"背景拖动"，否则点按钮时窗口会被顺带拖走
        window.isMovableByWindowBackground = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // 关键：不要移除 .titled —— 真正的无边框窗口里，SwiftUI 会把 .clear 玻璃
        // 降级成 behind-window 模糊（背景糊成一片）。
        // 交给场景的 .windowStyle(.hiddenTitleBar) 处理即可：内容铺满、无额外高度。
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.level = .floating
        forceMaterialActive(in: window)
        NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { _ in forceMaterialActive(in: window) }
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { _ in forceMaterialActive(in: window) }
    }

    /// 系统材质在窗口失焦时会自动切成"非活动外观"（发灰、变糊）。
    /// 这里把窗口里所有 NSVisualEffectView 的 state 固定成 .active，
    /// 让玻璃在任何焦点状态下都保持同一套质感与折射。
    static func forceMaterialActive(in window: NSWindow) {
        guard let root = window.contentView else { return }
        func walk(_ v: NSView) {
            if let fx = v as? NSVisualEffectView {
                fx.state = .active
                fx.isEmphasized = true
            }
            v.subviews.forEach(walk)
        }
        walk(root)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { walk(root) }
    }
}

// MARK: - 悬浮迷你播放器

// 非 key 窗口也能可靠触发的 hover 检测（NSTrackingArea + .activeAlways）
final class HoverTrackingView: NSView {
    var onHoverChange: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = trackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingArea = ta
    }

    override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
}

struct HoverDetector: NSViewRepresentable {
    var onHoverChange: (Bool) -> Void

    func makeNSView(context: Context) -> HoverTrackingView {
        let v = HoverTrackingView()
        v.onHoverChange = onHoverChange
        return v
    }

    func updateNSView(_ nsView: HoverTrackingView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }
}

struct FloatingPlayerView: View {
    @ObservedObject private var library = AudioLibrary.shared
    @AppStorage("nightMode") private var nightMode = true
    @AppStorage("floatingOpen") private var floatingOpen = false
    @AppStorage("dynamicCoverEnabled") private var dynamicCoverEnabled = true
    @AppStorage("cover3DEnabled") private var cover3DEnabled = false
    @AppStorage("karaokeEnabled") private var karaokeEnabled = true
    @AppStorage("floatingLyricsEnabled") private var floatingLyrics = false
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var hoveringClose = false
    @State private var appActive = NSApp.isActive
    @State private var dragOrigin: NSPoint?
    @State private var dragMouseStart: NSPoint?
    private var theme: AppTheme { nightMode ? .night : .day }

    /// 当前行在整窗中的纵向锚点：0.33 × 344 ≈ 113pt，保持原来 200pt 方块里的视觉位置，
    /// 让上下都有模糊歌词延伸（上方约 113pt，下方约 231pt）
    private let lyricAnchor = UnitPoint(x: 0.5, y: 0.33)

    /// 拖动窗口：封面区/标题区可用（按钮区不受影响）
    ///
    /// 用屏幕坐标（NSEvent.mouseLocation）自己算偏移：
    /// SwiftUI 手势的 `.global` 是窗口坐标系，窗口一动原点跟着动，会形成反馈回路 → "不跟鼠标"。
    private var windowDragGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { _ in
                guard let win = Self.floatingWindow() else { return }
                let mouse = NSEvent.mouseLocation
                if dragOrigin == nil { dragOrigin = win.frame.origin }
                if dragMouseStart == nil { dragMouseStart = mouse }
                guard let origin = dragOrigin, let startMouse = dragMouseStart else { return }
                win.setFrameOrigin(NSPoint(x: origin.x + (mouse.x - startMouse.x),
                                           y: origin.y + (mouse.y - startMouse.y)))
            }
            .onEnded { _ in
                dragOrigin = nil
                dragMouseStart = nil
            }
    }

    private static func floatingWindow() -> NSWindow? {
        NSApplication.shared.windows.first { $0.title == "悬浮窗" }
    }

    /// 与主窗口播放栏同一套材质：超透明玻璃 + 32% 黑（两种模式都一样）
    /// 注意：不要在这里用 .regular —— 那是磨砂材质，会把桌面糊掉
    private var glass: Glass {
        .clear.tint(Color.black.opacity(0.32))
    }

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                if !floatingLyrics {
                    Group {
                        if cover3DEnabled, let art = library.currentTrack?.artwork {
                            // 3D 封面（与主窗口同款管线：深度缓存→推理→视差）
                            // .id 按专辑文件夹强制重建，避免 SwiftUI 复用导致深度图残留
                            ParallaxCover3DView(cover: art,
                                                albumFolder: library.currentTrack?.url.deletingLastPathComponent())
                                .id(library.currentTrack?.url.deletingLastPathComponent().path ?? "no-folder")
                        } else if dynamicCoverEnabled, let dyn = library.currentTrack?.dynamicCoverURL {
                            DynamicCoverView(url: dyn)
                        } else {
                            CoverArtwork(artwork: library.currentTrack?.artwork,
                                         fallbackName: library.currentTrack?.title ?? "music",
                                         size: 52)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(width: 200, height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())          // 视频层是 NSView，需显式给出命中区域
            .gesture(windowDragGesture)
            .animation(.easeInOut(duration: 0.18), value: floatingLyrics)

            VStack(spacing: 2) {
                Text(library.currentTrack?.title ?? "未在播放")
                    .font(.title3)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                Text(library.currentTrack.map { $0.artist } ?? "选择一首歌开始播放")
                    .font(.callout)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
            .gesture(windowDragGesture)

            HStack(spacing: 24) {
                Button { library.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 46, height: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library.tracks.isEmpty)

                Button { library.togglePlay() } label: {
                    Image(systemName: library.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title.weight(.bold))
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 60, height: 60)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library.currentTrack == nil)

                Button { library.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 46, height: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(library.tracks.isEmpty)
            }
        }
        .padding(12)
        .frame(width: 224)
        // 歌词模式：歌词层铺满整个悬浮窗（含标题/按钮区域），上下多出的部分按距离模糊
        .background {
            if floatingLyrics {
                ZStack {
                    floatingLyricsBox
                    // 上下渐变压暗：保证顶部按钮与底部标题/控件的可读性
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.28), location: 0.00),
                        .init(color: .clear, location: 0.16),
                        .init(color: .clear, location: 0.58),
                        .init(color: .black.opacity(0.52), location: 1.00)
                    ], startPoint: .top, endPoint: .bottom)
                    .allowsHitTesting(false)
                }
                .transition(.opacity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        // 激活：用系统玻璃（质感 + 折射）
        // 失焦：系统会把玻璃换成灰色实心板，所以切成"静态同款"外观，
        //       避免观感突变（玻璃参数本身不改）
        .glassEffect(appActive ? glass : .identity, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .background {
            if !appActive {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(Color.black.opacity(0.32))
            }
        }
        .overlay {
            if !appActive {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.34), .white.opacity(0.06), .white.opacity(0.20)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            closeButton
        }
        .overlay(alignment: .topTrailing) {
            lyricsToggleButton
        }
        .background(FloatingWindowConfigurator())

        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            appActive = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            appActive = false
        }
        .onAppear {
            floatingOpen = true
            appActive = NSApp.isActive
            // 先切界面：同步隐藏主窗口（不排队，避免被 3D 首帧渲染挤到后面 → 主界面慢一拍消失）
            WindowManager.hideMainWindowNow()
            // 悬浮窗打开（主窗口已隐藏）→ 暂停背景旋转，避免不可见空转
            BackgroundRotation.shared.update(playing: library.isPlaying,
                                             energySaving: UserDefaults.standard.bool(forKey: "energySaving"),
                                             floatingOpen: true)
            // 3D 封面开启期间启用全局鼠标轮询（app 非激活时视差也能跟随鼠标）；
            // 歌词模式下封面不渲染 → 不用轮询
            ParallaxStore.shared.setGlobalTracking(cover3DEnabled && !floatingLyrics)
        }
        .onChange(of: cover3DEnabled) { _, on in
            // 悬浮窗开着时切换 3D 开关：同步启停全局鼠标轮询
            ParallaxStore.shared.setGlobalTracking(on && !floatingLyrics)
        }
        .onChange(of: floatingLyrics) { _, on in
            // 切到歌词：封面视图被移除 → 停掉全局轮询省电；切回封面：按 3D 开关恢复
            ParallaxStore.shared.setGlobalTracking(cover3DEnabled && !on)
        }
        .onDisappear {
            floatingOpen = false
            ParallaxStore.shared.setGlobalTracking(false)
            // 悬浮窗关闭（主窗口恢复可见）→ 按播放/节能状态恢复旋转
            BackgroundRotation.shared.update(playing: library.isPlaying,
                                             energySaving: UserDefaults.standard.bool(forKey: "energySaving"),
                                             floatingOpen: false)
            // 延迟 + 复核再恢复主窗口：SwiftUI 视图存在瞬时重建（appear→disappear→appear，实测 ~40ms），
            // 若立即 show 会先闪一下主窗口再被隐藏；以「悬浮窗是否真的还可见」为准（比状态标记可靠）
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                guard !WindowManager.isFloatingWindowVisible() else { return }
                WindowManager.showMainWindowNow()
            }
        }
    }

    // MARK: - 悬浮窗歌词（封面区域 200×200）

    private var lyricsToggleButton: some View {
        Image(systemName: floatingLyrics ? "photo" : "text.alignleft")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(theme.primaryText)
            .frame(width: 24, height: 24)
            .glassEffect(appActive ? glass : .identity, in: Circle())
            .background {
                if !appActive { Circle().fill(Color.black.opacity(0.38)) }
            }
            .contentShape(Circle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) { floatingLyrics.toggle() }
            }
            .help(floatingLyrics ? "显示封面" : "显示歌词")
            .padding(12)
    }

    /// 歌词区：与大封面歌词面板**同一套动效**（逐行占位层 + 交叉缩放过渡 + 波次位移/延迟 + 自动滚动），
    /// 只有字号与行间距按 200pt 方块缩放；波次上浮幅度调小（4pt/级 vs 主界面 13pt）。
    private var floatingLyricsBox: some View {
        GeometryReader { geo in
            let unit = geo.size.width / 224.0
            let lines = library.currentTrack?.lyrics ?? []

            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 6 * unit) {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            floatingLyricRow(index: index, line: line, unit: unit)
                        }
                    }
                    .padding(.horizontal, 10 * unit)
                    // 首尾各留整屏高度的一半：这样第一句/最后一句也能被 scrollTo 精确居中
                    // （原来留 (高度-行高)/2，遇到两行折行的当前行时首句会偏下约半行）
                    .padding(.vertical, geo.size.height / 2)
                }
                // 注意：不要加 .scrollDisabled(true) —— 它会连 scrollTo 一起禁掉（实测首句永远停在顶部）
                .onChange(of: currentLyricIndex) { _ in
                    // 与主界面一致：先让布局落地，再按新布局滚（避免稳定偏下）
                    let target = currentLyricIndex
                    DispatchQueue.main.async {
                        withAnimation(.spring(response: 0.46, dampingFraction: 0.78, blendDuration: 0.1)) {
                            proxy.scrollTo(target, anchor: lyricAnchor)
                        }
                    }
                }
                .onAppear {
                    proxy.scrollTo(currentLyricIndex, anchor: lyricAnchor)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                        proxy.scrollTo(currentLyricIndex, anchor: lyricAnchor)
                    }
                }
            }
            .overlay {
                if lines.isEmpty {
                    Text(library.currentTrack == nil ? "未在播放" : "暂无歌词")
                        .font(.system(size: 12 * unit))
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize()   // 否则会被 ScrollView 的窄宽度提案压成一字一行
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    /// 单行：结构与大封面 lyricsPanel 里的一行完全对应（占位层定尺寸 + 非当前层 / 当前层交叉过渡），
    /// 差别只有字号、行距、以及波次幅度。
    @ViewBuilder
    private func floatingLyricRow(index: Int, line: LyricsLine, unit: CGFloat) -> some View {
        let isCurrent = index == currentLyricIndex
        let gap = index - currentLyricIndex
        let d = min(abs(gap), 8)
        // 歌词层铺满整窗后，可视范围从 ±2 扩大到 ±9 句；越远越糊
        let isVisible = abs(gap) <= 9
        // 上浮位移（原样恢复）：距离越远上浮越多，主界面 13 → 悬浮窗 4
        let cascade = CGFloat(d) * 4 * unit * (gap >= 0 ? 1 : -1)
        let cascadeScale = 1.0 - Double(d) * 0.012
        let cascadeDelay = Double(d) * 0.06
        let currentSize = 19 * unit      // 当前行（原 17）
        let otherSize = 14 * unit        // 相邻行（原 12）
        // 延伸部分依旧模糊：距离 1 → 0.8pt；之后 2.0 起逐级加深，上限 4.6
        let blurRadius = (d == 1 ? 0.8 : min(2.0 + 0.45 * Double(max(0, d - 2)), 4.6)) * unit
        let textOpacity = d == 1 ? 0.55 : max(0.32 - 0.022 * Double(max(0, d - 2)), 0.10)

        ZStack(alignment: .leading) {
            // 占位层：只决定尺寸，不可见，切换瞬间到位（不参与动画）
            Text(line.text)
                .font(.system(size: isCurrent ? currentSize : otherSize,
                              weight: isCurrent ? .semibold : .regular))
                .opacity(0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transaction { $0.animation = nil }

            if !isCurrent {
                Text(line.text)
                    .font(.system(size: otherSize))
                    .foregroundStyle(.white.opacity(textOpacity))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .blur(radius: blurRadius)
                    .transition(.opacity.combined(with: .scale(scale: 1.08, anchor: .leading))
                        .animation(.spring(response: 0.45, dampingFraction: 0.70)))
            }

            if isCurrent {
                Group {
                    if karaokeEnabled {
                        KaraokeLineView(text: line.text,
                                        fontSize: currentSize,
                                        weight: .semibold,
                                        lineStart: line.time,
                                        lineEnd: lineEndTime(index),
                                        startOffset: library.currentTrack?.startOffset ?? 0,
                                        lyricOffset: library.lyricOffset,
                                        isPlaying: library.isPlaying,
                                        highlight: library.albumPalette.lyricBright,
                                        highlightLift: 0)
                    } else {
                        Text(line.text)
                            .font(.system(size: currentSize, weight: .semibold))
                            .foregroundStyle(library.albumPalette.lyricBright)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .lineLimit(3)
                .transition(.opacity.combined(with: .scale(scale: 0.50, anchor: .leading))
                    .animation(.spring(response: 0.52, dampingFraction: 0.62)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(isVisible ? 1 : 0)
        .animation(.spring(response: 0.42, dampingFraction: 0.72), value: isCurrent)
        .offset(y: cascade)
        .scaleEffect(cascadeScale, anchor: .leading)
        .animation(.spring(response: 0.62, dampingFraction: 0.52).delay(cascadeDelay), value: currentLyricIndex)
        .id(index)
    }

    /// 与主界面 lyricsPanel.currentLyricIndex 完全相同的定位规则（0.5s 提前量 + 分轨偏移 + 用户微调）
    private var currentLyricIndex: Int {
        guard let lines = library.currentTrack?.lyrics, !lines.isEmpty else { return 0 }
        let t = library.currentTime + (library.currentTrack?.startOffset ?? 0) + 0.5 + library.lyricOffset
        var idx = 0
        for (i, l) in lines.enumerated() where l.time <= t { idx = i }
        return idx
    }

    private func lineEndTime(_ index: Int) -> Double {
        guard let lines = library.currentTrack?.lyrics, index < lines.count else { return 0 }
        if index + 1 < lines.count { return lines[index + 1].time }
        return lines[index].time + 4.0
    }

    private var closeButton: some View {
        Button {
            floatingOpen = false
            dismissWindow(id: "floating")
        } label: {
            Circle()
                .fill(Color(red: 1.0, green: 0.373, blue: 0.341))
                .frame(width: 12, height: 12)
                .overlay(
                    Image(systemName: "xmark")
                        .font(.system(size: 6.5, weight: .bold))
                        .foregroundStyle(Color(red: 0.42, green: 0.05, blue: 0.05))
                )
                .opacity(hoveringClose ? 1 : 0)
        }
        .buttonStyle(.plain)
        .frame(width: 28, height: 28)
        .background(HoverDetector { hoveringClose = $0 })
        .animation(.easeInOut(duration: 0.15), value: hoveringClose)
        .padding(12)
        .help("关闭悬浮窗")
    }
}

/// 透明拖动把手：按下即交给系统执行窗口拖动（performDrag），全程跟手
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> DragHandleNSView { DragHandleNSView() }
    func updateNSView(_ nsView: DragHandleNSView, context: Context) {}
}

final class DragHandleNSView: NSView {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }
}
