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
         "artwork":{"dictionary":{"width":1123,"height":1123,"url":"https://is1-ssl.mzstatic.com/image/thumb/a/{w}x{h}{c}.{f}"}}}
        ]}]}}]</script></html>
        """
        #expect(AppleArtworkResolver.artistArtworkURL(inPage: page, artistID: 201549024)
            == "https://is1-ssl.mzstatic.com/image/thumb/a/1123x1123bb.jpg")
        #expect(AppleArtworkResolver.artistArtworkURL(inPage: page, artistID: 1) == nil)
        // Native size capped at 2400, never upscaled past the original.
        #expect(AppleArtworkResolver.filledTemplate(
            "https://is1-ssl.mzstatic.com/image/thumb/a/{w}x{h}{c}.{f}",
            nativeWidth: 3000, nativeHeight: 3000)
            == "https://is1-ssl.mzstatic.com/image/thumb/a/2400x2400bb.jpg")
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
            == "https://is1-ssl.mzstatic.com/image/thumb/square/2000x2000bb.jpg")
        // v3 cache: v2's 1200px URLs are dropped for native size.
        #expect(AppleArtworkResolver.indexFileName == "apple-artwork-index-v3.json")
    }

    @Test func artistMotionPrefersSquareVideo() {
        // Live shape (EXO): videoArtwork.motionArtistSquare1x1.video;
        // wide only as fallback; null (方大同) means no video.
        let page = """
        <html><script id="serialized-server-data">[{"data":{"sections":[{"items":[
        {"contentDescriptor":{"kind":"artist","identifiers":{"storeAdamID":"657630070"}},
         "videoArtwork":{"dictionary":{"motionArtistSquare1x1":{"video":"https://mvod.itunes.apple.com/square.m3u8"}},"cropStyle":"sr"},
         "wideVideoArtwork":{"dictionary":{"motionArtistFullscreen16x9":{"video":"https://mvod.itunes.apple.com/wide.m3u8"}}}}
        ]}]}}]</script></html>
        """
        #expect(AppleArtworkResolver.artistMotionVideoURL(inPage: page, artistID: 657630070)
            == "https://mvod.itunes.apple.com/square.m3u8")
        #expect(AppleArtworkResolver.artistMotionVideoURL(inPage: page, artistID: 1) == nil)
        let still = """
        <html><script id="serialized-server-data">[{"data":{"sections":[{"items":[
        {"contentDescriptor":{"kind":"artist","identifiers":{"storeAdamID":"201549024"}},
         "videoArtwork":null,"wideVideoArtwork":null}
        ]}]}}]</script></html>
        """
        #expect(AppleArtworkResolver.artistMotionVideoURL(inPage: still, artistID: 201549024) == nil)
    }

    @Test func artistMotionDeepSearchesWholePage() {
        // Device variant (BIGBANG): header fields null in the fixed
        // spot, video elsewhere in the embedded data. Deep search
        // must find it instead of caching "no video"; a page for a
        // different artist must not lend its video.
        let page = """
        <html><script id="serialized-server-data">[{"data":{"sections":[{"items":[
        {"contentDescriptor":{"kind":"artist","identifiers":{"storeAdamID":"318754656"}},
         "videoArtwork":null,"wideVideoArtwork":null}
        ]},{"items":[{"motionArtistSquare1x1":{"previewFrame":{"url":"https://is1-ssl.mzstatic.com/x.png"},
         "video":"https:\/\/mvod.itunes.apple.com\/bigbang.m3u8"}}]}]}}]</script></html>
        """
        #expect(AppleArtworkResolver.artistMotionVideoURL(inPage: page, artistID: 318754656)
            == "https://mvod.itunes.apple.com/bigbang.m3u8")
        #expect(AppleArtworkResolver.artistMotionVideoURL(inPage: page, artistID: 657630070) == nil)
    }

    @Test func artistMotionAcceptsNumericIDAndRenamedCrop() {
        // storeAdamID as a number and a crop name Apple has not used
        // before must still parse, not read as "no video".
        let page = """
        <html><script id="serialized-server-data">[{"data":{"sections":[{"items":[
        {"contentDescriptor":{"kind":"artist","identifiers":{"storeAdamID":657630070}},
         "videoArtwork":{"dictionary":{"motionArtistSquare2x2":{"video":"https://mvod.itunes.apple.com/new.m3u8"}}}}
        ]}]}}]</script></html>
        """
        #expect(AppleArtworkResolver.artistMotionVideoURL(inPage: page, artistID: 657630070)
            == "https://mvod.itunes.apple.com/new.m3u8")
    }
}
