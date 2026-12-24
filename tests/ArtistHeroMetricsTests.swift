import Foundation
import Testing
// ArtistHeroMetrics lives in the app target (ArtistDetailView.swift);
// run from an app test target. Not run locally (no Swift toolchain).
@Suite struct ArtistHeroMetricsTests {
    private func layout(r: Double, faces: [ArtistHeroFaceRect] = [],
                        px: CGSize? = CGSize(width: 1536, height: 1536)) -> ArtistHeroPhotoLayout {
        ArtistHeroPhotoLayout(aspectRatio: 1 / r, pixelSize: px, faces: faces)
    }
    @Test func fixedArea() {
        let m = ArtistHeroMetrics.make(width: 390, layout: layout(r: 1))
        #expect(m.photoAreaHeight == 468)
    }
    @Test func singleCloseUpFillsWidthBigFace() {
        let face = ArtistHeroFaceRect(x: 0.2, y: 0.05, width: 0.6, height: 0.5)
        let m = ArtistHeroMetrics.make(width: 390, layout: layout(r: 0.9, faces: [face]))
        #expect(m.photoWidth >= 390)
        #expect(!m.featherSides)
    }
    @Test func singleFullBodyTallFillsWidth() {
        let face = ArtistHeroFaceRect(x: 0.42, y: 0.04, width: 0.16, height: 0.1)
        let m = ArtistHeroMetrics.make(width: 390, layout: layout(r: 0.6, faces: [face]))
        #expect(m.photoWidth == 390)
        #expect(m.photoHeight > m.photoAreaHeight)
        #expect(m.photoOffsetY + 0.04 * m.photoHeight >= 40) // head below island
    }
    @Test func wideGroupFitsWidthNobodyCropped() {
        let faces = (0..<5).map { ArtistHeroFaceRect(x: 0.05 + Double($0) * 0.2, y: 0.2, width: 0.12, height: 0.3) }
        let m = ArtistHeroMetrics.make(width: 390, layout: layout(r: 1.6, faces: faces))
        #expect(m.photoWidth == 390)
        #expect(m.photoHeight < m.photoAreaHeight)
    }
    @Test func tallPortraitFillsWidth() {
        let m = ArtistHeroMetrics.make(width: 390, layout: layout(r: 0.5))
        #expect(m.photoWidth == 390)
        #expect(m.photoOffsetX == 0)
    }
    @Test func lowResCapsUpscale() {
        let m = ArtistHeroMetrics.make(width: 390,
            layout: layout(r: 1, px: CGSize(width: 160, height: 160)))
        #expect(m.photoWidth <= 240)
        #expect(m.featherSides)
    }
}
