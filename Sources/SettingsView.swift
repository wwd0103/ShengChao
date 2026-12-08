import SwiftUI
import AppKit

// MARK: - 分区

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general, playback, appearance, lyrics, library, advanced, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "通用"
        case .playback: return "播放"
        case .appearance: return "外观"
        case .lyrics: return "歌词"
        case .library: return "曲库"
        case .advanced: return "高级"
        case .about: return "关于"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .playback: return "play.circle"
        case .appearance: return "paintpalette"
        case .lyrics: return "text.quote"
        case .library: return "music.note.list"
        case .advanced: return "wrench.and.screwdriver"
        case .about: return "info.circle"
        }
    }

    var subtitle: String {
        switch self {
        case .general: return "启动与窗口行为"
        case .playback: return "播放器与系统集成"
        case .appearance: return "主题、封面与配色"
        case .lyrics: return "逐字高亮与时间轴"
        case .library: return "扫描、缓存与文件"
        case .advanced: return "诊断与重置"
        case .about: return "版本与开源信息"
        }
    }
}

// MARK: - 设置窗口

struct SettingsView: View {
    /// 关闭回调（现在是主窗口内的整页覆盖层，不再依赖独立窗口）
    var onClose: () -> Void = {}

    @ObservedObject private var library = AudioLibrary.shared

    @AppStorage("nightMode") private var nightMode = true
    @AppStorage("energySaving") private var energySaving = false
    @AppStorage("dynamicCoverEnabled") private var dynamicCoverEnabled = true
    @AppStorage("cover3DEnabled") private var cover3DEnabled = false
    @AppStorage(scanConcurrencyPrefKey) private var scanConcurrency = 0
    @AppStorage("settingsWindowOpen") private var settingsWindowOpen = false
    @AppStorage("nowPlayingEnabled") private var nowPlayingEnabled = true
    @AppStorage("depthPrefetchEnabled") private var depthPrefetchEnabled = true
    @AppStorage("albumColorEnabled") private var albumColorEnabled = true
    @AppStorage("karaokeEnabled") private var karaokeEnabled = true
    @AppStorage("stayWindowedOnLaunch") private var stayWindowedOnLaunch = true

    @State private var section: SettingsSection = .general
    @AppStorage("albumViewMode") private var albumViewMode = "grid"
    @State private var hoveringClose = false
    @State private var hoverReady = false
    @State private var confirmReset = false
    @State private var cacheBytes: Int64 = 0
    @State private var depthBytes: Int64 = 0
    @State private var depthCount = 0

    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(width: 1)
            content
        }
        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 420, maxHeight: .infinity)
        // 整窗设置页：只留一层轻毛玻璃（不再加深色压暗底板）
        .background {
            Rectangle().fill(.ultraThinMaterial)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .topLeading) { closeButton }
        .alert("恢复默认设置？", isPresented: $confirmReset) {
            Button("取消", role: .cancel) {}
            Button("恢复", role: .destructive) { resetAllSettings() }
        } message: {
            Text("将清除本机所有声潮设置（扫描并发、封面形态、配色、歌词等），曲库文件不受影响。")
        }
        .onAppear {
            hoverReady = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { hoverReady = true }
            if scanConcurrency != 0 && !(1...12).contains(scanConcurrency) { scanConcurrency = 0 }
            refreshCacheSizes()
        }
    }

    // MARK: 侧边栏

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsSection.allCases) { item in
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { section = item }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.system(size: 12.5, weight: .medium))
                            .frame(width: 17)
                            .foregroundStyle(section == item ? Color.white.opacity(0.95) : theme.secondaryText)
                        Text(item.title)
                            .font(.system(size: 13))
                            .foregroundStyle(section == item ? theme.primaryText : theme.secondaryText)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(section == item ? Color.white.opacity(0.11) : .clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
            Text("声潮 \(appVersion)")
                .font(.system(size: 10.5))
                .foregroundStyle(theme.tertiaryText)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)
        }
        .padding(.top, 64)
        .padding(.horizontal, 10)
        .frame(width: 198)
    }

    // MARK: 内容区

    private var content: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(section.title)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(theme.primaryText)
                    Text(section.subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.tertiaryText)
                }
                .padding(.bottom, 2)

                switch section {
                case .general: generalSection
                case .playback: playbackSection
                case .appearance: appearanceSection
                case .lyrics: lyricsSection
                case .library: librarySection
                case .advanced: advancedSection
                case .about: aboutSection
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 28)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 各分区内容

    @ViewBuilder private var generalSection: some View {
        SettingsGroup(title: "窗口") {
            SettingsRow(title: "启动时保持窗口模式",
                        subtitle: "防止以全屏状态启动（全屏状态退出后下次启动仍是窗口）") {
                GlassToggle(isOn: $stayWindowedOnLaunch, help: "启动时保持窗口模式")
            }
            SettingsRow(title: "设置窗口跟随主窗口",
                        subtitle: "设置窗始终吸附在主窗口右上角，全屏时也可见") {
                Text("始终开启").font(.system(size: 12)).foregroundStyle(theme.tertiaryText)
            }
        }
    }

    @ViewBuilder private var playbackSection: some View {
        SettingsGroup(title: "系统集成") {
            SettingsRow(title: "系统「正在播放」",
                        subtitle: "媒体键、控制中心与锁屏显示曲目、封面和进度") {
                GlassToggle(isOn: $nowPlayingEnabled, help: "系统「正在播放」")
                    .onChange(of: nowPlayingEnabled) { _, on in
                        if !on { NowPlayingController.shared.clear() } else { NowPlayingController.shared.sync() }
                    }
            }
            SettingsRow(title: "自动预生成 3D 深度图",
                        subtitle: "扫描完成后在后台为专辑生成深度图，点开 3D 封面无需等待") {
                GlassToggle(isOn: $depthPrefetchEnabled, help: "自动预生成 3D 深度图")
            }
        }
    }

    @ViewBuilder private var appearanceSection: some View {
        SettingsGroup(title: "主题") {
            SettingsRow(title: "外观") {
                Picker("", selection: $nightMode) {
                    Text("夜间").tag(true)
                    Text("日间").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 132)
            }
            SettingsRow(title: "专辑色彩",
                        subtitle: "从封面提取主色，驱动背景光晕、进度条与歌词高亮") {
                GlassToggle(isOn: $albumColorEnabled, help: "专辑色彩")
                    .onChange(of: albumColorEnabled) { _, on in
                        library.applyAlbumColorSetting(enabled: on)
                    }
            }
            SettingsRow(title: "背景封面旋转",
                        subtitle: "播放时背景缓慢旋转；关闭可省电") {
                GlassToggle(isOn: Binding(
                    get: { !energySaving },
                    set: { energySaving = !$0; if !$0 { cover3DEnabled = false } }
                ), help: "背景封面旋转")
            }
        }

        SettingsGroup(title: "专辑页") {
            SettingsRow(title: "显示方式",
                        subtitle: "网格列表 / 封面流（3D 横向封面带，可用触控板旋转切换）") {
                Picker("", selection: Binding(
                    get: { albumViewMode },
                    set: { albumViewMode = $0 }
                )) {
                    Text("网格").tag("grid")
                    Text("封面流").tag("flow")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }
        }

        SettingsGroup(title: "封面") {
            SettingsRow(title: "封面形态",
                        subtitle: "3D 视差 / 视频动态封面 / 静态封面，三者只能选一个") {
                Picker("", selection: coverModeBinding) {
                    Text("静态").tag(0)
                    Text("动态").tag(1)
                    Text("3D").tag(2)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 186)
            }
        }
    }

    @ViewBuilder private var lyricsSection: some View {
        SettingsGroup(title: "显示") {
            SettingsRow(title: "逐字高亮",
                        subtitle: "当前行按演唱进度逐字点亮，并轻微上浮") {
                GlassToggle(isOn: $karaokeEnabled, help: "逐字高亮")
            }
        }

        SettingsGroup(title: "时间轴") {
            SettingsRow(title: "歌词偏移",
                        subtitle: "正数表示歌词提前显示；CUE 整轨与内嵌歌词都会跟随") {
                HStack(spacing: 8) {
                    Button("−") { nudgeLyricOffset(-0.1) }
                        .buttonStyle(SettingsMiniButtonStyle())
                    Text(String(format: "%+.1fs", library.lyricOffset))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 44)
                        .contentShape(Rectangle())
                        .onTapGesture { library.lyricOffset = 0 }
                    Button("+") { nudgeLyricOffset(0.1) }
                        .buttonStyle(SettingsMiniButtonStyle())
                }
            }
        }
    }

    @ViewBuilder private var librarySection: some View {
        SettingsGroup(title: "扫描") {
            SettingsRow(title: "扫描并发数",
                        subtitle: "自动按内存选择（8G→6 / 16G→8 / 16G以上→12），也可手动指定") {
                HStack(spacing: 10) {
                    Slider(value: concurrencyBinding, in: 1...12, step: 1)
                        .frame(width: 150)
                        .tint(library.albumPalette.primary)
                    Text(manualConcurrency == 0 ? "自动 · \(AudioLibrary.metadataConcurrency)" : "\(manualConcurrency)")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(manualConcurrency == 0 ? theme.secondaryText : theme.primaryText)
                        .frame(width: 62, alignment: .trailing)
                        .contentShape(Rectangle())
                        .onTapGesture { scanConcurrency = 0 }
                        .help(manualConcurrency == 0 ? "自动按设备选择" : "点按恢复自动")
                }
            }
        }

        SettingsGroup(title: "缓存") {
            SettingsRow(title: "扫描缓存",
                        subtitle: "元数据缓存，命中时重扫几乎瞬时完成（\(byteText(cacheBytes))）") {
                Button("清理") { clearScanCache() }
                    .buttonStyle(SettingsActionButtonStyle(tint: theme.primaryText))
            }
            SettingsRow(title: "3D 深度图",
                        subtitle: depthCount > 0 ? "\(depthCount) 张，\(byteText(depthBytes))，存放在专辑文件夹内" : "暂无缓存") {
                Button("清理") { clearDepthCache() }
                    .buttonStyle(SettingsActionButtonStyle(tint: theme.primaryText))
                    .disabled(depthCount == 0)
            }
        }
    }

    @ViewBuilder private var advancedSection: some View {
        SettingsGroup(title: "诊断") {
            SettingsRow(title: "崩溃报告",
                        subtitle: "异常退出时生成，位于 ~/Library/Logs/声潮") {
                Button("打开目录") { openCrashLogFolder() }
                    .buttonStyle(SettingsActionButtonStyle(tint: theme.primaryText))
            }
        }

        SettingsGroup(title: "重置") {
            SettingsRow(title: "恢复默认设置",
                        subtitle: "清除所有偏好设置，曲库与文件不受影响") {
                Button("恢复默认") { confirmReset = true }
                    .buttonStyle(SettingsActionButtonStyle(tint: Color(red: 1.0, green: 0.42, blue: 0.38)))
            }
        }
    }

    @ViewBuilder private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 62, height: 62)
                VStack(alignment: .leading, spacing: 3) {
                    Text("声潮").font(.system(size: 17, weight: .semibold)).foregroundStyle(theme.primaryText)
                    Text("版本 \(appVersion)").font(.system(size: 11.5)).foregroundStyle(theme.tertiaryText)
                    Text("无损音乐播放器 · SwiftUI").font(.system(size: 11.5)).foregroundStyle(theme.tertiaryText)
                }
            }
            SettingsGroup(title: "开源") {
                SettingsRow(title: "GitHub 仓库", subtitle: "wwd0103/ShengChao") {
                    Button("打开") {
                        if let url = URL(string: "https://github.com/wwd0103/ShengChao") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(SettingsActionButtonStyle(tint: theme.primaryText))
                }
                SettingsRow(title: "许可协议", subtitle: "MIT License") {
                    Text("").frame(width: 0)
                }
            }
        }
    }

    // MARK: 关闭按钮

    /// 左上角退出按钮：圆形液态玻璃 + xmark（悬停时图标提亮）
    private var closeButton: some View {
        // 圆形液态玻璃按钮（与主界面按钮同一套材质），用 onTapGesture 避开 SwiftUI Button 的崩溃路径
        Image(systemName: "xmark")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(theme.primaryText.opacity(hoveringClose ? 1.0 : 0.72))
            .frame(width: 32, height: 32)
            .glassEffect(.regular.interactive(), in: Circle())
            .contentShape(Circle())
            .onTapGesture { onClose() }
            .background(HoverDetector { hoveringClose = hoverReady && $0 })
            .animation(.easeInOut(duration: 0.15), value: hoveringClose)
            .padding(.leading, 16)
            .padding(.top, 12)
            .help("关闭设置")
    }

    // MARK: 绑定与工具

    private var manualConcurrency: Int {
        (1...12).contains(scanConcurrency) ? scanConcurrency : 0
    }

    private var concurrencyBinding: Binding<Double> {
        Binding(
            get: {
                let m = manualConcurrency
                return Double(m == 0 ? AudioLibrary.metadataConcurrency : m)
            },
            set: { scanConcurrency = Int($0.rounded()) }
        )
    }

    /// 封面形态：0 静态 / 1 动态 / 2 3D（三者互斥）
    private var coverModeBinding: Binding<Int> {
        Binding(
            get: {
                if cover3DEnabled { return 2 }
                if dynamicCoverEnabled { return 1 }
                return 0
            },
            set: { mode in
                cover3DEnabled = (mode == 2)
                dynamicCoverEnabled = (mode == 1)
            }
        )
    }

    private func nudgeLyricOffset(_ delta: Double) {
        let v = (library.lyricOffset + delta) * 10
        library.lyricOffset = (v.rounded() / 10)
    }

    private var appVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "?"
    }

    private func byteText(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        return f.string(fromByteCount: bytes)
    }

    private func refreshCacheSizes() {
        cacheBytes = ScanCache.shared.diskUsage()
        let folders = library.albums.compactMap { $0.folderURL }
        DispatchQueue.global(qos: .utility).async {
            let result = DepthCacheInspector.measure(folders: folders)
            DispatchQueue.main.async {
                depthCount = result.count
                depthBytes = result.bytes
            }
        }
    }

    private func clearScanCache() {
        ScanCache.shared.clearAll()
        cacheBytes = 0
    }

    private func clearDepthCache() {
        DepthCacheInspector.clear(folders: library.albums.compactMap { $0.folderURL })
        depthCount = 0
        depthBytes = 0
    }

    private func openCrashLogFolder() {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/声潮")
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    private func resetAllSettings() {
        let keys = ["nightMode", "energySaving", "dynamicCoverEnabled", "cover3DEnabled",
                    scanConcurrencyPrefKey, "nowPlayingEnabled", "depthPrefetchEnabled",
                    "albumColorEnabled", "karaokeEnabled", "stayWindowedOnLaunch",
                    "lyricOffset", "repeatMode", "shuffleEnabled", "volume"]
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        library.applyAlbumColorSetting(enabled: true)
    }
}

// MARK: - 行 / 分组容器

private struct SettingsGroup<Content: View>: View {
    @AppStorage("nightMode") private var nightMode = true
    let title: String
    @ViewBuilder var content: Content

    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.tertiaryText)
                .padding(.leading, 3)

            VStack(spacing: 0) { content }
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.white.opacity(0.055))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        }
    }
}

private struct SettingsRow<Accessory: View>: View {
    @AppStorage("nightMode") private var nightMode = true
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var accessory: Accessory

    private var theme: AppTheme { nightMode ? .night : .day }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.primaryText)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 14)
        .padding(.vertical, subtitle == nil ? 10 : 11)
    }
}

// MARK: - 小控件样式

private struct SettingsActionButtonStyle: ButtonStyle {
    var tint: Color = .white
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12))
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
    }
}

private struct SettingsMiniButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(configuration.isPressed ? 1 : 0.75))
            .frame(width: 24, height: 22)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.08))
            )
    }
}

// MARK: - 深度图缓存统计

enum DepthCacheInspector {
    private static let prefix = "cover3d_depth"

    static func measure(folders: [URL]) -> (count: Int, bytes: Int64) {
        var count = 0
        var bytes: Int64 = 0
        let fm = FileManager.default
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else { continue }
            for item in items where item.lastPathComponent.hasPrefix(prefix) {
                count += 1
                bytes += Int64((try? item.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        return (count, bytes)
    }

    static func clear(folders: [URL]) {
        let fm = FileManager.default
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { continue }
            for item in items where item.lastPathComponent.hasPrefix(prefix) {
                try? fm.removeItem(at: item)
            }
        }
    }
}
