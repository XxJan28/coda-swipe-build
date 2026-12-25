import QuartzCore
import SwiftUI

enum IOSTab: Hashable {
    case home, search, library
}

extension IOSTab {
    /// Bottom navigation order shared by iPhone and compact windows.
    static let barItems: [GlassTabBar.Item] = [
        .init(tab: .home, title: "推荐", icon: "house"),
        .init(tab: .search, title: "探索", icon: "safari"),
        .init(tab: .library, title: "音乐库", icon: NavigationSymbol.library),
    ]

    /// iPhone portrait bar: the three tabs plus a search action in the same
    /// capsule. The action is not a page; it points at the 探索 tab and asks
    /// its page to scroll to the top and focus the search field. Compact
    /// iPad/macOS windows keep the three-item `barItems` above.
    static let phoneBarItems: [GlassTabBar.Item] = barItems + [
        .init(tab: .search, title: "搜索", icon: "magnifyingglass", isSearchAction: true),
    ]
}

private struct CompactWindowLayoutKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var compactWindowLayout: Bool {
        get { self[CompactWindowLayoutKey.self] }
        set { self[CompactWindowLayoutKey.self] = newValue }
    }
}

/// The phone presentation is shared by iPhone and every compact app window.
struct PhonePageLayout: DynamicProperty {
    var contentInset: CGFloat { isEnabled ? Theme.Spacing.phonePage : Theme.Layout.contentInset }
    @Environment(\.compactWindowLayout) private var compactWindowLayout
    var isEnabled: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone || compactWindowLayout
        #else
        compactWindowLayout
        #endif
    }
}

enum WindowLayout {
    static let compactWidth: CGFloat = 760
    /// Hysteresis band around `compactWidth` to prevent rapid layout flipping during window drag.
    static let compactHysteresis: CGFloat = 16
    /// Width at which the center player capsule expands to full desktop/iPad controls.
    static let expandedChromeWidth: CGFloat = 1080
    /// Maximum width of the floating three-segment landscape bar on very wide screens.
    static let landscapeBarMaxWidth: CGFloat = 1360
    #if os(macOS)
    // Playback needs more room for two columns than browsing with a sidebar.
    static let singleColumnPlayerWidth: CGFloat = 1180
    #endif
    static let minimumWidth: CGFloat = 360

    static func resolveCompact(width: CGFloat, current: Bool) -> Bool {
        guard width > 0 else { return current }
        if current {
            return width < compactWidth + compactHysteresis
        } else {
            return width < compactWidth - compactHysteresis
        }
    }
}


/// The navigation capsule stays fully expanded; every tab, search included,
/// is a regular item in it.
struct GlassTabBar: View {
    struct Item: Identifiable {
        let tab: IOSTab
        let title: LocalizedStringKey
        let icon: String
        /// A search action rather than a tab: tapping it runs
        /// `onSearchAction` and never becomes the selection.
        var isSearchAction = false
        var id: String { isSearchAction ? "searchAction" : "\(tab)" }
    }

    let items: [Item]
    @Binding var selection: IOSTab
    var onReselect: (IOSTab) -> Void = { _ in }
    var onSearchAction: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Finger x (in content space) while actively dragging the pill; nil at rest.
    @State private var dragX: CGFloat?
    @State private var isDragging = false

    private let innerInset: CGFloat = 4
    private let contentHeight: CGFloat = 56
    private var settle: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 0.82)
    }

    var body: some View {
        GeometryReader { geo in
            let count = max(items.count, 1)
            let cellW = max(geo.size.width, 1) / CGFloat(count)
            let selectedIndex = items.firstIndex { $0.tab == selection && !$0.isSearchAction } ?? 0
            let restX = cellW * (CGFloat(selectedIndex) + 0.5)
            let pillX = isDragging
                ? min(max(dragX ?? restX, cellW / 2), geo.size.width - cellW / 2)
                : restX

            ZStack(alignment: .leading) {
                selectionPill
                    .frame(width: cellW - 8, height: contentHeight)
                    .position(x: pillX, y: geo.size.height / 2)

                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    Button {
                        if item.isSearchAction { onSearchAction() }
                        else if selection == item.tab { onReselect(item.tab) }
                        else { withAnimation(settle) { selection = item.tab } }
                    } label: {
                        itemLabel(item)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selection == item.tab && !item.isSearchAction ? .isSelected : [])
                    .frame(width: cellW, height: contentHeight)
                    .position(x: cellW * (CGFloat(index) + 0.5), y: contentHeight / 2)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(cellW: cellW, count: count))
        }
        .frame(height: contentHeight)
        .padding(innerInset)
        .blocksTouchPassThrough(in: Capsule())
        .modifier(LegacyTabSurface())
    }

    private func itemLabel(_ item: GlassTabBar.Item) -> some View {
        TabBarItemLabel(title: Text(item.title), icon: item.icon,
                        isSelected: selection == item.tab && !item.isSearchAction)
    }

    private var selectionPill: some View { TabSelectionPill() }

    private func index(for x: CGFloat, cellW: CGFloat, count: Int) -> Int {
        min(max(Int(x / cellW), 0), count - 1)
    }

    private func dragGesture(cellW: CGFloat, count: Int) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                // Wait for a clear horizontal intent before "lifting" the pill,
                // so a plain tap slides rather than teleporting to the finger.
                guard abs(value.translation.width) > abs(value.translation.height), !items.isEmpty else { return }
                if !isDragging && abs(value.translation.width) < 8 { return }
                isDragging = true
                dragX = value.location.x
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                if tab != selection { selection = tab }   // live switch, pill tracks finger
            }
            .onEnded { value in
                guard isDragging, !items.isEmpty else { return }
                let tab = items[index(for: value.location.x, cellW: cellW, count: count)].tab
                withAnimation(settle) { selection = tab; dragX = nil; isDragging = false }
            }
    }
}

/// One tab bar item: icon over title, tinted when selected.
struct TabBarItemLabel: View {
    struct Metrics {
        var iconSize: CGFloat = 23
        var libraryIconSize: CGFloat = 26
        var titleSize: CGFloat = 10
        var spacing: CGFloat = 3

        static let regular = Metrics()
    }

    /// Nil shows the icon alone; give the item an accessibility label then.
    let title: Text?
    let icon: String
    let isSelected: Bool
    var metrics: Metrics = .regular

    var body: some View {
        VStack(spacing: metrics.spacing) {
            Group {
                if icon == NavigationSymbol.library {
                    LibraryStackIcon().frame(width: metrics.libraryIconSize, height: metrics.libraryIconSize)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: metrics.iconSize, weight: .semibold))
                        .symbolVariant(.fill)
                }
            }
            if let title {
                title
                    .font(.system(size: metrics.titleSize, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(isSelected
                         ? AnyShapeStyle(Theme.accent)
                         : AnyShapeStyle(Color.primary.opacity(0.8)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
    }
}

/// The sliding indicator — a bar-height capsule with Telegram's faint tint.
struct TabSelectionPill: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark
                  ? Color.white.opacity(0.10)
                  : Color.black.opacity(0.075))
    }
}

/// Shared floating glass material for the tab capsule.
struct LegacyTabSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.modifier(FloatingGlassSurface(shape: Capsule(), interactive: true))
    }
}

/// Renders mini-player content inside either a system-owned tab accessory or
/// the material-backed compatibility overlay used before iOS 26.
///
/// Do not add a background for `bottomAccessory` or `inlineAccessory`: the
/// tab view owns their Liquid Glass surface and adding another material creates
/// a visibly nested card.
struct IOSMiniPlayerBar: View {
    enum Presentation {
        case bottomAccessory
        case inlineAccessory
        case legacyOverlay
        case compactOverlay

        var isInline: Bool { self == .inlineAccessory || self == .compactOverlay }
        var drawsBackground: Bool { self == .legacyOverlay || self == .compactOverlay }
    }

    @EnvironmentObject private var player: PlayerService
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Apple Music-style swipe-to-switch: the current summary tracks the
    // finger while the adjacent track peeks in from the side; releasing
    // past the threshold springs it in and switches, otherwise it bounces
    // back. `frozenTrack` shields the display from the track change that
    // next()/previous() triggers mid-animation.
    @State private var swipeOffset: CGFloat = 0
    @State private var swipeAxis: SwipeAxis?
    @State private var frozenTrack: Track?
    @State private var previewTrack: Track?
    @State private var isSettlingSwipe = false
    @State private var swipeGeneration = 0
    /// 回弹中尚未执行的切歌（true = 下一首）。
    @State private var pendingSwitch: Bool?
    /// 回弹中即将落到的歌曲。
    @State private var settlingTrack: Track?
    /// 锁定横向时手指已走过的距离，避免起步跳一下。
    @State private var dragOrigin: CGFloat = 0
    @State private var suppressTapUntil = Date.distantPast

    private enum SwipeAxis { case horizontal, vertical }

    let presentation: Presentation
    /// Marks the bar as the Now Playing zoom source (bars that draw their own glass).
    var transitionNamespace: Namespace.ID? = nil
    /// Type and control color; nil follows the surrounding color scheme.
    var ink: Color? = nil

    var body: some View {
        playerBarSurface
            .simultaneousGesture(expandGesture)
            .onChange(of: player.currentTrack?.id) { _ in
                // Once the settle animation is done, the real current track
                // takes over (covers FM's async advance and offline picks
                // that differ from the preview).
                guard !isSettlingSwipe, swipeAxis == nil else { return }
                frozenTrack = nil
                previewTrack = nil
            }
    }

    @ViewBuilder
    private var playerBarSurface: some View {
        if presentation.drawsBackground {
            // The zoom source wraps the glass, so the surface travels with the content. Keep
            // this out of a GlassEffectContainer: that lifts the glass into the container's
            // own views, and the zoom then flies a bare bar on an opaque white backing.
            content
                .blocksTouchPassThrough(in: Capsule())
                .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true, isZoomSource: transitionNamespace != nil))
                .modifier(MiniPlayerZoomSource(namespace: transitionNamespace))
        } else {
            content
        }
    }

    // Cover, type, control sizes and spacing follow MeloX's iOS mini player.
    private var content: some View {
        HStack(spacing: presentation.isInline ? 8 : 10) {
            Button(action: showNowPlaying) {
                MiniPlayerPagingSummary(
                    currentTrack: frozenTrack ?? player.currentTrack,
                    previewTrack: previewTrack,
                    swipeOffset: swipeOffset,
                    pageWidth: pageWidth,
                    textWidth: $textWidth,
                    artworkSize: artworkSize,
                    isInline: presentation.isInline,
                    ink: ink,
                    reduceMotion: reduceMotion)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(nowPlayingAccessibilityLabel)
            .accessibilityHint("打开正在播放")
            // Swipe is the only previous-track path now that the button is
            // gone; VoiceOver needs an equivalent action.
            .accessibilityAction(named: "上一首") { player.previous() }
            .accessibilityAction(named: "下一首") { player.next() }

            // Two controls only (play/pause, next): the summary gets the
            // room the previous-track button used to take; swiping right
            // still goes to the previous track. Extracted (and Equatable)
            // so swipe-offset frames don't rebuild the buttons.
            MiniPlayerControls(
                isPlaying: player.isPlaying,
                isLoading: player.showsPlaybackLoading,
                suppressTapUntil: suppressTapUntil,
                tint: ink ?? PlayerControlAppearance.barTint,
                drawsBackground: presentation.drawsBackground,
                spacing: presentation.isInline ? 8 : 10)
            .equatable()
        }
        .padding(.horizontal, presentation.isInline ? 8 : 12)
        .padding(.vertical, presentation.isInline ? 3 : 6)
        .frame(maxWidth: .infinity)
    }

    private var tapSuppressed: Bool { Date() < suppressTapUntil }

    /// Width of the paging text area, measured on the text container
    /// itself so one page is exactly one container wide.
    @State private var textWidth: CGFloat = 0
    private var pageWidth: CGFloat { textWidth > 0 ? textWidth : 240 }

    /// The track a swipe in this direction would land on, mirroring
    /// PlaybackAdvancePlan (play-next list and FM feed included).
    private func adjacentTrack(next: Bool) -> Track? {
        if next {
            if player.isFMMode { return player.fmUpcoming.first }
            if let first = player.playNextList.first { return first }
            let queue = player.activeQueue
            let index = player.currentIndex + 1
            if index < queue.count { return queue[index] }
            if player.repeatMode == .all { return queue.first }
            return nil
        }
        guard let index = PlaybackAdvancePlan.previousIndex(
            queueCount: player.activeQueue.count, currentIndex: player.currentIndex,
            isFM: player.isFMMode, repeatMode: player.repeatMode) else { return nil }
        return player.activeQueue[index]
    }

    /// Kept near 70% of the bar's height so the cover sits in the capsule
    /// instead of filling it edge to edge.
    private var artworkSize: CGFloat {
        presentation.isInline ? 26 : 34
    }

    private var nowPlayingAccessibilityLabel: String {
        let title = player.currentTrack?.name ?? String(localized: "正在播放")
        guard let artist = player.currentTrack?.artistNames, !artist.isEmpty else {
            return title
        }
        return "\(title)，\(artist)"
    }

    /// One simultaneous drag for the whole bar. Horizontal: Apple
    /// Music-style paging — content follows the finger, the adjacent track
    /// peeks in, release past the threshold springs in and switches,
    /// otherwise it bounces back. Vertical: upward swipe expands.
    /// Simultaneous so taps and the transport buttons keep working; a real
    /// horizontal drag suppresses the tap that would fire on release.
    private var expandGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard player.hasCurrentTrack else { return }
                let width = value.translation.width
                let height = value.translation.height
                if swipeAxis == nil {
                    guard max(abs(width), abs(height)) > 10 else { return }
                    swipeAxis = abs(width) > abs(height) ? .horizontal : .vertical
                    if swipeAxis == .horizontal {
                        dragOrigin = width
                        if isSettlingSwipe {
                            interruptSettle()
                        } else {
                            swipeGeneration += 1
                            frozenTrack = player.currentTrack
                        }
                    }
                }
                guard swipeAxis == .horizontal else { return }
                let dragged = width - dragOrigin
                // Only assign on change: reassigning every frame rebuilds
                // the whole bar even when the preview is the same track.
                let nextPreview = adjacentTrack(next: dragged < 0)
                if nextPreview?.id != previewTrack?.id { previewTrack = nextPreview }
                // Rubber-band when there is nowhere to go (queue end, FM
                // previous) and past one full page.
                var offset = dragged
                if nextPreview == nil { offset = dragged * 0.35 }
                if abs(offset) > pageWidth {
                    offset = (offset > 0 ? 1 : -1) * (pageWidth + (abs(offset) - pageWidth) * 0.3)
                }
                swipeOffset = offset
            }
            .onEnded { value in
                let axis = swipeAxis
                swipeAxis = nil
                if axis == .horizontal {
                    endHorizontalSwipe(value)
                    return
                }
                // Diagonal drags that already read as horizontal never expand.
                guard abs(value.translation.height) >= abs(value.translation.width) else { return }
                #if os(iOS)
                guard NowPlayingPresentationMetrics.shouldExpandFromMiniPlayer(
                    translation: value.translation.height,
                    predictedTranslation: value.predictedEndTranslation.height
                ) else { return }
                #else
                guard value.translation.height < -24 || value.predictedEndTranslation.height < -60 else { return }
                #endif
                showNowPlaying()
            }
    }

    /// 上一次动画还没结束就又开始滑：立即收尾，接住新手势。
    private func interruptSettle() {
        swipeGeneration += 1
        flushPendingSwitch()
        isSettlingSwipe = false
        frozenTrack = player.isFMMode ? (settlingTrack ?? player.currentTrack) : player.currentTrack
        previewTrack = nil
        settlingTrack = nil
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { swipeOffset = 0 }
    }

    private func flushPendingSwitch() {
        guard let goNext = pendingSwitch else { return }
        pendingSwitch = nil
        if goNext { player.next() } else { player.previous() }
    }

    private func endHorizontalSwipe(_ value: DragGesture.Value) {
        // 与预览同一口径：都扣掉锁定方向时的起步距离。
        let dragged = value.translation.width - dragOrigin
        let predicted = value.predictedEndTranslation.width - dragOrigin
        if abs(value.translation.width) > 20 {
            suppressTapUntil = Date().addingTimeInterval(0.45)
        }
        let goNext = dragged < 0
        // A Qishui feed can load more even with no preview to show.
        let canSwitch = previewTrack != nil
            || (goNext && player.source.qishuiFeed?.hasMore == true)
        let committed = canSwitch
            // 松手时往回甩视为取消。
            && predicted * dragged > 0
            && (abs(dragged) >= 50 || abs(predicted) >= 140)
        swipeGeneration += 1
        let generation = swipeGeneration
        isSettlingSwipe = true
        // Carry the finger's velocity into the spring so the page keeps
        // moving instead of restarting from rest (the old fixed spring
        // read as a hard cut).
        let target: CGFloat = committed ? (goNext ? -pageWidth : pageWidth) : 0
        // initialVelocity 以“朝向目标”为正，单位是“剩余距离/秒”。
        // ×4 是由预测终点估算手指速度的经验系数。
        let remaining = target - swipeOffset
        let velocity = abs(remaining) > 1
            ? Double((predicted - dragged) * 4 / remaining) : 0
        let settle: Animation = reduceMotion
            ? .easeOut(duration: 0.15)
            : .interpolatingSpring(
                mass: 1, stiffness: 260, damping: 32,
                initialVelocity: min(max(velocity, -3), 8))
        settlingTrack = committed ? previewTrack : nil
        pendingSwitch = committed ? goNext : nil
        let finish = { [self] in
            // 动画回调和兜底定时器只有先到的那个生效。
            guard generation == swipeGeneration, isSettlingSwipe else { return }
            flushPendingSwitch()
            isSettlingSwipe = false
            settlingTrack = nil
            dragOrigin = 0
            if committed {
                // The incoming page is exactly in place and fully opaque;
                // swapping it for the real current track at offset 0 is
                // frame-identical, so no visible jump.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { swipeOffset = 0 }
                // Hold the incoming track on screen until playback actually
                // lands on it (FM advances asynchronously); onChange of the
                // current track clears the freeze.
                frozenTrack = player.currentTrack?.id == previewTrack?.id ? nil : previewTrack
                previewTrack = nil
                if frozenTrack != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                        guard generation == swipeGeneration, swipeAxis == nil else { return }
                        frozenTrack = nil
                    }
                }
            } else {
                frozenTrack = nil
                previewTrack = nil
            }
        }
        if #available(iOS 17.0, macOS 14.0, *) {
            withAnimation(settle, completionCriteria: .logicallyComplete) {
                swipeOffset = target
            } completion: {
                finish()
            }
        } else {
            withAnimation(settle) { swipeOffset = target }
        }
        // 兜底：iOS 16 没有完成回调，0.6s 定时收尾；iOS 17+ 只信回调，
        // 兜底延到 1.2s（弹簧尾巴早已结束，不会截断动画），只防视图
        // 消失导致回调丢失时切歌悬空。finish 有 generation 守卫，先到生效。
        let fallbackDelay: TimeInterval
        if #available(iOS 17.0, macOS 14.0, *) { fallbackDelay = 1.2 } else { fallbackDelay = 0.6 }
        DispatchQueue.main.asyncAfter(deadline: .now() + fallbackDelay) { finish() }
    }

    private func showNowPlaying() {
        // The bar stays visible while idle; there is no player page to open yet.
        guard player.hasCurrentTrack, !tapSuppressed else { return }
        #if os(iOS)
        if #available(iOS 18.0, *) {
            player.showNowPlaying = true
        } else {
            withAnimation(NowPlayingPresentationMetrics.presentationAnimation) {
                player.showNowPlaying = true
            }
        }
        #else
        withAnimation(AppAnimation.smooth) { player.showNowPlaying = true }
        #endif
    }
}


/// Paging summary (artwork cross-fade + title/artist strip), extracted so
/// swipe-offset frames only rebuild this subtree, not the whole bar.
/// Only the incoming adjacent page is rendered (two pages total, not
/// three); its side flips with the offset sign, invisible at offset 0
/// where its opacity is 0.
private struct MiniPlayerPagingSummary: View {
    let currentTrack: Track?
    let previewTrack: Track?
    let swipeOffset: CGFloat
    let pageWidth: CGFloat
    @Binding var textWidth: CGFloat
    let artworkSize: CGFloat
    let isInline: Bool
    let ink: Color?
    let reduceMotion: Bool

    /// Cross-fade progress: 0 at rest, 1 once the adjacent page has fully
    /// taken over. Derived from `swipeOffset`, so drag, spring settle and
    /// bounce-back all fade in sync for free.
    private var swipeProgress: CGFloat {
        min(abs(swipeOffset) / pageWidth, 1)
    }

    var body: some View {
        HStack(spacing: isInline ? 8 : 10) {
            ZStack {
                artwork(track: currentTrack)
                    // Reduce Motion: no cross-fade, cover swaps at settle.
                    .opacity(reduceMotion || previewTrack == nil ? 1 : 1 - Double(swipeProgress))
                if let previewTrack, swipeOffset != 0, !reduceMotion {
                    artwork(track: previewTrack)
                        .opacity(Double(swipeProgress))
                }
            }
            .frame(width: artworkSize, height: artworkSize)

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    textPage(track: currentTrack, width: width)
                        .opacity(1 - Double(swipeProgress))
                        .offset(x: swipeOffset)
                    if let previewTrack, swipeOffset != 0 {
                        textPage(track: previewTrack, width: width)
                            .opacity(Double(swipeProgress))
                            .offset(x: swipeOffset + (swipeOffset < 0 ? width : -width))
                    }
                }
                .onAppear { textWidth = width }
                .onChange(of: width) { textWidth = $0 }
            }
            .frame(height: artworkSize)
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// One fixed-width page of the paging strip. The explicit width (not
    /// maxWidth) is what keeps pages from overlapping or truncating
    /// mid-slide: each page is exactly one container wide.
    private func textPage(track: Track?, width: CGFloat) -> some View {
        textSummary(track: track)
            .frame(width: width, height: artworkSize, alignment: .leading)
    }

    private func artwork(track: Track?) -> some View {
        AppleCoverImage(original: track?.album.picUrl?.resizedImageURL(128), title: track?.name ?? "", artist: track?.artists.first?.name ?? "", album: track?.album.name ?? "", duration: track?.duration ?? 0)
            .frame(width: artworkSize, height: artworkSize)
            .clipShape(RoundedRectangle(cornerRadius: artworkSize * 0.15, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
    }

    private func textSummary(track: Track?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(track?.name ?? String(localized: "未在播放"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ink ?? .primary)
                .lineLimit(1)
                // Bar height is fixed; let AX sizes shrink instead of clip.
                .minimumScaleFactor(0.7)

            // The compact inline accessory has room for the title only.
            if !isInline {
                Text(track?.artistNames ?? "Coda")
                    .font(.caption)
                    .foregroundStyle(ink.map { $0.opacity(0.6) } ?? .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Play/pause + next, extracted and Equatable so swipe frames skip it.
/// 44pt hit area (HIG minimum) with negative padding keeping the old
/// 36pt layout footprint, so the bar's height and text width don't move.
private struct MiniPlayerControls: View, Equatable {
    let isPlaying: Bool
    let isLoading: Bool
    /// When tap suppression ends. Passed as a date and judged at tap time:
    /// a Bool frozen at body time stayed true after a paused swipe, since
    /// nothing refreshed the bar when the suppression ran out, and the
    /// buttons stopped answering.
    let suppressTapUntil: Date
    let tint: Color
    let drawsBackground: Bool
    let spacing: CGFloat

    @EnvironmentObject private var player: PlayerService

    // `suppressTapUntil` joins the comparison even though the body does
    // not read it: left out, the Equatable skip would keep the old date
    // and the actions would judge suppression by it. It changes once per
    // swipe, so the buttons rebuild once then, not per swipe frame.
    // Anything added here must join the comparison for the same reason.
    static func == (lhs: MiniPlayerControls, rhs: MiniPlayerControls) -> Bool {
        lhs.isPlaying == rhs.isPlaying
            && lhs.isLoading == rhs.isLoading
            && lhs.suppressTapUntil == rhs.suppressTapUntil
            && lhs.tint == rhs.tint
            && lhs.drawsBackground == rhs.drawsBackground
            && lhs.spacing == rhs.spacing
    }

    private var tapSuppressed: Bool { Date() < suppressTapUntil }

    var body: some View {
        HStack(spacing: spacing) {
            PlayerPlayPauseButton(isPlaying: isPlaying, isLoading: isLoading,
                                  size: 20, width: 44, tint: tint,
                                  height: 44, action: { guard !tapSuppressed else { return }; player.togglePlayPause() })
                .padding(-4)

            PlayerTransportButton(icon: "forward.fill", label: "下一首", size: 20,
                                  width: 44, tint: tint, height: 44, action: { guard !tapSuppressed else { return }; player.next() })
                .padding(-4)
                .transition(drawsBackground ? .identity : .opacity)
        }
    }
}

/// Where the round buttons beside the mini player lead.
enum LandscapeShortcut: Hashable {
    case tab(IOSTab)
    case library(Destination)

    static let leading: [LandscapeShortcut] = [.tab(.home), .tab(.search), .tab(.library)]
    static let trailing: [LandscapeShortcut] = [.library(.cloud), .library(.recents), .library(.downloaded), .library(.collections)]

    var icon: String {
        switch self {
        case .tab(.home): return "house"
        case .tab(.search): return "safari"
        case .tab(.library): return NavigationSymbol.library
        case .library(.cloud): return "icloud"
        case .library(.recents): return "clock"
        case .library(.downloaded): return "arrow.down"
        default: return "star"
        }
    }

    var title: String {
        switch self {
        case .tab(.home): return String(localized: "推荐")
        case .tab(.search): return String(localized: "探索")
        case .tab(.library): return String(localized: "音乐库")
        case .library(.cloud): return String(localized: "云盘")
        case .library(.recents): return String(localized: "最近")
        case .library(.downloaded): return String(localized: "下载")
        default: return String(localized: "收藏")
        }
    }
}


/// The iPhone's landscape chrome: the shortcuts gathered into two tab-bar capsules on
/// either side of the mini player, in place of the tab bar. Laid out against the whole
/// screen, so it sits the same over Cover Flow and over ordinary pages.
struct LandscapeChromeBar: View {
    static let height: CGFloat = 52
    static let bottomInset: CGFloat = 12
    /// Clears the notch and the rounded corners on either side; a square screen
    /// (iPhone SE, no home indicator) needs only an ordinary margin.
    @MainActor static var sideInset: CGFloat {
        #if os(iOS)
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        return (window?.safeAreaInsets.bottom ?? 0) > 0 ? 52 : 16
        #else
        return 52
        #endif
    }
    private static let spacing: CGFloat = 10
    /// The share of the bar's width the two capsules take; the mini player has the rest.
    private static let shortcutShare: CGFloat = 0.58
    private static let shortcutCount = LandscapeShortcut.leading.count + LandscapeShortcut.trailing.count

    /// One shortcut's width, grown with the screen: about 48pt on an iPhone SE,
    /// 60pt on a 6.3" Pro and 67pt on a Pro Max. Adaptive wide mode keeps side
    /// capsules slightly slimmer so the center Apple Music player pill has room.
    static func cellWidth(forBarWidth width: CGFloat, adaptivePlayer: Bool = false) -> CGFloat {
        let available = width - spacing * 2
        let insets = LandscapeShortcutGroup.innerInset * 4
        let share: CGFloat = adaptivePlayer ? 0.46 : shortcutShare
        let maxCell: CGFloat = adaptivePlayer ? 56 : 68
        let cell = (available * share - insets) / CGFloat(shortcutCount)
        return min(max(cell.rounded(), 46), maxCell)
    }
    /// What pages keep clear above the screen's bottom edge.
    static let clearance: CGFloat = height + bottomInset

    /// The item shown as selected, in whichever capsule holds it.
    var current: LandscapeShortcut?
    var transitionNamespace: Namespace.ID? = nil
    /// Mac & iPad wide screens use the adaptive capsule player so desktop/iPad controls expand with width.
    var usesAdaptivePlayer = false
    /// Horizontal margin from the window edges; iPhone defaults to `Self.sideInset` to clear the notch.
    var horizontalInset: CGFloat? = nil
    /// Bottom margin from the window edge; defaults to `Self.bottomInset`.
    var verticalBottomInset: CGFloat = LandscapeChromeBar.bottomInset
    /// Optional width cap for very wide desktop/iPad screens, centered horizontally.
    var maxWidth: CGFloat? = nil
    let onSelect: (LandscapeShortcut) -> Void

    /// The item just chosen, marked at once. The page itself may follow later and
    /// without animation: a Cover Flow row (every shortcut on the right) changes the
    /// page in a still transaction once its picture is held, which left the right
    /// capsule's pill jumping late while the left one slid.
    @State private var chosen: LandscapeShortcut?
    @StateObject private var leadingEngine = LiquidGlassTabBarEngine()
    @StateObject private var trailingEngine = LiquidGlassTabBarEngine()
    /// The scheme each capsule's glass currently gives its content.
    @State private var leadingGlassScheme: ColorScheme?
    @State private var trailingGlassScheme: ColorScheme?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shown: LandscapeShortcut? { chosen ?? current }
    private var resolvedSideInset: CGFloat { horizontalInset ?? Self.sideInset }

    var body: some View {
        GeometryReader { proxy in
            let effectiveWidth = maxWidth.map { min(proxy.size.width, $0) } ?? proxy.size.width
            let cell = Self.cellWidth(forBarWidth: effectiveWidth, adaptivePlayer: usesAdaptivePlayer)
            ZStack {
                // Layer 1: Liquid Glass surfaces & touch targets. Each capsule keeps its own glass:
                // a shared container would take it from the player, the Now Playing zoom source.
                HStack(spacing: Self.spacing) {
                    LandscapeShortcutCapsule(
                        items: LandscapeShortcut.leading,
                        selection: shown,
                        cellWidth: cell,
                        engine: leadingEngine,
                        glassScheme: $leadingGlassScheme,
                        onSelect: choose
                    )
                    if usesAdaptivePlayer {
                        AdaptiveCapsulePlayerBar(transitionNamespace: transitionNamespace)
                            .frame(maxWidth: .infinity)
                    } else {
                        IOSMiniPlayerBar(presentation: .legacyOverlay, transitionNamespace: transitionNamespace)
                            .frame(maxWidth: .infinity)
                    }
                    LandscapeShortcutCapsule(
                        items: LandscapeShortcut.trailing,
                        selection: shown,
                        cellWidth: cell,
                        engine: trailingEngine,
                        glassScheme: $trailingGlassScheme,
                        onSelect: choose
                    )
                }

                // Layer 2: Unclipped Metal icons & lifted refractive magnifier lenses, placed
                // strictly outside the glass so OS 26 never blurs or refracts the MTKView
                // layers beneath its backdrop pass.
                HStack(spacing: Self.spacing) {
                    LandscapeShortcutMetalOverlay(
                        items: LandscapeShortcut.leading,
                        cellWidth: cell,
                        engine: leadingEngine,
                        glassScheme: leadingGlassScheme
                    )
                    Spacer(minLength: 0)
                    LandscapeShortcutMetalOverlay(
                        items: LandscapeShortcut.trailing,
                        cellWidth: cell,
                        engine: trailingEngine,
                        glassScheme: trailingGlassScheme
                    )
                }
                .allowsHitTesting(false)
                .zIndex(1)
            }
            .frame(width: effectiveWidth)
            .frame(maxWidth: .infinity)
        }
        .frame(height: Self.height)
        .padding(.horizontal, resolvedSideInset)
        .padding(.bottom, verticalBottomInset)
        .onChange(of: current) { _ in chosen = nil }
    }

    private func choose(_ item: LandscapeShortcut) {
        chosen = item
        // A turn later, so the pill's first frames are committed before the page work.
        DispatchQueue.main.async { onSelect(item) }
        // A choice that opens nothing (云盘 asking for a login first) hands back to the page.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            if chosen == item { chosen = nil }
        }
    }

}

private enum LandscapeShortcutGroup {
    static let innerInset: CGFloat = 4

    static func metrics(for cellWidth: CGFloat) -> TabBarItemLabel.Metrics {
        let icon = min(max((cellWidth * 0.37).rounded(), 19), 23)
        return .init(iconSize: icon, libraryIconSize: icon + 3, titleSize: 0, spacing: 0)
    }
}

/// Glass capsule backdrop + native touch/mouse target for one wide-screen shortcut group.
/// Its Metal icons & refractive magnifier lens render in `LandscapeShortcutMetalOverlay`
/// above the glass so OS 26 never blurs them.
private struct LandscapeShortcutCapsule: View {
    let items: [LandscapeShortcut]
    let selection: LandscapeShortcut?
    let cellWidth: CGFloat
    let engine: LiquidGlassTabBarEngine
    @Binding var glassScheme: ColorScheme?
    let onSelect: (LandscapeShortcut) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var innerInset: CGFloat { LandscapeShortcutGroup.innerInset }
    private var selectedIndex: Int? {
        selection.flatMap { items.firstIndex(of: $0) }
    }

    var body: some View {
        let barWidth = cellWidth * CGFloat(items.count) + innerInset * 2
        let barHeight = LandscapeChromeBar.height

        LiquidGlassTabBarTouchSurface(
            engine: engine,
            itemTitles: items.map(\.title),
            selectedIndex: selectedIndex,
            innerInset: innerInset,
            cellWidth: cellWidth
        ) { index, didDrag in
            guard items.indices.contains(index) else { return }
            let item = items[index]
            if !didDrag || item != selection {
                onSelect(item)
            }
        }
        .frame(width: barWidth, height: barHeight)
        // Inside the glass, so it reads the scheme the glass hands its content.
        .background { GlassSchemeReader(scheme: $glassScheme) }
        .modifier(FloatingGlassSurface(shape: Capsule(), interactive: false))
        .accessibilityRepresentation {
            HStack(spacing: 0) {
                ForEach(items, id: \.self) { item in
                    Button(item.title) { onSelect(item) }
                        .accessibilityAddTraits(item == selection ? .isSelected : [])
                }
            }
        }
        .onAppear {
            engine.configure(itemCount: items.count, selectedIndex: selectedIndex, reduceMotion: reduceMotion)
        }
        .onChange(of: selectedIndex) { next in
            engine.syncSelection(next)
        }
        .onChange(of: reduceMotion) { next in
            engine.reduceMotion = next
            engine.wake()
        }
    }
}

/// Liquid Glass (OS 26) samples what lies beneath it and switches its content
/// between light and dark, as the system tab bar does. Artwork drawn outside the
/// glass misses that switch; this reports it from within. Older glass never
/// switches, so there it reports the app's own scheme.
private struct GlassSchemeReader: View {
    @Binding var scheme: ColorScheme?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color.clear
            .onAppear { scheme = colorScheme }
            .onChange(of: colorScheme) { scheme = $0 }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Unclipped Metal overlay rendering the capsule's resting pill, crisp icons, and lifted
/// refractive magnifier lens strictly in front of the glass.
private struct LandscapeShortcutMetalOverlay: View {
    let items: [LandscapeShortcut]
    let cellWidth: CGFloat
    let engine: LiquidGlassTabBarEngine
    /// From the capsule's glass; nil until it has reported.
    let glassScheme: ColorScheme?

    @Environment(\.colorScheme) private var colorScheme

    private var innerInset: CGFloat { LandscapeShortcutGroup.innerInset }

    var body: some View {
        let barWidth = cellWidth * CGFloat(items.count) + innerInset * 2
        let barHeight = LandscapeChromeBar.height
        let barSize = CGSize(width: barWidth, height: barHeight)
        let metrics = LandscapeShortcutGroup.metrics(for: cellWidth)

        Color.clear
            .frame(width: barWidth, height: barHeight)
            .overlay(alignment: .topLeading) {
                LiquidGlassTabBarOverlay(
                    engine: engine,
                    icons: items.map(\.icon),
                    barSize: barSize,
                    innerInset: innerInset,
                    cellWidth: cellWidth,
                    iconSize: metrics.iconSize,
                    libraryIconSize: metrics.libraryIconSize,
                    isDark: (glassScheme ?? colorScheme) == .dark
                )
                .frame(
                    width: barWidth + LiquidGlassTabBarOverlay.bleedX * 2,
                    height: barHeight + LiquidGlassTabBarOverlay.bleedTop + LiquidGlassTabBarOverlay.bleedBottom
                )
                .offset(x: -LiquidGlassTabBarOverlay.bleedX, y: -LiquidGlassTabBarOverlay.bleedTop)
                .allowsHitTesting(false)
            }
            .allowsHitTesting(false)
    }
}

/// Floating top chrome for Mac and iPad wide windows:
/// - Leading: back button on pushed pages, or the platform/account switcher pill on root pages.
/// - Trailing: Cover Flow ↔ standard style toggle (when the current page supports Cover Flow)
///   and the Settings button, grouped inside `CompatGlassGroup` for OS 26 Liquid Glass morphing.
/// The center remains empty and hit-test transparent so macOS titlebar dragging and double-click
/// zoom continue to work naturally, and Cover Flow's centered title sits cleanly in between.
struct WideTopChromeLeading: View {
    let canGoBack: Bool
    let onBack: () -> Void

    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        CompatGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if canGoBack {
                    FloatingGlassCircleButton(
                        systemImage: "chevron.backward",
                        label: "返回",
                        accessibilityID: "wideTopBackButton",
                        action: onBack
                    )
                    .blocksTouchPassThrough(in: Circle())
                    .compatGlassEffectID("top-back", in: glassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                } else {
                    AccountSwitcherGlassPill()
                        .compatGlassEffectID("top-account", in: glassNamespace)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: canGoBack)
    }
}

struct WideTopChromeTrailing: View {
    let canToggleCoverFlow: Bool
    let isCoverFlowEnabled: Bool
    let isSongListPage: Bool
    let showsSettingsButton: Bool
    let onToggleCoverFlow: () -> Void
    let onOpenSettings: () -> Void

    @Namespace private var glassNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var standardStyleIcon: String {
        isSongListPage ? "list.bullet" : "square.grid.2x2"
    }

    var body: some View {
        CompatGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                if canToggleCoverFlow {
                    FloatingGlassCircleButton(
                        systemImage: isCoverFlowEnabled ? standardStyleIcon : "rectangle.stack",
                        label: isCoverFlowEnabled ? "切换到一般样式" : "切换到封面流",
                        accessibilityID: "wideCoverFlowToggle",
                        action: onToggleCoverFlow
                    )
                    .blocksTouchPassThrough(in: Circle())
                    .compatGlassEffectID("top-coverflow", in: glassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }

                if showsSettingsButton {
                    FloatingGlassCircleButton(
                        systemImage: "gearshape",
                        label: "设置",
                        accessibilityID: "wideSettingsButton",
                        action: onOpenSettings
                    )
                    .blocksTouchPassThrough(in: Circle())
                    .compatGlassEffectID("top-settings", in: glassNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: canToggleCoverFlow)
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: isCoverFlowEnabled)
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: showsSettingsButton)
    }
}

struct WideTopChromeBar: View {
    let canGoBack: Bool
    let canToggleCoverFlow: Bool
    let isCoverFlowEnabled: Bool
    /// Whether the current Cover Flow page is a list of songs (vs playlist/album grid).
    let isSongListPage: Bool
    let showsSettingsButton: Bool
    let topInset: CGFloat
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    let onBack: () -> Void
    let onToggleCoverFlow: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            WideTopChromeLeading(canGoBack: canGoBack, onBack: onBack)
            Spacer(minLength: 0)
            WideTopChromeTrailing(
                canToggleCoverFlow: canToggleCoverFlow,
                isCoverFlowEnabled: isCoverFlowEnabled,
                isSongListPage: isSongListPage,
                showsSettingsButton: showsSettingsButton,
                onToggleCoverFlow: onToggleCoverFlow,
                onOpenSettings: onOpenSettings
            )
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
        .padding(.top, topInset)
    }
}

private struct MiniPlayerZoomSource: ViewModifier {
    let namespace: Namespace.ID?
    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace { content.nowPlayingTransitionSource(in: namespace) } else { content }
        #else
        content
        #endif
    }
}
