import CoreText
import SwiftUI

/// Cached strips of the original Core Text layout preserve shaping, wrapping,
/// emoji and ruby. Only compositing changes at playback cadence; no retypesetting.
@MainActor
struct KaraokeGlyphRenderer {
    /// Shared by the glow bitmap and `paintedRect`: the dirty region must
    /// cover exactly what the glow draws, so both derive from these.
    nonisolated static let glowBlurRatio: CGFloat = 0.32 // blur radius, as a fraction of font size
    nonisolated static let glowPadFactor: CGFloat = 1.5 // glow bitmap padding, as a multiple of blur
    nonisolated static let emphasisScaleRatio: CGFloat = 0.075 // swell at full emphasis
    nonisolated static let liftRatio: CGFloat = 0.065 // rise at full lift, as a fraction of font size

    struct Tile {
        let image: CGImage
        let rect: CGRect
        let timings: [LyricTimingTextAttribute]
        /// Glyphs in the tile, including any the timing source never covered.
        /// Uncovered glyphs count as unsung, never as lit.
        let characterCount: Int
        /// Outside this span the glyph is wholly unsung or wholly settled.
        let begin: TimeInterval
        let finish: TimeInterval
        /// Blurred silhouette, rendered once per tile. Applying `setShadow` per
        /// frame made Core Graphics run a CPU Gaussian blur on the main thread.
        let glow = GlowCache()

        init(image: CGImage, rect: CGRect, timings: [LyricTimingTextAttribute],
             characterCount: Int? = nil) {
            self.image = image
            self.rect = rect
            self.timings = timings
            self.characterCount = max(characterCount ?? timings.count, timings.count)
            // A timing with any non-finite field contributes no bounds: one
            // NaN would otherwise poison min/max for the whole tile.
            let valid = timings.filter {
                [$0.startTime, $0.endTime, $0.syllableStartTime, $0.syllableEndTime,
                 $0.wordStartTime, $0.wordEndTime].allSatisfy(\.isFinite)
            }
            begin = valid.map { min($0.startTime, $0.syllableStartTime, $0.wordStartTime) }.min()
                ?? .infinity
            finish = valid.map { timing in
                let span = max(timing.wordEndTime - timing.wordStartTime,
                               timing.syllableEndTime - timing.syllableStartTime, 0)
                return max(timing.endTime, timing.syllableEndTime, timing.wordEndTime) + span * 0.55 + 1
            }.max() ?? -.infinity
        }

        func phase(at time: TimeInterval, reduced: Bool) -> KaraokeGlyphVisualState.State {
            // No timing (source text never matched this line) stays dim: the
            // unsung ink only, never a fully lit line.
            guard time.isFinite, !timings.isEmpty else {
                return .init(reveal: 0, lift: 0, emphasis: 0, glow: 0)
            }
            if time < begin { return .init(reveal: 0, lift: 0, emphasis: 0, glow: 0) }
            if time > finish {
                return .init(reveal: (Double(timings.count) / Double(max(characterCount, 1))).clamped01,
                             lift: reduced ? 0 : 1, emphasis: 0, glow: 0)
            }
            let states = timings.map { KaraokeGlyphVisualState.state(timing: $0, at: time) }
            return .init(
                reveal: (states.map(\.reveal).reduce(0, +) / Double(max(characterCount, 1))).clamped01,
                lift: reduced ? 0 : (states.map(\.lift).max() ?? 0).clamped01,
                emphasis: reduced ? 0 : (states.map(\.emphasis).max() ?? 0).clamped01,
                glow: reduced ? 0 : (states.map(\.glow).max() ?? 0).clamped01
            )
        }
    }
    /// Lazily built, shared by reference so tiles stay immutable values.
    final class GlowCache {
        struct Glow { let image: CGImage; let rect: CGRect }
        private var built = false
        private var value: Glow?

        func glow(for tile: Tile, blur: CGFloat, scale: CGFloat) -> Glow? {
            if built { return value }
            built = true
            // Range-check in CGFloat first: Int(NaN) and Int(huge) trap.
            guard blur.isFinite, blur > 0, scale.isFinite, scale > 0,
                  tile.rect.width.isFinite, tile.rect.height.isFinite else { return nil }
            let pad = ceil(blur * KaraokeGlyphRenderer.glowPadFactor * scale)
            let pixelWidth = ceil(tile.rect.width * scale) + pad * 2
            let pixelHeight = ceil(tile.rect.height * scale) + pad * 2
            guard pixelWidth > 0, pixelHeight > 0, pixelWidth < 8192, pixelHeight < 8192 else {
                return nil
            }
            let width = Int(pixelWidth)
            let height = Int(pixelHeight)
            guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            // Drawn in place: Core Graphics culls off-canvas draws together with
            // their shadow. The glyph ink is covered by the white glyph drawn
            // on top, or masked with it by the wipe.
            bitmap.setShadow(offset: .zero, blur: blur * scale, color: CGColor(gray: 1, alpha: 1))
            bitmap.draw(tile.image, in: CGRect(x: pad, y: pad, width: CGFloat(tile.image.width),
                                               height: CGFloat(tile.image.height)))
            guard let image = bitmap.makeImage() else { return nil }
            let inset = pad / scale
            value = Glow(image: image, rect: tile.rect.insetBy(dx: -inset, dy: -inset))
            return value
        }
    }

    private var lastPhases: [SIMD4<Int16>] = []
    private var cachedScale: CGFloat = 0
    private var tiles: [Tile] = []
    /// False after `update` or a tile rebuild until `invalidatedRect` has
    /// handed out one full repaint; replaces inferring that from a phase
    /// count mismatch (which could yield a null/infinite rect pre-draw).
    private var tilesValid = false
    private var cachedBounds: CGRect = .null
    private var attributed: NSAttributedString?
    private var timing: [LyricTimingTextAttribute] = []
    private var ranges: [NSRange] = []
    private var size: CGFloat = 0
    private var inputs: Inputs?

    /// Everything `update` actually consumes. Callers may re-send the same
    /// line on every SwiftUI invalidation; unchanged inputs must not throw
    /// away the typesetting and tiles. Non-finite word times key as nil so
    /// NaN != NaN cannot defeat the guard (they render identically: dim).
    private struct Inputs: Equatable {
        struct Word: Equatable {
            let text: String
            let start: TimeInterval?
            let duration: TimeInterval?

            init(_ word: LyricWord) {
                text = word.text
                start = word.start.isFinite ? word.start : nil
                duration = word.duration.isFinite ? word.duration : nil
            }
        }

        let text: String
        let words: [Word]
        let segments: [RubySegment]
        let size: CGFloat
        let weight: PlatformFont.Weight
        let color: PlatformColor
        let rubyColor: PlatformColor
        let rubyScale: CGFloat
        let alignment: NSTextAlignment
        let rounded: Bool
    }

    mutating func update(line: LyricLine, words: [LyricWord], segments: [RubySegment],
                         style: RubyAttributedString.Style) {
        var style = style
        guard style.size.isFinite, style.size > 0 else { return }
        if !style.rubyScale.isFinite || style.rubyScale <= 0 { style.rubyScale = 0.5 }
        let next = Inputs(text: line.text, words: words.map(Inputs.Word.init), segments: segments,
                          size: style.size, weight: style.weight, color: style.color,
                          rubyColor: style.rubyColor, rubyScale: style.rubyScale,
                          alignment: style.alignment, rounded: style.rounded)
        guard next != inputs else { return }
        inputs = next
        attributed = RubyAttributedString.make(segments, style: style)
        size = style.size
        cachedBounds = .null
        tiles = []
        tilesValid = false
        lastPhases = []
        let joined = words.map(\.text).joined()
        let source = TimedLyricTextBuilder.attributes(from: words.map {
            LyricSyllable(text: $0.text, startTime: $0.start, endTime: $0.end)
        })
        let leading = joined.count - joined.drop(while: \.isWhitespace).count
        if joined == line.text {
            timing = source
        } else if joined.trimmingCharacters(in: .whitespacesAndNewlines) == line.text {
            timing = Array(source.dropFirst(leading).prefix(line.text.count))
        } else {
            timing = [] // Unmatched source must never illuminate unrelated characters.
        }
        ranges = []
        var location = 0
        for segment in segments {
            // Keep a ruby annotation and its base together to avoid tearing readings.
            let pieces = segment.ruby == nil ? segment.text.map(String.init) : [segment.text]
            for piece in pieces {
                let length = (piece as NSString).length
                ranges.append(NSRange(location: location, length: length))
                location += length
            }
        }
    }

    /// Union of the glyphs whose visible state moved since the last call. Only
    /// these need repainting; nil when the frame would be identical.
    mutating func invalidatedRect(at time: TimeInterval) -> CGRect? {
        // Tiles are built lazily in `draw`; until then there is nothing to
        // repaint and the pending full invalidation stays pending.
        guard !tiles.isEmpty else { return nil }
        let reduced = Platform.isReduceMotionEnabled
        let phases = tiles.map { tile in
            let state = tile.phase(at: time, reduced: reduced)
            // Clamped first: Int16(NaN) and out-of-range conversions trap.
            return SIMD4<Int16>([state.reveal, state.lift, state.emphasis, state.glow]
                .map { Int16(($0.clamped01 * 128).rounded()) })
        }
        guard tilesValid, lastPhases.count == phases.count else {
            tilesValid = true
            lastPhases = phases
            return fullPaintedRect()
        }
        var dirty = CGRect.null
        for index in phases.indices where phases[index] != lastPhases[index] {
            dirty = dirty.union(paintedRect(tiles[index]))
        }
        lastPhases = phases
        return dirty.isNull || dirty.isInfinite ? nil : dirty.integral
    }

    /// One full repaint after an update or tile rebuild: every tile's painted
    /// extent plus the layout bounds, finite by construction.
    private func fullPaintedRect() -> CGRect? {
        var full = CGRect.null
        if !cachedBounds.isNull, !cachedBounds.isInfinite { full = cachedBounds }
        for tile in tiles {
            let rect = paintedRect(tile)
            if !rect.isNull, !rect.isInfinite { full = full.union(rect) }
        }
        return full.isNull || full.isInfinite ? nil : full.integral
    }

    /// Covers the glyph with its lift, swell and glow. Derived from the same
    /// constants the glow bitmap is built with, so the dirty region can never
    /// be smaller than the halo it has to erase: glow pad on every side,
    /// swelled about the centre at full emphasis, lifted at full lift, plus
    /// a point for the glow bitmap's pixel rounding.
    private func paintedRect(_ tile: Tile) -> CGRect {
        guard size.isFinite, tile.rect.origin.x.isFinite, tile.rect.origin.y.isFinite,
              tile.rect.width.isFinite, tile.rect.height.isFinite else {
            return tile.rect.isNull || tile.rect.isInfinite ? .null : tile.rect
        }
        let pad = size * Self.glowBlurRatio * Self.glowPadFactor
        let swell = 1 + Self.emphasisScaleRatio
        let halfWidth = (tile.rect.width / 2 + pad) * swell
        let halfHeight = (tile.rect.height / 2 + pad) * swell
        return CGRect(x: tile.rect.midX - halfWidth, y: tile.rect.midY - halfHeight,
                      width: halfWidth * 2,
                      height: halfHeight * 2 + size * Self.liftRatio)
            .insetBy(dx: -1, dy: -1)
    }

    mutating func draw(in bounds: CGRect, context: CGContext, at time: TimeInterval, scale tileScale: CGFloat = 2) {
        guard let attributed, bounds.origin.x.isFinite, bounds.origin.y.isFinite,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width > 0, bounds.height > 0 else { return }
        // Hosts pass a backing scale; anything else would poison the tile
        // cache key and the bitmap sizes derived from it.
        let tileScale = tileScale.isFinite ? min(max(tileScale, 1), 8) : 2
        if cachedBounds != bounds || cachedScale != tileScale {
            cachedBounds = bounds
            cachedScale = tileScale
            lastPhases = []
            tilesValid = false
            tiles = makeTiles(attributed, bounds: bounds, scale: tileScale)
        }
        guard !tiles.isEmpty else {
            RubyAttributedString.draw(attributed, in: bounds, context: context)
            return
        }
        let reduced = Platform.isReduceMotionEnabled
        let clip = context.boundingBoxOfClipPath
        for tile in tiles where paintedRect(tile).intersects(clip) {
            let state = tile.phase(at: time, reduced: reduced)
            context.saveGState()
            let scale = 1 + CGFloat(state.emphasis.clamped01) * Self.emphasisScaleRatio
            context.translateBy(x: tile.rect.midX,
                                y: tile.rect.midY + CGFloat(state.lift.clamped01) * size * Self.liftRatio)
            context.scaleBy(x: scale, y: scale)
            let rect = CGRect(x: -tile.rect.width / 2, y: -tile.rect.height / 2,
                              width: tile.rect.width, height: tile.rect.height)
            context.setAlpha(0.28)
            context.draw(tile.image, in: rect)
            if state.reveal > 0 {
                let glow = state.glow > 0.004
                    ? tile.glow.glow(for: tile, blur: size * Self.glowBlurRatio, scale: tileScale) : nil
                // Glow rect in the same translated/scaled space as `rect`.
                let glowRect = glow.map {
                    CGRect(x: $0.rect.minX - tile.rect.midX, y: $0.rect.minY - tile.rect.midY,
                           width: $0.rect.width, height: $0.rect.height)
                }
                if state.reveal >= 1 {
                    if let glow, let glowRect {
                        context.setAlpha(CGFloat(state.glow.clamped01 * 0.9))
                        context.draw(glow.image, in: glowRect)
                    }
                    context.setAlpha(1)
                    context.draw(tile.image, in: rect)
                } else {
                    // The layer is composited with the alpha current at begin:
                    // reset it from the 0.28 unsung ink first.
                    context.setAlpha(1)
                    // Bounded: an open-ended layer covers the whole line per glyph.
                    context.beginTransparencyLayer(in: glowRect ?? rect, auxiliaryInfo: nil)
                    if let glow, let glowRect {
                        context.setAlpha(CGFloat(state.glow.clamped01 * 0.9))
                        context.draw(glow.image, in: glowRect)
                    }
                    context.setAlpha(1)
                    context.draw(tile.image, in: rect)
                    context.setBlendMode(.destinationIn)
                    let feather = min(rect.width * 0.45, size * 0.22)
                    let front = rect.minX - feather + (rect.width + 2 * feather) * state.reveal.clamped01
                    context.drawLinearGradient(Self.wipeGradient,
                        start: CGPoint(x: front - feather, y: 0), end: CGPoint(x: front + feather, y: 0),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.endTransparencyLayer()
                }
            }
            context.restoreGState()
        }
    }

    private static let wipeGradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceGray(),
        colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray,
        locations: [0, 1])!

    private func makeTiles(_ string: NSAttributedString, bounds: CGRect, scale: CGFloat) -> [Tile] {
        let fitted = RubyAttributedString.fittedSize(string, width: bounds.width)
        let height = max(bounds.height, ceil(fitted.height))
        let width = bounds.width
        // Pixel extents checked in CGFloat: Int(NaN) and Int(huge) trap.
        guard width.isFinite, height.isFinite, scale.isFinite, scale > 0,
              width > 0, height > 0, width < 8192, height < 16384,
              width * scale < 16384, height * scale < 32768,
              let bitmap = CGContext(data: nil, width: Int(ceil(width * scale)), height: Int(ceil(height * scale)),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.textMatrix = .identity
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0),
            CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil), nil)
        CTFrameDraw(frame, bitmap)
        guard let image = bitmap.makeImage() else { return [] }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), &origins)
        var characterRanges: [NSRange] = []
        var offset = 0
        for character in string.string {
            let length = String(character).utf16.count
            characterRanges.append(NSRange(location: offset, length: length))
            offset += length
        }
        var result: [Tile] = []
        var top = height
        for (index, line) in lines.enumerated() {
            let origin = origins[index]
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, nil, &descent, nil)
            let bottom = index == lines.count - 1 ? 0 : max(0, origin.y - descent - 1)
            let lineRange = CTLineGetStringRange(line)
            let nsLine = NSRange(location: lineRange.location, length: lineRange.length)
            for range in ranges {
                let intersection = NSIntersectionRange(range, nsLine)
                guard intersection.length > 0,
                      !(string.string as NSString).substring(with: intersection).allSatisfy(\.isWhitespace) else { continue }
                let first = CTLineGetOffsetForStringIndex(line, intersection.location, nil) + origin.x
                let last = CTLineGetOffsetForStringIndex(line, NSMaxRange(intersection), nil) + origin.x
                let left = max(0, floor(min(first, last) * scale))
                let right = min(CGFloat(image.width), ceil(max(first, last) * scale))
                let crop = CGRect(x: left, y: floor((height - top) * scale),
                                  width: right - left, height: ceil((top - bottom) * scale))
                guard crop.width > 0, crop.height > 0, let piece = image.cropping(to: crop) else { continue }
                let indices = characterRanges.indices.filter {
                    NSIntersectionRange(characterRanges[$0], intersection).length > 0
                }
                let times = indices.compactMap { $0 < timing.count ? timing[$0] : nil }
                result.append(Tile(image: piece,
                    rect: CGRect(x: bounds.minX + crop.minX / scale, y: bounds.maxY - crop.maxY / scale,
                                 width: crop.width / scale, height: crop.height / scale),
                    timings: times, characterCount: indices.count))
            }
            top = bottom
        }
        return result
    }
}

/// Timing is absolute: pause and seek never leave an independent animation running.
enum KaraokeGlyphVisualState {
    struct State {
        let reveal: Double
        let lift: Double
        let emphasis: Double
        let glow: Double
    }

    static func state(timing: LyricTimingTextAttribute, at time: TimeInterval) -> State {
        // Non-finite time or timing renders unsung. The reveal/emphasis
        // helpers clamp with min/max, which pass NaN straight through, so
        // every field is clamped again on the way out.
        guard time.isFinite, timing.startTime.isFinite, timing.endTime.isFinite else {
            return State(reveal: 0, lift: 0, emphasis: 0, glow: 0)
        }
        guard !timing.isWhitespace else { return State(reveal: time >= timing.startTime ? 1 : 0, lift: 0, emphasis: 0, glow: 0) }
        let reveal = LyricHighlightRevealProgress.progress(playbackTime: time, timing: timing,
            detectionMode: .character, durationThreshold: 0.95)
        let progress = ((time - timing.startTime)
            / max(0.001, timing.endTime - timing.startTime + 0.32)).clamped01
        let lift = progress * progress * (3 - 2 * progress)
        let emphasis = LyricLongToneEmphasis.state(playbackTime: time, timing: timing,
            detectionMode: .character, durationThreshold: 0.95)
        let attack = ((time - timing.startTime) / 0.12).clamped01
        let tail = (1 - (time - timing.endTime) / 0.55).clamped01
        return State(reveal: reveal.clamped01, lift: lift.clamped01,
                     emphasis: (emphasis.envelope.clamped01 * emphasis.expansionAmount.clamped01).clamped01,
                     glow: max(emphasis.envelope.clamped01 * emphasis.glowAmount.clamped01,
                               attack * tail * 0.48).clamped01)
    }
}

fileprivate extension Double {
    /// 0...1, with NaN and infinities mapped to 0 instead of propagating
    /// into alphas, transforms and Int16 phase quantization.
    var clamped01: Double { isFinite ? min(max(self, 0), 1) : 0 }
}
