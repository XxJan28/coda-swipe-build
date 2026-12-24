import Foundation
import Testing
@testable import CodaCore

struct AppleArtworkTests {
    private typealias Result = AppleArtworkResolver.SearchResponse.Result

    private func song(_ title: String, _ artist: String, _ album: String,
                      millis: Int = 0, art: String = "https://is1-ssl.mzstatic.com/image/thumb/x/100x100bb.jpg") -> Result {
        Result(wrapperType: "track", artistId: nil, artistName: artist, trackName: title,
               collectionName: album, trackTimeMillis: millis, artworkUrl100: art)
    }

    @Test func coverNeedsSameAlbumOrSameLength() {
        // Traditional-script hit for a Simplified target, same album: taken.
        let target = RecordingTarget(title: "特别的人", artists: ["方大同"], album: "危险世界", duration: 257)
        let hit = song("特別的人", "方大同", "危險世界", millis: 257_000)
        #expect(AppleArtworkResolver.pickCover(from: [hit], target: target)
            == "https://is1-ssl.mzstatic.com/image/thumb/x/1200x1200bb.jpg")
        // Same title and artist but a different album and length: rejected,
        // the original cover stays.
        let compilation = song("特別的人", "方大同", "精選集", millis: 300_000)
        #expect(AppleArtworkResolver.pickCover(from: [compilation], target: target) == nil)
        // A cover version by someone else: rejected.
        let cover = song("特別的人", "別人", "危險世界", millis: 257_000)
        #expect(AppleArtworkResolver.pickCover(from: [cover], target: target) == nil)
    }

    @Test func artistArtworkParsesHeaderTemplate() {
        let page = """
        <html><script id="serialized-server-data">[{"data":{"sections":[{"items":[
        {"title":"方大同","contentDescriptor":{"kind":"artist","identifiers":{"storeAdamID":"201549024"}},
         "artwork":{"dictionary":{"url":"https://is1-ssl.mzstatic.com/image/thumb/a/{w}x{h}{c}.{f}"}}}
        ]}]}}]</script></html>
        """
        #expect(AppleArtworkResolver.artistArtworkURL(inPage: page, artistID: 201549024)
            == "https://is1-ssl.mzstatic.com/image/thumb/a/1200x1200bb.jpg")
        #expect(AppleArtworkResolver.artistArtworkURL(inPage: page, artistID: 1) == nil)
    }

    @Test func artistArtworkPrefersSquareArtworkOverWide() {
        // wideArtwork is a landscape banner; the square identity
        // photo must win or the hero shows a right-hand blur strip.
        let page = """
        <html><script id="serialized-server-data">[{"data":{"sections":[{"items":[
        {"contentDescriptor":{"kind":"artist","identifiers":{"storeAdamID":"42"}},
         "wideArtwork":{"dictionary":{"width":3000,"height":1500,"url":"https://is1-ssl.mzstatic.com/image/thumb/wide/{w}x{h}{c}.{f}"}},
         "artwork":{"dictionary":{"width":2000,"height":2000,"url":"https://is1-ssl.mzstatic.com/image/thumb/square/{w}x{h}{c}.{f}"}},
         "circleArtwork":{"dictionary":{"width":2000,"height":2000,"url":"https://is1-ssl.mzstatic.com/image/thumb/circle/{w}x{h}{c}.{f}"}}}
        ]}]}}]</script></html>
        """
        #expect(AppleArtworkResolver.artistArtworkURL(inPage: page, artistID: 42)
            == "https://is1-ssl.mzstatic.com/image/thumb/square/1200x1200bb.jpg")
        // v2 cache: URLs cached under the old priority are dropped.
        #expect(AppleArtworkResolver.indexFileName == "apple-artwork-index-v2.json")
    }
}
