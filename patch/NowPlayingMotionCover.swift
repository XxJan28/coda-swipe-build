#if os(iOS)
import AVFoundation
import SwiftUI

/// A motion cover on disk and the colour the page continues in below it.
struct MotionCover: Equatable {
    let url: URL
    let base: Color

    /// The video's bottom edge, darkened until white text reads on it.
    static func load(_ url: URL) async -> MotionCover? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.maximumSize = CGSize(width: 240, height: 320)
        guard let frame = try? await generator.image(at: .zero).image else { return nil }
        let strip = CGRect(x: 0, y: frame.height * 9 / 10, width: frame.width, height: max(1, frame.height / 10))
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let edge = frame.cropping(to: strip),
              let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(edge, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return MotionCover(url: url, base: readable(pixel.prefix(3).map { Double($0) / 255 }))
    }

    /// Scales the colour down to a relative luminance of 0.16, where white
    /// text keeps a contrast of 5:1. Darker colours stay as they are.
    static func readable(_ rgb: [Double]) -> Color {
        let linear = rgb.map { pow($0, 2.2) }
        let luminance = 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        let scale = luminance > 0.16 ? pow(0.16 / luminance, 1 / 2.2) : 1
        return Color(red: rgb[0] * scale, green: rgb[1] * scale, blue: rgb[2] * scale)
    }
}

/// The motion cover of the song that is playing: nil until it is matched and
/// saved, so the page starts with the still cover.
@MainActor
final class MotionCoverModel: ObservableObject {
    @Published private(set) var cover: MotionCover?
    @Published private var isReady = false
    private var album: AlbumRef?
    private let store: MotionCoverStore

    init() { store = .shared }

    /// Runs inside the view's task; a track change cancels the wait, not the
    /// lookup itself.
    func load(_ track: Track?) async {
        guard let track else { album = nil; return show(nil) }
        let saved = store.cached(for: track)
        album = track.album
        // The next song of the album keeps the video running.
        if let saved, saved == cover?.url { return objectWillChange.send() }
        show(nil)
        if saved == nil {
            // Skipping through songs should not search for each of them.
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
        }
        guard let url = await store.video(for: track), !Task.isCancelled else { return }
        let loaded = await MotionCover.load(url)
        guard !Task.isCancelled else { return }
        show(loaded)
    }

    /// Whether the video can stand in for this song's cover right now; false
    /// for the moment between a track change and the lookup it starts.
    func isReady(for track: Track?) -> Bool {
        isReady && cover != nil && album != nil && album == track?.album
    }

    func markReady(_ cover: MotionCover) {
        if self.cover == cover { isReady = true }
    }

    private func show(_ cover: MotionCover?) {
        guard self.cover != cover else { return }
        isReady = false
        self.cover = cover
    }
}

/// Motion artwork across the top of the page, dissolving into its own colour
/// behind the song title and the controls.
struct NowPlayingMotionCover: View {
    let cover: MotionCover
    let playing: Bool
    let onReady: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            // Apple's phone cut is 3:4; a square video is cropped to it.
            let height = min(width * 4 / 3, geometry.size.height)
            ZStack(alignment: .top) {
                cover.base
                LoopingVideo(url: cover.url, playing: playing, onReady: onReady)
                    .frame(width: width, height: height)
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0.58),
                                               .init(color: .black.opacity(0.82), location: 0.70),
                                               .init(color: .black.opacity(0.28), location: 0.85),
                                               .init(color: .clear, location: 0.97)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                // Status bar and grabber stay visible on a bright video.
                LinearGradient(colors: [.black.opacity(0.28), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 110)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LoopingVideo: UIViewRepresentable {
    let url: URL
    let playing: Bool
    let onReady: () -> Void

    func makeUIView(context: Context) -> LoopingVideoView {
        // Playing state and the ready callback go in at creation:
        // a local file can be ready for display before the first
        // updateUIView, and a callback assigned only there would
        // never fire, leaving the layer invisible at opacity 0.
        LoopingVideoView(url: url, playing: playing, onReady: onReady)
    }

    func updateUIView(_ view: LoopingVideoView, context: Context) {
        view.onReady = onReady
        view.playing = playing
        view.reportReadyIfNeeded()
    }

    static func dismantleUIView(_ view: LoopingVideoView, coordinator: ()) { view.stop() }
}

/// A silent looping video that keeps out of the app's own playback: no sound,
/// no AirPlay video, and no hold on the screen's auto-lock.
final class LoopingVideoView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }

    var onReady: () -> Void = {}
    var playing = false { didSet { if playing != oldValue { apply() } } }

    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private var readiness: NSKeyValueObservation?
    private var itemStatus: NSKeyValueObservation?
    private var timeObserver: Any?
    private var activation: NSObjectProtocol?
    private var endObserver: NSObjectProtocol?
    private var reportedReady = false

    init(url: URL, playing: Bool = false, onReady: @escaping () -> Void = {}) {
        self.playing = playing
        self.onReady = onReady
        super.init(frame: .zero)
        player.isMuted = true
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.audiovisualBackgroundPlaybackPolicy = .pauses
        let item = AVPlayerItem(url: url)
        if !url.isFileURL {
            // Start streaming at the first usable frame instead of
            // waiting to minimize stalling: this is a short silent
            // loop behind a still photo, not feature playback.
            item.preferredForwardBufferDuration = 2
            player.automaticallyWaitsToMinimizeStalling = false
        }
        itemStatus = item.observe(\.status, options: [.new]) { item, _ in
            if item.status == .failed {
                RunLog.warning(.playback, "动态视频播放失败：\(item.error.map { RunLog.describe($0) } ?? "未知")")
            }
        }
        if url.isFileURL {
            looper = AVPlayerLooper(player: player, templateItem: item)
        } else {
            // Remote HLS (artist motion streaming before the file is
            // cached): AVPlayerLooper does not loop HLS reliably,
            // so restart the item at its end instead.
            player.insert(item, after: nil)
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.player.seek(to: .zero)
                if self.playing { self.player.play() }
            }
        }
        let layer = layer as! AVPlayerLayer
        layer.videoGravity = .resizeAspectFill
        layer.player = player
        readiness = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            DispatchQueue.main.async { self?.reportReadyIfNeeded() }
        }
        // First-frame readiness via playback time as well as the
        // layer flag: a streamed item can be visibly playing while
        // isReadyForDisplay never flips, which left the layer at
        // opacity 0 behind the still photo.
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main) { [weak self] time in
            guard time.seconds > 0.1 else { return }
            self?.reportReadyIfNeeded(force: true)
        }
        apply()
        // The system pauses video players in the background and leaves them so.
        activation = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.apply()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let activation { NotificationCenter.default.removeObserver(activation) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    /// Fires onReady once, including when the layer was already
    /// ready before the callback was (re)assigned.
    func reportReadyIfNeeded(force: Bool = false) {
        guard !reportedReady,
              force || (layer as? AVPlayerLayer)?.isReadyForDisplay == true else { return }
        reportedReady = true
        RunLog.info(.playback, "动态视频首帧就绪，开始显示")
        onReady()
    }

    private func apply() { playing ? player.play() : player.pause() }

    func stop() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        looper?.disableLooping()
        player.pause()
        player.removeAllItems()
        (layer as? AVPlayerLayer)?.player = nil
    }
}
#endif
