import SwiftUI

/// 播放列表（播放队列）浮层：贴窗口右侧，材质与底部播放栏一致
struct QueuePanelView: View {
    @ObservedObject var library: AudioLibrary
    @AppStorage("nightMode") private var nightMode = true
    private var theme: AppTheme { nightMode ? .night : .day }

    var width: CGFloat = 268

    private var queue: [AudioTrack] { library.effectiveQueue }
    @State private var targetedIndex: Int? = nil     // 拖拽悬停到哪一行
    @State private var draggingID: UUID? = nil       // 正在拖的曲目
    @State private var lastDropAt = Date.distantPast  // 刚放下：这段时间内不要触发行的点击播放
    @State private var hiddenRowID: UUID? = nil        // 拖动/刚放下时隐藏的那一行
    @State private var droppedInsidePanel = true      // 本次拖动是否落在面板内
    @State private var scrollRef = ScrollRef()
    @State private var autoScrollDir = 0
    @State private var autoScrollTask: Task<Void, Never>?

    @State private var panelTargeted = false         // 悬停在面板空白处（追加到末尾）

    /// 当前曲之后要播的曲目
    private var upNext: [AudioTrack] {
        guard let cur = library.currentTrack,
              let idx = queue.firstIndex(where: { $0.id == cur.id }) else { return queue }
        return Array(queue.dropFirst(idx + 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
                .overlay(Color.white.opacity(0.08))
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        sectionTitle("正在播放")
                        if let cur = library.currentTrack {
                            row(cur, index: currentIndexInQueue, isCurrent: true)
                                .id(cur.id)
                        } else {
                            Text("未在播放")
                                .font(.system(size: 13))
                                .foregroundStyle(theme.tertiaryText)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                        }

                        if !upNext.isEmpty {
                            sectionTitle("接下来播放")
                            ForEach(Array(upNext.enumerated()), id: \.element.id) { offset, t in
                                row(t, index: currentIndexInQueue + 1 + offset, isCurrent: false)
                                    .id(t.id)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .background(ScrollCatcher { sv in scrollRef.view = sv })
                }
                .onAppear {
                    // 只有当前曲目比较靠后才滚动过去，避免把「正在播放」标题顶出可视区
                    guard let cur = library.currentTrack,
                          let idx = queue.firstIndex(where: { $0.id == cur.id }),
                          idx > 2 else { return }
                    proxy.scrollTo(cur.id, anchor: .top)
                }
            }
        }
        .overlay(alignment: .top) {
            if library.isQueueDragActive {
                autoScrollZone(dir: -1)
            }
        }
        .overlay(alignment: .bottom) {
            if library.isQueueDragActive {
                autoScrollZone(dir: 1)
            }
        }
        .onChange(of: autoScrollDir) { _, dir in startAutoScroll(dir) }
        .frame(width: width)
        .overlay {
            if panelTargeted {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.9), lineWidth: 2)
            }
        }
        .onDrop(of: [.text], isTargeted: $panelTargeted) { providers in
            droppedInsidePanel = true
            scheduleRowReveal()
            library.isQueueDragActive = false
            library.queueDragTrackID = nil
            autoScrollDir = 0
            let ok = handleDrop(providers, at: nil)   // 拖到面板空白处 = 加到队尾
            targetedIndex = nil
            draggingID = nil
            return ok
        }
        .glassEffect(theme.barGlass, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("播放列表")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(theme.primaryText)
            Spacer(minLength: 0)
            Text("\(queue.count) 首")
                .font(.system(size: 12))
                .foregroundStyle(theme.tertiaryText)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private func sectionTitle(_ s: String) -> some View {
        Text(s)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(theme.tertiaryText)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 4)
    }

    /// 队列内容签名：内容一变就触发每一行自己的错峰弹簧动画
    private var queueSignature: [UUID] { queue.map(\.id) }

    /// 当前曲目在队列中的下标（-1 表示列表里没有它）
    private var currentIndexInQueue: Int {
        guard let cur = library.currentTrack,
              let idx = queue.firstIndex(where: { $0.id == cur.id }) else { return -1 }
        return idx
    }

    /// 放下后等系统拖拽预览淡出再显示原来的行，避免松手瞬间出现两份一样的歌
    private func scheduleRowReveal() {
        let id = hiddenRowID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) {
            if hiddenRowID == id { hiddenRowID = nil }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider], at index: Int?) -> Bool {
        guard let provider = providers.first else { return false }
        provider.loadObject(ofClass: NSString.self) { obj, _ in
            guard let payload = obj as? String,
                  let id = TrackDragPayload.id(from: payload) else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.18)) {
                    library.insertIntoQueue(id, atDisplayIndex: index)
                }
            }
        }
        return true
    }

    private func row(_ track: AudioTrack, index: Int, isCurrent: Bool) -> some View {
        HStack(spacing: 10) {
            CoverArtwork(artwork: track.artwork, fallbackName: track.title, size: 24)
                .frame(width: 42, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? theme.primaryText : theme.primaryText.opacity(0.9))
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(isCurrent ? theme.secondaryText : theme.tertiaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white.opacity(0.10))
            }
        }
        .padding(.horizontal, 4)
        // 拖动中的这一行本身隐掉：屏幕上只保留跟着鼠标的那一份，避免"两个一样的歌"
        .opacity(hiddenRowID == track.id ? 0 : 1)
        .overlay(alignment: .top) {
            if targetedIndex == index {
                Capsule()
                    .fill(Color.accentColor)
                    .frame(height: 2)
                    .padding(.horizontal, 8)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // 拖放结束的瞬间也会收到 tap：0.25s 内忽略，避免"放下一首歌"变成"播放它"
            guard Date().timeIntervalSince(lastDropAt) > 0.25 else { return }
            if !isCurrent { library.play(track) }
        }
        .onDrag {
            draggingID = track.id
            hiddenRowID = track.id
            library.isQueueDragActive = true
            library.queueDragTrackID = track.id
            targetedIndex = index
            droppedInsidePanel = false
            // 兜底：只有「拖动已经结束但没走到任何落点」时才恢复显示。
            // 拖动过程中（draggingID 还在）绝不能恢复——否则按住不动几秒后
            // 原行会重新出现，屏幕上就同时有原行 + 跟随鼠标的预览 = 两个一样的歌。
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
                if hiddenRowID == track.id, draggingID == nil { hiddenRowID = nil }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                if hiddenRowID == track.id {
                    hiddenRowID = nil
                    draggingID = nil
                    library.isQueueDragActive = false
                    library.queueDragTrackID = nil
                    autoScrollDir = 0
                }
            }
            let provider = NSItemProvider(object: (TrackDragPayload.make(track.id)) as NSString)
            provider.suggestedName = TrackDragPayload.make(track.id)   // 供落点同步识别
            return provider
        }
        .onDrop(of: [.text], delegate: QueueRowDropDelegate(
            index: index,
            onEnter: { i in
                targetedIndex = i
                // 拖动过程中实时换位：被挤开的上下行各自用弹簧错峰归位，形成波次
                guard let id = draggingID else { return }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.76)) {
                    library.insertIntoQueue(id, atDisplayIndex: i)
                }
            },
            onDrop: { i, providers in
                droppedInsidePanel = true
                scheduleRowReveal()
                // 面板内部的拖动在 onEnter 已经实时换过位了；
                // 从左侧歌曲列表拖进来的（draggingID 为空）在这里插入
                if draggingID == nil {
                    _ = handleDrop(providers, at: i)
                }
                lastDropAt = Date()
                targetedIndex = nil
                draggingID = nil
                library.isQueueDragActive = false
                library.queueDragTrackID = nil
                autoScrollDir = 0
            },
            onLeave: {}
        ))
        // 每一行按离落点的距离错峰收尾（越远越晚），就像歌词那种波次
        .animation(
            .spring(response: 0.44, dampingFraction: 0.70)
                .delay(Double(min(abs(index - (targetedIndex ?? index)), 8)) * 0.028),
            value: queueSignature
        )
    }
}


/// 队列行的拖放代理：拖到某一行上就实时把曲目挪到这个位置
struct QueueRowDropDelegate: DropDelegate {
    let index: Int
    let onEnter: (Int) -> Void
    let onDrop: (Int, [NSItemProvider]) -> Void
    let onLeave: () -> Void

    func dropEntered(info: DropInfo) { onEnter(index) }
    func dropExited(info: DropInfo) { onLeave() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        onDrop(index, info.itemProviders(for: [.text]))
        return true
    }
}

// MARK: - 面板边缘自动滚动

extension QueuePanelView {
    func autoScrollZone(dir: Int) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 40)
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

    func startAutoScroll(_ dir: Int) {
        autoScrollTask?.cancel()
        guard dir != 0, let sv = scrollRef.view else { return }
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
