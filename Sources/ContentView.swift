import SwiftUI
import Combine
import AppKit
import AVFoundation

// MARK: - 主题（白天/夜晚）

enum AppTheme {
    case night, day

    var isDay: Bool { self == .day }

    var primaryText: Color { .white }
    var secondaryText: Color { .white.opacity(0.60) }
    var tertiaryText: Color { .white.opacity(0.45) }
    var glass: Glass {
        isDay ? .regular : .clear
    }

    /// 播放栏 / 播放列表用的玻璃：白天模式在超透明玻璃上加一层深色，
    /// 做成"深色液态玻璃"，避免通透到看不清字
    var barGlass: Glass {
        isDay ? .regular : .clear.tint(Color.black.opacity(0.32))
    }
    var selectionFill: Color { Color.white.opacity(0.16) }
    var fieldFill: Color { Color.white.opacity(0.10) }
}

// MARK: - 液态玻璃开关（开=蓝，关=灰）

/// 自定义开关：完全自绘（轨道 + 滑块），颜色 100% 可控，
/// 开=蓝渐变、关=灰渐变，点击带弹簧动画，与液态玻璃风格统一。
struct GlassToggle<Label: View>: View {
    @Binding var isOn: Bool
    var help: String = ""
    @ViewBuilder var label: Label

    var body: some View {
        HStack(spacing: 8) {
            label
            GlassSwitchKnob(isOn: isOn)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                isOn.toggle()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(help.isEmpty ? "开关" : help)
        .accessibilityValue(isOn ? "开" : "关")
        .help(help)
    }
}

extension GlassToggle where Label == EmptyView {
    init(isOn: Binding<Bool>, help: String = "") {
        self._isOn = isOn
        self.help = help
        self.label = EmptyView()
    }
}

/// 自绘开关外观：40×22 轨道 + 16pt 白色滑块，开=蓝渐变、关=灰渐变
private struct GlassSwitchKnob: View {
    let isOn: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            // 轨道
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: isOn
                            ? [Color(red: 0.35, green: 0.62, blue: 1.0),
                               Color(red: 0.05, green: 0.35, blue: 0.95)]
                            : [Color(white: 0.58), Color(white: 0.42)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            // 滑块
            Circle()
                .fill(.white)
                .frame(width: 16, height: 16)
                .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                .padding(3)
                .offset(x: isOn ? 18 : 0)
        }
        .frame(width: 40, height: 22, alignment: .leading)
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = AppTheme.night
}

extension EnvironmentValues {
    var theme: AppTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

// MARK: - 记录播放栏小封面全局位置（大封面 Hero 动画的起点）

final class CoverFrameStore: ObservableObject {
    static let shared = CoverFrameStore()
    @Published var smallCoverFrame: CGRect = .zero
}

// 大封面 Hero 动画时长（原 4s，提速 9.2 倍）
private let coverAnimationDuration: Double = 4.0 / 9.2

// 大封面 Hero 的「末尾回弹」：
// 位移仍用 easeInOut（不越过端点，关到播放栏小封面时贴边不会被 clipped 切掉），
// 缩放单独挂弹簧：dampingFraction < 1 → 到位后轻微过冲再回落。
// response 0.46s ≈ 一个振荡周期。打开 0.65 → 首次过冲约 6.8%（578pt 封面约 +36pt）；
// 收起要更收敛一些：0.74 → 过冲约 3.2%（54pt 小封面对应约 ±1.7pt），"稍微降低一点点"。
private let coverBounceOpen: Animation = .spring(response: 0.46, dampingFraction: 0.65, blendDuration: 0)
private let coverBounceClose: Animation = .spring(response: 0.46, dampingFraction: 0.74, blendDuration: 0)
// 弹簧尾巴比位移长，关闭时多等 0.2s 再隐藏大封面层，否则回弹被截断
private let coverHideDelay: Double = 0.75

// 歌词面板：收集每行歌词的中心 y（用于按距面板中心的距离计算边缘模糊）
/// 专辑夹卡片在屏幕上的位置（展开动画的起点）
struct FolderFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 顶栏「扫描音乐」按钮在屏幕上的矩形（搜索栏吸顶时对齐它）
struct ScanButtonFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// 歌曲列表的滚动偏移（负数越界），用于搜索栏吸顶判断
struct SongScrollKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// 专辑「封面本身」在屏幕上的矩形（不含下方标题），飞行落点用
struct AlbumCoverRectKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 专辑卡片在屏幕上的落点（专辑夹展开动画用）
struct AlbumFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct LyricMidKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// 歌词面板：收集每行的高度（命中判定用；宽度无关）
struct LyricHeightKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// MARK: - 液态玻璃主界面

/// 背景封面旋转引擎：30fps 角度驱动，独立于任何窗口的可见性。
/// 播放中 且 非节能 且 悬浮窗未开（主窗口可见）时才旋转；
/// 悬浮窗打开（主窗口被隐藏）时由 FloatingPlayerView 直接调 update 暂停，避免不可见空转。
final class BackgroundRotation: ObservableObject {
    static let shared = BackgroundRotation()

    @Published private(set) var angle: Double = 0
    private var timer: Timer?

    /// 统一状态入口：播放/节能/悬浮窗任一条件不满足即停
    func update(playing: Bool, energySaving: Bool, floatingOpen: Bool) {
        if playing && !energySaving && !floatingOpen {
            start()
        } else {
            stop()
        }
    }

    func reset() {
        stop()
        angle = 0
    }

    private func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.angle = (self.angle + 0.3).truncatingRemainder(dividingBy: 360)
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }
}

struct ContentView: View {
    @ObservedObject private var library = AudioLibrary.shared
    // 背景旋转不再由 ContentView 观察：它 30fps 发布角度，若让本视图订阅，
    // 整个主界面（含歌曲列表）会每帧重算，播放时滚动会卡死。
    // 角度读取下沉到 RotatingArtworkBackground 这个叶子视图里。
    @State private var selectedSidebar = "专辑"
    @State private var scanButtonFrame: CGRect = .zero
    @State private var showFullCover = false
    @State private var showLyrics = false
    @State private var coverVisible = false  // 大封面层可见性（关闭时延迟隐藏，保证回程动画可见）
    @ObservedObject private var coverFrameStore = CoverFrameStore.shared
    @State private var coverSeekPosition: Double = 0
    @State private var coverIsDragging = false
    @State private var lyricMids: [Int: CGFloat] = [:]
    @State private var liveLyricIndex = 0      // 逐帧刷新的当前歌词行
    @State private var hoveredLyricIndex: Int? = nil  // 鼠标悬停的歌词行（点击前先看清点的是哪句）
    @State private var hoverPoint: CGPoint? = nil     // 鼠标在歌词面板中的位置（滚动后据此重算）
    @State private var lyricHeights: [Int: CGFloat] = [:]  // 每行高度（命中判定用）
    @State private var needsInitialScroll = true      // 歌词面板首次布局完成后滚到当前行（onAppear 那次太早）
    @State private var statusVisible = false          // 左上角状态信息是否可见（出现 5s 后自动淡出）
    @State private var statusHideTask: Task<Void, Never>? = nil
    @State private var volumeIndicatorVisible = false
    @State private var volumeIndicatorTask: Task<Void, Never>?
    @State private var keyMonitor: Any? = nil
    @Namespace private var coverNamespace
    @Namespace private var albumHero          // 专辑夹 → 专辑网格的 hero 过渡
    @Namespace private var searchHero         // 歌曲页搜索栏吸顶过渡
    @AppStorage("albumViewMode") private var albumViewMode = "grid"
    @AppStorage("nightMode") private var nightMode = true
    @AppStorage("energySaving") private var energySaving = false
    @AppStorage("dynamicCoverEnabled") private var dynamicCoverEnabled = true
    @AppStorage("cover3DEnabled") private var cover3DEnabled = false
    @AppStorage("floatingOpen") private var floatingOpen = false
    @AppStorage("karaokeEnabled") private var karaokeEnabled = true
    @AppStorage("settingsWindowOpen") private var settingsWindowOpen = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 1) 内容层：贯穿整个窗口纵向（从顶栏下方一直滚到播放栏底下）
                MainArea(library: library, hero: albumHero, searchHero: searchHero, selectedSection: selectedSidebar)
                    // 封面流：让内容层铺满整个窗口（封面从侧边栏左边一直铺到窗口右边）
                    .padding(.leading, 226)
                    .padding(.trailing, 14)
                    .contentMargins(.top, 60, for: .scrollContent)
                    .contentMargins(.bottom, 96, for: .scrollContent)

                // 专辑夹展开/收拢的飞行封面：同一个视图从起点插值到终点，全程不换对象
                if let flight = library.albumFlight {
                    let origin = geo.frame(in: .global).origin
                    ZStack {
                        // 与专辑夹图标一致：索引 0 画在最上层（图标里是 reversed 绘制，
                        // 所以第 1 张在最上面）；起飞瞬间的重叠顺序必须一致
                        ForEach(Array(flight.items.reversed())) { item in
                            let r = flight.flying ? (item.to ?? item.from) : item.from
                            CoverArtwork(artwork: item.artwork, fallbackName: item.name, size: 40)
                                .frame(width: r.width, height: r.height)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                // 不加阴影：多张封面在收拢时会叠在一起，
                                // 每张的阴影叠加起来就是那条明显的黑边
                                .rotationEffect(.degrees(flight.flying ? item.toRotation : item.fromRotation))
                                .position(x: r.midX - origin.x, y: r.midY - origin.y)
                        }
                    }
                    .allowsHitTesting(false)
                    .animation(.spring(response: 0.5, dampingFraction: 0.76), value: flight.flying)
                }

                // 播放列表浮层：贴右侧，材质与播放栏一致；上限在播放栏上沿之上
                if library.queuePanelOpen {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        QueuePanelView(library: library)
                            .padding(.trailing, 14)
                    }
                    .padding(.top, 64)
                    .padding(.bottom, 118)
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
                    .zIndex(4)
                }

                // 2) 原始布局：顶栏 / 侧边栏 / 播放栏 位置保持原样；
                //    内容位置用 Spacer 占位（Spacer 不拦截鼠标事件，滚动照常）
                VStack(spacing: 0) {
                    TopBar(library: library)
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .padding(.bottom, 10)

                    // 只在"完成"后出现：扫描/补词进行中的进度信息不占用这块区域
                    if statusVisible && !library.statusMessage.isEmpty
                        && !library.isScanning && !library.lyricsDownloading {
                        statusBar
                            .padding(.horizontal, 14)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    HStack(spacing: 14) {
                        Sidebar(selected: $selectedSidebar, library: library)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)

                    NowPlayingBar(library: library,
                                  coverNamespace: coverNamespace,
                                  showFullCover: $showFullCover,
                                  coverVisible: $coverVisible)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                }


                // 大封面（常驻；背景淡入淡出，封面不透明只做位移动画）
                fullCoverOverlay
                    .zIndex(10)

                // 歌曲页搜索栏吸顶：滚过标题行后移到顶栏高度、窗口水平居中
                if library.songSearchPinned, selectedSidebar == "歌曲",
                   !showFullCover, !settingsWindowOpen {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(theme.secondaryText)
                        TextField("搜索歌曲", text: Binding(
                            get: { library.songSearchText },
                            set: { library.songSearchText = $0 }
                        ))
                        .textFieldStyle(.plain)
                        .foregroundStyle(theme.primaryText)
                    }
                    .padding(.horizontal, 12)
                    .frame(width: 220, height: 34)
                    .glassEffect(in: Capsule())
                    .matchedGeometryEffect(id: "songSearch", in: searchHero)
                    .position(x: pinnedSearchX(origin: geo.frame(in: .global).origin,
                                               fallbackWidth: geo.size.width),
                              y: pinnedSearchY(origin: geo.frame(in: .global).origin))
                    .zIndex(15)
                }

                if showFullCover {
                    // 「词」按钮 - 用窗口实际尺寸显式定位到右上角（不受布局膨胀影响）
                    Button {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            showLyrics.toggle()
                        }
                    } label: {
                        Text("词")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 44, height: 44)
                            .glassEffect(.clear, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .padding(24)
                    .position(x: geo.size.width - 46, y: 46 - windowTopInset)
                    .zIndex(20)
                }

                // 设置：整页覆盖在主界面上（同一窗口内，全屏下也能直接显示，不再另开新窗口）
                if settingsWindowOpen {
                    SettingsView(onClose: {
                        withAnimation(.easeInOut(duration: 0.18)) { settingsWindowOpen = false }
                    })
                    .zIndex(40)
                    .transition(.opacity)
                }
            }
            .background(backgroundView)
        }
        .onPreferenceChange(ScanButtonFrameKey.self) { scanButtonFrame = $0 }
        .environment(\.theme, nightMode ? .night : .day)
        .onChange(of: library.isPlaying) { _, playing in
            BackgroundRotation.shared.update(playing: playing, energySaving: energySaving, floatingOpen: floatingOpen)
        }
        .onChange(of: energySaving) { _, saving in
            if saving {
                BackgroundRotation.shared.reset()
            } else {
                BackgroundRotation.shared.update(playing: library.isPlaying, energySaving: false, floatingOpen: floatingOpen)
            }
        }
        .onChange(of: floatingOpen) { _, open in
            BackgroundRotation.shared.update(playing: library.isPlaying, energySaving: energySaving, floatingOpen: open)
        }
        .onChange(of: library.statusMessage) { _ in
            showStatusTemporarily()
        }
        .onAppear {
            showStatusTemporarily()
        }
        .onChange(of: showFullCover) { showing in
            if showing {
                coverVisible = true
            } else {
                // 等关闭动画（含弹簧回弹尾巴）结束再隐藏大封面层，让回程动画完整可见
                DispatchQueue.main.asyncAfter(deadline: .now() + coverHideDelay) {
                    if !showFullCover {
                        coverVisible = false
                    }
                }
            }
        }
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // 文本输入框聚焦时不拦截，空格/方向键正常输入
                if let fr = NSApp.keyWindow?.firstResponder,
                   fr is NSTextView || fr is NSTextField {
                    return event
                }
                let flags = event.modifierFlags
                if flags.contains(.command) || flags.contains(.control) || flags.contains(.option) {
                    return event
                }
                switch event.keyCode {
                case 49:  // 空格
                    library.togglePlay()
                    return nil
                case 123: // 左方向键
                    library.previous()
                    return nil
                case 124: // 右方向键
                    library.next()
                    return nil
                case 126: // 上方向键：音量 +5%
                    library.volume = min(1.0, library.volume + 0.05)
                    showVolumeIndicator()
                    return nil
                case 125: // 下方向键：音量 -5%
                    library.volume = max(0.0, library.volume - 0.05)
                    showVolumeIndicator()
                    return nil
                case 37: // L：切换歌词面板（同大封面右上角「词」按钮）
                    withAnimation(.easeInOut(duration: 0.3)) {
                        showLyrics.toggle()
                    }
                    return nil
                case 6: // Z：打开/关闭大封面（同点击播放栏小封面 / 点击空白关闭）
                    withAnimation(.easeInOut(duration: coverAnimationDuration)) {
                        if showFullCover {
                            showFullCover = false
                            showLyrics = false
                        } else {
                            showFullCover = true
                        }
                    }
                    return nil
                default:
                    return event
                }
            }
        }
        .onDisappear {
            if let m = keyMonitor {
                NSEvent.removeMonitor(m)
                keyMonitor = nil
            }
        }
    }

    // 大封面界面：方向键调音量时在顶端显示音量胶囊，1.6s 后自动淡出
    private func showVolumeIndicator() {
        guard showFullCover else { return }
        volumeIndicatorTask?.cancel()
        withAnimation(.easeOut(duration: 0.15)) {
            volumeIndicatorVisible = true
        }
        volumeIndicatorTask = Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.35)) {
                volumeIndicatorVisible = false
            }
        }
    }

    @ViewBuilder
    private var backgroundView: some View {
        ZStack {
            if let artwork = library.currentTrack?.artwork {
                RotatingArtworkBackground(artwork: artwork)
            } else {
                Background()
            }
            // 专辑色场：主色自左上、次色自右下晕开（不随封面旋转）
            paletteWash
        }
    }

    /// 由当前专辑配色生成的背景光晕（切歌时随 albumPalette 1.2s 过渡）
    private var paletteWash: some View {
        let palette = library.albumPalette
        return ZStack {
            RadialGradient(colors: [palette.glow.opacity(0.33), .clear],
                           center: .topLeading, startRadius: 20, endRadius: 1100)
            RadialGradient(colors: [palette.secondary.opacity(0.38), .clear],
                           center: .bottomTrailing, startRadius: 20, endRadius: 1100)
            Color.black.opacity(0.10)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var fullCoverOverlay: some View {
        GeometryReader { geo in
            let wf = geo.frame(in: .global)
            // 封面中心位置：显示时在窗口中央（有歌词时左移），隐藏时在小封面原位置
            // 小封面位置捕获失败时兜底为窗口左下角（播放栏封面位置）
            let sc = coverFrameStore.smallCoverFrame
            let hasSmall = sc.width > 1 && sc.height > 1
            let startX = hasSmall ? sc.midX : (wf.origin.x + 59)
            let startY = hasSmall ? sc.midY : (wf.origin.y + wf.height - 57)
            // 大封面边长：窗口高度的 50%，限制在 480–640pt
            let coverSide = min(640, max(480, wf.height * 0.5))
            // 大封面：横向落在「窗口左缘 ↔ 歌词面板左缘」的正中；纵向在 4/7 高度（偏上）
            let lyricsLeftEdge = wf.width / 2 + 60
            let coverX: CGFloat = showFullCover
                ? (showLyrics ? lyricsLeftEdge / 2 : wf.width / 2)
                : startX - wf.origin.x - (showLyrics ? 300 : 0)
            // 纵向：距底 4/7（即距顶 3/7），位置偏下
            let coverY: CGFloat = showFullCover ? wf.height * 3 / 7 : startY - wf.origin.y
            ZStack {
                // 全窗点击层：只在大封面时存在，点空白处关闭（放在封面/进度条之下，
                // 不会抢走它们的手势）
                if showFullCover {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { closeFullCover() }
                }

                // 背景（慢慢淡入淡出，逐渐盖住主界面玻璃栏）
                // 必须显式约束到窗口尺寸：resizable Image + maxWidth/maxHeight .infinity
                // 会取图片像素理想尺寸（如 1342×1342）导致溢出 ZStack，翻转 .position 坐标系
                backgroundView
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .allowsHitTesting(false)
                    .opacity(showFullCover ? 1 : 0)
                    .animation(.easeInOut(duration: coverAnimationDuration), value: showFullCover)

                // 封面（Hero 动画：全程不透明，只做移动+缩放）
                // HeroCover：scaleEffect 平滑放大（视频层不跳变），视觉圆角 10→22 不变
                Group {
                    if cover3DEnabled, let art = library.currentTrack?.artwork {
                        // 3D 封面：封面 + 深度图视差（鼠标全屏驱动）
                        // .id() 按专辑文件夹强制重建——否则 SwiftUI 复用视图时 @State depth 残留上一张专辑的深度
                        ParallaxCover3DView(cover: art,
                                            albumFolder: library.currentTrack?.url.deletingLastPathComponent())
                            .id(library.currentTrack?.url.deletingLastPathComponent().path ?? "no-folder")
                    } else if dynamicCoverEnabled, let dyn = library.currentTrack?.dynamicCoverURL {
                        DynamicCoverView(url: dyn)
                    } else {
                        CoverArtwork(artwork: library.currentTrack?.artwork,
                                     fallbackName: library.currentTrack?.title ?? "music",
                                     size: coverSide)
                    }
                }
                .modifier(HeroCover(progress: showFullCover ? 1 : 0, side: coverSide))
                // 末尾回弹：缩放走弹簧（打开 6.8% / 收起 3.2% 过冲），位移仍走 easeInOut
                .animation(showFullCover ? coverBounceOpen : coverBounceClose, value: showFullCover)
                .opacity(coverVisible ? 1 : 0)
                .animation(nil, value: coverVisible)
                .position(x: coverX, y: coverY)
                .animation(.easeInOut(duration: coverAnimationDuration), value: showFullCover)
                .shadow(color: .black.opacity(0.45), radius: 42, y: 18)
                .allowsHitTesting(showFullCover)   // 非大封面时封面只是装饰，不接收点击
                .onTapGesture { if showFullCover { closeFullCover() } }

                // 进度条（封面下方：封面底边与窗口底边的中点）
                coverControls(width: coverSide)
                    .opacity(coverVisible ? 1 : 0)
                    .animation(nil, value: coverVisible)
                    .allowsHitTesting(showFullCover)
                    .position(x: coverX, y: (coverY + coverSide / 2 + wf.height) / 2 - 18)

                // 歌词（右侧，纵向充满窗口，向右扩展）
                if showLyrics {
                    let lyricsLeft = wf.width / 2 + 60
                    let lyricsWidth = max(480, wf.width - 40 - lyricsLeft)
                    lyricsPanel(height: wf.height)
                        .frame(width: lyricsWidth, height: wf.height)
                        // 手势必须在 position 之前：position 会让视图撑满父容器，
                        // 写在后面会让"吞点击"区域变成整个窗口（进度条就拖不动了）
                        .contentShape(Rectangle())
                        .onTapGesture { if showFullCover { closeFullCover() } }
                        .position(x: lyricsLeft + lyricsWidth / 2, y: wf.height / 2)
                        .transition(.opacity)
                }

                // 音量指示胶囊（顶端居中偏下，调音量时出现）
                volumeIndicator
                    .position(x: wf.width / 2, y: 66 - windowTopInset)
                    .zIndex(30)
                    .allowsHitTesting(false)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }

        .ignoresSafeArea()
    }

    private var theme: AppTheme { nightMode ? .night : .day }

    /// 关闭大封面（点封面 / 点空白 / 按 Z 都走这里）
    private func closeFullCover() {
        withAnimation(.easeInOut(duration: coverAnimationDuration)) {
            showFullCover = false
            showLyrics = false
        }
    }

    /// 吸顶搜索栏的水平位置：右边缘对齐「扫描音乐」左边缘，间距与顶栏按钮间距一致（10pt）
    private func pinnedSearchX(origin: CGPoint, fallbackWidth: CGFloat) -> CGFloat {
        guard scanButtonFrame != .zero else { return fallbackWidth / 2 }
        return scanButtonFrame.minX - origin.x - 10 - 110   // 10 = 按钮间距，110 = 搜索框半宽
    }

    /// 垂直位置：与顶栏按钮中心齐平
    private func pinnedSearchY(origin: CGPoint) -> CGFloat {
        guard scanButtonFrame != .zero else { return 32 }
        return scanButtonFrame.midY - origin.y
    }

    // 窗口化时顶部标题栏高度（全屏为 0），「词」按钮用它保持相对窗口最顶边的固定位置
    private var windowTopInset: CGFloat {
        guard let window = NSApp.windows.first(where: { $0.title == "声潮" }) else { return 0 }
        let clr = window.contentLayoutRect
        return max(0, window.frame.height - (clr.origin.y + clr.height))
    }

    // 封面下方进度条（可拖动 seek）
    private var coverProgressBar: some View {
        let duration = library.currentTrack?.duration ?? 0
        return HStack(spacing: 12) {
            Text(library.formatTime(library.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundColor(.white.opacity(0.75))
                .frame(width: 48, alignment: .leading)

            Slider(value: $coverSeekPosition, in: 0...max(1, duration),
                   onEditingChanged: { editing in
                coverIsDragging = editing
                if !editing {
                    library.seek(to: coverSeekPosition)
                }
            })
            // 进度条颜色 = 歌词高亮色（专辑主色混白 34%，AlbumPalette.lyricBright），与歌词同一套配色
            .tint(library.albumPalette.lyricBright)

            Text(library.formatTime(duration))
                .font(.caption.monospacedDigit())
                .foregroundColor(.white.opacity(0.75))
                .frame(width: 48, alignment: .trailing)
        }
        .frame(maxWidth: .infinity)
        .onChange(of: library.currentTime) { t in
            if !coverIsDragging {
                coverSeekPosition = t
            }
        }
    }

    /// 实时码率（和主界面播放栏同一个数据源：library.liveBitrate）。
    /// 它是按播放位置从码率曲线里取值的，会随播放进度变化；
    /// 而 track.bitrate 只是整轨平均码率（整轨 WAV 直接是文件总大小算出来的恒定值）。
    private var bitrateText: String {
        guard let b = library.liveBitrate, b > 0 else { return "—" }
        return "\(b) kbps"
    }

    /// 大封面控制区：标题/艺人 + 收藏/更多 → 进度条 + 时间/码率 → 随机/上一首/播放/下一首/循环
    private func coverControls(width: CGFloat) -> some View {
        let track = library.currentTrack
        let isFavorite = track.map { library.isFavorite($0) } ?? false
        let duration = track?.duration ?? 0
        let remaining = max(0, duration - library.currentTime)
        return VStack(alignment: .leading, spacing: 0) {
            // 标题行
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(track?.title ?? "未在播放")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.map { "\($0.artist) — \($0.album)" } ?? "—")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
                Spacer(minLength: 12)

                Button {
                    if let t = track { library.toggleFavorite(t) }
                } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(isFavorite ? library.albumPalette.lyricBright : .white.opacity(0.85))
                        .frame(width: 38, height: 38)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(track == nil)
                .help(isFavorite ? "取消喜欢" : "喜欢")

                Menu {
                    Button(isFavorite ? "取消喜欢" : "喜欢") {
                        if let t = track { library.toggleFavorite(t) }
                    }
                    Button("在 Finder 中显示") {
                        if let url = track?.url {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    Button("添加歌词…") {
                        if let a = library.albums.first(where: { $0.name == track?.album }) {
                            Task { await library.downloadLyrics(for: a) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 38, height: 38)
                        .background(.white.opacity(0.12), in: Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 38, height: 38)
            }

            // 进度 + 时间 / 码率
            VStack(spacing: 6) {
                Slider(value: $coverSeekPosition, in: 0...max(1, duration),
                       onEditingChanged: { editing in
                    coverIsDragging = editing
                    if !editing { library.seek(to: coverSeekPosition) }
                })
                .tint(library.albumPalette.lyricBright)
                .onChange(of: library.currentTime) { t in
                    if !coverIsDragging { coverSeekPosition = t }
                }

                HStack {
                    Text(library.formatTime(library.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    HStack(spacing: 6) {
                        WaveformBars(isPlaying: library.isPlaying,
                                     color: .white.opacity(0.55))
                        Text(bitrateText)
                            .font(.caption.monospacedDigit())
                    }
                    .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                    Text("-\(library.formatTime(remaining))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.top, 20)

            // 传输控制：随机 / 上一首 / 播放 / 下一首 / 循环
            HStack(spacing: 0) {
                Button { library.isShuffled.toggle() } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(library.isShuffled ? library.albumPalette.lyricBright
                                                            : .white.opacity(0.9))
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .help(library.isShuffled ? "随机播放：开" : "随机播放：关")

                Spacer()

                HStack(spacing: 30) {
                Button { library.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(.plain)
                .disabled(library.tracks.isEmpty)

                Button { library.togglePlay() } label: {
                    Image(systemName: library.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                }
                .buttonStyle(.plain)
                .disabled(track == nil)

                Button { library.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(.plain)
                .disabled(library.tracks.isEmpty)
                }

                Spacer()

                Button {
                    switch library.repeatMode {
                    case .off: library.repeatMode = .all
                    case .all: library.repeatMode = .one
                    case .one: library.repeatMode = .off
                    }
                } label: {
                    Image(systemName: library.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(library.repeatMode == .off ? .white.opacity(0.9)
                                                                    : library.albumPalette.lyricBright)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .help(library.repeatMode == .one ? "单曲循环"
                      : (library.repeatMode == .all ? "列表循环" : "不循环"))
            }
            .padding(.top, 10)
        }
        .frame(width: width)
    }

    // 音量指示胶囊（大封面界面顶端）
    private var volumeIndicator: some View {
        HStack(spacing: 10) {
            Image(systemName: library.volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)
            Text("\(Int(library.volume * 100))%")
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundColor(.white)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.25))
                    Capsule().fill(Color.white)
                        .frame(width: max(0, geo.size.width * CGFloat(library.volume)))
                }
            }
            .frame(width: 90, height: 5)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
        .opacity(volumeIndicatorVisible ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: volumeIndicatorVisible)
        .allowsHitTesting(false)
    }

    // 歌词面板（右侧，纵向充满窗口；越靠近上/下边缘的歌词越模糊）
    private func lyricsPanel(height: CGFloat) -> some View {
        let lines = library.currentTrack?.lyrics ?? []
        let halfHeight = height / 2
        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    if lines.isEmpty {
                        Text("暂无歌词")
                            .font(.headline)
                            .foregroundColor(.white.opacity(0.5))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                            let isCurrent = index == liveLyricIndex
                            let isHovered = !isCurrent && hoveredLyricIndex == index
                            // 波次弹性：离当前行越远的后续行，位移越多、回落越晚
                            // （当前行先归位 → 下一句立刻跟上 → 再后面的依次延迟 30ms 追上）
                            // 上下对称的波浪：下方行从下面弹上来，上方行从上面落下来
                            let gap = index - liveLyricIndex
                            let cascadeDistance = min(abs(gap), 8)
                            let direction: CGFloat = gap >= 0 ? 1 : -1
                            let cascade = CGFloat(cascadeDistance) * 13 * direction
                            let cascadeScale = 1.0 - Double(cascadeDistance) * 0.012
                            let cascadeDelay = Double(cascadeDistance) * 0.06
                            // 当前行：逐字高亮（高亮层被遮罩擦过，文字本身不变 → 不重排）
                            // 小字保持原样：非当前行按 28pt 排版，该单行就单行。
                            // 变成当前行时，占位层立刻切成 56pt 的排版尺寸（折行数、行高、最终位置当场定死），
                            // 之后只有可见层在交叉淡入 + 放大，不会中途重排把上下顶开。
                            ZStack(alignment: .leading) {
                                // 占位层：只决定尺寸，不可见，切换瞬间到位（不参与动画）
                                Text(line.text)
                                    .font(.system(size: isCurrent ? 56 : 28,
                                                  weight: isCurrent ? .semibold : .regular))
                                    .opacity(0)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .transaction { $0.animation = nil }

                                if !isCurrent {
                                    Text(line.text)
                                        .font(.system(size: 28, weight: .regular))
                                        .foregroundColor(.white.opacity(isHovered ? 0.94 : 0.4))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .transition(.opacity.combined(with: .scale(scale: 1.08, anchor: .leading))
                                            .animation(.spring(response: 0.45, dampingFraction: 0.70)))
                                }

                                if isCurrent {
                                    Group {
                                        if karaokeEnabled {
                                            KaraokeLineView(text: line.text,
                                                            fontSize: 56,
                                                            weight: .semibold,
                                                            lineStart: line.time,
                                                            lineEnd: lineEndTime(for: index),
                                                            startOffset: library.currentTrack?.startOffset ?? 0,
                                                            lyricOffset: library.lyricOffset,
                                                            isPlaying: library.isPlaying,
                                                            highlight: library.albumPalette.lyricBright)
                                        } else {
                                            Text(line.text)
                                                .font(.system(size: 56, weight: .semibold))
                                                .foregroundColor(library.albumPalette.lyricBright)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    // 0.5 倍正好是 28pt：放大是「小字长成大字」，缩回是「大字缩回小字」
                                    .transition(.opacity.combined(with: .scale(scale: 0.50, anchor: .leading))
                                        .animation(.spring(response: 0.52, dampingFraction: 0.62)))
                                }
                            }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                // 背景测量真实位置（长句自动换行后按整块中心计算模糊）
                                .background(
                                    GeometryReader { g in
                                        let f = g.frame(in: .named("lyricsPanel"))
                                        Color.clear
                                            .preference(key: LyricMidKey.self, value: [index: f.midY])
                                            .preference(key: LyricHeightKey.self, value: [index: f.height])
                                    }
                                )
                                // 悬停：去模糊 + 提亮 + 整行浅色底 —— 让用户看清即将点击的是哪一句
                                .blur(radius: isHovered ? 0 : lyricBlur(for: index, half: halfHeight))
                                .opacity(isHovered ? 1.0 : lyricFade(for: index, half: halfHeight))
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.white.opacity(isHovered ? 0.08 : 0))
                                        .padding(.vertical, -7)
                                )
                                .animation(.easeOut(duration: 0.12), value: hoveredLyricIndex)
                                // 高亮切换：字号/颜色/模糊/透明度统一缓动过渡，
                                // 只给 isCurrent 做动画会让模糊值硬切，视觉上就是"顿一下"
                                .animation(.spring(response: 0.42, dampingFraction: 0.72), value: isCurrent)
                                .contentShape(Rectangle())
                                // 波浪式弹性：后续行先「悬」在下方并略小，再按距离依次落位
                                .offset(y: cascade)
                                .scaleEffect(cascadeScale, anchor: .leading)
                                .animation(.spring(response: 0.62, dampingFraction: 0.52)
                                            .delay(cascadeDelay), value: liveLyricIndex)
                                // 命中统一由面板负责：逐行 onHover 在 offset 位移下会命中错行
                                .id(index)
                        }
                    }
                }
                .onPreferenceChange(LyricMidKey.self) { dict in
                    lyricMids = dict
                    // 自动滚动/切行会让行从鼠标下方移走，而鼠标没动时 hover 事件不会重发 →
                    // 每次位置更新后用当前指针位置重算，高亮始终跟着鼠标所在的那一行
                    if let p = hoverPoint { hoveredLyricIndex = lyricHitIndex(at: p) }
                    // 首次测量到行位置（= 布局完成）后才滚到当前行。
                    // onAppear 里那次 scrollTo 跑在 ScrollView 测量之前，滚不动 → 当前行停在顶部。
                    if needsInitialScroll && !dict.isEmpty {
                        needsInitialScroll = false
                        DispatchQueue.main.async {
                            proxy.scrollTo(liveLyricIndex, anchor: .center)
                        }
                    }
                }
                .onPreferenceChange(LyricHeightKey.self) { lyricHeights = $0 }
                .onContinuousHover(coordinateSpace: .named("lyricsPanel")) { phase in
                    switch phase {
                    case .active(let p):
                        hoverPoint = p
                        hoveredLyricIndex = lyricHitIndex(at: p)
                    case .ended:
                        hoverPoint = nil
                        hoveredLyricIndex = nil
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if let i = hoveredLyricIndex { playFromLyricLine(i) }
                }
                .help("点击歌词跳转到该句")
                // 顶部/底部留出半屏高度的空白，保证高亮行（含第一行/最后一行）始终能滚动到面板中央
                .padding(.top, max(halfHeight - 32, 24))
                .padding(.bottom, max(halfHeight - 32, 24))
            }
            .coordinateSpace(name: "lyricsPanel")
            // 切歌后行索引/行高全变了：清掉悬停与测量缓存，并重新做一次首滚
            .onChange(of: library.currentTrack?.id) { _ in
                hoveredLyricIndex = nil
                lyricMids = [:]
                lyricHeights = [:]
                needsInitialScroll = true
            }
            // 底部渐隐：越往下越透明（配合逐行 blur，歌词在下沿自然化开，而不是被硬边切掉）
            .mask(
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.82), location: 0.30),
                            .init(color: .black.opacity(0.38), location: 0.62),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 150)
                }
            )
            .onChange(of: liveLyricIndex) { _ in
                // 关键：当前行 28pt → 56pt 会让这一行的布局高度当场改变（+32pt，中心下移 16pt）。
                // 如果和状态变更在同一个事务里 scrollTo，目标位置是按"改之前"的布局算的 → 稳定偏下 ~16pt。
                // 所以先让这一帧的布局落地，下一轮 runloop 再滚（≈16ms，肉眼无感），目标一次算准，
                // 不再需要事后补偿滚动（那会在波次收尾窗口里插入第二次滚动 → 不丝滑）。
                let target = liveLyricIndex
                DispatchQueue.main.async {
                    withAnimation(.spring(response: 0.46, dampingFraction: 0.78, blendDuration: 0.1)) {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
            }
            .onDisappear {
                hoveredLyricIndex = nil
                needsInitialScroll = true   // 下次打开面板时重新做首滚
            }
            .onAppear {
                // 立刻滚一次做兜底（布局已就绪时有效）；真正的首滚由 onPreferenceChange 在测量完成后执行
                needsInitialScroll = true
                proxy.scrollTo(liveLyricIndex, anchor: .center)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                    if needsInitialScroll {
                        needsInitialScroll = false
                        proxy.scrollTo(liveLyricIndex, anchor: .center)
                    }
                }
            }
            // 逐帧用采样级播放时间更新当前行索引：不再依赖 0.5s 的 progressTimer，
            // 只在行号真的变化时才写 @State，所以不会每帧重排整段歌词
            .background(perFrameLyricTicker)
        }
    }

    private var perFrameLyricTicker: some View {
        TimelineView(.animation(paused: !library.isPlaying)) { ctx in
            Color.clear
                .onChange(of: ctx.date) { _, _ in
                    let idx = lyricIndex(at: library.smoothPlaybackTime())
                    if idx != liveLyricIndex { liveLyricIndex = idx }
                }
        }
        .onChange(of: library.currentTime) { _, _ in
            let idx = lyricIndex(at: library.smoothPlaybackTime())
            if idx != liveLyricIndex { liveLyricIndex = idx }
        }
        .onChange(of: library.currentTrack?.id) { _, _ in
            liveLyricIndex = lyricIndex(at: library.smoothPlaybackTime())
        }
    }

    // 某行歌词距面板垂直中心的归一化距离（0=正中，1=上/下边缘），中间 60% 完全清晰
    private func lyricEdge(for index: Int, half: CGFloat) -> CGFloat {
        guard let midY = lyricMids[index] else { return 0 }
        let dist = abs(midY - half) / max(half, 1)
        return max(0, dist - 0.6) / 0.4
    }

    private func lyricBlur(for index: Int, half: CGFloat) -> CGFloat {
        let e = lyricEdge(for: index, half: half)
        return min(12.0, e * e * 14)
    }

    private func lyricFade(for index: Int, half: CGFloat) -> Double {
        let e = lyricEdge(for: index, half: half)
        return 1.0 - min(0.85, e * 0.9)
    }

    /// 指针（面板坐标）→ 行号。
    /// 关键：`lyricMids` 是 GeometryReader 在 `.offset(y: cascade)` 之前测的，但实测（相邻行间距 67pt
    /// = 布局 54pt + cascade 13pt，且第 8 行后回到 55pt）表明它返回的已经是**含位移的视觉位置**。
    /// 所以这里直接比较，绝不能再叠加 cascade；行高按 scaleEffect 的系数折算。
    private func lyricHitIndex(at point: CGPoint) -> Int? {
        var best: (index: Int, distance: CGFloat)? = nil
        for (index, mid) in lyricMids {
            let scale = CGFloat(1.0 - Double(min(abs(index - liveLyricIndex), 8)) * 0.012)
            let height = (lyricHeights[index] ?? 34) * scale
            let distance = abs(mid - point.y)
            guard distance <= height / 2 else { continue }
            if best == nil || distance < best!.distance { best = (index, distance) }
        }
        return best?.index
    }

    // 当前应高亮的歌词行索引（按播放时间定位；整轨 CUE 歌要加上 startOffset）
    // 提前 0.5 秒高亮：下一句在其时间戳前 0.5s 就开始显示
    // lyricOffset：用户微调（正数=歌词提前）
    // 用采样级时间传入，避免依赖 0.5s 的 progressTimer 造成半秒跳一下
    private func lyricIndex(at playbackTime: Double) -> Int {
        guard let lines = library.currentTrack?.lyrics, !lines.isEmpty else { return 0 }
        let time = playbackTime + (library.currentTrack?.startOffset ?? 0) + 0.5 + library.lyricOffset
        var idx = 0
        for (i, line) in lines.enumerated() where line.time <= time {
            idx = i
        }
        return idx
    }

    /// 点击歌词：跳到该句并开始播放。
    /// 目标时刻 = 该句时间戳 − 分轨偏移 − 用户歌词偏移 − 0.5s（0.5s 是当前行高亮的提前量，
    /// 减掉它才能让这句在 seek 后立刻成为「当前行」）
    private func playFromLyricLine(_ index: Int) {
        guard let track = library.currentTrack,
              let lines = track.lyrics, index < lines.count else { return }
        let target = lines[index].time - track.startOffset - library.lyricOffset - 0.5
        library.seek(to: max(0, target))
        if !library.isPlaying { library.togglePlay() }
    }

    /// 当前行的结束时间（下一行的时间戳；最后一行给 4 秒兜底）
    private func lineEndTime(for index: Int) -> Double {
        guard let lines = library.currentTrack?.lyrics, index < lines.count else { return 0 }
        if index + 1 < lines.count { return lines[index + 1].time }
        return lines[index].time + 4.0
    }


    /// 左上角状态信息（扫描结果 / 歌词补齐）：出现后 5s 自动淡出。
    /// 每次消息更新都会重置计时，所以扫描进行中的进度不会中途消失，
    /// 而"扫描完成：…" / "补齐歌词完成：…" 这类结果 5 秒后自动隐藏。
    private func showStatusTemporarily() {
        statusHideTask?.cancel()
        guard !library.statusMessage.isEmpty else {
            withAnimation(.easeOut(duration: 0.2)) { statusVisible = false }
            return
        }
        if !statusVisible {
            withAnimation(.easeOut(duration: 0.2)) { statusVisible = true }
        }
        statusHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { statusVisible = false }
        }
    }

    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !library.statusMessage.isEmpty {
                HStack(spacing: 8) {
                    if library.isScanning {
                        ProgressView().controlSize(.small)
                    }
                    Text(library.statusMessage)
                        .font(.footnote)
                        .foregroundStyle(theme.secondaryText)
                }
            }
            ForEach(library.warnings, id: \.self) { warning in
                Text(warning)
                    .font(.footnote)
                    .foregroundStyle(warning.hasPrefix("✅") ? .green.opacity(0.9) : .yellow.opacity(0.9))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }
}

// MARK: - 旋转背景（独立叶子视图）

/// 背景封面 + 缓慢旋转。角度在**这个视图内部**订阅，
/// 避免 30fps 的 angle 变化把整个主界面（列表、播放栏）每帧重算。
/// `.drawingGroup()` 把「模糊 + 缩放」栅格化一次，之后每帧只做 GPU 变换。
private struct RotatingArtworkBackground: View {
    let artwork: NSImage
    @ObservedObject private var rotation = BackgroundRotation.shared

    var body: some View {
        Image(nsImage: artwork)
            .resizable()
            .scaledToFill()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .blur(radius: 22)
            .overlay(Color.black.opacity(0.22))
            .scaleEffect(1.5)
            .rotationEffect(.degrees(rotation.angle))
            .drawingGroup()
            .ignoresSafeArea()
    }
}

// MARK: - 背景（彩色光斑）

struct Background: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.10, green: 0.08, blue: 0.22),
                         Color(red: 0.16, green: 0.10, blue: 0.30),
                         Color(red: 0.08, green: 0.12, blue: 0.24)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )

            Circle()
                .fill(LinearGradient(colors: [.pink, .purple], startPoint: .top, endPoint: .bottom))
                .frame(width: 380, height: 380)
                .blur(radius: 90)
                .offset(x: -320, y: -220)
                .opacity(0.75)

            Circle()
                .fill(LinearGradient(colors: [.cyan, .blue], startPoint: .top, endPoint: .bottom))
                .frame(width: 360, height: 360)
                .blur(radius: 90)
                .offset(x: 340, y: -180)
                .opacity(0.7)

            Circle()
                .fill(LinearGradient(colors: [.orange, .red], startPoint: .top, endPoint: .bottom))
                .frame(width: 300, height: 300)
                .blur(radius: 90)
                .offset(x: -80, y: 320)
                .opacity(0.6)
        }
        .ignoresSafeArea()
    }
}

// MARK: - 顶栏

struct TopBar: View {
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    @State private var showVersion = false
    @AppStorage("settingsWindowOpen") private var settingsWindowOpen = false
    private var theme: AppTheme { nightMode ? .night : .day }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0.0"
    }

    var body: some View {
        HStack {
            Button {
                showVersion.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Text("声潮")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(theme.primaryText)
                    Text("SOUND WAVE")
                        .font(.caption2.weight(.semibold))
                        .tracking(2)
                        .foregroundStyle(theme.secondaryText)
                        .padding(.leading, 4)
                }
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showVersion, arrowEdge: .top) {
                HStack(spacing: 8) {
                    Text("声潮")
                        .font(.headline)
                    Text("版本 \(appVersion)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
            }

            Spacer()

            HStack(spacing: 10) {
                // 自定义点击手势（避开 SwiftUI ButtonGesture 的崩溃路径），原玻璃外观
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 13, weight: .medium))
                    Text("扫描音乐")
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .glassEffect(in: Capsule())
                .contentShape(Capsule())
                .onTapGesture {
                    library.chooseFolder()
                }
                .background(
                    GeometryReader { g in
                        Color.clear.preference(key: ScanButtonFrameKey.self,
                                               value: g.frame(in: .global))
                    }
                )
                .help("扫描音乐")

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        nightMode.toggle()
                    }
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "sun.max.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(nightMode ? theme.secondaryText : theme.primaryText)
                            .frame(width: 30, height: 30)
                            .background {
                                if !nightMode {
                                    Capsule().fill(theme.selectionFill)
                                }
                            }
                        Image(systemName: "moon.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(nightMode ? theme.primaryText : theme.secondaryText)
                            .frame(width: 30, height: 30)
                            .background {
                                if nightMode {
                                    Capsule().fill(theme.selectionFill)
                                }
                            }
                    }
                    .padding(2)
                    .glassEffect(in: Capsule())
                }
                .buttonStyle(.plain)
                .help(nightMode ? "切换到白天模式" : "切换到夜晚模式")

                // 播放列表：材质/尺寸与设置按钮一致，点击开关右侧队列浮层
                Image(systemName: "list.bullet")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.primaryText)
                    .frame(width: 44, height: 34)
                    .background {
                        if library.queuePanelOpen {
                            Capsule().fill(theme.selectionFill)
                        }
                    }
                    .glassEffect(in: Capsule())
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                            library.queuePanelOpen.toggle()
                        }
                    }
                    .help("播放列表")

                // 设置：与扫描胶囊、日夜切换同一高度（34）的玻璃胶囊
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.primaryText)
                    .frame(width: 44, height: 34)
                    .glassEffect(in: Capsule())
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            settingsWindowOpen.toggle()
                        }
                    }
                    .help("设置")
            }
        }
    }
}

// MARK: - 设置窗口



// MARK: - 侧边栏

struct Sidebar: View {
    @Binding var selected: String
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }
    @State private var playlistsExpanded = false
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("音乐资料库")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.secondaryText)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 8)

            ForEach(sidebarItems, id: \.name) { item in
                if item.name == "播放列表" {
                    playlistItem(item)
                    if playlistsExpanded {
                        playlistSubItems
                    }
                } else {
                    Button {
                        selected = item.name
                        library.activeSidebar = item.name
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon)
                                .frame(width: 20)
                            Text(item.name)
                            Spacer()
                        }
                        .font(.body)
                        .foregroundStyle(selected == item.name ? theme.primaryText : theme.secondaryText)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background {
                            if selected == item.name {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(theme.selectionFill)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            VStack(alignment: .leading, spacing: 8) {
                Text("存储设备")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.secondaryText)
                HStack(spacing: 8) {
                    Image(systemName: "internaldrive")
                        .foregroundStyle(theme.primaryText)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Macintosh HD")
                            .font(.footnote)
                            .foregroundStyle(theme.primaryText)
                        Text("1.2 TB · 无损音乐库")
                            .font(.caption2)
                            .foregroundStyle(theme.secondaryText)
                    }
                    Spacer()
                }
                .padding(10)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(theme.fieldFill)
                }
            }
            .padding(14)
        }
        .frame(width: 210)
        .glassEffect(theme.barGlass, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .alert("新建播放列表", isPresented: $showNewPlaylistAlert) {
            TextField("播放列表名称", text: $newPlaylistName)
            Button("创建") {
                library.createPlaylist(name: newPlaylistName)
                newPlaylistName = ""
            }
            Button("取消", role: .cancel) { newPlaylistName = "" }
        }
    }

    private func playlistItem(_ item: (name: String, icon: String)) -> some View {
        HStack(spacing: 0) {
            Button {
                selected = item.name
                library.activeSidebar = item.name
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: item.icon)
                        .frame(width: 20)
                    Text(item.name)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                withAnimation { playlistsExpanded.toggle() }
            } label: {
                Image(systemName: playlistsExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.secondaryText)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
        }
        .font(.body)
        .foregroundStyle(selected == item.name ? theme.primaryText : theme.secondaryText)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background {
            if selected == item.name {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(theme.selectionFill)
            }
        }
    }

    private var playlistSubItems: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(library.playlists) { playlist in
                Button {
                    library.selectedPlaylist = playlist
                    selected = "播放列表"
                    library.activeSidebar = "播放列表"
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "music.note.list")
                            .frame(width: 20)
                        Text(playlist.name)
                            .lineLimit(1)
                        Spacer()
                    }
                    .font(.body)
                    .foregroundStyle(library.selectedPlaylist?.id == playlist.id ? theme.primaryText : theme.secondaryText)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .padding(.leading, 12)
                    .background {
                        if library.selectedPlaylist?.id == playlist.id {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(theme.selectionFill)
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            Button {
                showNewPlaylistAlert = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .frame(width: 20)
                    Text("新建播放列表")
                    Spacer()
                }
                .font(.body)
                .foregroundStyle(theme.secondaryText)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .padding(.leading, 12)
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 主内容区

struct MainArea: View {
    @ObservedObject var library: AudioLibrary
    var hero: Namespace.ID
    var searchHero: Namespace.ID
    let selectedSection: String
    @AppStorage("nightMode") private var nightMode = true
    @AppStorage("albumViewMode") private var albumViewMode = "grid"
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        Group {
            switch selectedSection {
            case "歌曲":
                SongListView(library: library, hero: searchHero)
            case "最近播放":
                RecentListView(library: library)
            case "艺术家":
                ArtistListView(library: library)
            case "收藏":
                FavoritesView(library: library)
            case "播放列表":
                PlaylistView(library: library)
            default:
                // 专辑详情优先于专辑夹：夹内点专辑要能立刻进入，
                // 返回（清空 selectedAlbum）后会回到夹内网格（selectedFolder 仍保留）
                if let album = library.selectedAlbum {
                    AlbumDetailView(album: album, library: library)
                        .transition(.opacity)
                } else if let folder = library.selectedFolder {
                    FolderDetailView(folderID: folder.id, library: library, hero: hero)
                        .transition(.opacity)
                } else if library.albums.isEmpty {
                    EmptyLibraryView(library: library)
                        .transition(.opacity)
                } else {
                    if albumViewMode == "flow" {
                        // 用负内边距把这层撑满整个窗口（侧边栏浮在上面）
                        CoverFlowView(library: library, hero: hero)
                            .padding(.leading, -226)
                            .padding(.trailing, -14)
                            .transition(.opacity)
                    } else {
                        AlbumGridView(library: library, hero: hero)
                            .transition(.opacity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 专辑夹内视图

extension Notification.Name {
    static let collapseFolder = Notification.Name("shengchao.collapseFolder")
}

struct FolderDetailView: View {
    let folderID: UUID
    @ObservedObject var library: AudioLibrary
    var hero: Namespace.ID
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }
    static let flightDuration: Double = 0.5
    @State private var cardRects: [String: CGRect] = [:]

    private var flightActive: Bool { library.albumFlight != nil }

    private var folder: AlbumFolder? { library.albumFolders.first { $0.id == folderID } }

    private var members: [AlbumGroup] {
        guard let folder else { return [] }
        let keyed = Dictionary(library.albums.map { (AudioLibrary.albumKey($0), $0) },
                               uniquingKeysWith: { a, _ in a })
        return folder.albumKeys.compactMap { keyed[$0] }.sorted { $0.name < $1.name }
    }

    /// 返回：封面从网格位置飞回专辑夹图标里各自那一层
    private func collapseAndExit() {
        let src = library.folderSourceFrame
        guard src != .zero, !cardRects.isEmpty else {
            withAnimation(.easeInOut(duration: 0.22)) { library.selectedFolder = nil }
            return
        }
        var items: [AlbumFlightItem] = []
        for (index, album) in members.enumerated() {
            let key = AudioLibrary.albumKey(album)
            guard let from = cardRects[key] else { continue }
            let layer = CGFloat(min(index, 2))
            let side = src.width
            let to = CGRect(x: src.minX + layer * side * 0.038,
                            y: src.minY - layer * side * 0.030,
                            width: side, height: side)
            items.append(AlbumFlightItem(id: key, artwork: album.artwork,
                                         name: album.name, from: from, to: to,
                                         fromRotation: 0,
                                         toRotation: Double(layer) * 3.2 - 3.2))
        }
        guard !items.isEmpty else {
            withAnimation(.easeInOut(duration: 0.22)) { library.selectedFolder = nil }
            return
        }
        var flight = AlbumFlight(folderID: folderID, items: items)
        library.albumFlight = flight            // 先按起点（各专辑在网格中的位置）绘制
        // 立刻切回主界面：飞行封面画在根视图上，会继续飞回专辑夹图标，
        // 不用等动画结束才露出主界面
        withAnimation(.easeInOut(duration: 0.22)) {
            library.selectedFolder = nil
        }
        DispatchQueue.main.async {
            flight.flying = true
            library.albumFlight = flight
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.flightDuration + 0.05) {
                library.albumFlight = nil
            }
        }
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    // 非懒加载：所有卡片都会渲染并上报封面矩形，
                    // 首屏之外（需要滚动才看得到）的专辑同样参与飞出动画
                    eagerGrid(width: geo.size.width)
                }
                .padding(18)
            }
            .onPreferenceChange(AlbumCoverRectKey.self) { frames in
                cardRects = frames
                guard var flight = library.albumFlight, !flight.flying, !frames.isEmpty else { return }
                flight.items = flight.items.map { item in
                    var it = item
                    it.to = frames[item.id] ?? item.from
                    return it
                }
                library.albumFlight = flight
                DispatchQueue.main.async {
                    var f = flight
                    f.flying = true
                    library.albumFlight = f
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.flightDuration + 0.05) {
                        if library.albumFlight?.id == f.id { library.albumFlight = nil }
                    }
                }
            }
            .background(ScrollbarStyler())
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                collapseAndExit()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                    .frame(width: 30, height: 30)
                    .background(theme.secondaryText.opacity(0.14), in: Circle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                Text(folder?.name ?? "专辑夹")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(theme.primaryText)
                Text("\(members.count) 张专辑 · \(members.reduce(0) { $0 + $1.tracks.count }) 首歌曲")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer()

            Button {
                if let folder { library.playFolder(folder: folder) }
            } label: {
                Label("播放全部", systemImage: "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(theme.secondaryText.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    /// 列数与列宽：宽度来自 ScrollView 外层（稳定，不会因内容自适应而反馈放大）
    private func gridConfig(width: CGFloat) -> (count: Int, itemWidth: CGFloat) {
        let spacing: CGFloat = 16, minW: CGFloat = 160, maxW: CGFloat = 220
        let usable = max(200, width - 36)      // 左右各 18pt 内边距
        let n = max(1, Int((usable + spacing) / (minW + spacing)))
        let w = min(maxW, (usable - spacing * CGFloat(max(0, n - 1))) / CGFloat(n))
        return (n, w)
    }

    private func eagerGrid(width: CGFloat) -> some View {
        let cfg = gridConfig(width: width)
        let rows = stride(from: 0, to: members.count, by: cfg.count).map {
            Array(members[$0..<min($0 + cfg.count, members.count)])
        }
        return VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(row) { album in
                        albumCell(album).frame(width: cfg.itemWidth)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder
    private func albumCell(_ album: AlbumGroup) -> some View {
        AlbumCard(album: album,
                  onPlay: { library.playAlbum(album) },
                  lyricsProgress: library.lyricsDownloadAlbumID == album.id
                      ? library.lyricsProgress : nil,
                  heroNamespace: hero,
                  measureCoverRect: true)
            .opacity(flightActive ? 0 : 1)
            .contentShape(Rectangle())
            .onTapGesture { library.selectedAlbum = album }
            .contextMenu {
                Button("从专辑夹移出") {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        library.removeAlbumFromFolders(album)
                    }
                }
                Button {
                    Task { await library.downloadLyrics(for: album) }
                } label: {
                    Label("添加歌词…", systemImage: "text.quote")
                }
                .disabled(library.lyricsDownloading)
            }
    }
}

// MARK: - 空状态

struct EmptyLibraryView: View {
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 56))
                .foregroundStyle(theme.secondaryText)
            Text("曲库还是空的")
                .font(.title2.weight(.semibold))
                .foregroundStyle(theme.primaryText)
            Text("扫描电脑或外接存储里的无损音乐\n当前支持 FLAC / ALAC / WAV / AIFF / MP3 / AAC")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(theme.secondaryText)
            // 系统自带液态玻璃效果按钮（自定义手势避开 ButtonGesture 崩溃路径）
            HStack(spacing: 8) {
                Image(systemName: "folder.badge.plus")
                Text("扫描音乐")
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .glassEffect(in: Capsule())
            .contentShape(Capsule())
            .onTapGesture {
                library.chooseFolder()
            }
            .help("扫描音乐")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 专辑网格

struct AlbumGridView: View {
    @ObservedObject var library: AudioLibrary
    var hero: Namespace.ID
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    private let columns = [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16)]

    @State private var folderFrames: [UUID: CGRect] = [:]
    @State private var scrollRef = ScrollRef()
    @State private var dragActive = false
    @State private var dragMonitor: Any?
    @State private var autoScrollDir = 0
    @State private var autoScrollTask: Task<Void, Never>?
    @State private var renameTarget: AlbumFolder?
    @State private var renameText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("专辑")
                            .font(.largeTitle.weight(.bold))
                            .foregroundStyle(theme.primaryText)
                        Text("\(library.albums.count) 张专辑 · \(library.tracks.count) 首歌曲")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                    }
                    Spacer()
                }

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(library.displayEntries) { entry in
                        switch entry {
                        case .album(let album):
                            albumCell(album)
                        case .folder(let folder, let members):
                            folderCell(folder, members)
                        }
                    }
                }
            }
            .padding(18)
            // 把外层 NSScrollView 交给 drag 自动滚动使用（之前漏了这一步，scrollRef 一直是 nil）
            .background(ScrollCatcher { sv in
                scrollRef.view = sv
                // 从专辑/专辑夹退回时恢复原来的滚动位置。
                // 刚建好时内容高度还没算完，直接 scroll 会被夹到最大值，所以稍等一拍再恢复一次。
                restoreMainGridScroll(sv, attempts: 3)
            })
        }
        // 拖拽到上/下边缘时自动滚动：只在拖动过程中插入这两条透明接收区
        .overlay(alignment: .top) { if dragActive && !library.isQueueDragActive { autoScrollZone(dir: -1) } }
        // 底部自动滚动区要抬到播放栏之上（播放栏覆盖了窗口底部 96pt，否则拖到那里会点到播放栏）
        .overlay(alignment: .bottom) { if dragActive && !library.isQueueDragActive { autoScrollZone(dir: 1).padding(.bottom, 96) } }
        .onChange(of: autoScrollDir) { dir in startAutoScroll(dir) }
        .onAppear {
            dragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { e in
                let active = (e.type == .leftMouseDragged)
                if dragActive != active { dragActive = active }
                return e
            }
        }
        .onDisappear {
            // 离开主网格（进专辑/专辑夹）时记住滚动位置
            if let sv = scrollRef.view {
                library.mainGridScrollY = sv.contentView.bounds.origin.y
            }
            autoScrollTask?.cancel()
            if let m = dragMonitor { NSEvent.removeMonitor(m) }
            dragMonitor = nil
        }
        .onPreferenceChange(FolderFrameKey.self) { frames in
            folderFrames = frames
        }
        .background(ScrollbarStyler())
        .alert("重命名专辑夹", isPresented: renameAlertBinding) {
            TextField("专辑夹名称", text: $renameText)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("确定") {
                let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let f = renameTarget, !name.isEmpty {
                    library.renameFolder(f.id, to: name)
                }
                renameTarget = nil
            }
        }
    }

    /// 恢复主网格滚动位置：内容布局完成后才滚得动，所以重试几次
    private func restoreMainGridScroll(_ sv: NSScrollView, attempts: Int) {
        let y = library.mainGridScrollY
        guard y > 1 else { return }
        if abs(sv.contentView.bounds.origin.y - y) <= 1 { return }
        sv.contentView.scroll(to: NSPoint(x: sv.contentView.bounds.origin.x, y: y))
        sv.reflectScrolledClipView(sv.contentView)
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak sv] in
            guard let sv else { return }
            if abs(sv.contentView.bounds.origin.y - y) > 1 {
                restoreMainGridScroll(sv, attempts: attempts - 1)
            }
        }
    }

    // MARK: 单元格

    @ViewBuilder
    private func albumCell(_ album: AlbumGroup) -> some View {
        AlbumCard(album: album,
                  onPlay: { library.playAlbum(album) },
                  lyricsProgress: library.lyricsDownloadAlbumID == album.id ? library.lyricsProgress : nil,
                  onDropAlbumKey: { key in mergeDragged(key, into: album) })
            .contentShape(Rectangle())
            .onTapGesture { library.selectedAlbum = album }
            .contextMenu {
                Button {
                    library.chooseCustomArtwork(for: album.id)
                } label: {
                    Label("更换封面…", systemImage: "photo")
                }
                Button {
                    Task { await library.downloadLyrics(for: album) }
                } label: {
                    if library.lyricsDownloading && library.lyricsDownloadAlbumID == album.id {
                        Label("正在添加歌词…", systemImage: "arrow.down.circle")
                    } else {
                        Label("添加歌词…", systemImage: "text.quote")
                    }
                }
                .disabled(library.lyricsDownloading)
                if library.albumFolders.contains(where: { $0.albumKeys.contains(AudioLibrary.albumKey(album)) }) {
                    Divider()
                    Button("移出专辑夹") {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                            library.removeAlbumFromFolders(album)
                        }
                    }
                }
            }
    }

    @ViewBuilder
    private func folderCell(_ folder: AlbumFolder, _ members: [AlbumGroup]) -> some View {
        AlbumFolderCard(folder: folder, members: members,
                        theme: theme,
                        hero: hero,
                        onOpen: { openFolder(folder) },
                        onPlayAll: { library.playFolder(folder: folder) },
                        onDropAlbumKey: { key in addDragged(key, to: folder) })
            // 该夹正在收拢动画中：网格里先隐藏这张夹卡片，
            // 等封面飞回来落位、动画结束再显示，避免和飞行封面重影
            .opacity(library.albumFlight?.folderID == folder.id ? 0 : 1)
            .contentShape(Rectangle())
            .onTapGesture { openFolder(folder) }
            .contextMenu {
                Button { openFolder(folder) } label: { Label("打开专辑夹", systemImage: "folder") }
                Button {
                    renameTarget = folder
                    renameText = folder.name
                } label: {
                    Label("重命名…", systemImage: "pencil")
                }
                Button {
                    library.playFolder(folder: folder)
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                }
                Divider()
                Button(role: .destructive) {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                        library.dissolveFolder(folder.id)
                    }
                } label: {
                    Label("解散专辑夹", systemImage: "folder.badge.minus")
                }
            }
    }

    private func openFolder(_ folder: AlbumFolder) {
        let src = folderFrames[folder.id] ?? .zero
        library.folderSourceFrame = src        // 返回动画要用这个起点
        let keyed = Dictionary(library.albums.map { (AudioLibrary.albumKey($0), $0) },
                               uniquingKeysWith: { a, _ in a })
        let members = folder.albumKeys.compactMap { keyed[$0] }.sorted { $0.name < $1.name }
        if src != .zero, !members.isEmpty {
            let items = members.enumerated().map { index, album -> AlbumFlightItem in
                let layer = CGFloat(min(index, 2))
                // 堆叠封面位于卡片顶部的正方形区域（宽度 = 卡片宽度），逐层偏移 (5, -4)
                let side = src.width
                let from = CGRect(x: src.minX + layer * side * 0.038,
                                  y: src.minY - layer * side * 0.030,
                                  width: side, height: side)
                return AlbumFlightItem(id: AudioLibrary.albumKey(album),
                                       artwork: album.artwork,
                                       name: album.name,
                                       from: from,
                                       to: nil,
                                       fromRotation: Double(layer) * 3.2 - 3.2,
                                       toRotation: 0)
            }
            library.albumFlight = AlbumFlight(folderID: folder.id, items: items)
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            library.selectedAlbum = nil
            library.selectedFolder = folder
        }
    }

    private func mergeDragged(_ key: String, into album: AlbumGroup) {
        // 拖到专辑上的是队列里的歌 → 视为"拖出播放列表"，从队列删除
        if let trackID = TrackDragPayload.id(from: key) {
            withAnimation(.easeInOut(duration: 0.2)) { library.removeFromQueue(trackID) }
            return
        }
        guard let source = library.albums.first(where: { AudioLibrary.albumKey($0) == key }) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            library.mergeAlbum(source, into: album)
        }
    }

    private func addDragged(_ key: String, to folder: AlbumFolder) {
        if let trackID = TrackDragPayload.id(from: key) {
            withAnimation(.easeInOut(duration: 0.2)) { library.removeFromQueue(trackID) }
            return
        }
        guard let source = library.albums.first(where: { AudioLibrary.albumKey($0) == key }) else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            library.addAlbum(source, toFolder: folder.id)
        }
    }

    private var renameAlertBinding: Binding<Bool> {
        Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })
    }

    private func autoScrollZone(dir: Int) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .contentShape(Rectangle())
            .onDrop(of: [.text], isTargeted: Binding(
                get: { autoScrollDir == dir },
                set: { v in
                    if v {
                        autoScrollDir = dir
                    } else if autoScrollDir == dir {
                        autoScrollDir = 0
                    }
                })) { _ in false }
    }

    private func startAutoScroll(_ dir: Int) {
        autoScrollTask?.cancel()
        // 拖动的是播放列表里的曲目 → 主界面不跟着滚
        guard !library.isQueueDragActive, dir != 0, let sv = scrollRef.view else { return }
        let clip = sv.contentView
        let flipped = clip.isFlipped
        autoScrollTask = Task { @MainActor in
            var elapsed = 0.0
            while !Task.isCancelled && autoScrollDir == dir {
                let speed = 4.0 + min(elapsed / 0.25, 1.0) * 5.0
                var proposed = clip.bounds
                proposed.origin.y += (flipped ? 1 : -1) * CGFloat(dir) * speed
                let allowed = clip.constrainBoundsRect(proposed)
                if abs(allowed.origin.y - clip.bounds.origin.y) > 0.01 {
                    clip.scroll(to: allowed.origin)
                    sv.reflectScrolledClipView(clip)
                }
                elapsed += 1.0 / 60.0
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }
}

// MARK: - 专辑卡片

struct AlbumCard: View {
    let album: AlbumGroup
    var onPlay: () -> Void = {}
    /// 正在为该专辑添加歌词时的进度（0…1）；nil 表示没有进行中的任务
    var lyricsProgress: Double? = nil
    /// 有别的专辑被拖到这张卡片上时回调（参数是拖拽源专辑的稳定键）
    var onDropAlbumKey: ((String) -> Void)? = nil
    /// 有值时，封面参与「专辑夹 → 网格」的 hero 过渡
    var heroNamespace: Namespace.ID? = nil
    /// true = 作为 hero 的源（专辑夹图标里的那一层）；false = 目标端
    var heroIsSource: Bool = false
    /// 是否上报封面矩形（只有专辑夹内视图需要；主网格上报 100 个会拖慢滚动）
    var measureCoverRect: Bool = false
    @State private var isDropTarget = false
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                // hero 修饰符要挂在「最终的 frame/clip 之后」，否则参与形变的是内容原始尺寸，
                // 飞行途中只有位移、没有尺寸变化
                let cover = CoverArtwork(artwork: album.artwork, fallbackName: album.name, size: 44)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .background(
                        Group {
                            if measureCoverRect {
                                GeometryReader { g in
                                    Color.clear.preference(
                                        key: AlbumCoverRectKey.self,
                                        value: [AudioLibrary.albumKey(album): g.frame(in: .global)]
                                    )
                                }
                            }
                        }
                    )
                cover
            }
                .overlay(alignment: .bottomTrailing) {
                    Button(action: onPlay) {
                        Image(systemName: "play.circle.fill")
                            .font(.title)
                            .foregroundStyle(.white.opacity(0.9))
                            .padding(8)
                    }
                    .buttonStyle(.plain)
                }
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
                // 添加歌词进度：封面底部一条细进度条，完成/取消后自动消失
                .overlay(alignment: .bottom) {
                    if let progress = lyricsProgress {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Rectangle()
                                    .fill(.black.opacity(0.35))
                                Rectangle()
                                    .fill(Color(red: 0.30, green: 0.85, blue: 0.38))   // 明亮草绿
                                    .frame(width: max(0, min(1, progress)) * g.size.width)
                            }
                        }
                        .frame(height: 4)          // 贴着封面底边，不留内边距
                        .animation(.easeOut(duration: 0.25), value: progress)
                        .transition(.opacity)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(album.name)
                    .font(.headline)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                Text("\(album.artist) · \(album.tracks.count) 首")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
            }
        }
        // 拖动这张专辑 → 拖到另一张专辑/专辑夹上即可合并
        .onDrag {
            NSItemProvider(object: AudioLibrary.albumKey(album) as NSString)
        }
        .onDrop(of: [.text], isTargeted: Binding(
            get: { isDropTarget },
            set: { isDropTarget = $0 && onDropAlbumKey != nil }
        )) { providers in
            guard let provider = providers.first,
                  AudioLibrary.albumKey(album) != "",
                  let handler = onDropAlbumKey else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let key = object as? String else { return }
                DispatchQueue.main.async { handler(key) }
            }
            return true
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .padding(-4)
                    .transition(.opacity)
            }
        }
        .scaleEffect(isDropTarget ? 1.03 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isDropTarget)
    }
}

// MARK: - 专辑夹卡片

struct AlbumFolderCard: View {
    let folder: AlbumFolder
    let members: [AlbumGroup]
    var theme: AppTheme
    var hero: Namespace.ID
    var onOpen: () -> Void = {}
    var onPlayAll: () -> Void = {}
    var onDropAlbumKey: ((String) -> Void)? = nil
    /// 上报卡片在屏幕上的位置：展开动画要以此为起点
    var onFrameChange: ((CGRect) -> Void)? = nil
    @State private var isDropTarget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // 封面尺寸跟随格子（原来写死 132，格宽一变图标就会"上移"）
            GeometryReader { g in
                let side = min(g.size.width, g.size.height)
                ZStack {
                    // 最多 3 张封面错位堆叠，形成"一叠唱片"的观感
                    ForEach(Array(members.prefix(3).enumerated().reversed()), id: \.element.id) { index, album in
                        CoverArtwork(artwork: album.artwork, fallbackName: album.name, size: 40)
                            .frame(width: side, height: side)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .rotationEffect(.degrees(Double(index) * 3.2 - 3.2))
                            .offset(x: CGFloat(index) * side * 0.038,
                                    y: CGFloat(index) * -side * 0.030)
                    }
                    if members.isEmpty {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(theme.secondaryText.opacity(0.15))
                            .frame(width: side, height: side)
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .aspectRatio(1, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill").font(.system(size: 10, weight: .bold))
                    Text("\(members.count) 张").font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(8)
            }
            .overlay(alignment: .bottomLeading) {
                Button(action: onPlayAll) {
                    Image(systemName: "play.circle.fill")
                        .font(.title)
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(8)
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(folder.name)
                    .font(.headline)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                Text("\(members.count) 张专辑 · \(members.reduce(0) { $0 + $1.tracks.count }) 首")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
            }
        }
        .onDrop(of: [.text], isTargeted: $isDropTarget) { providers in
            guard let provider = providers.first, let handler = onDropAlbumKey else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let key = object as? String else { return }
                DispatchQueue.main.async { handler(key) }
            }
            return true
        }
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    .padding(-4)
                    .transition(.opacity)
            }
        }
        .scaleEffect(isDropTarget ? 1.03 : 1)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: isDropTarget)
        // 上报卡片在屏幕上的位置（展开动画的起点）
        .background(
            GeometryReader { g in
                Color.clear.preference(key: FolderFrameKey.self,
                                       value: [folder.id: g.frame(in: .global)])
            }
        )
    }
}

// MARK: - 封面（真实图或渐变占位）

struct CoverArtwork: View {
    let artwork: NSImage?
    let fallbackName: String
    let size: CGFloat

    var body: some View {
        Group {
            if let artwork {
                // 走缩略图缓存：避免每次布局都对原始大图做实时缩放
                Image(nsImage: CoverThumbCache.shared.thumbnail(for: artwork, maxDimension: 512))
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: gradientFor(fallbackName),
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
        }
    }
}

func gradientFor(_ name: String) -> [Color] {
    let palettes: [[Color]] = [
        [.indigo, .purple], [.pink, .orange], [.teal, .cyan],
        [.blue, .mint], [.orange, .red], [.yellow, .orange],
        [.cyan, .blue], [.red, .brown]
    ]
    let h = abs(name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % palettes.count
    return palettes[h]
}

// MARK: - 动态封面（cover.mp4 视频播放）

/// Hero 封面动画修饰符：固定 578 尺寸 + scaleEffect 缩放（对 NSViewRepresentable
/// 视频层，frame 尺寸动画会跳变，scaleEffect 是纯图层变换，平滑且开/关对称）。
/// 视觉圆角随进度 10 → 22 线性渐变（与 frame 动画版一致），corner 做缩放补偿：
/// corner × scale = visualCorner，clip 跟随缩放，无跳变、无切角。
struct HeroCover: Animatable, ViewModifier {
    var progress: CGFloat  // 0 = 播放栏小封面形态，1 = 全屏大封面
    /// 大封面边长（随窗口高度自适应，480–640pt）
    var side: CGFloat = 578
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let scale = (54.0 / side) + (1.0 - 54.0 / side) * progress
        let visualCorner = 10.0 + (22.0 - 10.0) * progress  // 视觉圆角：10 → 22
        let corner = visualCorner / scale  // 缩放补偿：缩放后视觉圆角恒 = visualCorner
        return content
            .frame(width: side, height: side)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .scaleEffect(scale)
    }
}

/// 共享播放器：小封面与大封面共用一个 AVPlayer，保证进度同步、
/// 开/关大封面 Hero 动画画面一致（各视图只挂自己的 AVPlayerLayer）。
final class DynamicCoverManager {
    static let shared = DynamicCoverManager()
    private var player: AVPlayer?
    private var currentURL: URL?
    private var endObserver: NSObjectProtocol?
    private var refCount = 0

    /// 视图挂接时调用（小封面/大封面各挂一次）；无人使用时自动暂停省电
    func attach() {
        refCount += 1
    }

    func detach() {
        refCount -= 1
        if refCount <= 0 {
            refCount = 0
            player?.pause()
        }
    }

    /// 返回播放给定动态封面的共享 AVPlayer（同一 URL 复用，换 URL 换片）
    func player(for url: URL) -> AVPlayer? {
        if url != currentURL {
            currentURL = url
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            let p = AVPlayer()
            p.isMuted = true
            p.volume = 0
            p.actionAtItemEnd = .none
            let item = AVPlayerItem(url: url)
            p.replaceCurrentItem(with: item)
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                guard let self, let p = self.player else { return }
                p.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
                p.play()
            }
            player = p
            p.play()
        }
        if player?.timeControlStatus != .playing, refCount > 0 {
            player?.play()
        }
        return player
    }
}

/// 播放文件夹里的动态封面视频：静音、循环、裁剪填充，随曲目切换自动换片。
struct DynamicCoverView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> VideoPlayerNSView {
        VideoPlayerNSView(url: url)
    }

    func updateNSView(_ nsView: VideoPlayerNSView, context: Context) {
        nsView.setURL(url)
    }
}

final class VideoPlayerNSView: NSView {
    private var playerLayer: AVPlayerLayer?
    private var currentURL: URL?

    init(url: URL) {
        super.init(frame: .zero)
        wantsLayer = true
        DynamicCoverManager.shared.attach()
        let layer = AVPlayerLayer(player: DynamicCoverManager.shared.player(for: url))
        layer.videoGravity = .resizeAspectFill
        layer.frame = bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        self.layer?.addSublayer(layer)
        playerLayer = layer
        currentURL = url
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setURL(_ url: URL) {
        guard url != currentURL else { return }
        currentURL = url
        playerLayer?.player = DynamicCoverManager.shared.player(for: url)
    }

    override func layout() {
        super.layout()
        playerLayer?.frame = bounds
    }

    /// 不拦鼠标：视频层只负责显示，点击/拖动交给上层的 SwiftUI 手势
    /// （否则悬浮窗在封面上按下拖不动）
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    deinit {
        DynamicCoverManager.shared.detach()
        playerLayer?.removeFromSuperlayer()
    }
}

// MARK: - 专辑详情（曲目列表）

struct AlbumDetailView: View {
    let album: AlbumGroup
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }
    /// 多碟专辑：当前查看的是第几张碟（nil = 碟列表）
    @State private var selectedDisc: Int?

    /// 按碟号分组（碟号缺失视为第 1 碟），组内保持专辑原本的曲序
    private var discs: [(disc: Int, tracks: [AudioTrack])] {
        let grouped = Dictionary(grouping: album.tracks) { $0.discNumber ?? 1 }
        return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
    }

    private var isMultiDisc: Bool { discs.count > 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header

                if isMultiDisc, let disc = selectedDisc {
                    discContent(disc)
                } else if isMultiDisc {
                    discList
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(album.tracks) { track in
                            TrackRow(track: track, library: library)
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(ScrollbarStyler())
        .onChange(of: album.id) { _ in selectedDisc = nil }
    }

    // 顶部：返回 / 封面 / 标题（多碟时标题下方显示碟数）
    private var header: some View {
        HStack(spacing: 16) {
            Button {
                if isMultiDisc, selectedDisc != nil {
                    selectedDisc = nil            // 从碟内容退回碟列表
                } else {
                    library.selectedAlbum = nil
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
            }
            .buttonStyle(.glass)
            .controlSize(.large)

            CoverArtwork(artwork: album.artwork, fallbackName: album.name, size: 60)
                .frame(width: 90, height: 90)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)

            VStack(alignment: .leading, spacing: 4) {
                Text(album.name)
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(theme.primaryText)
                Text(isMultiDisc
                     ? "\(album.artist) · \(discs.count) 张 CD · \(album.tracks.count) 首"
                     : "\(album.artist) · \(album.tracks.count) 首")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer()

            Button {
                library.playAlbum(album)
            } label: {
                Label("播放全部", systemImage: "play.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(theme.secondaryText.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    // 多碟：碟列表（点进去才显示曲目）
    private var discList: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 14)],
                  spacing: 14) {
            ForEach(discs, id: \.disc) { item in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedDisc = item.disc }
                } label: {
                    HStack(spacing: 12) {
                        Text(String(format: "%02d", item.disc))
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .foregroundStyle(theme.primaryText)
                            .frame(width: 52, height: 52)
                            .background(theme.secondaryText.opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 3) {
                            Text("CD \(item.disc)")
                                .font(.headline)
                                .foregroundStyle(theme.primaryText)
                            Text("\(item.tracks.count) 首")
                                .font(.subheadline)
                                .foregroundStyle(theme.secondaryText)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(theme.secondaryText)
                    }
                    .padding(12)
                    .background(.white.opacity(nightMode ? 0.06 : 0.35),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("播放这张 CD") {
                        library.playQueue = item.tracks
                        if let first = item.tracks.first { library.play(first) }
                    }
                }
            }
        }
    }

    // 多碟：某一张碟的曲目
    private func discContent(_ disc: Int) -> some View {
        let tracks = discs.first { $0.disc == disc }?.tracks ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("CD \(disc)")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.primaryText)
                Text("\(tracks.count) 首")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)
                Spacer()
                Button {
                    library.playQueue = tracks
                    if let first = tracks.first { library.play(first) }
                } label: {
                    Label("播放这张 CD", systemImage: "play.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.primaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.secondaryText.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            LazyVStack(spacing: 6) {
                ForEach(tracks) { track in
                    TrackRow(track: track, library: library)
                }
            }
        }
    }
}

// MARK: - 曲目行（复用）

struct TrackRow: View {
    let track: AudioTrack
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }
    private var isPlaying: Bool { library.currentTrack?.id == track.id }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                library.playTrack(track)
            } label: {
                HStack(spacing: 12) {
                    // 左侧：该歌曲所属专辑的封面缩略图（原来是音符图标）
                    CoverArtwork(artwork: track.artwork, fallbackName: track.album, size: 15)
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(.white.opacity(isPlaying ? 0.30 : 0.12), lineWidth: 0.8)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            // 播放中的那首：封面右下角加一个小喇叭角标（保留原来的"正在播放"识别）
                            if isPlaying {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(2.5)
                                    .background(Circle().fill(.black.opacity(0.62)))
                                    .offset(x: 4, y: 4)
                            }
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body)
                            .foregroundStyle(theme.primaryText)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(library.formatTime(track.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                library.toggleFavorite(track)
            } label: {
                Image(systemName: library.isFavorite(track) ? "heart.fill" : "heart")
                    .foregroundStyle(library.isFavorite(track) ? .red : theme.secondaryText)
                    .frame(width: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background {
            if library.currentTrack?.id == track.id {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(theme.selectionFill)
            }
        }
        .contextMenu {
            if !library.playlists.isEmpty {
                Menu("加入播放列表") {
                    ForEach(library.playlists) { playlist in
                        Button(playlist.name) {
                            library.addToPlaylist(track, playlist)
                        }
                    }
                }
            }
        }
        // 拖到右侧播放列表面板即可加入队列
        .onDrag {
            let provider = NSItemProvider(object: (TrackDragPayload.make(track.id)) as NSString)
            provider.suggestedName = TrackDragPayload.make(track.id)   // 供落点同步识别
            return provider
        }
    }
}

// MARK: - 播放列表曲目行

struct PlaylistTrackRow: View {
    let track: AudioTrack
    let playlist: Playlist
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                library.playTrack(track)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: library.currentTrack?.id == track.id
                          ? "speaker.wave.2.fill" : "music.note")
                        .foregroundStyle(library.currentTrack?.id == track.id
                                         ? theme.primaryText : theme.secondaryText)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.body)
                            .foregroundStyle(theme.primaryText)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(library.formatTime(track.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                library.removeFromPlaylist(track, playlist)
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(theme.secondaryText)
                    .frame(width: 24)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background {
            if library.currentTrack?.id == track.id {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(theme.selectionFill)
            }
        }
    }
}

// MARK: - 歌曲列表

struct SongListView: View {
    @ObservedObject var library: AudioLibrary
    var hero: Namespace.ID
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    private var searchText: String {
        get { library.songSearchText }
        nonmutating set { library.songSearchText = newValue }
    }

    private var filteredTracks: [AudioTrack] {
        guard !searchText.isEmpty else { return library.tracks }
        return library.tracks.filter {
            $0.title.localizedCaseInsensitiveContains(searchText) ||
            $0.artist.localizedCaseInsensitiveContains(searchText) ||
            $0.album.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("歌曲")
                            .font(.largeTitle.weight(.bold))
                            .foregroundStyle(theme.primaryText)
                        Text("\(library.tracks.count) 首歌曲")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                    }
                    Spacer()
                    ZStack {
                        // 吸顶时原位留占位（保持标题行高度），真正的框飞到顶部
                        Color.clear.frame(width: 220, height: 34)
                        if !library.songSearchPinned {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .foregroundStyle(theme.secondaryText)
                                TextField("搜索歌曲", text: Binding(
                                    get: { library.songSearchText },
                                    set: { library.songSearchText = $0 }
                                ))
                                .textFieldStyle(.plain)
                                .foregroundStyle(theme.primaryText)
                            }
                            .padding(.horizontal, 12)
                            .frame(width: 220, height: 34)
                            .glassEffect(in: Capsule())
                            .matchedGeometryEffect(id: "songSearch", in: hero)
                        }
                    }
                }

                if filteredTracks.isEmpty {
                    Text(searchText.isEmpty ? "曲库为空，点击右上角「扫描音乐」导入" : "没有匹配的歌曲")
                        .foregroundStyle(theme.secondaryText)
                        .padding(.top, 20)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredTracks) { track in
                            TrackRow(track: track, library: library)
                        }
                    }
                }
            }
            .padding(18)
            .background(
                ScrollOffsetReader { y in
                    // 滚过标题行（≈56pt）后搜索栏吸到顶栏；同一次事务里改状态，
                    // matchedGeometryEffect 会把它「飞」到新位置（不是淡入淡出）
                    SearchDebug.log("y=\(Int(y))")
                    let pinned = y > -52
                    guard pinned != library.songSearchPinned else { return }
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                        library.songSearchPinned = pinned
                    }
                }
            )
        }
        .onDisappear { library.songSearchPinned = false }
        .background(ScrollbarStyler())
    }
}

// MARK: - 最近播放

struct RecentListView: View {
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("最近播放")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(theme.primaryText)
                Text("\(library.recentTracks.count) 首")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)

                if library.recentTracks.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "clock")
                            .font(.system(size: 40))
                            .foregroundStyle(theme.tertiaryText)
                        Text("还没有播放记录")
                            .foregroundStyle(theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(library.recentTracks) { track in
                            TrackRow(track: track, library: library)
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(ScrollbarStyler())
    }
}

// MARK: - 艺术家列表

struct ArtistListView: View {
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }
    @State private var selectedArtist: String?

    private var artistNames: [String] {
        Set(library.tracks.map { $0.artist })
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var selectedTracks: [AudioTrack] {
        guard let artist = selectedArtist else { return [] }
        return library.tracks.filter { $0.artist == artist }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let artist = selectedArtist {
                    HStack(spacing: 12) {
                        Button {
                            selectedArtist = nil
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(theme.primaryText)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(artist)
                                .font(.largeTitle.weight(.bold))
                                .foregroundStyle(theme.primaryText)
                            Text("\(selectedTracks.count) 首歌曲")
                                .font(.subheadline)
                                .foregroundStyle(theme.secondaryText)
                        }
                        Spacer()
                    }

                    LazyVStack(spacing: 6) {
                        ForEach(selectedTracks) { track in
                            TrackRow(track: track, library: library)
                        }
                    }
                } else {
                    Text("艺术家")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(theme.primaryText)
                    Text("\(artistNames.count) 位艺术家")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)

                    VStack(spacing: 6) {
                        ForEach(artistNames, id: \.self) { artist in
                            Button {
                                selectedArtist = artist
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "person.crop.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(theme.primaryText)
                                    Text(artist)
                                        .font(.body)
                                        .foregroundStyle(theme.primaryText)
                                    Spacer()
                                    Text("\(library.tracks.filter { $0.artist == artist }.count) 首")
                                        .font(.caption)
                                        .foregroundStyle(theme.secondaryText)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(theme.fieldFill)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(ScrollbarStyler())
    }
}

// MARK: - 收藏

struct FavoritesView: View {
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("收藏")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(theme.primaryText)
                Text("\(library.favoriteTracks.count) 首歌曲")
                    .font(.subheadline)
                    .foregroundStyle(theme.secondaryText)

                if library.favoriteTracks.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "heart")
                            .font(.system(size: 40))
                            .foregroundStyle(theme.tertiaryText)
                        Text("还没有收藏的歌曲\n在歌曲列表点击右侧的心形图标收藏")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(library.favoriteTracks) { track in
                            TrackRow(track: track, library: library)
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(ScrollbarStyler())
    }
}

// MARK: - 播放列表视图

struct PlaylistView: View {
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let playlist = library.selectedPlaylist {
                    HStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 36))
                            .foregroundStyle(theme.primaryText)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(playlist.name)
                                .font(.largeTitle.weight(.bold))
                                .foregroundStyle(theme.primaryText)
                            Text("\(library.tracks(in: playlist).count) 首歌曲")
                                .font(.subheadline)
                                .foregroundStyle(theme.secondaryText)
                        }
                        Spacer()
                        Button {
                            library.deletePlaylist(playlist)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                    }

                    let playlistTracks = library.tracks(in: playlist)
                    if playlistTracks.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "music.note.list")
                                .font(.system(size: 40))
                                .foregroundStyle(theme.tertiaryText)
                            Text("播放列表是空的\n在歌曲列表右键歌曲加入播放列表")
                                .multilineTextAlignment(.center)
                                .foregroundStyle(theme.secondaryText)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(playlistTracks) { track in
                                PlaylistTrackRow(track: track, playlist: playlist, library: library)
                            }
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 40))
                            .foregroundStyle(theme.tertiaryText)
                        Text("选择或新建一个播放列表")
                            .foregroundStyle(theme.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                }
            }
            .padding(18)
        }
    }
}

// MARK: - 正在播放栏

struct NowPlayingBar: View {
    @ObservedObject var library: AudioLibrary
    var coverNamespace: Namespace.ID
    @Binding var showFullCover: Bool
    @Binding var coverVisible: Bool
    @AppStorage("nightMode") private var nightMode = true
    @AppStorage("dynamicCoverEnabled") private var dynamicCoverEnabled = true
    private var theme: AppTheme { nightMode ? .night : .day }

    /// 播放栏前景色：白天模式按封面平均亮度反色
    /// （亮封面 → 深色图标；暗封面 → 白色图标），夜间模式保持白色
    private var isBarInverted: Bool { !nightMode && library.albumPalette.luminance > 0.45 }
    private var fgPrimary: Color { isBarInverted ? Color.black.opacity(0.84) : theme.primaryText }
    private var fgSecondary: Color { isBarInverted ? Color.black.opacity(0.56) : theme.secondaryText }
    private var fgTertiary: Color { isBarInverted ? Color.black.opacity(0.40) : theme.tertiaryText }
    @State private var seekPosition: Double = 0
    @State private var isDragging = false
    @State private var isVolumeDragging = false

    var body: some View {
        HStack(spacing: 0) {
            // 左栏：封面 + 歌曲信息
            HStack(spacing: 14) {
                Group {
                    if dynamicCoverEnabled, let dyn = library.currentTrack?.dynamicCoverURL {
                        DynamicCoverView(url: dyn)
                    } else {
                        CoverArtwork(artwork: library.currentTrack?.artwork,
                                     fallbackName: library.currentTrack?.title ?? "music",
                                     size: 28)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .opacity(coverVisible ? 0 : 1)  // 大封面激活期间隐藏小封面（关闭动画结束后再现）
                    .animation(nil, value: coverVisible)
                    .background(GeometryReader { g in
                        Color.clear
                            .onAppear {
                                CoverFrameStore.shared.smallCoverFrame = g.frame(in: .global)
                            }
                            .onChange(of: g.frame(in: .global)) { newFrame in
                                CoverFrameStore.shared.smallCoverFrame = newFrame
                            }
                    })
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: coverAnimationDuration)) {
                            showFullCover = true
                        }
                    }

                VStack(alignment: .leading, spacing: 3) {
                    Text(library.currentTrack?.title ?? "未在播放")
                        .font(.headline)
                        .foregroundStyle(fgPrimary)
                        .lineLimit(1)
                        .id(library.currentTrack?.id)  // 切歌时强制重建（防御 UI 不刷新）
                    HStack(spacing: 6) {
                        Text(library.currentTrack.map { "\($0.artist) — \($0.album)" } ?? "选择一首歌曲开始播放")
                            .lineLimit(1)
                        if let sr = library.currentTrack?.sampleRateText {
                            Text("· \(sr)")
                                .foregroundStyle(fgTertiary)
                        }
                        if let bd = library.currentTrack?.bitDepthText {
                            Text("· \(bd)")
                                .foregroundStyle(fgTertiary)
                        }
                        if let br = library.liveBitrate, br > 0 {
                            Text("· \(br) kbps")
                                .foregroundStyle(fgTertiary)
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(fgSecondary)
                    .id(library.currentTrack?.id)  // 切歌时强制重建
                }
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // 中栏：播放控制（固定中央，圆形液态玻璃）+ 随机/循环
            HStack(spacing: 16) {
                // 随机播放
                Button {
                    library.isShuffled.toggle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(library.isShuffled ? fgPrimary : fgTertiary)
                        .frame(width: 34, height: 34)
                        .glassEffect(nightMode ? .clear : .regular, in: Circle())
                }
                .buttonStyle(.plain)
                .help(library.isShuffled ? "随机播放：开" : "随机播放：关")

                Button { library.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(fgPrimary)
                        .frame(width: 48, height: 48)
                        .glassEffect(nightMode ? .clear : .regular, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(library.tracks.isEmpty)

                Button { library.togglePlay() } label: {
                    Image(systemName: library.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title.weight(.bold))
                        .foregroundStyle(fgPrimary)
                        .frame(width: 62, height: 62)
                        .glassEffect(nightMode ? .clear : .regular, in: Circle())
                        // 专辑主色光晕：每张专辑的播放按钮都带自己的色彩
                        .shadow(color: library.albumPalette.glow.opacity(0.55), radius: 22)
                }
                .buttonStyle(.plain)
                .disabled(library.currentTrack == nil)

                Button { library.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(fgPrimary)
                        .frame(width: 48, height: 48)
                        .glassEffect(nightMode ? .clear : .regular, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(library.tracks.isEmpty)

                // 循环模式：关 → 列表循环 → 单曲循环
                Button {
                    switch library.repeatMode {
                    case .off: library.repeatMode = .all
                    case .all: library.repeatMode = .one
                    case .one: library.repeatMode = .off
                    }
                } label: {
                    Image(systemName: library.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(library.repeatMode == .off ? fgTertiary : fgPrimary)
                        .frame(width: 34, height: 34)
                        .glassEffect(nightMode ? .clear : .regular, in: Circle())
                }
                .buttonStyle(.plain)
                .help(library.repeatMode == .one ? "单曲循环" : (library.repeatMode == .all ? "列表循环" : "不循环"))
            }
            .frame(width: 330)

            // 右栏：进度（可拖动） + 音量
            HStack(spacing: 14) {
                TimelineView(.animation(paused: !library.isPlaying || isDragging)) { _ in
                    // 逐帧读播放器的渲染时钟：进度条和秒数跟着屏幕刷新率走
                    let shown = isDragging ? seekPosition : min(library.smoothPlaybackTime(), max(1, duration))
                    HStack(spacing: 8) {
                        Text(library.formatTime(shown))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(fgSecondary)
                        VStack(spacing: 3) {
                            if isDragging {
                                Text(library.formatTime(seekPosition))
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(fgPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .glassEffect(in: Capsule())
                                    .transition(.opacity)
                            }
                            Slider(value: Binding(get: { shown }, set: { seekPosition = $0 }),
                                   in: 0...max(1, duration),
                                   onEditingChanged: { editing in
                                       isDragging = editing
                                       if !editing {
                                           library.seek(to: seekPosition)
                                       }
                                   })
                            .frame(width: 140)
                            .tint(library.albumPalette.lyricBright)
                        }
                        .animation(.easeInOut(duration: 0.15), value: isDragging)
                        Text(library.formatTime(library.currentTrack?.duration ?? 0))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(fgSecondary)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: library.volume == 0 ? "speaker.slash.fill" : "speaker.fill")
                        .foregroundStyle(fgSecondary)
                    VStack(spacing: 3) {
                        if isVolumeDragging {
                            Text("\(Int(library.volume * 100))%")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(fgPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .glassEffect(in: Capsule())
                                .transition(.opacity)
                        }
                        Slider(value: $library.volume, in: 0...1, onEditingChanged: { editing in
                            isVolumeDragging = editing
                        })
                        .frame(width: 80)
                        .tint(library.albumPalette.lyricBright)   // 与大封面进度条同一配色
                    }
                    .animation(.easeInOut(duration: 0.15), value: isVolumeDragging)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .onChange(of: library.currentTime) { t in
                if !isDragging {
                    seekPosition = t
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(theme.barGlass, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var duration: Double {
        library.currentTrack?.duration ?? 0
    }
}

// MARK: - 逐字歌词

/// 当前行歌词的「逐字高亮 + 轻微上浮」。
///
/// 为什么是遮罩而不是逐字改颜色：
/// 遮罩是一条**连续滑动的扫描线**，GPU 合成，看起来最丝滑；逐字改颜色是离散跳变，会显得一顿一顿。
///
/// 长句折行时会变成上下两行：如果用一个整块矩形当遮罩，两行会被同时从左往右扫。
/// 所以这里按**行**分别擦：用 NSFont 行高（实测与 SwiftUI 排版一致，132 = 66×2）
/// 把遮罩切成若干条横带，第 n 行只有在前一行擦完后才开始擦，阅读顺序正确。
///
/// 时间来自 `AudioLibrary.smoothPlaybackTime()`（播放器采样级），
/// 不能用 0.5s 的 progressTimer，否则每半秒跳一下。
struct KaraokeLineView: View {
    let text: String
    let fontSize: CGFloat
    let weight: Font.Weight
    let lineStart: Double
    let lineEnd: Double
    let startOffset: Double
    let lyricOffset: Double
    let isPlaying: Bool
    /// 高亮色 = 专辑主色提亮（每首歌的歌词高亮自带这张专辑的色调）
    let highlight: Color
    /// 高亮层相对文字的纵向偏移：大封面保留 2pt 的「轻微上浮」，
    /// 悬浮窗传 0 让高亮与文字完全重合（小字号下 2pt 会看成重影）
    var highlightLift: CGFloat = 2

    var body: some View {
        ZStack(alignment: .leading) {
            // 底层：未唱部分
            Text(text)
                .foregroundColor(.white.opacity(0.42))
            // 高亮层：被逐行擦过的扫描线点亮 + 轻微上浮
            Text(text)
                .foregroundColor(highlight)
                .mask { wipeMask }
                .offset(y: -highlightLift)
        }
        .font(.system(size: fontSize, weight: weight))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 遮罩：按行依次擦过（Canvas 每帧只画几条渐变横带，成本极低）
    private var wipeMask: some View {
        GeometryReader { geo in
            TimelineView(.animation(paused: !isPlaying)) { _ in
                let p = progress
                let lh = lineHeight
                Canvas { context, size in
                    let rows = max(1, Int((size.height / lh).rounded()))
                    let cursor = p * Double(rows)          // 整体进度 → 行内进度
                    for row in 0..<rows {
                        let fraction = min(max(cursor - Double(row), 0), 1)
                        guard fraction > 0 else { continue }
                        let y = CGFloat(row) * lh
                        let rect = CGRect(x: 0, y: y, width: size.width, height: lh)
                        // 行内：左白右透明，边缘羽化，扫过去更柔和
                        let feather = 0.02
                        let a = max(0, min(1, fraction - feather))
                        let b = max(a, min(1, fraction + feather))
                        let shading = GraphicsContext.Shading.linearGradient(
                            Gradient(stops: [
                                .init(color: .white, location: 0),
                                .init(color: .white, location: a),
                                .init(color: .clear, location: b),
                                .init(color: .clear, location: 1)
                            ]),
                            startPoint: CGPoint(x: 0, y: y),
                            endPoint: CGPoint(x: size.width, y: y)
                        )
                        context.fill(Path(rect), with: shading)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    /// SwiftUI 单行文字高度（实测 56pt semibold = 66pt，与 NSFont 度量一致）
    private var lineHeight: CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize, weight: weight == .semibold ? .semibold : .regular)
        return max(1, font.ascender - font.descender + font.leading)
    }

    /// 当前行已唱比例
    private var progress: Double {
        let span = lineEnd - lineStart
        let t = AudioLibrary.shared.smoothPlaybackTime() + startOffset + lyricOffset
        guard span > 0.01 else { return t >= lineEnd ? 1 : 0 }
        return min(max((t - lineStart) / span, 0), 1)
    }
}


/// 可动画的字号：SwiftUI 会按 animatableData 逐帧插值 size，
/// 让「小字 → 大字」是连续放大，而不是两个不同视图硬替换。
private struct AnimatableFontSize: ViewModifier, Animatable {
    var size: CGFloat
    var weight: Font.Weight

    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

// MARK: - 拖拽自动滚动：找到外层 NSScrollView

/// 弱引用持有 SwiftUI ScrollView 背后的 NSScrollView
final class ScrollRef {
    weak var view: NSScrollView?
}

/// 透明探针：挂在 ScrollView 内容里，向上遍历找到 NSScrollView 并交出去
struct ScrollCatcher: NSViewRepresentable {
    let onFound: (NSScrollView) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = CatcherView()
        v.onFound = onFound
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    final class CatcherView: NSView {
        var onFound: ((NSScrollView) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            var p: NSView? = superview
            while let cur = p {
                if let sv = cur as? NSScrollView {
                    onFound?(sv)
                    return
                }
                p = cur.superview
            }
        }
    }
}

// MARK: - 播放波形（六根竖线，随播放上下跳动）

struct WaveformBars: View {
    var isPlaying: Bool
    var color: Color
    var barCount: Int = 6
    var barWidth: CGFloat = 2
    var spacing: CGFloat = 2
    var maxHeight: CGFloat = 11
    var minHeight: CGFloat = 3

    var body: some View {
        TimelineView(.animation(paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: spacing) {
                ForEach(0..<barCount, id: \.self) { i in
                    Capsule()
                        .fill(color)
                        .frame(width: barWidth, height: height(at: t, index: i))
                }
            }
            .frame(height: maxHeight)
        }
    }

    private func height(at time: TimeInterval, index: Int) -> CGFloat {
        guard isPlaying else { return minHeight + (maxHeight - minHeight) * 0.18 }
        // 每根线不同频率 + 不同相位，形成自然的波纹起伏
        let speed = 3.2 + Double(index) * 0.85
        let phase = Double(index) * 1.15 + 0.6
        let wave = (sin(time * speed + phase) + 1) / 2          // 0…1
        let secondary = (sin(time * (speed * 0.57) + phase * 1.7) + 1) / 2
        let mixed = wave * 0.7 + secondary * 0.3
        return minHeight + (maxHeight - minHeight) * CGFloat(mixed)
    }
}
