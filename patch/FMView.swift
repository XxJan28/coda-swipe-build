import SwiftUI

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

/// The 私人漫游 mode picker, Apple Music style: the three primary modes as
/// one rounded grouped list, then the scene modes as two-column gradient
/// cards. Picking a mode jumps straight to that mode's first song (see
/// `PlayerService.setFMMode`) and closes the sheet. Content is constrained
/// to the sheet width (20pt margins, vertical scrolling only) — no
/// full-bleed backdrop layer may widen it past the screen edges.
struct PersonalFMModePicker: View {
    @EnvironmentObject private var player: PlayerService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    primaryGroup
                    sceneSection
                    // Coda cannot tell whether the plugin honors modes; say
                    // so instead of pretending the switch always takes effect.
                    Text("需支持模式的网易云插件，旧插件将按默认模式播放")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Platform.windowBackgroundColor)
            .navigationTitle("漫游模式")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("完成")
                            .font(Theme.Typography.body.weight(.semibold))
                    }
                    .tint(Theme.accent)
                }
            }
        }
        .preferredColorScheme(.dark)
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
        .modifier(ModePickerSheetBackground())
    }

    private func pick(_ mode: PersonalFMMode) {
        player.setFMMode(mode)
        dismiss()
    }

    /// The three primary modes in one rounded group with hairline dividers;
    /// the selected row carries a red checkmark.
    private var primaryGroup: some View {
        VStack(spacing: 0) {
            ForEach(Array(PersonalFMMode.primary.enumerated()), id: \.element.id) { index, mode in
                if index > 0 {
                    Divider()
                        .overlay(Color.white.opacity(0.12))
                        .padding(.leading, 68)
                }
                primaryRow(mode)
            }
        }
        .background(Color.white.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func primaryRow(_ mode: PersonalFMMode) -> some View {
        let selected = player.fmMode == mode
        return Button {
            pick(mode)
        } label: {
            HStack(spacing: Theme.Spacing.component) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(mode.tintColor)
                    .frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                    Text(mode.name)
                        .font(Theme.Typography.cardTitle)
                        .foregroundStyle(.white)
                    if let subtitle = mode.subtitle {
                        Text(subtitle)
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, Theme.Spacing.component)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.subtitle.map { "\(mode.name)，\($0)" } ?? mode.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sceneSection: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.component) {
            Text("场景模式")
                .font(Theme.Typography.sectionTitle.weight(.semibold))
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12),
                                GridItem(.flexible(), spacing: 12)],
                      spacing: 12) {
                ForEach(PersonalFMMode.scenes) { mode in
                    sceneCard(mode)
                }
            }
        }
    }

    /// Gradient card in the mode's own color (bright top, dark bottom so
    /// the white name stays readable), solid symbol top-right, name
    /// bottom-left.
    private func sceneCard(_ mode: PersonalFMMode) -> some View {
        let selected = player.fmMode == mode
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            pick(mode)
        } label: {
            ZStack(alignment: .bottomLeading) {
                shape.fill(LinearGradient(
                    colors: [mode.tintColor, mode.tintDarkColor],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: mode.systemImage)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(10)
                Text(mode.name)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .padding(12)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(10)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(minHeight: 100)
            .overlay {
                if selected {
                    shape.strokeBorder(.white, lineWidth: 2)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(mode.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Solid dark system background for the picker sheet (no artwork wash
/// bleeding through), as the presentation background where available.
private struct ModePickerSheetBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            content.presentationBackground(Platform.windowBackgroundColor)
        } else {
            content.background(Platform.windowBackgroundColor)
        }
        #else
        content.background(Platform.windowBackgroundColor)
        #endif
    }
}

private extension PersonalFMMode {
    var tintColor: Color {
        Color(red: Double(tint >> 16 & 0xFF) / 255,
              green: Double(tint >> 8 & 0xFF) / 255,
              blue: Double(tint & 0xFF) / 255)
    }

    /// The same hue darkened toward black, for the card gradient's foot.
    var tintDarkColor: Color {
        Color(red: Double(tint >> 16 & 0xFF) / 255 * 0.38,
              green: Double(tint >> 8 & 0xFF) / 255 * 0.38,
              blue: Double(tint & 0xFF) / 255 * 0.38)
    }
}
