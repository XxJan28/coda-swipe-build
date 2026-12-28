import Foundation
import Testing
@testable import CodaCore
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
    @Test func lowResStillFillsWidthNoSeam() {
        // Soft full-bleed beats a sharp narrow strip (EXO-KASE seam).
        let m = ArtistHeroMetrics.make(width: 390,
            layout: layout(r: 1, px: CGSize(width: 160, height: 160)))
        #expect(m.photoWidth >= 390)
        #expect(!m.featherSides)
        #expect(m.photoOffsetX <= 0)
        #expect(m.photoOffsetX + m.photoWidth >= 390)
    }
    @Test func fillCasesAlwaysCoverBothEdges() {
        // Face far right must not expose the right edge, and vice versa.
        for faceX in [0.0, 0.45, 0.9] {
            let face = ArtistHeroFaceRect(x: faceX, y: 0.05, width: 0.1, height: 0.2)
            let m = ArtistHeroMetrics.make(width: 390, layout: layout(r: 1, faces: [face]))
            #expect(m.photoOffsetX <= 0)
            #expect(m.photoOffsetX + m.photoWidth >= 390)
        }
    }
    @Test func wideLandscapeSingleCoversBothEdges() {
        // A landscape artist photo (the old wideArtwork priority)
        // must still cover left and right with no blur strip.
        for faceX in [0.0, 0.45, 0.9] {
            let face = ArtistHeroFaceRect(x: faceX, y: 0.2, width: 0.1, height: 0.3)
            let m = ArtistHeroMetrics.make(width: 390, layout: layout(r: 2.0, faces: [face]))
            #expect(m.photoWidth >= 390)
            #expect(m.photoOffsetX <= 0)
            #expect(m.photoOffsetX + m.photoWidth >= 390)
            #expect(!m.featherSides)
        }
        // Low-res landscape likewise never shrinks below screen width.
        let m = ArtistHeroMetrics.make(width: 390,
            layout: layout(r: 2.0, px: CGSize(width: 300, height: 150)))
        #expect(m.photoWidth >= 390)
        #expect(m.photoOffsetX + m.photoWidth >= 390)
    }
    @Test func pullStretchRubberBand() {
        let h: CGFloat = 564
        #expect(ArtistHeroMetrics.pullStretch(pull: 0, heroHeight: h) == 0)
        // ~1:1 for small pulls, asymptote at +15% (scale cap 1.15).
        #expect(abs(ArtistHeroMetrics.pullStretch(pull: 10, heroHeight: h) - 10) < 0.5)
        #expect(ArtistHeroMetrics.pullStretch(pull: 10000, heroHeight: h) <= h * 0.15)
        // Monotonic, no jump at maximum pull.
        var prev: CGFloat = 0
        for pull in stride(from: 0, through: 600, by: 20) {
            let v = ArtistHeroMetrics.pullStretch(pull: CGFloat(pull), heroHeight: h)
            #expect(v >= prev && v - prev <= 20)
            prev = v
        }
    }
}
