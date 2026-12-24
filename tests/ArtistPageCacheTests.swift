import Foundation
import Testing
@testable import CodaCore

struct ArtistPageCacheTests {
    /// Snapshot round-trips page data and never carries follow state:
    /// a followed artist comes back with followed == false, so the
    /// live account check is the only source for the follow button.
    @Test func snapshotRoundTripDropsFollowState() throws {
        let artist = ArtistSummary(id: 6452, name: "周杰伦", picUrl: "https://example.com/a.jpg",
                                   albumSize: 15, musicSize: 300, briefDesc: "简介",
                                   alias: ["Jay"], followed: true)
        let album = AlbumSummary(id: 1, name: "叶惠美", picUrl: nil, artistName: "周杰伦",
                                 publishTime: 1_058_000_000_000, size: 11, subType: "录音室版")
        let track = try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":9,"name":"晴天","ar":[{"id":6452,"name":"周杰伦"}],"al":{"id":1,"name":"叶惠美"},"dt":269000}"#.utf8))
        let snapshot = ArtistPageSnapshot(
            savedAt: Date(timeIntervalSince1970: 1_700_000_000),
            artist: .init(artist), hotSongs: [track],
            albums: [.init(album)], albumsHasMore: true,
            similar: [.init(ArtistSummary(id: 2, name: "林俊杰", picUrl: nil))])

        let decoded = try JSONDecoder().decode(
            ArtistPageSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded.artistSummary.name == "周杰伦")
        #expect(decoded.artistSummary.followed == false)
        #expect(decoded.hotSongs.first?.name == "晴天")
        #expect(decoded.albumSummaries.first?.name == "叶惠美")
        #expect(decoded.albumsHasMore == true)
        #expect(decoded.similarSummaries.first?.name == "林俊杰")
    }

    /// Refresh cadence is one month, caps are bounded.
    @Test func lifetimeAndCaps() {
        #expect(ArtistPageCache.lifetime == 30 * 86_400)
        #expect(ArtistPageCache.maximumCount == 60)
        #expect(ArtistPageCache.maximumBytes == 24 * 1_024 * 1_024)
    }
}
