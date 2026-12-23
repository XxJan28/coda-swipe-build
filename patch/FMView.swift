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
        .sheet(isPresented: $showModePicker) {
            PersonalFMModePicker()
        }
    }

    /// 「私人漫游 · 当前模式」 — tapping opens the mode picker.
    private var modeHeader: some View {
        PersonalFMModeCapsule { showModePicker = true }
    }

    private var track: Track? {
        player.isFMMode ? player.currentTrack : nil
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        ZStack {
            Platform.windowBackgroundColor
            if let cover = track?.album.picUrl?.resizedImageURL(384) {
                CachedAsyncImage(url: cover)
                    .scaledToFill()
                    .blur(radius: 80)
                    .opacity(colorScheme == .dark ? 0.45 : 0.3)
                    .saturation(1.4)
            }
            LinearGradient(
                colors: [.clear, Platform.windowBackgroundColor.opacity(0.6)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(AppAnimation.smooth, value: track?.id)
    }

    // MARK: - Content

    private var content: some View {
        GeometryReader { geo in
            let maxDim: CGFloat = isPhone ? 240 : 300
            let coverDimension = max(110, min(maxDim, min(geo.size.width - 48, geo.size.height * 0.38)))
            let spacing: CGFloat = isPhone && geo.size.height < 520 ? Theme.Spacing.control : Theme.Spacing.section

            VStack(spacing: spacing) {
                modeHeader
                    .padding(.top, Theme.Spacing.small)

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

/// 「私人漫游 · 当前模式」 capsule — the mode-picker entry point, shared by
/// the FM page and the now-playing page (the home FM card starts playback
/// directly, so the player is where most users meet FM).
struct PersonalFMModeCapsule: View {
    @EnvironmentObject private var player: PlayerService
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.small) {
                Image(systemName: player.fmMode.systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("私人漫游 · \(player.fmMode.name)")
                    .font(Theme.Typography.body.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Theme.Spacing.component)
            .frame(minHeight: 44)
            .modifier(FloatingGlassSurface(shape: Capsule(), interactive: true))
            .contentShape(Capsule())
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("私人漫游，当前模式\(player.fmMode.name)，点按切换模式")
    }
}

/// The 私人漫游 mode picker: the three primary modes as large cards, then the
/// scene modes as a grid. Picking a mode jumps straight to that mode's first
/// song (see `PlayerService.setFMMode`) and closes the sheet.
struct PersonalFMModePicker: View {
    @EnvironmentObject private var player: PlayerService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        NavigationStack {
            ZStack {
                backdrop
                ScrollView {
                // One glass container for every mode face: OS 26 renders them
                // as shared Liquid Glass, older systems pass through to each
                // card's compatGlass. Spacing stays under the 12pt card gaps
                // so adjacent faces never merge into one blob.
                CompatGlassGroup(spacing: 8) {
                VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                    VStack(spacing: Theme.Spacing.control) {
                        ForEach(PersonalFMMode.primary) { mode in
                            primaryCard(mode)
                        }
                    }

                    Text("场景模式")
                        .font(Theme.Typography.sectionTitle.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)

                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.control),
                                             count: 4),
                              spacing: Theme.Spacing.control) {
                        ForEach(PersonalFMMode.scenes) { mode in
                            sceneCell(mode)
                        }
                    }

                    // Coda cannot tell whether the plugin honors modes; say so
                    // instead of pretending the switch always takes effect.
                    Text("需支持模式的网易云插件，旧插件将按默认模式播放")
                        .font(Theme.Typography.caption)
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .padding(Theme.Layout.contentInset)
                }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("漫游模式")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .compatHiddenToolbarBackground()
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
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
        .modifier(ModePickerSheetBackground())
    }

    /// Same visual language as the rest of the app: the shared bar material
    /// (as on the add-to-playlist sheet) so the fluid artwork background
    /// behind the sheet tints through, washed with the current cover exactly
    /// like `FMView.backdrop` instead of the opaque system sheet gray.
    private var backdrop: some View {
        ZStack {
            Rectangle().fill(Theme.barMaterial)
            if !reduceTransparency,
               let cover = player.currentTrack?.album.picUrl?.resizedImageURL(384) {
                CachedAsyncImage(url: cover)
                    .scaledToFill()
                    .blur(radius: 80)
                    .opacity(colorScheme == .dark ? 0.45 : 0.3)
                    .saturation(1.4)
            }
            LinearGradient(
                colors: [.clear, Platform.windowBackgroundColor.opacity(0.6)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(AppAnimation.smooth, value: player.currentTrack?.id)
    }

    private func pick(_ mode: PersonalFMMode) {
        player.setFMMode(mode)
        dismiss()
    }

    private func primaryCard(_ mode: PersonalFMMode) -> some View {
        let selected = player.fmMode == mode
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
        return Button {
            pick(mode)
        } label: {
            HStack(spacing: Theme.Spacing.component) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? Color.white : mode.tintColor)
                    .frame(width: 48, height: 48)
                    .background(selected ? AnyShapeStyle(Theme.accentGradient)
                                         : AnyShapeStyle(Color.primary.opacity(0.06)),
                                in: Circle())
                VStack(alignment: .leading, spacing: Theme.Spacing.micro) {
                    Text(mode.name)
                        .font(Theme.Typography.cardTitle)
                    if let subtitle = mode.subtitle {
                        Text(subtitle)
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Theme.accent)
                }
            }
            .padding(Theme.Spacing.component)
            .compatGlass(interactive: true, in: shape)
            .overlay {
                // Selected tint sits above the glass face; as a background
                // under it the glass washed the accent out.
                if selected {
                    shape.fill(Theme.accent.opacity(0.12))
                    shape.strokeBorder(Theme.accent.opacity(0.55), lineWidth: 1.5)
                } else {
                    shape.strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sceneCell(_ mode: PersonalFMMode) -> some View {
        let selected = player.fmMode == mode
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous)
        return Button {
            pick(mode)
        } label: {
            VStack(spacing: Theme.Spacing.small) {
                Image(systemName: mode.systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(selected ? Color.white : mode.tintColor)
                    .frame(width: 44, height: 44)
                    .background(selected ? AnyShapeStyle(mode.tintColor)
                                         : AnyShapeStyle(Color.primary.opacity(0.06)),
                                in: Circle())
                Text(mode.name)
                    .font(Theme.Typography.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accent : Color.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Spacing.control)
            .compatGlass(interactive: true, in: shape)
            .overlay {
                // Selected tint above the glass, as in primaryCard.
                if selected {
                    shape.fill(Theme.accent.opacity(0.12))
                    shape.strokeBorder(Theme.accent.opacity(0.55), lineWidth: 1.5)
                } else {
                    shape.strokeBorder(.primary.opacity(0.06), lineWidth: 0.5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The add-to-playlist sheet's background recipe: shared bar material as the
/// presentation background where available (iOS 16.4+), plain material fill
/// on older systems and macOS.
private struct ModePickerSheetBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 16.4, *) {
            content.presentationBackground(Theme.barMaterial)
        } else {
            content.background(Theme.barMaterial)
        }
        #else
        content.background(Theme.barMaterial)
        #endif
    }
}

private extension PersonalFMMode {
    var tintColor: Color {
        Color(red: Double(tint >> 16 & 0xFF) / 255,
              green: Double(tint >> 8 & 0xFF) / 255,
              blue: Double(tint & 0xFF) / 255)
    }
}
