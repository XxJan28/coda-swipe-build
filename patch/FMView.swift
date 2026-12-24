import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// 私人漫游 — immersive personal FM page.
struct FMView: View {
    @EnvironmentObject private var player: PlayerService
    @EnvironmentObject private var account: AccountStore
    @Environment(\.openLogin) private var openLogin
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var phoneLayout = PhonePageLayout()
    private var isPhone: Bool { phoneLayout.isEnabled }

    @State private var showModePicker = false

    var body: some View {
        ZStack {
            backdrop
            if account.hasAuthCookie {
                content
            } else {
                loginPrompt
            }
        }
        .navigationTitle("漫游")
        .compatHiddenToolbarBackground()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                // The mode switch lives in the roaming page's own 「…」
                // menu only — never in the regular player's menu.
                Menu {
                    Button {
                        showModePicker = true
                    } label: {
                        Label("私人漫游模式 · \(player.fmMode.name)",
                              systemImage: player.fmMode.systemImage)
                    }
                } label: {
                    fmMoreIcon
                }
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier("fmMoreMenu")
            }
        }
        .sheet(isPresented: $showModePicker) {
            PersonalFMModePicker()
        }
    }

    /// On iOS 26 the toolbar already wraps items in its own Liquid Glass
    /// circle (like the back button); adding `compatGlass` stacked a
    /// second glass circle inside it. Older systems keep the explicit
    /// 44pt glass circle.
    @ViewBuilder
    private var fmMoreIcon: some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
        } else {
            legacyFMMoreIcon
        }
        #else
        legacyFMMoreIcon
        #endif
    }

    private var legacyFMMoreIcon: some View {
        Image(systemName: "ellipsis")
            .font(.body.weight(.semibold))
            .frame(width: 44, height: 44)
            .compatGlass(interactive: true, in: Circle())
            .contentShape(Circle())
    }

    private var track: Track? {
        player.isFMMode ? player.currentTrack : nil
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        // Overlay, not ZStack siblings: a scaledToFill cover reports its
        // overflowed size, and as a ZStack child that widened the whole
        // stack (the mode sheet's cards ran off both screen edges). An
        // overlay never affects the base view's layout size.
        Platform.windowBackgroundColor
            .overlay {
                if let cover = track?.album.picUrl?.resizedImageURL(384) {
                    CachedAsyncImage(url: cover)
                        .scaledToFill()
                        .blur(radius: 80)
                        .opacity(colorScheme == .dark ? 0.45 : 0.3)
                        .saturation(1.4)
                }
            }
            .overlay {
                LinearGradient(
                    colors: [.clear, Platform.windowBackgroundColor.opacity(0.6)],
                    startPoint: .top, endPoint: .bottom
                )
            }
            .ignoresSafeArea()
            .clipped()
            .animation(AppAnimation.smooth, value: track?.id)
    }

    // MARK: - Content

    private var content: some View {
        GeometryReader { geo in
            let maxDim: CGFloat = isPhone ? 240 : 300
            let coverDimension = max(110, min(maxDim, min(geo.size.width - 48, geo.size.height * 0.38)))
            let spacing: CGFloat = isPhone && geo.size.height < 520 ? Theme.Spacing.control : Theme.Spacing.section

            VStack(spacing: spacing) {
                Spacer()

                ZStack {
                    if let cover = track?.album.picUrl?.resizedImageURL(768) {
                        CachedAsyncImage(url: cover)
                            .frame(width: coverDimension, height: coverDimension)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 28, y: 14)
                    } else {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(.quaternary.opacity(0.4))
                            .frame(width: coverDimension, height: coverDimension)
                            .overlay(
                                Image(systemName: "wave.3.right.circle")
                                    .font(
                                        .system(
                                            size: max(32, coverDimension * 0.25),
                                            weight: .light
                                        )
                                    )
                                    .foregroundStyle(.tertiary)
                            )
                    }
                }
                .scaleEffect(reduceMotion || (player.isPlaying && player.isFMMode) ? 1 : 0.94)
                .animation(reduceMotion ? nil : AppAnimation.bouncy,
                           value: player.isPlaying && player.isFMMode)

                VStack(spacing: Theme.Spacing.small) {
                    HStack(spacing: Theme.Spacing.small) {
                        Text(track?.name ?? String(localized: "私人漫游"))
                            .font(isPhone && geo.size.height < 520 ? Theme.Typography.cardTitle : Theme.Typography.detailTitle)
                            .lineLimit(1)
                        if track?.fee == 1 {
                            VIPBadge()
                        }
                    }
                    Text(track?.artistNames ?? String(localized: "根据你的口味漫游好音乐"))
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: 420)

                if player.isFMMode {
                    controls
                } else {
                    Button {
                        player.startFM()
                    } label: {
                        Label("开始漫游", systemImage: "wave.3.right")
                            .font(Theme.Typography.body.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, Theme.Spacing.page)
                            .padding(.vertical, Theme.Spacing.control)
                            .background(Theme.accentGradient, in: Capsule())
                            .shadow(color: Theme.accent.opacity(0.35), radius: 10, y: 3)
                    }
                    .buttonStyle(.pressable)
                }

                Spacer()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, Theme.Layout.contentInset)
        }
    }

    private var controls: some View {
        HStack(spacing: Theme.Spacing.group) {
            Button {
                player.fmTrash()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("不喜欢，换一首")
            .help("不喜欢，换一首")

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Theme.accentGradient)
                        .frame(width: 64, height: 64)
                        .shadow(color: Theme.accent.opacity(0.4), radius: 12, y: 4)
                    if player.showsPlaybackLoading {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white)
                            .modifier(PlayerSymbolTransition(symbol: player.isPlaying ? "pause.fill" : "play.fill"))
                    }
                }
                .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")

            Button {
                player.fmNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("下一首")
            .help("下一首")

            if let track {
                // `side: 48` makes the button's own hit area fill the circle;
                // LikeButton's fixed 26pt side left only the icon tappable
                // inside this 48pt frame. Same action and icon size.
                PlayerFavoriteButton(track: track, size: 16, side: 48)
                    .frame(width: 48, height: 48)
                    .background(.primary.opacity(0.06), in: Circle())
            }
        }
    }

    private var loginPrompt: some View {
        VStack(spacing: Theme.Spacing.component) {
            Image(systemName: "wave.3.right.circle")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tertiary)
            Text("登录后开启私人漫游")
                .font(Theme.Typography.cardTitle)
            Text("网易云会根据你的听歌口味推荐音乐")
                .font(Theme.Typography.secondary)
                .foregroundStyle(.secondary)
            Button("登录") { openLogin() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
        }
    }
}

/// The 私人漫游 mode picker, NetEase layout with Liquid Glass: the
/// three primary modes as large centered glass cards, then the scene
/// modes as a four-column icon grid inside one rounded glass card
/// (icon over label, the selected cell on a brighter rounded block).
/// The sheet follows the current song instead of a fixed color: the
/// same cover palette the player page uses (`ArtworkPalette`) forms
/// the backdrop under a translucent frosted material, so the artwork
/// color shows through; cards are plain low-opacity white glass.
/// Picking a mode jumps straight to that mode's first song (see
/// `PlayerService.setFMMode`) and closes the sheet. Content is
/// constrained to the sheet width (16pt margins, vertical scrolling
/// only).
struct PersonalFMModePicker: View {
    @EnvironmentObject private var player: PlayerService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Current cover's palette, shared with the player page (same
    /// extraction, same cache key). Kept across track changes until
    /// the next cover's palette lands, so the color cross-fades
    /// instead of dipping through the fallback.
    @State private var colors: ArtworkColors = .fallback

    /// Cards are Liquid Glass over the artwork backdrop, so their
    /// fills are translucent white the glass can refract through;
    /// the selected card/cell gets the brighter white.
    private static let cardTint = Color.white.opacity(0.10)
    private static let selectedColor = Color.white.opacity(0.24)

    /// Black scrim over the backdrop, scaled by the palette's
    /// luminance: a bright cover gets a stronger veil so the white
    /// labels stay readable, a dark cover barely any.
    private var scrimOpacity: Double {
        let luminance = Self.luminance(of: colors.primary)
        return min(max((luminance - 0.16) * 0.9, 0.06), 0.38)
    }

    private static func luminance(of color: Color) -> Double {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        #if os(iOS)
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #elseif os(macOS)
        (NSColor(color).usingColorSpace(.sRGB)
            ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            .getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #endif
        return Double(red) * 0.2126 + Double(green) * 0.7152 + Double(blue) * 0.0722
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(PersonalFMMode.primary) { mode in
                        primaryCard(mode)
                    }
                    sceneSection
                    // Coda cannot tell whether the plugin honors modes; say
                    // so instead of pretending the switch always takes effect.
                    Text("需支持模式的网易云插件，旧插件将按默认模式播放")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background {
                // Current cover's palette (the player page's own
                // colors) as a gradient, slightly translucent over
                // the sheet's frosted material so the color glows
                // through the glass; a luminance-scaled black scrim
                // keeps white text readable on bright covers. The
                // gradient gives the glass cards something to
                // refract instead of reading as solid blocks.
                ZStack {
                    LinearGradient(
                        colors: [colors.primary.opacity(reduceTransparency ? 1 : 0.88),
                                 colors.secondary.opacity(reduceTransparency ? 1 : 0.94)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    Color.black.opacity(scrimOpacity)
                }
                .ignoresSafeArea()
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.5),
                           value: colors)
            }
            .navigationTitle("私人漫游")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
        .preferredColorScheme(.dark)
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        #endif
        .modifier(ModePickerSheetBackground())
        .task(id: player.currentTrack?.album.picUrl) {
            // Same cover, same cache key as the player page, so the
            // palette is usually already extracted. The previous
            // colors stay until the new ones land, then cross-fade.
            guard let picUrl = player.currentTrack?.album.picUrl,
                  let url = picUrl.resizedImageURL(384),
                  let image = await ImageCache.shared.image(for: url),
                  !Task.isCancelled,
                  player.currentTrack?.album.picUrl == picUrl else { return }
            let extracted = ArtworkPalette.extract(from: image, cacheKey: picUrl)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) {
                colors = extracted
            }
        }
    }

    private func pick(_ mode: PersonalFMMode) {
        player.setFMMode(mode)
        dismiss()
    }

    /// One primary mode as a large Liquid Glass card: centered bold
    /// title over a gray subtitle, no icon. The selected card carries
    /// the brighter tint. Proportions follow the NetEase sheet: about
    /// 88pt tall, 18pt corners, 12pt between cards.
    private func primaryCard(_ mode: PersonalFMMode) -> some View {
        let selected = player.fmMode == mode
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        return Button {
            pick(mode)
        } label: {
            VStack(spacing: 5) {
                Text(mode.name)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(.white)
                if let subtitle = mode.subtitle {
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .background(selected ? Self.selectedColor : Self.cardTint, in: shape)
            .compatGlass(interactive: true, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.subtitle.map { "\(mode.name)，\($0)" } ?? mode.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sceneSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("场景模式")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                     count: 4),
                      spacing: 6) {
                ForEach(PersonalFMMode.scenes) { mode in
                    sceneCell(mode)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 14)
            .background(Self.cardTint,
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            // Non-interactive glass: the card is a panel full of
            // buttons, it must not squash or track their presses.
            .compatGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(.top, 8)
    }

    /// One scene: solid symbol over its name; the selected cell sits on a
    /// gray rounded block with brighter icon and label, as in NetEase.
    private func sceneCell(_ mode: PersonalFMMode) -> some View {
        let selected = player.fmMode == mode
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            pick(mode)
        } label: {
            VStack(spacing: 8) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.75))
                    .frame(height: 32)
                Text(mode.name)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(selected ? 1 : 0.6))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(selected ? Self.selectedColor : Color.clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Translucent frosted material behind the picker sheet, so the
/// artwork-tinted backdrop inside glows through the glass instead of
/// sitting on a solid fill.
private struct ModePickerSheetBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            content.presentationBackground(.ultraThinMaterial)
        } else {
            content.background(.ultraThinMaterial)
        }
        #else
        content.background(.ultraThinMaterial)
        #endif
    }
}

