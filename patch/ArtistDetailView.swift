import SwiftUI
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
    @State private var latestReleasePlayTask: Task<Void, Never>?
    @State private var latestReleasePlayToken: UUID?
    @State private var isLoadingLatestRelease = false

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
                SongCollectionSplitPage {
                    profileHeader(artist)
                } content: {
                    if usesPhoneHeader, let latestAlbum {
                        latestReleaseCard(latestAlbum)
                    }
                    if !hotSongs.isEmpty {
                        SectionHeader(title: "热门单曲", action: {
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
        .modifier(DetailArtworkBackground(artworkURL: artist?.picUrl, saturation: usesPhoneHeader ? 1.65 : 1))
        .loadingCrossfade(artist == nil && isLoading)
        .musicLibraryNavigationTitle(artist?.name ?? String(localized: "歌手"), enabled: true)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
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
                    similar = result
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

    private var latestAlbum: AlbumSummary? {
        // No valid publish time means we cannot tell which release is the
        // latest, so show no card rather than guessing the first item.
        albumPages.items.filter { $0.publishTime > 0 }
            .max { $0.publishTime < $1.publishTime }
    }

    /// Apple Music-style immersive phone header: full-bleed artist photo with
    /// the name overlaid at the bottom and a glass action row beneath it.
    private func immersiveHeader(_ artist: ArtistSummary) -> some View {
        VStack(spacing: Theme.Spacing.component) {
            ArtistImmersiveHero(artist: artist, catalogText: catalogText(artist))
            immersiveActions(artist)
                .padding(.horizontal, layout.contentInset)
                .aboveHorizontalScroller()
        }
        .padding(.bottom, -Theme.Spacing.small)
    }

    private func immersiveActions(_ artist: ArtistSummary) -> some View {
        ZStack {
            HStack(spacing: Theme.Spacing.control) {
                Button { showsArtistInfo = true } label: {
                    Image(systemName: Self.infoSymbolName)
                        .font(.title3.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .compatGlass(interactive: true, in: Circle())
                        .contentShape(Circle())
                }
                .accessibilityLabel("歌手信息")
                .accessibilityIdentifier("artistInfo")
                Spacer()
                Button(action: toggleFollow) {
                    CollectionStarIcon(isSelected: isFollowed)
                        .font(.title3.weight(.semibold))
                        .frame(width: 48, height: 48)
                        .compatGlass(interactive: true, in: Circle())
                        .contentShape(Circle())
                }
                .disabled(!(provider.supports(.collectionArtists) && account.isLoggedIn(on: provider) && !isLoadingFollow) || isUpdatingFollow)
                .accessibilityLabel(isFollowed ? String(localized: "取消关注歌手") : String(localized: "关注歌手"))
                .accessibilityIdentifier("artistFollow")
                Menu {
                    PlatformPageMenu(page: page(artist), replace: replaceDestination)
                    DownloadCollectionButton(tracks: hotSongs, owner: "artist:\(artistID)",
                                             name: "\(artist.name) · 热门单曲", menuPresentation: true)
                } label: { PlaylistMoreLabel() }
                .preparesPlatforms(of: page(artist))
                .accessibilityLabel("更多操作")
                .accessibilityIdentifier("artistMoreActions")
            }
            Button {
                player.play(tracks: hotSongs, source: .artist(artistID),
                            context: .artist(id: artistID, name: artist.name))
            } label: {
                Image(systemName: "play.fill")
                    .font(.title2.weight(.bold))
                    .frame(width: 64, height: 64)
                    .compatGlass(interactive: true, in: Circle())
                    .contentShape(Circle())
            }
            .disabled(hotSongs.isEmpty)
            .accessibilityLabel("播放热门单曲")
            .accessibilityIdentifier("artistPlayAll")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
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

    private func latestReleaseCard(_ album: AlbumSummary) -> some View {
        HStack(spacing: Theme.Spacing.control) {
            NavigationLink(value: Destination.album(album.id)) {
                HStack(spacing: Theme.Spacing.control) {
                    CachedAsyncImage(url: album.picUrl?.resizedImageURL(384), animated: false)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                        Text("最新发行")
                            .font(Theme.Typography.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(album.name)
                            .font(Theme.Typography.cardTitle)
                            .lineLimit(1)
                        if !album.publishYear.isEmpty {
                            Text(album.publishYear)
                                .font(Theme.Typography.secondary)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                playLatestRelease(album)
            } label: {
                Group {
                    if isLoadingLatestRelease {
                        ProgressView()
                    } else {
                        Image(systemName: "play.fill")
                            .font(.body.weight(.bold))
                    }
                }
                .frame(width: 44, height: 44)
                .compatGlass(interactive: true, in: Circle())
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(isLoadingLatestRelease)
            .accessibilityLabel("播放最新发行《\(album.name)》")
        }
        .padding(Theme.Spacing.control)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
        .padding(.horizontal, layout.contentInset)
        .aboveHorizontalScroller()
        .onChange(of: album.id) { _ in cancelLatestReleasePlay() }
        .onDisappear { cancelLatestReleasePlay() }
    }

    private func playLatestRelease(_ album: AlbumSummary) {
        guard !isLoadingLatestRelease else { return }
        isLoadingLatestRelease = true
        let token = UUID()
        latestReleasePlayToken = token
        latestReleasePlayTask = Task { @MainActor in
            defer {
                // Only the current attempt may clear the shared state; a
                // cancelled/superseded task must not re-enable the button
                // while its replacement is still loading.
                if latestReleasePlayToken == token {
                    latestReleasePlayToken = nil
                    latestReleasePlayTask = nil
                    isLoadingLatestRelease = false
                }
            }
            do {
                let detail = try await MusicLibrary.album(id: album.id)
                guard !Task.isCancelled else { return }
                guard !detail.songs.isEmpty else {
                    ToastCenter.shared.show(String(localized: "《\(album.name)》暂无可播放歌曲"))
                    return
                }
                player.play(tracks: detail.songs, source: .album(album.id),
                            context: .album(id: album.id, name: album.name))
            } catch {
                guard !Task.isCancelled else { return }
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func cancelLatestReleasePlay() {
        latestReleasePlayTask?.cancel()
        latestReleasePlayTask = nil
        latestReleasePlayToken = nil
        isLoadingLatestRelease = false
    }

    /// Phone hot songs as a vertical ranked list (top 5); the section header
    /// still opens the full list.
    private func hotSongsRankedList(_ artist: ArtistSummary) -> some View {
        VStack(spacing: 1) {
            ForEach(Array(hotSongs.prefix(5).enumerated()), id: \.element.id) { index, track in
                TrackRow(track: track, index: index + 1, style: .likedMusic,
                         highlightsTopRanks: true, showsLikeButton: false,
                         showsAlbumSubtitle: true) {
                    player.play(tracks: hotSongs, source: .artist(artistID), startAt: track,
                                context: .artist(id: artistID, name: artist.name))
                }
                .padding(.horizontal, Theme.Layout.trackRowHorizontalInset)
            }
        }
        .padding(.horizontal, layout.contentInset - Theme.Layout.trackRowHorizontalInset)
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
                    songs += page.tracks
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
                artists = result
                hasMore = false
            case .albums, .singles:
                let result = try await MusicLibrary.artistAlbums(id: artistID, limit: 60, offset: offset)
                try Task.checkCancellation()
                let existing = Set(albums.map(\.id))
                albums += result.hotAlbums.filter {
                    !existing.contains($0.id) && (section == .albums ? !$0.isEPOrSingle : $0.isEPOrSingle)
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
/// Apple Music's artist page: the photo fills the width and runs under the
/// navigation bar, the bottom fades into the page's artwork background, and
/// the artist name sits over a darkened scrim so it stays readable on
/// light photos.
private struct ArtistImmersiveHero: View {
    let artist: ArtistSummary
    let catalogText: String

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .largeTitle) private var artistNameSize: CGFloat = 40

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomLeading) {
                CachedAsyncImage(url: artist.picUrl?.resizedImageURL(1536), animated: false) {
                    LinearGradient(colors: [Theme.accentDeep, Theme.accent],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .saturation(1.08)
                // Fade the photo's bottom edge into the themed page background.
                .mask {
                    LinearGradient(stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.78),
                        .init(color: .clear, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                }
                .accessibilityHidden(true)
                // Scrim: darkens the top under the navigation bar and the
                // bottom behind the name, whatever the photo's brightness.
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.28), location: 0),
                    .init(color: .clear, location: 0.30),
                    .init(color: .clear, location: 0.52),
                    .init(color: .black.opacity(0.55), location: 0.72),
                    .init(color: .black.opacity(0.78), location: 1),
                ], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text(artist.name)
                        .font(.system(size: min(artistNameSize, 56), weight: .bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 2)
                        .accessibilityAddTraits(.isHeader)
                    if !artist.alias.isEmpty {
                        Text(artist.alias.joined(separator: " / "))
                            .font(Theme.Typography.secondary)
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    Text(catalogText)
                        .font(Theme.Typography.secondary.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, Theme.Spacing.phonePage)
                .padding(.bottom, Theme.Spacing.component)
            }
        }
        .frame(height: verticalSizeClass == .compact ? 300 : 460)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artistImmersiveHero")
    }
}
