// SPDX-License-Identifier: GPL-3.0-only
// Adapted from MeloX ArtworkAccentColorProvider.swift and PlaylistDetailContent.swift
// at 9c2f87b57b54ddbab76a4a53736f4840719a0947 (GPL-3.0-only).
// Copyright MeloX contributors. See ThirdPartyNotices/MeloX.md.
import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins

// Keep async results reference-backed and scalar-aligned. SIMD3<Double> in
// the SwiftUI task result triggers a task-allocation abort on device runtimes.
final class DetailArtworkAssets: @unchecked Sendable {
    let red: Double
    let green: Double
    let blue: Double
    let isDark: Bool
    let blurredImage: CGImage?
    /// Raw average color of the artwork's bottom edge (the two side
    /// bands of the bottom strip), before the neutral mix. The
    /// immersive artist page derives its solid page color from it so
    /// the hero photo dissolves into exactly that color.
    let bottomRed: Double?
    let bottomGreen: Double?
    let bottomBlue: Double?

    init(red: Double, green: Double, blue: Double, isDark: Bool, blurredImage: CGImage?,
         bottomRed: Double? = nil, bottomGreen: Double? = nil, bottomBlue: Double? = nil) {
        self.red = red
        self.green = green
        self.blue = blue
        self.isDark = isDark
        self.blurredImage = blurredImage
        self.bottomRed = bottomRed
        self.bottomGreen = bottomGreen
        self.bottomBlue = bottomBlue
    }

    static func fallback(dark: Bool) -> DetailArtworkAssets {
        let value = dark ? 0.16 : 0.88
        return DetailArtworkAssets(red: value, green: value, blue: value,
                                       isDark: dark, blurredImage: nil)
    }

    var background: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }

    /// The base color with the same saturation boost the blurred artwork
    /// layer gets, computed in sRGB so the solid base (and the page
    /// background preference derived from it) matches the image layer
    /// without saturating the whole layer stack.
    func saturatedBackground(_ saturation: Double) -> Color {
        let components = saturatedComponents(saturation)
        return Color(.sRGB, red: components.red, green: components.green,
                     blue: components.blue, opacity: 1)
    }

    func saturatedComponents(_ saturation: Double) -> (red: Double, green: Double, blue: Double) {
        Self.saturatedComponents(red: red, green: green, blue: blue, saturation: saturation)
    }

    static func saturatedComponents(red: Double, green: Double, blue: Double,
                                    saturation: Double) -> (red: Double, green: Double, blue: Double) {
        guard saturation != 1 else { return (red, green, blue) }
        let luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722
        func boosted(_ component: Double) -> Double {
            min(max(luminance + (component - luminance) * saturation, 0), 1)
        }
        return (boosted(red), boosted(green), boosted(blue))
    }

    /// The artwork's average color before the provider mixed it toward
    /// neutral, recovered by inverting that mix. This estimates what the
    /// blurred layer contributes once composited over the base.
    var sourceComponents: (red: Double, green: Double, blue: Double) {
        let weight = isDark ? 0.38 : 0.30
        let neutral = isDark ? 0.055 * 0.62 : 0.94 * 0.70
        func recovered(_ component: Double) -> Double {
            min(max((component - neutral) / weight, 0), 1)
        }
        return (recovered(red), recovered(green), recovered(blue))
    }
}

actor DetailArtworkProvider {
    static let shared = DetailArtworkProvider()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private final class Box: NSObject {
        let assets: DetailArtworkAssets
        init(_ assets: DetailArtworkAssets) { self.assets = assets }
    }
    private let cache: NSCache<NSURL, Box> = {
        let cache = NSCache<NSURL, Box>()
        cache.countLimit = 80
        cache.totalCostLimit = 12 * 1_024 * 1_024
        return cache
    }()

    private var inflight: [URL: Task<DetailArtworkAssets?, Never>] = [:]

    /// Memory warning: blurred detail backgrounds are reconstructible.
    func clearCache() { cache.removeAllObjects() }

    func cachedAssets(for url: URL) -> DetailArtworkAssets? {
        cache.object(forKey: url as NSURL)?.assets
    }

    func assets(for url: URL) async -> DetailArtworkAssets? {
        if let cached = cache.object(forKey: url as NSURL) { return cached.assets }
        if let existing = inflight[url] { return await existing.value }
        let task = Task<DetailArtworkAssets?, Never> {
            await computeAssets(for: url)
        }
        inflight[url] = task
        let result = await task.value
        inflight[url] = nil
        return result
    }

    private func computeAssets(for url: URL) async -> DetailArtworkAssets? {
        let requestURL = url.absoluteString.resizedImageURL(160) ?? url
        guard let platformImage = await ImageCache.shared.image(for: requestURL),
              !Task.isCancelled,
              let cgImage = platformImage.cgImageRef else {
            return nil
        }
        var image = CIImage(cgImage: cgImage)
        let dimension = max(image.extent.width, image.extent.height)
        if dimension > 160 {
            let scale = CIFilter.lanczosScaleTransform()
            scale.inputImage = image
            scale.scale = Float(160 / dimension)
            scale.aspectRatio = 1
            image = scale.outputImage ?? image
        }
        func averageColor(in extent: CGRect) -> (red: Double, green: Double, blue: Double)? {
            let average = CIFilter.areaAverage()
            average.inputImage = image
            average.extent = extent
            var pixel = [UInt8](repeating: 0, count: 4)
            guard let averageImage = average.outputImage else { return nil }
            context.render(averageImage, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: colorSpace)
            return (Double(pixel[0]) / 255, Double(pixel[1]) / 255, Double(pixel[2]) / 255)
        }
        guard let whole = averageColor(in: image.extent) else { return nil }
        let red = whole.red
        let green = whole.green
        let blue = whole.blue
        // CIImage's origin is bottom-left: the bottom edge is at minY.
        // Sample only the two side bands of a thin bottom strip: the
        // page color should come from the photo's bottom-edge
        // background, not from clothes or a face in the middle.
        let stripHeight = max(1, image.extent.height * 0.08)
        let bandWidth = max(1, image.extent.width * 0.18)
        let leftBand = averageColor(in: CGRect(x: image.extent.minX,
                                               y: image.extent.minY,
                                               width: bandWidth,
                                               height: stripHeight))
        let rightBand = averageColor(in: CGRect(x: image.extent.maxX - bandWidth,
                                                y: image.extent.minY,
                                                width: bandWidth,
                                                height: stripHeight))
        let bottom: (red: Double, green: Double, blue: Double)?
        if let leftBand, let rightBand {
            bottom = ((leftBand.red + rightBand.red) / 2,
                      (leftBand.green + rightBand.green) / 2,
                      (leftBand.blue + rightBand.blue) / 2)
        } else {
            bottom = leftBand ?? rightBand
        }
        let isDark = red * 0.2126 + green * 0.7152 + blue * 0.0722 < 0.52
        let sourceWeight = isDark ? 0.38 : 0.30
        let neutral = isDark ? 0.055 * 0.62 : 0.94 * 0.70
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = image.clampedToExtent()
        blur.radius = 18
        let blurred = blur.outputImage.flatMap {
            context.createCGImage($0.cropped(to: image.extent.integral), from: image.extent.integral,
                                  format: .RGBA8, colorSpace: colorSpace)
        }
        let assets = DetailArtworkAssets(red: red * sourceWeight + neutral,
                                         green: green * sourceWeight + neutral,
                                         blue: blue * sourceWeight + neutral,
                                         isDark: isDark, blurredImage: blurred,
                                         bottomRed: bottom?.red, bottomGreen: bottom?.green,
                                         bottomBlue: bottom?.blue)
        cache.setObject(Box(assets), forKey: url as NSURL,
                        cost: blurred.map { $0.width * $0.height * 4 } ?? 0)
        return assets
    }
}

private struct DetailPageBackgroundColorKey: EnvironmentKey {
    static let defaultValue = Color.black
}

extension EnvironmentValues {
    /// The solid page color `DetailArtworkBackground` resolved, so a hero
    /// inside the scrolling content can fade its photo into exactly the
    /// color behind the list — no seam where the two meet.
    var detailPageBackgroundColor: Color {
        get { self[DetailPageBackgroundColorKey.self] }
        set { self[DetailPageBackgroundColorKey.self] = newValue }
    }
}

struct DetailArtworkBackground: ViewModifier {
    let artworkURL: String?
    var enabled = true
    /// Artist page: solid dark page color taken from the photo's bottom
    /// strip and darkened until white text reads on it, whatever the
    /// system appearance. The hero fades into this same color.
    var immersiveDark = false
    /// >1 deepens the artwork tint (artist page); 1 keeps the shared look.
    var saturation: Double = 1
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var assets: DetailArtworkAssets?
    @State private var backgroundID = 0
    @State private var foregroundScheme: ColorScheme?

    private var palette: DetailArtworkAssets {
        assets ?? .fallback(dark: systemScheme == .dark)
    }

    /// The one solid color behind the whole immersive page: the photo's
    /// bottom-edge average, mildly saturated, then scaled down until its
    /// luminance is low enough for white text. The hero's gradient ends in
    /// this exact color (via `detailPageBackgroundColor`).
    private var immersivePageColor: Color {
        let source: (red: Double, green: Double, blue: Double)
        if let r = palette.bottomRed, let g = palette.bottomGreen, let b = palette.bottomBlue {
            source = (r, g, b)
        } else if assets != nil {
            source = palette.sourceComponents
        } else {
            return Color(.sRGB, red: 0.13, green: 0.13, blue: 0.13, opacity: 1)
        }
        // A near-gray bottom edge (dark group photos, B&W shots) used
        // to collapse to flat black-gray. Borrow a little of the whole
        // photo's hue when the bottom edge has almost none of its own,
        // then boost saturation harder the weaker it starts, so the
        // page keeps a color identity without inventing one for truly
        // monochrome photos.
        var blended = source
        let bottomChroma = max(source.red, source.green, source.blue)
            - min(source.red, source.green, source.blue)
        if bottomChroma < 0.09 {
            let whole = palette.sourceComponents
            let wholeWeight = (0.09 - bottomChroma) / 0.09 * 0.45
            blended = (source.red * (1 - wholeWeight) + whole.red * wholeWeight,
                       source.green * (1 - wholeWeight) + whole.green * wholeWeight,
                       source.blue * (1 - wholeWeight) + whole.blue * wholeWeight)
        }
        let chroma = max(blended.red, blended.green, blended.blue)
            - min(blended.red, blended.green, blended.blue)
        let boost = chroma < 0.05 ? 2.4 : (chroma < 0.14 ? 1.9 : min(max(saturation, 1), 1.5))
        var components = DetailArtworkAssets.saturatedComponents(
            red: blended.red, green: blended.green, blue: blended.blue,
            saturation: boost)
        // Land luminance in a band with visible depth: bright photos
        // scale down for white text, near-black ones lift a little so
        // the page isn't a flat black slab behind the list.
        let luminance = components.red * 0.2126 + components.green * 0.7152 + components.blue * 0.0722
        if luminance > 0.17 {
            let factor = (0.17 / luminance).squareRoot()
            components = (components.red * factor, components.green * factor, components.blue * factor)
        } else if luminance < 0.085, luminance > 0.001 {
            let factor = min(0.085 / luminance, 1.9)
            components = (min(components.red * factor, 1),
                          min(components.green * factor, 1),
                          min(components.blue * factor, 1))
        }
        return Color(.sRGB, red: components.red, green: components.green,
                     blue: components.blue, opacity: 1)
    }

    var phoneLayout = PhonePageLayout()
    private var usesArtworkBackground: Bool {
        enabled && phoneLayout.isEnabled
    }

    /// Richness (artist page): how far the saturation boost goes. Zero at
    /// saturation 1, so playlist/album pages keep the shared look exactly.
    private var richness: Double {
        min(max((saturation - 1) / 1.4, 0), 1)
    }

    /// Neutral wash over the artwork tint. Richness fades it so the list
    /// area stays the saturated theme color, but never below the floor:
    /// that minimum wash is the readability safeguard for list text, and
    /// only just enough for that — the background stays rich. At
    /// saturation 1 richness is 0 and the wash is the full shared value.
    private var wash: Double {
        max(0.55, 1 - 0.65 * richness)
    }

    private var blurredOpacity: Double {
        0.22 + 0.28 * richness
    }

    /// Foreground scheme for a palette. At saturation 1 this is the
    /// provider's light/dark verdict, unchanged. With the richness boost
    /// the verdict no longer describes what is on screen — a saturated
    /// mid-tone (bright green, vivid magenta) can flip which text color
    /// reads — so both candidates are scored against the composited
    /// background (saturated base + blurred layer + floored wash, each
    /// with its own wash direction) by WCAG contrast from linearized
    /// relative luminance, and the higher contrast wins.
    private func resolvedForegroundScheme(for palette: DetailArtworkAssets) -> ColorScheme {
        if immersiveDark { return .dark }
        guard saturation > 1 else { return palette.isDark ? .dark : .light }
        let whiteText = contrastRatio(of: compositeComponents(palette, washIsBlack: true),
                                      againstLuminance: 1)
        let blackText = contrastRatio(of: compositeComponents(palette, washIsBlack: false),
                                      againstLuminance: 0)
        return whiteText >= blackText ? .dark : .light
    }

    /// Average composited color where the list rows sit (the gradient's
    /// middle stop): saturated base, the blurred artwork at its layer
    /// opacity and saturation, then the floored neutral wash.
    private func compositeComponents(_ palette: DetailArtworkAssets,
                                     washIsBlack: Bool) -> (red: Double, green: Double, blue: Double) {
        var components = palette.saturatedComponents(saturation)
        if palette.blurredImage != nil {
            let source = palette.sourceComponents
            let blurred = DetailArtworkAssets.saturatedComponents(
                red: source.red, green: source.green, blue: source.blue, saturation: saturation)
            let opacity = blurredOpacity
            components = (blurred.red * opacity + components.red * (1 - opacity),
                          blurred.green * opacity + components.green * (1 - opacity),
                          blurred.blue * opacity + components.blue * (1 - opacity))
        }
        let washOpacity = (washIsBlack ? 0.24 : 0.16) * wash
        let washValue = washIsBlack ? 0.0 : 1.0
        return (washValue * washOpacity + components.red * (1 - washOpacity),
                washValue * washOpacity + components.green * (1 - washOpacity),
                washValue * washOpacity + components.blue * (1 - washOpacity))
    }

    /// WCAG contrast ratio between an sRGB color and a foreground of the
    /// given relative luminance (1 for white text, 0 for black).
    private func contrastRatio(of components: (red: Double, green: Double, blue: Double),
                               againstLuminance foreground: Double) -> Double {
        func linearized(_ component: Double) -> Double {
            component <= 0.04045 ? component / 12.92
                : pow((component + 0.055) / 1.055, 2.4)
        }
        let luminance = linearized(components.red) * 0.2126
            + linearized(components.green) * 0.7152
            + linearized(components.blue) * 0.0722
        return (max(luminance, foreground) + 0.05) / (min(luminance, foreground) + 0.05)
    }

    func body(content: Content) -> some View {
        content
            .background {
                if usesArtworkBackground {
                    GeometryReader { geometry in
                        ZStack {
                            // Keep the base opaque while complete background layers dissolve.
                            DetailArtworkAssets.fallback(dark: systemScheme == .dark).background
                            artworkLayer(palette, size: geometry.size)
                                .id(backgroundID)
                                // Keep outgoing layers opaque until the incoming layer
                                // covers them, avoiding a gray dip halfway through a dissolve.
                                .transition(reduceMotion ? .identity : .asymmetric(
                                    insertion: .opacity,
                                    removal: .opacity.animation(.linear(duration: 0.001).delay(0.55))))
                                .zIndex(Double(backgroundID))
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    }
                    .ignoresSafeArea().accessibilityHidden(true)
                } else {
                    Theme.LikedMusic.background(systemScheme)
                }
            }
            .preference(key: AppPageBackgroundKey.self,
                        value: usesArtworkBackground
                            ? (immersiveDark ? immersivePageColor : palette.saturatedBackground(saturation))
                            : nil)
            .environment(\.detailPageBackgroundColor, immersivePageColor)
            .environment(\.colorScheme, usesArtworkBackground
                         ? (immersiveDark ? .dark : (foregroundScheme ?? systemScheme))
                         : systemScheme)
            #if os(iOS)
            .modifier(LegacyBarColorScheme(scheme: usesArtworkBackground
                                           ? (immersiveDark ? .dark : (foregroundScheme ?? systemScheme))
                                           : systemScheme))
            #endif
            .task(id: "\(artworkURL ?? ""):\(usesArtworkBackground)") {
                guard usesArtworkBackground else { return }
                guard let url = artworkURL.flatMap(URL.init(string:)) else {
                    // Artwork cleared: drop the previous background and its
                    // foreground scheme instead of leaving them behind.
                    guard assets != nil || foregroundScheme != nil else { return }
                    let animation: Animation? = reduceMotion ? nil
                        : .timingCurve(0.25, 0, 0.2, 1, duration: 0.4)
                    withAnimation(animation) {
                        assets = nil
                        foregroundScheme = nil
                        backgroundID += 1
                    }
                    return
                }
                let provider = DetailArtworkProvider.shared
                let cached = await provider.cachedAssets(for: url)
                let loaded: DetailArtworkAssets?
                if let cached { loaded = cached }
                else { loaded = await provider.assets(for: url) }
                guard !Task.isCancelled, let loaded else { return }
                // A cache hit on first presentation needs no delayed reveal.
                let duration = assets == nil ? 0.4 : 0.55
                let animation: Animation? = reduceMotion || (assets == nil && cached != nil)
                    // Gentle onset followed by a longer settling phase, without
                    // the pronounced middle acceleration of the standard easeInOut.
                    ? nil : .timingCurve(0.25, 0, 0.2, 1, duration: duration)
                // Flip the foreground scheme in the same animation as the
                // background dissolve so text colors cross-fade with the
                // backdrop instead of snapping ahead of it.
                withAnimation(animation) {
                    assets = loaded
                    backgroundID += 1
                    foregroundScheme = resolvedForegroundScheme(for: loaded)
                }
            }
    }

    @ViewBuilder
    private func artworkLayer(_ palette: DetailArtworkAssets, size: CGSize) -> some View {
        // Richness (artist page): the blurred artwork shows through more and
        // the neutral wash fades (to its floor), so the list area stays the
        // same saturated theme color as the header instead of washing out
        // to white/gray. The wash direction follows the resolved foreground
        // scheme — black wash under white text, white wash under black —
        // which at saturation 1 is the provider's verdict as before.
        let washIsBlack = resolvedForegroundScheme(for: palette) == .dark
        ZStack {
            if immersiveDark {
                // Solid color only: any blurred layer or wash over it would
                // differ from the hero gradient's end color and show a seam.
                immersivePageColor
            } else {
                palette.saturatedBackground(saturation)
                if let image = palette.blurredImage {
                    Image(decorative: image, scale: 1)
                        .resizable().scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .opacity(blurredOpacity)
                        .saturation(saturation)
                }
                LinearGradient(colors: washIsBlack
                    ? [.black.opacity(0.08 * wash), .black.opacity(0.24 * wash), .black.opacity(0.40 * wash)]
                    : [.white.opacity(0.06 * wash), .white.opacity(0.16 * wash), .white.opacity(0.30 * wash)],
                    startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}

#if os(iOS)
/// Before iOS 26 the bars follow the artwork's light/dark verdict. From iOS 26
/// on they are Liquid Glass, which picks light or dark from what is actually
/// beneath it; a fixed scheme stops that, and leaves the tab bar at odds with
/// the mini player above it.
private struct LegacyBarColorScheme: ViewModifier {
    let scheme: ColorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.toolbarColorScheme(scheme, for: .navigationBar, .tabBar)
        }
    }
}
#endif
