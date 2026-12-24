import SwiftUI
import ImageIO
import Vision
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ArtistDetailView: View {
    let artistID: Int

    @State private var artist: ArtistSummary?
    @State private var hotSongs: [Track] = []
    @StateObject private var albumPages = HorizontalPageSource<AlbumSummary>(pageSize: 60)
    private var albums: [AlbumSummary] { albumPages.items.filter { !$0.isEPOrSingle } }
    private var epsAndSingles: [AlbumSummary] { albumPages.items.filter { $0.isEPOrSingle } }
    @State private var similar: [ArtistSummary] = []
    @State private var isFollowed = false
    @State private var isUpdatingFollow = false
    @State private var isLoadingFollow = true
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var refreshGate = PanelRefreshGate()
    @State private var authentication: String?
    @State private var showsArtistInfo = false
    @State private var isPreparingShare = false

    private let player = PlayerService.shared
    @Environment(\.openDestination) private var openDestination
    @Environment(\.replaceDestination) private var replaceDestination
    @EnvironmentObject private var account: AccountStore
    private var layout = ProfileDetailLayout()

    private var isCompact: Bool { layout.isCompact }

    var phoneLayout = PhonePageLayout()
    private var usesPhoneHeader: Bool { phoneLayout.isEnabled }

    init(artistID: Int) {
        self.artistID = artistID
    }

    var body: some View {
        Group {
            if let artist {
                SongCollectionSplitPage(immersiveTop: usesPhoneHeader) {
                    profileHeader(artist)
                } content: {
                    if !hotSongs.isEmpty {
                        SectionHeader(title: usesPhoneHeader ? "歌曲排行" : "热门单曲", action: {
                            openDestination(.artistSection(artistID, .songs))
                        })
                        .padding(.horizontal, layout.contentInset)
                        .padding(.top, usesPhoneHeader ? 0 : Theme.Spacing.small)
                        if usesPhoneHeader {
                            hotSongsRankedList(artist)
                        } else {
                            hotSongsShelf
                        }
                    }
                    shelves
                }
            } else if isLoading {
                SongCollectionSplitPage {
                    loadingHeader
                } content: {
                    SkeletonView(cornerRadius: 4)
                        .frame(width: 100, height: 22)
                        .padding(.horizontal, layout.contentInset)
                        .padding(.top, usesPhoneHeader ? 0 : Theme.Spacing.small)
                        .accessibilityHidden(true)
                    MusicLibraryLoadingView(rowsPerColumn: 7,
                                            scrollsHorizontally: true,
                                            showsHorizontalPanel: false)
                }
            } else {
                ScenePreservingScrollView {
                    VStack(alignment: .leading, spacing: layout.sectionSpacing) {
                        if let errorMessage {
                            ErrorStateView(message: errorMessage) { Task { await load() } }
                                .frame(minHeight: 400)
                        }
                        PlayerClearanceSpacer()
                    }
                }
            }
        }
        .modifier(DetailArtworkBackground(artworkURL: artist?.picUrl, immersiveDark: usesPhoneHeader, saturation: usesPhoneHeader ? 1.35 : 1))
        .loadingCrossfade(artist == nil && isLoading)
        .musicLibraryNavigationTitle(artist?.name ?? String(localized: "歌手"), enabled: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .preference(key: AppImmersiveTopKey.self, value: usesPhoneHeader)
        .toolbar {
            if usesPhoneHeader, let artist {
                ToolbarItem(placement: .primaryAction) {
                    artistShareButton(artist)
                }
            }
        }
        .panelRefresh(key: "artist:\(artistID):\(account.libraryRevision):\(MusicProviderContext.shared.authenticationKey ?? "guest")") {
            await load(force: $0)
        }
        .safeAreaInset(edge: .top) {
            PanelRefreshFailure(message: artist == nil ? nil : errorMessage) { Task { await load() } }
        }
        .sheet(isPresented: $showsArtistInfo) {
            if let artist { artistInfoSheet(artist) }
        }
    }

    /// Album, single, and similar-artist shelves below the hot songs.
    @ViewBuilder
    private var shelves: some View {
        if !albums.isEmpty {
            SectionHeader(title: "专辑", action: {
                openDestination(.artistSection(artistID, .albums))
            })
                .padding(.horizontal, layout.contentInset)
            ProfileDetailCoverShelf(itemCount: albums.count, resetKey: artistID, loading: albumLoading) { visibleCount in
                ForEach(albums.prefix(visibleCount)) { album in albumCard(album) }
            }
        }
        if !epsAndSingles.isEmpty {
            SectionHeader(title: "EP 与单曲", action: {
                openDestination(.artistSection(artistID, .singles))
            })
                .padding(.horizontal, layout.contentInset)
            ProfileDetailCoverShelf(itemCount: epsAndSingles.count, resetKey: artistID, loading: albumLoading) { visibleCount in
                ForEach(epsAndSingles.prefix(visibleCount)) { album in albumCard(album) }
            }
        }
        if !similar.isEmpty {
            SectionHeader(title: "相似歌手", action: {
                openDestination(.artistSection(artistID, .similar))
            })
                .padding(.horizontal, layout.contentInset)
            ProfileDetailCoverShelf(itemCount: similar.count, resetKey: similar.first?.id) { visibleCount in
                ForEach(similar.prefix(visibleCount)) { sim in
                    NavigationLink(value: Destination.artist(sim.id)) {
                        ProfileDetailArtistCardBody(artist: sim)
                    }
                    .buttonStyle(.interactiveCard)
                }
            }
        }
    }

    private var albumLoading: HorizontalPageLoading {
        albumPages.loading { limit, offset in
            let result = try await MusicLibrary.artistAlbums(id: artistID, limit: limit, offset: offset)
            return HorizontalRemotePage(items: result.hotAlbums,
                                        hasMore: result.more ?? (result.hotAlbums.count == limit))
        }
    }

    private var hotSongsShelf: some View {
        // A paged horizontal shelf on every width, like the album shelves below.
        MusicTrackPanel(tracks: hotSongs, scrollsHorizontally: true,
                        showsHorizontalPanel: false, source: .artist(artistID),
                                  context: artist.map { .artist(id: artistID, name: $0.name) })
    }

    private var provider: MusicProvider { account.provider(for: artistID) }

    private func load(force: Bool = true) async {
        guard !isUpdatingFollow else { return }
        let binding = MusicProviderContext.shared.authenticationKey
        if authentication != binding {
            authentication = binding; isFollowed = false; similar = []
            albumPages.replace([], hasMore: false)
        }
        let key = "\(artistID):\(binding ?? "guest"):\(account.libraryRevision)"
        guard let ticket = refreshGate.begin(key: key, lifetime: 300, force: force) else { return }
        var success = false
        albumPages.invalidate()
        isLoading = artist == nil
        isLoadingFollow = true
        defer {
            if refreshGate.isCurrent(ticket) { isLoading = false; isLoadingFollow = false }
            refreshGate.finish(ticket, success: success)
        }
        errorMessage = nil
        do {
            let response = try await MusicLibrary.artist(id: artistID)
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            artist = response.artist
            hotSongs = response.hotSongs
            isFollowed = response.artist.followed || account.likedArtists.contains { $0.id == artistID }
            isLoading = false

            if let following = provider.platform as? any PlatformArtistFollowState, account.isLoggedIn(on: provider) {
                let followed = try? await MusicProviderContext.scope(provider) { try await following.isArtistFollowed(id: artistID) }
                guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                if let followed { isFollowed = followed }
            } else if provider == account.provider, account.isLoggedIn {
                await account.refreshSublists(force: force)
                guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                isFollowed = account.likedArtists.contains {
                    $0.id == artistID || (provider.descriptor.followsArtistsByName && $0.name == response.artist.name)
                } || response.artist.followed
            }
            isLoadingFollow = false

            do {
                let result = try await MusicLibrary.artistAlbums(id: artistID, limit: 60)
                guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                albumPages.replace(result.hotAlbums, hasMore: result.more ?? (result.hotAlbums.count == 60))
            }
            catch { errorMessage = error.localizedDescription }
            if account.isLoggedIn(on: provider) && provider.supports(.similarArtists) {
                if let result = try? await MusicLibrary.similarArtists(id: artistID) {
                    guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                    var seen = Set<Int>()
                    similar = result.filter { seen.insert($0.id).inserted }
                }
            } else { similar = [] }
            success = refreshGate.accepts(ticket) && binding == MusicProviderContext.shared.authenticationKey
        } catch {
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    private func profileHeader(_ artist: ArtistSummary) -> some View {
        if usesPhoneHeader {
            immersiveHeader(artist)
        } else {
            detailHeader(artist)
        }
    }

    /// Apple Music-style immersive phone header: the original photo
    /// (no cutout) spans the top ~60% of the screen at screen width and
    /// dissolves into the page color; the name and the action row sit
    /// centered over that fade.
    private func immersiveHeader(_ artist: ArtistSummary) -> some View {
        ArtistImmersiveHero(artist: artist) {
            immersiveActions(artist)
        }
        .padding(.bottom, -Theme.Spacing.small)
        .aboveHorizontalScroller()
    }

    private func immersiveActions(_ artist: ArtistSummary) -> some View {
        HStack(spacing: 28) {
            Button { showsArtistInfo = true } label: {
                Image(systemName: Self.infoSymbolName)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("歌手信息")
            .accessibilityIdentifier("artistInfo")
            Button {
                player.play(tracks: hotSongs, source: .artist(artistID),
                            context: .artist(id: artistID, name: artist.name))
            } label: {
                Image(systemName: "play.fill")
                    .font(.title.weight(.bold))
                    .foregroundStyle(.black.opacity(0.85))
                    .frame(width: 72, height: 72)
                    .background(Circle().fill(.white))
                    .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                    .contentShape(Circle())
            }
            .disabled(hotSongs.isEmpty)
            .accessibilityLabel("播放热门单曲")
            .accessibilityIdentifier("artistPlayAll")
            Button(action: toggleFollow) {
                CollectionStarIcon(isSelected: isFollowed)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .disabled(!(provider.supports(.collectionArtists) && account.isLoggedIn(on: provider) && !isLoadingFollow) || isUpdatingFollow)
            .accessibilityLabel(isFollowed ? String(localized: "取消关注歌手") : String(localized: "关注歌手"))
            .accessibilityIdentifier("artistFollow")
        }
        .buttonStyle(.plain)
    }

    /// "info" is not present on every supported OS (notably iOS 16), where
    /// SwiftUI would render an empty image; fall back to "info.circle".
    private static var infoSymbolName: String {
        #if os(iOS)
        UIImage(systemName: "info") != nil ? "info" : "info.circle"
        #elseif os(macOS)
        NSImage(systemSymbolName: "info", accessibilityDescription: nil) != nil ? "info" : "info.circle"
        #else
        "info.circle"
        #endif
    }

    /// The artist's real homepage on the platform that issued this ID,
    /// or nil when that platform (or its artist handle) is unknown.
    /// Positive IDs are NetEase's own; other platforms' handles live in
    /// the catalog entry behind the hashed ID. Only platforms with a
    /// confirmed public artist URL shape get a link.
    private var artistShareURL: URL? {
        if artistID > 0 {
            return URL(string: "https://music.163.com/#/artist?id=\(artistID)")
        }
        guard let entry = PlatformCatalogStore.shared.catalog.artists[artistID] else { return nil }
        let handle = entry.id
        switch entry.source {
        case .netease:
            guard let number = Int(handle), number > 0 else { return nil }
            return URL(string: "https://music.163.com/#/artist?id=\(number)")
        case .qq:
            // QQ singer mids are alphanumeric; anything else is not a mid.
            guard handle.count >= 10,
                  handle.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
            return URL(string: "https://y.qq.com/n/ryqq_v2/singer/\(handle)")
        default:
            return nil
        }
    }

    /// Share button mirroring the system back button: same-size circular
    /// glass, white icon, aligned in the navigation bar. Shares the name,
    /// avatar image and, when known, the real homepage link.
    ///
    /// On iOS 26 the toolbar already wraps items in its own Liquid Glass
    /// background (exactly like the back button), so the label is the bare
    /// icon — adding `compatGlass` there stacked a second glass circle
    /// inside the system's. Older systems have no toolbar glass, so they
    /// keep the explicit 44pt glass circle.
    @ViewBuilder
    private func artistShareButton(_ artist: ArtistSummary) -> some View {
        #if os(iOS)
        Button {
            presentArtistShare(artist)
        } label: {
            artistShareIcon
        }
        .buttonStyle(.plain)
        .disabled(isPreparingShare)
        .accessibilityLabel("分享歌手")
        .accessibilityIdentifier("artistShare")
        #else
        ShareLink(item: artistShareURL?.absoluteString ?? artist.name) {
            Image(systemName: "square.and.arrow.up")
        }
        .accessibilityLabel("分享歌手")
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var artistShareIcon: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Bare icon: the toolbar's own glass circle is the background,
            // sized by the system to match the back button.
            Image(systemName: "square.and.arrow.up")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
        } else {
            legacyArtistShareIcon
        }
        #else
        legacyArtistShareIcon
        #endif
    }

    private var legacyArtistShareIcon: some View {
        Image(systemName: "square.and.arrow.up")
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .compatGlass(interactive: true, in: Circle())
            .contentShape(Circle())
    }

    private func presentArtistShare(_ artist: ArtistSummary) {
        // The avatar fetch can take a moment; ignore repeat taps so two
        // share sheets never race to present.
        guard !isPreparingShare else { return }
        isPreparingShare = true
        Task { @MainActor in
            defer { isPreparingShare = false }
            var items: [Any] = [artist.name]
            if let link = artistShareURL { items.append(link) }
            if let url = artist.picUrl?.resizedImageURL(512) {
                if let image = await ImageCache.shared.image(for: url) {
                    items.append(image)
                } else {
                    items.append(url)
                }
            }
            presentShareSheet(items: items)
        }
    }

    private func presentShareSheet(items: [Any]) {
        let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
        guard let scene = UIApplication.shared.connectedScenes
                .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }
        var presenter = root
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        // iPad popover anchor; harmless on iPhone.
        activity.popoverPresentationController?.sourceView = presenter.view
        activity.popoverPresentationController?.sourceRect =
            CGRect(x: presenter.view.bounds.maxX - 44, y: 44, width: 1, height: 1)
        presenter.present(activity, animated: true)
    }
    #endif

    private func artistInfoSheet(_ artist: ArtistSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.component) {
                Text(artist.name)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                if !artist.alias.isEmpty {
                    Text(artist.alias.joined(separator: " / "))
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                }
                Text(catalogText(artist))
                    .font(Theme.Typography.secondary.weight(.medium))
                    .foregroundStyle(.secondary)
                if let brief = artist.briefDesc?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !brief.isEmpty {
                    Text(brief)
                        .font(Theme.Typography.body)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("暂无歌手简介")
                        .font(Theme.Typography.secondary)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.page)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    /// Phone hot songs as a compact vertical list (top 5), Apple Music
    /// style: cover, title, album, "…" — no rank numbers, no durations.
    /// The section header still opens the full list. (Track data carries
    /// no release year, so none is shown.)
    private func hotSongsRankedList(_ artist: ArtistSummary) -> some View {
        VStack(spacing: 0) {
            // Keyed by song + occurrence: the same song can appear twice
            // in hotSongs, but row state must follow the song, not the
            // position, when the list refreshes.
            ForEach(rankedHotSongs, id: \.key) { entry in
                let index = entry.index
                let track = entry.track
                if index > 0 {
                    Divider()
                        .overlay(Color.white.opacity(0.18))
                        .padding(.leading, Theme.Layout.trackRowHorizontalInset
                                 + Theme.Layout.trackArtworkSize + Theme.Spacing.control)
                }
                TrackRow(track: track, index: index + 1, style: .likedMusic,
                         highlightsTopRanks: false, showsDuration: false,
                         showsLikeButton: false, showsAlbumSubtitle: true,
                         albumOnlySubtitle: true, showsMoreButton: true) {
                    player.play(tracks: hotSongs, source: .artist(artistID), startAt: track,
                                context: .artist(id: artistID, name: artist.name))
                }
                .padding(.horizontal, Theme.Layout.trackRowHorizontalInset)
            }
        }
        .padding(.horizontal, layout.contentInset - Theme.Layout.trackRowHorizontalInset)
    }

    private var rankedHotSongs: [(key: String, index: Int, track: Track)] {
        var occurrences: [Int: Int] = [:]
        return hotSongs.prefix(5).enumerated().map { index, track in
            let occurrence = occurrences[track.id, default: 0]
            occurrences[track.id] = occurrence + 1
            return (key: "\(track.id)#\(occurrence)", index: index, track: track)
        }
    }

    private func detailHeader(_ artist: ArtistSummary) -> some View {
        PlaylistDetailHero(
            artworkURL: artist.picUrl,
            title: artist.name,
            subtitle: artist.alias.isEmpty ? String(localized: "歌手") : artist.alias.joined(separator: " / "),
            avatarURL: nil,
            metadataText: catalogText(artist),
            showsAvatar: false
        ) {
            detailActions(artist)
        }
    }

    /// The artist's whole catalog where the platform counts it, else the songs shown here.
    private func catalogText(_ artist: ArtistSummary) -> String {
        if artist.musicSize > 0, artist.albumSize > 0 {
            return String(localized: "\(artist.musicSize) 首歌曲 · \(artist.albumSize) 张专辑")
        }
        if artist.musicSize > 0 { return String(localized: "\(artist.musicSize) 首歌曲") }
        return String(localized: "\(hotSongs.count) 首热门歌曲")
    }

    private func page(_ artist: ArtistSummary) -> PlatformPage {
        .artist(artist, id: artistID, provider: provider)
    }

    private func detailActions(_ artist: ArtistSummary, horizontalPadding: CGFloat? = nil) -> some View {
        PlaylistPrimaryActions(
            isSaved: isFollowed,
            canSave: provider.supports(.collectionArtists) && account.isLoggedIn(on: provider) && !isLoadingFollow,
            canPlay: !hotSongs.isEmpty,
            isSaving: isUpdatingFollow,
            onToggleSaved: toggleFollow,
            onPlayAll: {
                player.play(tracks: hotSongs, source: .artist(artistID),
                            context: .artist(id: artistID, name: artist.name))
            },
            saveAccessibilityLabel: isFollowed ? String(localized: "取消关注歌手") : String(localized: "关注歌手"),
            saveAccessibilityIdentifier: "artistFollow",
            horizontalPadding: horizontalPadding
        ) {
            Menu {
                PlatformPageMenu(page: page(artist), replace: replaceDestination)
                DownloadCollectionButton(tracks: hotSongs, owner: "artist:\(artistID)",
                                         name: "\(artist.name) · 热门单曲", menuPresentation: true)
            } label: { PlaylistMoreLabel() }
            .preparesPlatforms(of: page(artist))
            .accessibilityLabel("更多操作")
            .accessibilityIdentifier("artistMoreActions")
        }
    }
    private func albumCard(_ album: AlbumSummary) -> some View {
        NavigationLink(value: Destination.album(album.id)) {
            CoverCardBody(
                coverURL: album.picUrl?.resizedImageURL(384),
                title: album.name,
                subtitle: album.publishYear
            )
        }
        .buttonStyle(.interactiveCard)
    }

    private func toggleFollow() {
        guard !isUpdatingFollow, !isLoadingFollow, account.isLoggedIn(on: provider) else { return }
        refreshGate.invalidate()
        isUpdatingFollow = true
        let target = !isFollowed
        let binding = MusicProviderContext.shared.authenticationKey
        Task {
            defer { isUpdatingFollow = false }
            do {
                try await MusicLibrary.subscribeArtist(id: artistID, subscribe: target)
                guard binding == MusicProviderContext.shared.authenticationKey else { return }
                isFollowed = target
                ToastCenter.shared.show(isFollowed ? String(localized: "已关注歌手") : String(localized: "已取消关注"))
                await account.refreshSublists()
            } catch {
                guard binding == MusicProviderContext.shared.authenticationKey else { return }
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private var loadingHeader: some View {
        MusicLibraryHeaderSkeleton(artistHero: true)
    }
}


enum ArtistSection: String, Hashable {
    case songs, albums, singles, similar

    var title: String {
        switch self {
        case .songs: return String(localized: "热门单曲")
        case .albums: return String(localized: "专辑")
        case .singles: return String(localized: "EP 与单曲")
        case .similar: return String(localized: "相似歌手")
        }
    }
}

struct ArtistSectionView: View {
    let artistID: Int
    let section: ArtistSection
    @State private var artistName: String?
    @State private var songs: [Track] = []
    @State private var albums: [AlbumSummary] = []
    @State private var artists: [ArtistSummary] = []
    @State private var offset = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var didLoad = false
    @State private var error: String?

    var body: some View {
        ScenePreservingScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.section) {
                if section == .songs {
                    MusicTrackPanel(tracks: songs, source: .artist(artistID),
                                    context: artistName.map { .artist(id: artistID, name: $0) })
                } else {
                    CardGrid {
                        if section == .similar {
                            ForEach(artists) { artist in
                                NavigationLink(value: Destination.artist(artist.id)) {
                                    ProfileDetailArtistCardBody(artist: artist)
                                }.buttonStyle(.interactiveCard)
                            }
                        } else {
                            ForEach(albums) { album in
                                NavigationLink(value: Destination.album(album.id)) {
                                    CoverCardBody(coverURL: album.picUrl?.resizedImageURL(384),
                                                  title: album.name, subtitle: album.publishYear)
                                }.buttonStyle(.interactiveCard)
                            }
                        }
                    }.padding(.horizontal, Theme.Layout.contentInset)
                }
                if isLoading {
                    if section == .songs {
                        MusicLibraryLoadingView(rowsPerColumn: songs.isEmpty ? 6 : 2)
                    } else {
                        MusicLibraryCardLoadingView()
                    }
                } else if let error {
                    ErrorStateView(message: error) { Task { await loadMore() } }
                } else if hasMore {
                    Button("加载更多") { Task { await loadMore() } }
                        .frame(maxWidth: .infinity, minHeight: 44)
                } else if songs.isEmpty && albums.isEmpty && artists.isEmpty {
                    Text("暂无内容").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                PlayerClearanceSpacer()
            }.padding(.top, Theme.Spacing.component)
        }
        .navigationTitle(section.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if !didLoad { await loadMore() } }
    }

    @MainActor
    private func loadMore() async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            switch section {
            case .songs:
                let owner = AccountStore.shared.provider(for: artistID)
                if let catalog = owner.platform as? any PlatformArtistTracks {
                    let page = try await MusicProviderContext.scope(owner) {
                        try await catalog.artistTracks(id: artistID, limit: 50, offset: offset)
                    }
                    try Task.checkCancellation()
                    artistName = page.name
                    // Pages can overlap (catalogue shifts, repeated entries):
                    // append only IDs not already listed, but still advance
                    // the offset by the raw page size.
                    var seen = Set(songs.map(\.id))
                    songs += page.tracks.filter { seen.insert($0.id).inserted }
                    offset += page.tracks.count
                    hasMore = page.hasMore && !page.tracks.isEmpty
                } else {
                    let result = try await MusicLibrary.artist(id: artistID)
                    try Task.checkCancellation()
                    artistName = result.artist.name
                    songs = result.hotSongs
                    hasMore = false
                }
            case .similar:
                let result = try await MusicLibrary.similarArtists(id: artistID)
                try Task.checkCancellation()
                var seen = Set<Int>()
                artists = result.filter { seen.insert($0.id).inserted }
                hasMore = false
            case .albums, .singles:
                let result = try await MusicLibrary.artistAlbums(id: artistID, limit: 60, offset: offset)
                try Task.checkCancellation()
                // `seen` grows with the page, so duplicates within one page
                // are dropped as well as overlap with earlier pages.
                var seen = Set(albums.map(\.id))
                albums += result.hotAlbums.filter {
                    (section == .albums ? !$0.isEPOrSingle : $0.isEPOrSingle)
                        && seen.insert($0.id).inserted
                }
                offset += result.hotAlbums.count
                hasMore = !result.hotAlbums.isEmpty && (result.more ?? (result.hotAlbums.count == 60))
            }
            didLoad = true
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}


/// Full-bleed artist photo header for the phone layout, in the style of
/// Apple Music's artist page. The original photo (never cut out) is shown
/// at screen width, aspect-preserved and top-aligned under the status
/// bar — never enlarged just to fill the hero height. A single-person
/// close-up whose face would exceed 35% of the hero height is shrunk
/// (centered, side edges feathered) over an enlarged Gaussian-blurred
/// copy of the same photo. The photo's lower third progressively blurs
/// and fades into the solid page color (extracted from the photo's
/// bottom edge by `DetailArtworkBackground`, darkened for white text),
/// and the centered name + action row sit over that fade. The gradient
/// lives inside the scrolling hero and ends in exactly the page color,
/// so scrolling never reveals a seam.
private struct ArtistImmersiveHero<Actions: View>: View {
    let artist: ArtistSummary
    @ViewBuilder var actions: () -> Actions

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.detailTopSafeInset) private var topSafeInset
    @Environment(\.detailViewportHeight) private var viewportHeight
    @Environment(\.detailPageBackgroundColor) private var pageColor
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var artistNameSize: CGFloat = 40
    /// Photo aspect + single-face size for this artist's photo, bound to
    /// its URL so a late result for a previous artist can never resize
    /// this one. Nil (still loading or load failed) keeps the fitted
    /// fallback layout.
    @State private var heroLayoutURL: URL?
    @State private var heroLayout: ArtistHeroPhotoLayout?

    private var heroHeight: CGFloat {
        // The window's height, not the physical screen's: in Split View
        // or a resized window `UIScreen.main` would oversize the hero.
        let screenHeight = viewportHeight > 0 ? viewportHeight : 800
        // The photo starts at y=0 under the status/navigation bars, so
        // add that covered inset: the visible height stays ~60%.
        if verticalSizeClass == .compact {
            return max(360, screenHeight * 0.6) + topSafeInset
        }
        return max(460, screenHeight * 0.6) + topSafeInset
    }

    var body: some View {
        GeometryReader { geometry in
            // Overscroll only: pulling down moves the hero's top below
            // y=0 (minY > 0); scrolling up makes minY negative and must
            // not stretch anything. Grow the photo layers by the pull
            // amount so no page color shows above them. The stack is
            // then framed to the hero's own size with bottom alignment,
            // which anchors the layers' bottom (their top extends above
            // the hero) and — crucially — keeps the name/actions at the
            // hero's bottom edge. Without that frame the stack grows
            // with the pull and pushes the name down a second time on
            // top of the content's own overscroll movement.
            let pull = min(max(0, geometry.frame(in: .global).minY),
                           geometry.size.height)
            let heroURL = artist.picUrl?.resizedImageURL(1536)
            ZStack(alignment: .bottom) {
                // Equatable: scrolling up re-runs this GeometryReader
                // every frame with pull clamped to 0; without equality
                // the blurred photo layers would re-render each frame
                // even though nothing changed.
                ArtistHeroPhoto(picUrl: artist.picUrl,
                                layout: heroLayoutURL == heroURL ? heroLayout : nil,
                                width: geometry.size.width,
                                height: geometry.size.height + pull,
                                baseHeight: geometry.size.height,
                                pageColor: pageColor,
                                reduceTransparency: reduceTransparency)
                    .equatable()
                // Top scrim so the status bar and back button read on a
                // bright photo. It sits at the stack's top (above the
                // hero by `pull`), so extend it by `pull` to still cover
                // the top 120pt of the hero itself.
                VStack(spacing: 0) {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.38), location: 0),
                        .init(color: .black.opacity(0.16), location: 0.55),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                    .frame(height: 120 + pull)
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                VStack(spacing: 20) {
                    Text(artist.name)
                        .font(.system(size: min(artistNameSize, 52), weight: .bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                        .appMainTitle()
                        .accessibilityAddTraits(.isHeader)
                    actions()
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, Theme.Spacing.phonePage)
                .padding(.bottom, 28)
            }
            .frame(width: geometry.size.width,
                   height: geometry.size.height,
                   alignment: .bottom)
        }
        .frame(height: heroHeight)
        .frame(maxWidth: .infinity)
        .task(id: artist.picUrl ?? "") {
            guard let url = artist.picUrl?.resizedImageURL(1536) else {
                heroLayoutURL = nil
                heroLayout = nil
                return
            }
            if heroLayoutURL != url {
                heroLayoutURL = url
                // Seed the aspect from the decoded cache so the photo
                // takes its screen-width size immediately; the face
                // check then only shrinks a close-up if needed.
                if let cached = ImageCache.shared.cachedImage(for: url),
                   cached.size.width > 0 {
                    heroLayout = ArtistHeroPhotoLayout(
                        aspectRatio: Double(cached.size.height / cached.size.width),
                        singleFaceHeightFraction: nil)
                } else {
                    heroLayout = nil
                }
            }
            guard let layout = await ArtistHeroFaceProvider.shared.layout(for: url),
                  !Task.isCancelled, heroLayoutURL == url else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                heroLayout = layout
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artistImmersiveHero")
    }
}

/// What the hero needs to size the original photo: its aspect ratio
/// (height / width) and, when exactly one face was detected, that
/// face's height as a fraction of the photo's height.
struct ArtistHeroPhotoLayout: Equatable, Sendable {
    let aspectRatio: Double
    let singleFaceHeightFraction: Double?
}

/// The hero's photo layers, split out as an `Equatable` view so scroll
/// frames that change nothing (pull clamped to 0 while scrolling up)
/// skip re-rendering the blurred copies.
///
/// `height` includes any overscroll pull; `baseHeight` is the hero's
/// resting height. The foreground photo is sized from the layout:
/// screen width wide, aspect-preserved, top-aligned — unless a single
/// detected face would stand taller than 35% of the hero, in which
/// case the whole photo shrinks until the face is 35%, centered with
/// feathered side edges over the blurred fill. Without a layout yet
/// (photo still loading) it falls back to aspect-fit inside the hero.
private struct ArtistHeroPhoto: View, Equatable {
    let picUrl: String?
    let layout: ArtistHeroPhotoLayout?
    let width: CGFloat
    let height: CGFloat
    let baseHeight: CGFloat
    let pageColor: Color
    let reduceTransparency: Bool

    static func == (lhs: ArtistHeroPhoto, rhs: ArtistHeroPhoto) -> Bool {
        lhs.picUrl == rhs.picUrl
            && lhs.layout == rhs.layout
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.baseHeight == rhs.baseHeight
            && lhs.pageColor == rhs.pageColor
            && lhs.reduceTransparency == rhs.reduceTransparency
    }

    /// Displayed foreground size. Screen-width by default; shrunk only
    /// for a single-person close-up (face taller than 35% of the hero).
    private var photoSize: CGSize {
        guard let layout, layout.aspectRatio > 0 else {
            return CGSize(width: width, height: baseHeight)
        }
        let fullHeight = width * CGFloat(layout.aspectRatio)
        var scale: CGFloat = 1
        if let fraction = layout.singleFaceHeightFraction, fraction > 0 {
            let faceHeight = fullHeight * CGFloat(fraction)
            let limit = baseHeight * 0.35
            if faceHeight > limit {
                scale = limit / faceHeight
            }
        }
        return CGSize(width: width * scale, height: fullHeight * scale)
    }

    private var isShrunk: Bool { photoSize.width < width - 0.5 }

    var body: some View {
        let url = picUrl?.resizedImageURL(1536)
        ZStack(alignment: .top) {
            if reduceTransparency {
                pageColor
                    .frame(width: width, height: height)
            } else {
                // Enlarged Gaussian-blurred copy of the same photo
                // behind the foreground: fills the sides when a
                // close-up is shrunk and the gaps when the fitted
                // photo is shorter than the hero. Scaled up a little
                // so the blur's transparent edge stays off-screen, and
                // faded out toward the bottom so its own lower edge
                // never reads as a line against the page color.
                CachedAsyncImage(url: url, animated: false) {
                    LinearGradient(colors: [Theme.accentDeep, Theme.accent],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .frame(width: width, height: height, alignment: .top)
                .clipped()
                .blur(radius: 36)
                .saturation(1.25)
                .scaleEffect(1.15)
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.45),
                        .init(color: .black.opacity(0.4), location: 0.75),
                        .init(color: .clear, location: 0.92),
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            // Foreground: the original photo at its computed size,
            // top-aligned (centered horizontally when shrunk). Its
            // lower third alpha-fades into the layers behind, so the
            // photo's own bottom edge — wherever the aspect ratio puts
            // it — never shows as a horizontal line.
            foregroundPhoto(url)
                .mask { verticalFadeMask }
                .mask { sideFeatherMask }
            if !reduceTransparency {
                // Progressive blur over the photo's lower third: a
                // blurred copy at the same geometry, masked in from
                // ~60% of the photo down and back out at its bottom
                // edge so no blurred block edge shows.
                CachedAsyncImage(url: url, animated: false, contentMode: .fit,
                                 alignment: .top) { Color.clear }
                    .frame(width: photoSize.width, height: photoSize.height,
                           alignment: .top)
                    .blur(radius: 28)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0.58),
                            .init(color: .black.opacity(0.6), location: 0.74),
                            .init(color: .black, location: 0.88),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .mask { sideFeatherMask }
            }
            // Color fade into the page color over the hero's lower
            // third. Fully opaque page color well before the bottom
            // edge, so the last stretch of hero and the list below
            // are one solid field with no seam.
            LinearGradient(stops: reduceTransparency ? [
                .init(color: pageColor.opacity(0), location: 0.45),
                .init(color: pageColor.opacity(0.45), location: 0.68),
                .init(color: pageColor.opacity(0.8), location: 0.85),
                .init(color: pageColor, location: 0.95),
                .init(color: pageColor, location: 1),
            ] : [
                .init(color: pageColor.opacity(0), location: 0.62),
                .init(color: pageColor.opacity(0.45), location: 0.78),
                .init(color: pageColor.opacity(0.85), location: 0.9),
                .init(color: pageColor, location: 0.97),
                .init(color: pageColor, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .clipped()
        .accessibilityHidden(true)
    }

    private func foregroundPhoto(_ url: URL?) -> some View {
        CachedAsyncImage(url: url, animated: false, contentMode: .fit,
                         alignment: .top) { Color.clear }
            .frame(width: photoSize.width, height: photoSize.height,
                   alignment: .top)
    }

    /// Alpha fade over the photo's lower third. Reduce Transparency
    /// keeps the photo solid and lets the color gradient do the melt.
    @ViewBuilder
    private var verticalFadeMask: some View {
        if reduceTransparency {
            Color.black
        } else {
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.64),
                .init(color: .black.opacity(0.45), location: 0.84),
                .init(color: .clear, location: 0.98),
            ], startPoint: .top, endPoint: .bottom)
        }
    }

    /// Feathered left/right edges for a shrunk close-up, so the photo
    /// dissolves sideways into the blurred fill instead of ending in
    /// two vertical lines. Full-width photos need no feather.
    @ViewBuilder
    private var sideFeatherMask: some View {
        if isShrunk && !reduceTransparency {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.14),
                .init(color: .black, location: 0.86),
                .init(color: .clear, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
        } else {
            Color.black
        }
    }
}

/// Aspect ratio + single-face size for artist hero photos, via Vision
/// face-rectangle detection. Runs off the main thread on the already
/// cached hero image; results (including "not a single face") are
/// memory cached by URL so re-entering an artist doesn't re-detect.
/// Only a load failure returns nil, and the hero then keeps its
/// fitted fallback layout.
actor ArtistHeroFaceProvider {
    static let shared = ArtistHeroFaceProvider()

    private final class Box: NSObject {
        let layout: ArtistHeroPhotoLayout
        init(_ layout: ArtistHeroPhotoLayout) { self.layout = layout }
    }
    private let cache: NSCache<NSURL, Box> = {
        let cache = NSCache<NSURL, Box>()
        cache.countLimit = 40
        return cache
    }()
    private var inflight: [URL: Task<ArtistHeroPhotoLayout?, Never>] = [:]

    func layout(for url: URL) async -> ArtistHeroPhotoLayout? {
        if let cached = cache.object(forKey: url as NSURL) { return cached.layout }
        if let existing = inflight[url] { return await existing.value }
        let task = Task<ArtistHeroPhotoLayout?, Never> {
            await Self.computeLayout(for: url)
        }
        inflight[url] = task
        let layout = await task.value
        inflight[url] = nil
        if let layout {
            cache.setObject(Box(layout), forKey: url as NSURL)
        }
        return layout
    }

    @concurrent
    private nonisolated static func computeLayout(for url: URL) async -> ArtistHeroPhotoLayout? {
        guard let image = await ImageCache.shared.image(for: url),
              image.size.width > 0, image.size.height > 0,
              let cgImage = image.cgImageRef else {
            return nil
        }
        let aspectRatio = Double(image.size.height / image.size.width)
        // Exactly one face counts as a single-person close-up; group
        // photos and faceless photos keep the screen-width layout.
        var singleFaceHeightFraction: Double?
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage,
                                            orientation: imageOrientation(of: image),
                                            options: [:])
        if (try? handler.perform([request])) != nil,
           let faces = request.results, faces.count == 1 {
            let fraction = Double(faces[0].boundingBox.height)
            if fraction > 0.02, fraction < 0.98 {
                singleFaceHeightFraction = fraction
            }
        }
        return ArtistHeroPhotoLayout(aspectRatio: aspectRatio,
                                     singleFaceHeightFraction: singleFaceHeightFraction)
    }

    private nonisolated static func imageOrientation(of image: PlatformImage) -> CGImagePropertyOrientation {
        #if os(iOS)
        switch image.imageOrientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
        #else
        return .up
        #endif
    }
}
