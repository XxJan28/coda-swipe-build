import SwiftUI
import Combine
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
    /// Apple Music artist photo when a strict name match exists; the hero
    /// and page background prefer it, everything else keeps the original.
    @State private var appleArtworkURL: String?
    @State private var appleArtworkArtistName: String?
    /// Apple motion header video on disk, bound to its artist name
    /// so a late download can never land on the next artist.
    @State private var motionVideoURL: URL?
    @State private var motionVideoArtistName: String?
    /// Bumped to re-run the motion lookup: pull-to-refresh forces a
    /// fresh ask, and re-entering the page retries a lookup that
    /// failed or was cancelled last time (same-name task id alone
    /// would never re-run).
    @State private var motionAttempt = 0
    @State private var motionForceLookup = false
    @State private var motionAttemptedName: String?
    private var heroPicUrl: String? {
        appleArtworkArtistName == artist?.name ? (appleArtworkURL ?? artist?.picUrl) : artist?.picUrl
    }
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
        .modifier(DetailArtworkBackground(artworkURL: heroPicUrl, immersiveDark: usesPhoneHeader, saturation: usesPhoneHeader ? 1.35 : 1))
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
        .task(id: artist?.name ?? "") {
            guard let artist, AppleArtworkResolver.isEnabled else { return }
            let found = await AppleArtworkResolver.shared.artistArtwork(
                name: artist.name, aliases: artist.alias)
            guard !Task.isCancelled else { return }
            appleArtworkURL = found?.absoluteString
            appleArtworkArtistName = artist.name
        }
        .task(id: "motion:\(artist?.name ?? ""):\(motionAttempt)") {
            guard let artist, usesPhoneHeader,
                  AppleArtworkResolver.isMotionEnabled else {
                if artist != nil {
                    RunLog.info(.playback, "动态歌手头图未启用（phoneHeader=\(usesPhoneHeader)，开关=\(AppleArtworkResolver.isMotionEnabled)）")
                }
                return
            }
            // Always go through the store: a viewed artist's cached
            // file/playlist returns at once (and a playlist-only
            // entry kicks off the file download for next time),
            // while a fresh lookup streams as soon as it matches.
            // Cancellation (artist changed) drops the result, never
            // the download.
            if motionVideoArtistName != artist.name {
                // Switching artists is the only thing that changes
                // the video. Seed a viewed artist's cached file
                // synchronously so it plays at once on re-entry,
                // with no static-photo wait for the lookup task.
                motionVideoURL = ArtistMotionStore.shared.cached(name: artist.name)
                motionVideoArtistName = motionVideoURL == nil ? nil : artist.name
            }
            let force = motionForceLookup
            motionForceLookup = false
            let found = await ArtistMotionStore.shared.video(
                name: artist.name, aliases: artist.alias, force: force)
            guard !Task.isCancelled else { return }
            motionAttemptedName = artist.name
            // Empty/failed re-lookup never deletes a video that
            // already appeared for this artist.
            guard let found else { return }
            motionVideoURL = found
            motionVideoArtistName = artist.name
        }
        .onAppear {
            // Returning to a page whose lookup already ran and
            // found nothing (failure, cancellation, stale verdict):
            // ask again instead of staying static forever.
            if let artist, motionVideoURL == nil,
               motionAttemptedName == artist.name {
                motionAttempt += 1
            }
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
        if force, artist != nil {
            // Pull-to-refresh also re-asks Apple for the motion
            // header, bypassing any "no video" verdict on file.
            motionForceLookup = true
            motionAttempt += 1
        }
        let binding = MusicProviderContext.shared.authenticationKey
        if authentication != binding {
            authentication = binding; isFollowed = false; similar = []
            artist = nil; hotSongs = []
            albumPages.replace([], hasMore: false)
        }
        let key = "\(artistID):\(binding ?? "guest"):\(account.libraryRevision)"
        guard let ticket = refreshGate.begin(key: key, lifetime: 300, force: force) else { return }
        var success = false
        // Already showing this artist (panel tick / foreground): keep
        // the page as it is, only re-verify the live follow state.
        if let artist, !force {
            isLoadingFollow = true
            await refreshFollowState(artistName: artist.name, followedHint: artist.followed,
                                     ticket: ticket, binding: binding, force: false)
            success = refreshGate.accepts(ticket) && binding == MusicProviderContext.shared.authenticationKey
            if refreshGate.isCurrent(ticket) { isLoading = false; isLoadingFollow = false }
            refreshGate.finish(ticket, success: success)
            return
        }
        // Local snapshot first: a viewed artist opens instantly from
        // disk (page data; hero image and motion video already have
        // their own disk caches). It is refreshed in the background
        // only once it is a month old, and that refresh is saved for
        // the next visit instead of swapping content under the user.
        // Pull-to-refresh (force) always fetches and applies at once.
        let cacheKey = "\(provider.rawValue)-\(artistID)"
        let snapshot = artist == nil ? await ArtistPageCache.load(key: cacheKey) : nil
        guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
        var showingSnapshot = false
        if let snapshot {
            artist = snapshot.artistSummary
            hotSongs = snapshot.hotSongs
            albumPages.replace(snapshot.albumSummaries, hasMore: snapshot.albumsHasMore)
            similar = snapshot.similarSummaries
            // Follow state is live, never from the snapshot: seed from
            // the account's current liked list, then verify below.
            isFollowed = account.likedArtists.contains { $0.id == artistID }
            showingSnapshot = true
            RunLog.info(.playback, "歌手页缓存命中（\(snapshot.artist.name)，\(Int(Date().timeIntervalSince(snapshot.savedAt) / 86_400)) 天前）")
        } else {
            albumPages.invalidate()
        }
        isLoading = artist == nil
        isLoadingFollow = true
        defer {
            if refreshGate.isCurrent(ticket) { isLoading = false; isLoadingFollow = false }
            refreshGate.finish(ticket, success: success)
        }
        errorMessage = nil
        let snapshotFresh = snapshot.map { Date().timeIntervalSince($0.savedAt) < ArtistPageCache.lifetime } ?? false
        if showingSnapshot && snapshotFresh && !force {
            // Fresh enough: no page fetch at all, only the live
            // follow check so the button never shows stale state.
            await refreshFollowState(artistName: snapshot?.artist.name ?? "", followedHint: false,
                                     ticket: ticket, binding: binding, force: false)
            success = refreshGate.accepts(ticket) && binding == MusicProviderContext.shared.authenticationKey
            return
        }
        // Stale snapshot: fetch in the background and save for next
        // time; the page on screen stays as it is.
        let applyFresh = !showingSnapshot || force
        do {
            let response = try await MusicLibrary.artist(id: artistID)
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            if applyFresh {
                artist = response.artist
                hotSongs = response.hotSongs
                isFollowed = response.artist.followed || account.likedArtists.contains { $0.id == artistID }
                isLoading = false
            }

            await refreshFollowState(artistName: response.artist.name, followedHint: response.artist.followed,
                                     ticket: ticket, binding: binding, force: force)
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            isLoadingFollow = false

            var fetchedAlbums: [AlbumSummary]?
            var fetchedAlbumsHasMore = false
            do {
                let result = try await MusicLibrary.artistAlbums(id: artistID, limit: 60)
                guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                fetchedAlbums = result.hotAlbums
                fetchedAlbumsHasMore = result.more ?? (result.hotAlbums.count == 60)
                if applyFresh { albumPages.replace(result.hotAlbums, hasMore: fetchedAlbumsHasMore) }
            }
            catch { if applyFresh { errorMessage = error.localizedDescription } }
            var fetchedSimilar: [ArtistSummary]?
            if account.isLoggedIn(on: provider) && provider.supports(.similarArtists) {
                if let result = try? await MusicLibrary.similarArtists(id: artistID) {
                    guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
                    var seen = Set<Int>()
                    fetchedSimilar = result.filter { seen.insert($0.id).inserted }
                    if applyFresh, let fetchedSimilar { similar = fetchedSimilar }
                }
            } else if applyFresh { similar = [] }
            // Only a complete page (artist + albums) replaces the
            // snapshot; a partial failure keeps the old one intact.
            if let fetchedAlbums {
                let fresh = ArtistPageSnapshot(
                    savedAt: Date(),
                    artist: .init(response.artist),
                    hotSongs: response.hotSongs,
                    albums: fetchedAlbums.map(ArtistPageSnapshot.Album.init),
                    albumsHasMore: fetchedAlbumsHasMore,
                    similar: (fetchedSimilar ?? snapshot?.similarSummaries ?? []).map(ArtistPageSnapshot.Artist.init))
                await ArtistPageCache.save(fresh, key: cacheKey)
                if !applyFresh {
                    RunLog.info(.playback, "歌手页缓存已后台更新（\(response.artist.name)，下次打开生效）")
                }
            }
            success = refreshGate.accepts(ticket) && binding == MusicProviderContext.shared.authenticationKey
        } catch {
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            isLoading = false
            // A snapshot is already on screen; a failed background
            // refresh stays silent instead of covering it with an error.
            if !showingSnapshot { errorMessage = error.localizedDescription }
        }
    }

    /// Follow state always comes from the live account, never from
    /// the page snapshot.
    private func refreshFollowState(artistName: String, followedHint: Bool,
                                    ticket: PanelRefreshGate.Ticket, binding: String?,
                                    force: Bool) async {
        if let following = provider.platform as? any PlatformArtistFollowState, account.isLoggedIn(on: provider) {
            let followed = try? await MusicProviderContext.scope(provider) { try await following.isArtistFollowed(id: artistID) }
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            if let followed { isFollowed = followed }
        } else if provider == account.provider, account.isLoggedIn {
            await account.refreshSublists(force: force)
            guard refreshGate.accepts(ticket), binding == MusicProviderContext.shared.authenticationKey else { return }
            isFollowed = account.likedArtists.contains {
                $0.id == artistID || (provider.descriptor.followsArtistsByName && $0.name == artistName)
            } || followedHint
        }
        isLoadingFollow = false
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
    /// (no cutout) fills the screen width, the hero height follows its
    /// aspect ratio, and it dissolves into the page color with the
    /// name and action row centered over that fade.
    private func immersiveHeader(_ artist: ArtistSummary) -> some View {
        ArtistImmersiveHero(artist: artist, picUrlOverride: heroPicUrl,
                            motionVideoURL: motionVideoArtistName == artist.name
                                ? motionVideoURL : nil) {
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
/// Apple Music's artist page. The original photo (never cut out) fills
/// the screen width; the hero height follows the photo's aspect ratio
/// (capped, so the name + actions always sit over the photo's bottom
/// fade with no blank stretch and the list follows right below).
/// Wide photos show their full width — nobody at the edges is cropped —
/// and the hero simply gets shorter. Tall photos fill the width and
/// crop vertically, anchored so a detected face keeps its headroom.
/// A single-person close-up stays full-width and immersive like Apple
/// Music (big face and all); only a face cropped to a partial sliver
/// at the photo's edges shrinks very slightly. The photo's lower edge
/// dissolves into the solid page
/// color (extracted from the photo's bottom edge by
/// `DetailArtworkBackground`, darkened for white text) with no seam.
///
/// Pull-to-stretch is transform-only: the photo layers are built once
/// at the hero's resting size (`ArtistHeroPhoto` is `Equatable` and
/// never receives the pull amount), and overscroll only scales/offsets
/// that finished layer while the name/actions parallax behind it. No
/// layout, blur, face detection or color work happens per scroll frame.
private struct ArtistImmersiveHero<Actions: View>: View {
    let artist: ArtistSummary
    var picUrlOverride: String? = nil
    var motionVideoURL: URL? = nil
    private var picUrl: String? { picUrlOverride ?? artist.picUrl }
    @ViewBuilder var actions: () -> Actions

    @Environment(\.detailViewportHeight) private var viewportHeight
    @Environment(\.detailPageBackgroundColor) private var pageColor
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var artistNameSize: CGFloat = 40
    /// Photo aspect + single-face size for this artist's photo, bound to
    /// its URL so a late result for a previous artist can never resize
    /// this one. Nil (still loading or load failed) keeps a square
    /// placeholder geometry until the layout lands.
    @State private var heroLayoutURL: URL?
    @State private var heroLayout: ArtistHeroPhotoLayout?
    /// Measured once per width change (rotation / resize), never per
    /// scroll frame: the hero height is derived from the photo aspect
    /// at this width, so it must be known before layout.
    @State private var measuredWidth: CGFloat = 0
    /// While the user is pulling, the displayed photo, its layout and
    /// the page color are frozen: an Apple-artwork swap, a late face
    /// result or a late color extraction landing mid-pull used to
    /// resize/recolor the hero under the finger — the visible jump
    /// at maximum pull. Pending values apply on release.
    @State private var isPulling = false
    @State private var frozenPicUrl: String?
    @State private var frozenPageColor: Color?
    @State private var frozenMotionVideoURL: URL?
    @State private var lowPowerMode = false
    @State private var constrainedNetwork = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var pendingLayoutURL: URL?
    @State private var pendingLayout: ArtistHeroPhotoLayout?

    private var effectivePicUrl: String? {
        isPulling ? (frozenPicUrl ?? picUrl) : picUrl
    }
    private var effectivePageColor: Color {
        isPulling ? (frozenPageColor ?? pageColor) : pageColor
    }
    /// Frozen mid-pull like the photo: a video landing under the
    /// finger would swap the hero at maximum pull. Reduce Motion
    /// and Low Power Mode keep the still photo instead.
    private var effectiveMotionVideoURL: URL? {
        // Reduce Motion / Low Power keep the still photo; both are
        // system states, logged in the lookup path when they bite.
        guard !reduceMotion, !lowPowerMode, !constrainedNetwork else { return nil }
        return isPulling ? frozenMotionVideoURL : motionVideoURL
    }
    private var currentLayout: ArtistHeroPhotoLayout? {
        heroLayoutURL == effectivePicUrl?.resizedImageURL(2048) ? heroLayout : nil
    }

    var body: some View {
        let metrics = ArtistHeroMetrics.make(
            width: measuredWidth > 0 ? measuredWidth : 390,
            viewportHeight: viewportHeight,
            layout: currentLayout)
        GeometryReader { geometry in
            // Overscroll only: pulling down moves the hero's top below
            // y=0 (minY > 0); scrolling up makes minY negative and must
            // not stretch anything (that was the old up-scroll bounce).
            // Damped pull: tanh gives a smooth asymptote instead of
            // the old hard cap, where the stretch stopped dead at
            // maximum pull while the scroll kept moving (a visible
            // hitch, then the photo's top edge dropped below the
            // screen top and showed a gap). The photo layer is
            // offset by the RAW pull so its top always covers the
            // screen top; only the scale (and name parallax) use
            // the damped value. The small shortfall lands at the
            // hero's bottom, where the layer is already solid page
            // color over the same-colored page background.
            let pullRaw = max(0, geometry.frame(in: .global).minY)
            // One damped stretch value drives everything (apple-design
            // rubber-banding): derivative 1 at rest so the photo
            // tracks the finger 1:1, tanh asymptote at +15% height
            // (scale cap 1.15), continuous at maximum pull — no hard
            // stop, no jump, fast or slow. The layer offsets by the
            // RAW pull so its top never leaves the screen top; the
            // name/actions offset by (stretch - pullRaw) so they stay
            // glued to the stretched photo's fade instead of drifting
            // away from it as damping bites.
            let stretch = ArtistHeroMetrics.pullStretch(
                pull: pullRaw, heroHeight: metrics.heroHeight)
            let pullScale = 1 + stretch / metrics.heroHeight
            ZStack(alignment: .bottomLeading) {
                // Equatable with pull-free inputs: scroll frames skip
                // re-rendering the photo layers entirely; the stretch
                // below is a pure render transform on the finished
                // layer, anchored at the top and offset up by the pull
                // so the photo keeps covering the screen top while its
                // bottom edge stays exactly at the hero's bottom.
                ArtistHeroPhoto(picUrl: effectivePicUrl,
                                motionVideoURL: effectiveMotionVideoURL,
                                videoPlaying: scenePhase == .active
                                    && geometry.frame(in: .global).maxY > 0,
                                metrics: metrics,
                                pageColor: effectivePageColor,
                                reduceTransparency: reduceTransparency)
                    .equatable()
                    .scaleEffect(pullScale, anchor: .top)
                    .offset(y: -pullRaw)

                VStack(spacing: 18) {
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
                .padding(.bottom, 20)
                // Rendered exactly once (no ghost copy); the offset
                // only cancels the rubber-band shortfall so the
                // name/actions ride the photo's bottom fade.
                .offset(y: stretch - pullRaw)
            }
            .frame(width: geometry.size.width,
                   height: metrics.heroHeight,
                   alignment: .bottomLeading)
            .onChange(of: pullRaw > 0.5) { pulling in
                if pulling {
                    frozenPicUrl = picUrl
                    frozenPageColor = pageColor
                    frozenMotionVideoURL = motionVideoURL
                    isPulling = true
                } else {
                    isPulling = false
                    frozenPicUrl = nil
                    frozenPageColor = nil
                    frozenMotionVideoURL = nil
                    if let pendingLayoutURL, pendingLayoutURL == picUrl?.resizedImageURL(2048) {
                        heroLayoutURL = pendingLayoutURL
                        heroLayout = pendingLayout
                    }
                    pendingLayoutURL = nil
                    pendingLayout = nil
                }
            }
            .onChange(of: geometry.size.width) { newWidth in
                // Width only (rotation/resize); never fires per
                // scroll frame, so metrics stay pull-stable.
                if abs(newWidth - measuredWidth) > 0.5 {
                    measuredWidth = newWidth
                }
            }
        }
        .frame(height: metrics.heroHeight)
        .frame(maxWidth: .infinity)
        .background {
            GeometryReader { geometry in
                Color.clear
                    .onAppear { measuredWidth = geometry.size.width }
                    .onChange(of: geometry.size.width) { measuredWidth = $0 }
            }
        }
        .task(id: picUrl ?? "") {
            guard let url = picUrl?.resizedImageURL(2048) else {
                heroLayoutURL = nil
                heroLayout = nil
                return
            }
            if heroLayoutURL != url {
                let seeded: ArtistHeroPhotoLayout?
                if let cached = ImageCache.shared.cachedImage(for: url),
                   cached.size.width > 0 {
                    seeded = ArtistHeroPhotoLayout(
                        aspectRatio: ArtistHeroPhotoLayout.displayedAspectRatio(of: cached),
                        pixelSize: ArtistHeroPhotoLayout.displayedPixelSize(of: cached))
                } else {
                    seeded = nil
                }
                if isPulling {
                    // Don't resize under the finger; apply on release.
                    pendingLayoutURL = url
                    pendingLayout = seeded
                } else {
                    heroLayoutURL = url
                    heroLayout = seeded
                }
            }
            guard let layout = await ArtistHeroFaceProvider.shared.layout(for: url),
                  !Task.isCancelled else { return }
            // No animation: a crossfade here ghosted the name/buttons
            // when the face result landed mid-pull.
            _ = reduceMotion
            if isPulling {
                pendingLayoutURL = url
                pendingLayout = layout
            } else if heroLayoutURL == url || pendingLayoutURL == url {
                heroLayoutURL = url
                heroLayout = layout
                pendingLayoutURL = nil
                pendingLayout = nil
            }
        }
        .onAppear {
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            if reduceMotion || lowPowerMode {
                RunLog.info(.playback, "动态歌手头图静态显示（减弱动态=\(reduceMotion)，低电量=\(lowPowerMode)）")
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        // Low Data Mode: keep the still photo (the cached video
        // itself is retained, it just does not play).
        .onReceive(DownloadManager.shared.$network.map(\.constrained).removeDuplicates()) {
            constrainedNetwork = $0
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("artistImmersiveHero")
    }
}

/// What the hero needs to size the original photo: its aspect ratio
/// (height / width) and, when exactly one face was detected, that
/// face's size and top edge as fractions of the photo.
struct ArtistHeroFaceRect: Equatable, Sendable {
    /// Fractions of the photo, top-origin.
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    var centerX: Double { x + width / 2 }
    var centerY: Double { y + height / 2 }
    /// Eyes sit roughly a third down the face box.
    var eyeY: Double { y + height * 0.35 }
}

struct ArtistHeroPhotoLayout: Equatable, Sendable {
    /// Height / width.
    let aspectRatio: Double
    var pixelSize: CGSize? = nil
    var faces: [ArtistHeroFaceRect] = []

    var widthOverHeight: Double { aspectRatio > 0 ? 1 / aspectRatio : 1 }

    /// Union of all faces (group photos center on the whole span).
    var faceUnion: ArtistHeroFaceRect? {
        guard let first = faces.first else { return nil }
        var minX = first.x, minY = first.y
        var maxX = first.x + first.width, maxY = first.y + first.height
        for f in faces.dropFirst() {
            minX = min(minX, f.x); minY = min(minY, f.y)
            maxX = max(maxX, f.x + f.width); maxY = max(maxY, f.y + f.height)
        }
        return ArtistHeroFaceRect(x: minX, y: minY,
                                  width: maxX - minX, height: maxY - minY)
    }

    static func displayedPixelSize(of image: PlatformImage) -> CGSize? {
        guard let cg = image.cgImageRef, cg.width > 0, cg.height > 0 else { return nil }
        var w = Double(cg.width), h = Double(cg.height)
        #if os(iOS)
        switch image.imageOrientation {
        case .left, .right, .leftMirrored, .rightMirrored: swap(&w, &h)
        default: break
        }
        #endif
        return CGSize(width: w, height: h)
    }

    /// Displayed height/width from pixels + orientation (UIImage.size
    /// alone mis-measured rotated renditions as landscape).
    static func displayedAspectRatio(of image: PlatformImage) -> Double {
        if let px = displayedPixelSize(of: image), px.width > 0 {
            return min(max(Double(px.height / px.width), 0.25), 4)
        }
        return image.size.width > 0
            ? min(max(Double(image.size.height / image.size.width), 0.25), 4) : 1
    }
}

/// Resting geometry of the hero, derived once from the photo aspect
/// (never from scroll position): how tall the hero is, how much of it
/// the photo area occupies before the fade, the foreground photo's
/// displayed size, and how far a tall photo is cropped from the top.
struct ArtistHeroMetrics: Equatable {
    let width: CGFloat
    let heroHeight: CGFloat
    /// Fixed photo zone: width x 1.2, same for every artist.
    let photoAreaHeight: CGFloat
    let photoWidth: CGFloat
    let photoHeight: CGFloat
    /// Photo's top-left inside the photo area (may be negative when
    /// cropping; positive when shifted down over the blurred backdrop
    /// so heads clear the Dynamic Island / back / share buttons).
    let photoOffsetX: CGFloat
    let photoOffsetY: CGFloat
    /// Photo doesn't cover the whole area (wide-fit or low-res):
    /// feather the exposed edges into the same-photo blur.
    let featherSides: Bool
    let featherEdges: Bool
    var isShrunk: Bool { featherSides || featherEdges }

    static func make(width: CGFloat, viewportHeight: CGFloat = 0,
                     layout: ArtistHeroPhotoLayout?) -> ArtistHeroMetrics {
        // Fixed photo zone, width x 1.2 — capped against the
        // viewport so name/buttons/list land where Apple Music puts
        // them (~62% of screen height) on tall phones.
        let area = viewportHeight > 0
            ? min(width * 1.2, max(width * 1.05, viewportHeight * 0.54))
            : width * 1.2
        let actionZone: CGFloat = 96
        let r = CGFloat(layout?.widthOverHeight ?? 1)  // width / height
        let union = layout?.faceUnion
        let faceCount = layout?.faces.count ?? 0

        var photoWidth: CGFloat
        var photoHeight: CGFloat
        if r > 1.2 {
            // Wide: fill height, crop sides around the faces — unless
            // that would crop a person (group span wider than the
            // crop window), then fit width, top-aligned, gradient
            // fills below.
            let fillWidth = area * r
            if let union, faceCount > 1,
               CGFloat(union.width) * fillWidth > width * 0.98 {
                photoWidth = width
                photoHeight = width / r
            } else {
                photoWidth = fillWidth
                photoHeight = area
            }
        } else {
            // Square-ish (0.8-1.2) and tall (<0.8): fill the area.
            // Tall fills width and crops vertically, head preserved
            // by the eye anchor below. Close-ups stay big-face.
            photoWidth = max(width, area * r)
            photoHeight = photoWidth / r
        }

        // Low resolution: prefer a soft full-bleed photo over a
        // sharp narrow strip with exposed seams (the EXO-KASE right
        // edge). Cap the upscale at 1.5x only down to screen width;
        // never shrink below it. Only a wide group fit (already
        // exactly screen width) is unaffected.
        if let px = layout?.pixelSize, px.width > 0,
           photoWidth / px.width > 1.5 {
            let capped = max(px.width * 1.5, min(width, photoWidth))
            photoHeight *= capped / photoWidth
            photoWidth = capped
        }

        // Coverage invariant: the foreground photo always spans at
        // least the full container width (wide group fit is exactly
        // width, centered). A narrower photo is what left the
        // right-hand blur strip; never let stale aspect data do it.
        if photoWidth < width {
            photoHeight *= width / photoWidth
            photoWidth = width
        }

        // Horizontal: center the face union (or photo center).
        let focusX = union.map { CGFloat($0.centerX) } ?? 0.5
        var offsetX = width / 2 - focusX * photoWidth
        offsetX = photoWidth >= width
            ? min(max(offsetX, width - photoWidth), 0)
            : (width - photoWidth) / 2

        // Vertical: eyes at ~35% of the area (group: union center
        // ~42%); no face: center-biased-up crop.
        var offsetY: CGFloat
        if let union {
            if faceCount > 1 {
                offsetY = area * 0.42 - CGFloat(union.centerY) * photoHeight
            } else {
                offsetY = area * 0.35 - CGFloat(union.eyeY) * photoHeight
            }
            // Head top below the Dynamic Island when reachable by
            // shifting down at most 40pt over the backdrop.
            let headTop = offsetY + CGFloat(union.y) * photoHeight
            if headTop < 48 {
                offsetY += min(48 - headTop, 40)
            }
        } else {
            offsetY = area * 0.35 - photoHeight * 0.38
        }
        // Clamp: never expose blank beyond the 40pt downshift strip
        // (backdrop fills that), never lift the bottom above the area
        // when the photo is tall enough to cover it.
        let minY = min(40, area - photoHeight)
        offsetY = min(max(offsetY, minY), 40)
        if photoHeight < area {
            // Wide-fit / low-res: top-aligned with the downshift,
            // gradient + backdrop fill below.
            offsetY = min(40, max(0, area - photoHeight))
            if let union, faceCount == 1 {
                // Keep a single face's eyes near 35% if it fits.
                let eyeOffset = area * 0.35 - CGFloat(union.eyeY) * photoHeight
                offsetY = min(max(eyeOffset, 0), max(0, area - photoHeight))
            }
        }

        return ArtistHeroMetrics(
            width: width,
            heroHeight: area + actionZone,
            photoAreaHeight: area,
            photoWidth: photoWidth,
            photoHeight: photoHeight,
            photoOffsetX: offsetX,
            photoOffsetY: offsetY,
            featherSides: photoWidth < width - 1,
            featherEdges: photoHeight < area - 1)
    }

    /// Rubber-band stretch for pull-to-stretch: 1:1 with the finger
    /// at rest (derivative 1), tanh asymptote at +15% of hero height
    /// so scale never exceeds 1.15 and the cap is approached
    /// continuously — no hard stop or jump at maximum pull.
    static func pullStretch(pull: CGFloat, heroHeight: CGFloat) -> CGFloat {
        let cap = heroHeight * 0.15
        guard pull > 0, cap > 0 else { return 0 }
        return cap * CGFloat(tanh(Double(pull / cap)))
    }
}

/// The hero's photo layers at resting size, split out as an
/// `Equatable` view with pull-free inputs so scroll frames skip it
/// entirely; pull-to-stretch transforms this finished layer.
///
/// Blur cost is kept off the scroll path: the backdrop and the
/// progressive-blur band use the 160px rendition (already decoded for
/// the page background) with a small radius, never a per-frame
/// Gaussian over the full-size photo.
private struct ArtistHeroPhoto: View, Equatable {
    let picUrl: String?
    var motionVideoURL: URL? = nil
    var videoPlaying: Bool = true
    let metrics: ArtistHeroMetrics
    let pageColor: Color
    let reduceTransparency: Bool

    static func == (lhs: ArtistHeroPhoto, rhs: ArtistHeroPhoto) -> Bool {
        lhs.picUrl == rhs.picUrl
            && lhs.motionVideoURL == rhs.motionVideoURL
            && lhs.videoPlaying == rhs.videoPlaying
            && lhs.metrics == rhs.metrics
            && lhs.pageColor == rhs.pageColor
            && lhs.reduceTransparency == rhs.reduceTransparency
    }

    var body: some View {
        let url = picUrl?.resizedImageURL(2048)
        let smallURL = picUrl?.resizedImageURL(160)
        ZStack(alignment: .topLeading) {
            pageColor
                .frame(width: metrics.width, height: metrics.heroHeight)
            if !reduceTransparency {
                // Blurred backdrop from the small rendition: fills the
                // sides of a shrunk close-up and the area under a wide
                // photo. Darkened and faded out well before the name
                // so a bright photo can't bloom into a white fog band.
                CachedAsyncImage(url: smallURL, animated: false,
                                 contentMode: .fill, alignment: .top,
                                 fillsFrame: true) {
                    LinearGradient(colors: [Theme.accentDeep, Theme.accent],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .frame(width: metrics.width,
                       height: metrics.photoAreaHeight + 48,
                       alignment: .topLeading)
                .clipped()
                .blur(radius: metrics.isShrunk ? 24 : 14)
                .saturation(1.25)
                .scaleEffect(metrics.isShrunk ? 1.3 : 1.12)
                .overlay(Color.black.opacity(metrics.isShrunk ? 0.1 : 0.22))
                .mask {
                    // A shrunk close-up sits ON this backdrop: keep the
                    // same-photo blur present around all its edges so
                    // the feathered photo melts into it instead of
                    // floating on flat page color.
                    LinearGradient(stops: metrics.isShrunk ? [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.72),
                        .init(color: .black.opacity(0.4), location: 0.92),
                        .init(color: .clear, location: 0.99),
                    ] : [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.52),
                        .init(color: .black.opacity(0.35), location: 0.8),
                        .init(color: .clear, location: 0.97),
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            // Foreground: the original photo at its computed size,
            // centered horizontally, cropped from the top by
            // its computed offset. Its lower edge alpha-fades so it
            // never shows as a horizontal line wherever it lands.
            foregroundLayer(url: url, smallURL: smallURL)
            // Color fade into the page color, timed to the photo
            // area's bottom (not the hero's): fully opaque page color
            // shortly below it, so the name zone and the list are one
            // solid field with no seam and no fog.
            LinearGradient(stops: colorFadeStops, startPoint: .top, endPoint: .bottom)
                .frame(width: metrics.width, height: metrics.heroHeight)
            // Top scrim so the status bar and back/share glass read on
            // a bright photo or a face near the top corner.
            LinearGradient(stops: [
                .init(color: .black.opacity(0.42), location: 0),
                .init(color: .black.opacity(0.18), location: 0.55),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
            .frame(width: metrics.width, height: 132)
        }
        .frame(width: metrics.width, height: metrics.heroHeight)
        .clipped()
        .accessibilityHidden(true)
    }

    private var colorFadeStops: [Gradient.Stop] {
        let hero = metrics.heroHeight
        let area = metrics.photoAreaHeight
        func at(_ y: CGFloat) -> CGFloat { min(max(y / hero, 0), 1) }
        if reduceTransparency {
            return [
                .init(color: pageColor.opacity(0), location: at(area - 170)),
                .init(color: pageColor.opacity(0.5), location: at(area - 70)),
                .init(color: pageColor.opacity(0.85), location: at(area + 6)),
                .init(color: pageColor, location: at(area + 52)),
                .init(color: pageColor, location: 1),
            ]
        }
        return [
            .init(color: pageColor.opacity(0), location: at(area - 150)),
            .init(color: pageColor.opacity(0.45), location: at(area - 64)),
            .init(color: pageColor.opacity(0.85), location: at(area - 8)),
            .init(color: pageColor, location: at(area + 40)),
            .init(color: pageColor, location: 1),
        ]
    }

    /// Foreground photo plus its narrow progressive-blur band, both
    /// clipped to the photo area and alpha-faded at its bottom.
    private func foregroundLayer(url: URL?, smallURL: URL?) -> some View {
        // Full-width, fixed-height container owns the size; the
        // photo fills it (scaledToFill via ArtistHeroFillImage,
        // face offset clamped inside the overflow) and overflow
        // is clipped — left/right edges can never fall short.
        Color.clear
            .frame(width: metrics.width, height: metrics.photoAreaHeight)
            .overlay(alignment: .topLeading) { foregroundContent(url: url, smallURL: smallURL) }
            .clipped()
            .mask { verticalFadeMask }
    }

    private func foregroundContent(url: URL?, smallURL: URL?) -> some View {
        ZStack(alignment: .topLeading) {
            ArtistHeroFillImage(url: url, width: metrics.photoWidth,
                                height: metrics.photoHeight)
                .mask { sideFeatherMask }
                .mask { edgeFeatherMask }
                .offset(x: metrics.photoOffsetX, y: metrics.photoOffsetY)
            #if os(iOS)
            // Motion header over the still photo at the same
            // geometry (square video cropped by the same metrics),
            // fading in only once it can actually display; the
            // still underneath means no black flash, ever.
            if let motionVideoURL {
                ArtistHeroVideoLayer(url: motionVideoURL, playing: videoPlaying)
                    .frame(width: metrics.photoWidth, height: metrics.photoHeight)
                    .clipped()
                    .mask { sideFeatherMask }
                    .mask { edgeFeatherMask }
                    .offset(x: metrics.photoOffsetX, y: metrics.photoOffsetY)
            }
            #endif
            if !reduceTransparency {
                // Progressive blur, kept narrow and cheap: the small
                // rendition at the same geometry, masked into only
                // the bottom sliver of the photo area.
                ArtistHeroFillImage(url: smallURL, width: metrics.photoWidth,
                                    height: metrics.photoHeight)
                    .blur(radius: 6)
                    .mask { sideFeatherMask }
                    .mask { edgeFeatherMask }
                    .offset(x: metrics.photoOffsetX, y: metrics.photoOffsetY)
                    .frame(width: metrics.width, height: metrics.photoAreaHeight,
                           alignment: .topLeading)
                    .clipped()
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0.66),
                            .init(color: .black.opacity(0.55), location: 0.86),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                    }
            }
        }
        // topLeading, NOT top: `.top` centers horizontally, which
        // shifted the wider-than-screen photo left by half its
        // overflow on top of photoOffsetX — the right side then
        // ended inside the screen as a vertical seam with a blur
        // strip beside it (EXO-KASE). Offset math assumes the
        // photo's left edge is measured from the container's left,
        // and the container above clips to the full screen width.
    }

    /// Alpha fade over the photo area's bottom edge. Reduce
    /// Transparency keeps the photo solid and lets the color gradient
    /// do the melt.
    @ViewBuilder
    private var verticalFadeMask: some View {
        if reduceTransparency {
            Color.black
        } else {
            // Lower third dissolves: alpha reaches zero well before
            // the clip edge, so no photo bottom — wherever it lands
            // inside the area — can show as a hard horizontal line.
            LinearGradient(stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.62),
                .init(color: .black.opacity(0.5), location: 0.82),
                .init(color: .black.opacity(0.18), location: 0.93),
                .init(color: .clear, location: 0.99),
            ], startPoint: .top, endPoint: .bottom)
        }
    }

    /// Feathered left/right edges for a shrunk close-up, so the photo
    /// dissolves sideways into the blurred backdrop instead of ending
    /// in two vertical lines. Full-width photos need no feather.
    @ViewBuilder
    private var sideFeatherMask: some View {
        if metrics.featherSides && !reduceTransparency {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.22),
                .init(color: .black, location: 0.78),
                .init(color: .clear, location: 1),
            ], startPoint: .leading, endPoint: .trailing)
        } else {
            Color.black
        }
    }

    /// Top/bottom edge feather for a shrunk close-up, intersected
    /// with the side feather so no rectangle edge or corner of the
    /// photo survives against the blurred backdrop.
    @ViewBuilder
    private var edgeFeatherMask: some View {
        if metrics.featherEdges && !reduceTransparency {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.16),
                .init(color: .black, location: 0.84),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        } else {
            Color.black
        }
    }
}


#if os(iOS)
/// Silent looping motion header, invisible until its first frame
/// can display, then a short crossfade over the still photo.
private struct ArtistHeroVideoLayer: View {
    let url: URL
    let playing: Bool
    @State private var readyURL: URL?

    var body: some View {
        LoopingVideo(url: url, playing: playing) {
            if readyURL != url {
                withAnimation(.easeInOut(duration: 0.45)) { readyURL = url }
            }
        }
        .opacity(readyURL == url ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            // Still invisible after a while: say so in the log
            // instead of failing silently behind the still photo.
            try? await Task.sleep(for: .seconds(8))
            if readyURL != url {
                RunLog.warning(.playback, "动态歌手头图 8 秒未就绪（\(url.isFileURL ? "本地文件" : "流式")），保持静态图")
            }
        }
    }
}
#endif

/// Foreground hero photo that fills its frame by construction: the
/// frame is put directly on the `Image` with `scaledToFill`, so a
/// portrait photo always spans the full frame width and crops
/// vertically. (Routing through `CachedAsyncImage`'s ZStack let the
/// image settle at fit size inside the frame — portrait group photos
/// landed as a narrow centered strip with empty sides.)
private struct ArtistHeroFillImage: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    @State private var imageState: CachedImageState

    init(url: URL?, width: CGFloat, height: CGFloat) {
        self.url = url
        self.width = width
        self.height = height
        let seeded = url.flatMap { ImageCache.shared.cachedImage(for: $0) }
        _imageState = State(initialValue: CachedImageState(url: url, image: seeded))
    }

    var body: some View {
        let image = imageState.image(for: url)
            ?? url.flatMap { ImageCache.shared.cachedImage(for: $0) }
        Group {
            if let image {
                Image(platformImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.clear
            }
        }
        .frame(width: width, height: height, alignment: .center)
        .clipped()
        .task(id: url) {
            guard let url else {
                imageState = CachedImageState()
                return
            }
            let memoryHit = ImageCache.shared.cachedImage(for: url)
            if imageState.url != url || memoryHit != nil {
                imageState = CachedImageState(url: url, image: memoryHit)
            }
            guard memoryHit == nil else { return }
            let cached = await ImageCache.shared.image(for: url) { preview in
                guard !Task.isCancelled else { return }
                imageState.finish(preview, for: url)
            }
            guard !Task.isCancelled, let cached else { return }
            imageState.finish(cached, for: url)
        }
    }
}

/// Aspect ratio + single-face size for artist hero photos, via Vision
/// face-rectangle detection. Runs off the main thread on the already
/// cached hero image; results (including "not a single face") are
/// memory cached by URL so re-entering an artist doesn't re-detect.
/// Only a load failure returns nil, and the hero then keeps its
/// placeholder geometry.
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
        var layout = ArtistHeroPhotoLayout(
            aspectRatio: ArtistHeroPhotoLayout.displayedAspectRatio(of: image),
            pixelSize: ArtistHeroPhotoLayout.displayedPixelSize(of: image))
        let request = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage,
                                            orientation: imageOrientation(of: image),
                                            options: [:])
        if (try? handler.perform([request])) != nil,
           let faces = request.results {
            layout.faces = faces.compactMap { face in
                let b = face.boundingBox
                guard b.width > 0.02, b.height > 0.02,
                      b.width < 0.99, b.height < 0.99 else { return nil }
                // Vision boxes are bottom-origin; store top-origin.
                return ArtistHeroFaceRect(x: Double(b.minX),
                                          y: Double(1 - b.maxY),
                                          width: Double(b.width),
                                          height: Double(b.height))
            }
        }
        return layout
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

// MARK: - Artist page snapshot cache

/// One viewed artist page on disk: artist, hot songs, first album
/// page and similar artists. Follow/playback state is deliberately
/// absent — those always come from the live account/player.
/// `ArtistSummary`/`AlbumSummary` are decode-only models, so the
/// snapshot mirrors their fields in its own Codable shapes.
struct ArtistPageSnapshot: Codable {
    struct Artist: Codable {
        var id: Int
        var name: String
        var picUrl: String?
        var albumSize: Int
        var musicSize: Int
        var briefDesc: String?
        var alias: [String]

        init(_ artist: ArtistSummary) {
            id = artist.id; name = artist.name; picUrl = artist.picUrl
            albumSize = artist.albumSize; musicSize = artist.musicSize
            briefDesc = artist.briefDesc; alias = artist.alias
        }

        var summary: ArtistSummary {
            ArtistSummary(id: id, name: name, picUrl: picUrl, albumSize: albumSize,
                          musicSize: musicSize, briefDesc: briefDesc, alias: alias,
                          followed: false)
        }
    }

    struct Album: Codable {
        var id: Int
        var name: String
        var picUrl: String?
        var artistName: String
        var publishTime: Int
        var size: Int
        var subType: String?
        var alias: [String]

        init(_ album: AlbumSummary) {
            id = album.id; name = album.name; picUrl = album.picUrl
            artistName = album.artistName; publishTime = album.publishTime
            size = album.size; subType = album.subType; alias = album.alias
        }

        var summary: AlbumSummary {
            AlbumSummary(id: id, name: name, picUrl: picUrl, artistName: artistName,
                         publishTime: publishTime, size: size, subType: subType, alias: alias)
        }
    }

    var savedAt: Date
    var artist: Artist
    var hotSongs: [Track]
    var albums: [Album]
    var albumsHasMore: Bool
    var similar: [Artist]

    var artistSummary: ArtistSummary { artist.summary }
    var albumSummaries: [AlbumSummary] { albums.map(\.summary) }
    var similarSummaries: [ArtistSummary] { similar.map(\.summary) }
}

/// Disk store for artist page snapshots, one JSON file per artist.
/// A snapshot is served as-is for a month; after that the page still
/// opens from disk and refreshes in the background for next time.
/// Bounded by count and bytes, oldest-accessed evicted first (the
/// hero image and motion video keep their own larger disk caches).
enum ArtistPageCache {
    /// One month, per the user's chosen refresh cadence.
    static let lifetime: TimeInterval = 30 * 86_400
    static let maximumCount = 60
    static let maximumBytes: Int64 = 24 * 1_024 * 1_024

    private static var directory: URL { CodaDirectories.caches("ArtistPages") }

    private static func fileURL(key: String) -> URL {
        let safe = key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" }
        return directory.appendingPathComponent(String(safe) + ".json")
    }

    static func load(key: String) async -> ArtistPageSnapshot? {
        let url = fileURL(key: key)
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? JSONDecoder().decode(ArtistPageSnapshot.self, from: data)
            else { return nil }
            // Touch for LRU: last access, not save time, decides eviction.
            try? FileManager.default.setAttributes(
                [.modificationDate: Date()], ofItemAtPath: url.path)
            return snapshot
        }.value
    }

    static func save(_ snapshot: ArtistPageSnapshot, key: String) async {
        let url = fileURL(key: key)
        await Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
            trim()
        }.value
    }

    /// Evict least-recently-accessed snapshots until both caps hold.
    private static func trim() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        else { return }
        var entries: [(url: URL, size: Int64, accessed: Date)] = files.compactMap { url in
            guard url.pathExtension == "json",
                  let values = try? url.resourceValues(
                    forKeys: [.fileSizeKey, .contentModificationDateKey])
            else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        entries.sort { $0.accessed < $1.accessed }
        var bytes = entries.reduce(Int64(0)) { $0 + $1.size }
        while entries.count > maximumCount || bytes > maximumBytes, let oldest = entries.first {
            try? manager.removeItem(at: oldest.url)
            bytes -= oldest.size
            entries.removeFirst()
        }
    }
}
