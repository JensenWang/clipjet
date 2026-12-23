import AppKit
import CoreGraphics
import Foundation

/// Caches resized source-application icons and sampled accent colors on the main actor to keep shelf scrolling responsive.
@MainActor
public final class AppIconCache {
    /// Shared process-wide cache bounded to 150 rendered icon bitmaps.
    public static let shared = AppIconCache()

    private static let fallbackSymbolName = "doc.on.clipboard"
    private static let sampleDimension = 16
    private static let hueBucketCount = 24
    // WCAG AA 4.5:1 contrast against pure white text requires background relative luminance <= 0.1833.
    private static let maxHeaderRelativeLuminance: CGFloat = 0.183

    private let cache = NSCache<NSString, NSImage>()
    private let accentColorCache = NSCache<NSString, NSColor>()
    private var missingAccentBundleIDs = Set<String>()

    private init() {
        cache.countLimit = 150
        accentColorCache.countLimit = 150
    }

    /// Returns a crisp `size×size` icon for `bundleID`, falling back to the `doc.on.clipboard` SF Symbol.
    /// - Parameters:
    ///   - bundleID: Application bundle identifier, or `nil` when unknown.
    ///   - size: Target edge length in points.
    /// - Returns: Cached or freshly rendered `NSImage`.
    public func icon(forBundleID bundleID: String?, size: CGFloat = 20) -> NSImage {
        let clampedSize = max(size, 1)
        let sizeKey = Int(clampedSize.rounded())
        let normalizedBundleID = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let normalizedBundleID, !normalizedBundleID.isEmpty else {
            return fallbackIcon(size: clampedSize, sizeKey: sizeKey)
        }

        let cacheKey = "\(normalizedBundleID)@\(sizeKey)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let rendered: NSImage
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: normalizedBundleID) {
            let sourceIcon = NSWorkspace.shared.icon(forFile: appURL.path)
            rendered = resize(sourceIcon, to: clampedSize)
        } else {
            rendered = fallbackIcon(size: clampedSize, sizeKey: sizeKey)
        }

        cache.setObject(rendered, forKey: cacheKey)
        return rendered
    }

    /// Samples a representative, header-safe macOS accent color from the application icon of `bundleID`.
    ///
    /// Downscales the app icon into a 16×16 sRGB RGBA bitmap, ignores transparent, near-black, near-white,
    /// and achromatic pixels, selects the dominant saturated hue cluster, and clamps saturation/brightness
    /// (plus WCAG relative luminance) so white header labels maintain crisp contrast without looking muddy or harsh.
    /// - Parameter bundleID: Application bundle identifier, or `nil` when unknown.
    /// - Returns: Cached or freshly sampled `NSColor`, or `nil` when the app cannot be resolved or its icon has no chromatic accent.
    @MainActor
    public func accentColor(forBundleID bundleID: String?) -> NSColor? {
        guard let normalizedBundleID = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !normalizedBundleID.isEmpty else {
            return nil
        }

        let cacheKey = normalizedBundleID as NSString
        if let cached = accentColorCache.object(forKey: cacheKey) {
            return cached
        }
        if missingAccentBundleIDs.contains(normalizedBundleID) {
            return nil
        }

        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: normalizedBundleID) else {
            recordMissingAccent(bundleID: normalizedBundleID)
            return nil
        }

        let sourceIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        guard let sampled = sampleAccentColor(from: sourceIcon) else {
            recordMissingAccent(bundleID: normalizedBundleID)
            return nil
        }

        accentColorCache.setObject(sampled, forKey: cacheKey)
        return sampled
    }

    /// Records a bundle identifier known to lack a resolvable chromatic accent to avoid repeated bitmap sampling.
    /// - Parameter bundleID: Normalized non-empty bundle identifier.
    private func recordMissingAccent(bundleID: String) {
        if missingAccentBundleIDs.count >= 150 {
            missingAccentBundleIDs.removeAll(keepingCapacity: true)
        }
        missingAccentBundleIDs.insert(bundleID)
    }

    /// Renders `image` into a 16×16 RGBA bitmap and extracts the dominant saturated hue cluster clamped for white-text card headers.
    /// - Parameter image: Source application icon.
    /// - Returns: Header-safe `NSColor`, or `nil` if the icon has fewer than 3 qualifying chromatic pixels.
    private func sampleAccentColor(from image: NSImage) -> NSColor? {
        guard let rgba = renderSampleBitmap(from: image) else {
            return nil
        }

        /// Weighted RGB accumulator for a single 15-degree hue slice in the 24-bucket histogram.
        struct HueBucket {
            var weight: CGFloat = 0
            var redSum: CGFloat = 0
            var greenSum: CGFloat = 0
            var blueSum: CGFloat = 0
            var count: Int = 0
        }

        let bucketCount = Self.hueBucketCount
        var buckets = Array(repeating: HueBucket(), count: bucketCount)
        var chromaticPixels = 0

        // Unpremultiply each RGBA pixel, skip transparent/achromatic/near-black/near-white pixels, and bucket by hue.
        for offset in stride(from: 0, to: rgba.count, by: 4) {
            let alpha = CGFloat(rgba[offset + 3]) / 255.0
            guard alpha >= 0.45 else { continue }

            let r = min(1.0, (CGFloat(rgba[offset]) / 255.0) / alpha)
            let g = min(1.0, (CGFloat(rgba[offset + 1]) / 255.0) / alpha)
            let b = min(1.0, (CGFloat(rgba[offset + 2]) / 255.0) / alpha)

            let hsb = rgbToHSB(r: r, g: g, b: b)
            // Exclude near-black shadows, near-white squircle backgrounds, and low-chroma grays.
            if hsb.brightness < 0.16 { continue }
            if hsb.brightness > 0.94 && hsb.saturation < 0.14 { continue }
            if hsb.saturation < 0.18 { continue }

            let weight = hsb.saturation * (0.5 + 0.5 * hsb.saturation) * (0.4 + 0.6 * hsb.brightness) * alpha
            let index = min(bucketCount - 1, Int(hsb.hue * CGFloat(bucketCount)) % bucketCount)
            buckets[index].weight += weight
            buckets[index].redSum += r * weight
            buckets[index].greenSum += g * weight
            buckets[index].blueSum += b * weight
            buckets[index].count += 1
            chromaticPixels += 1
        }

        // Require at least 3 chromatic pixels so monochrome icons with minor anti-aliasing fringes do not produce fake accents.
        guard chromaticPixels >= 3 else {
            return nil
        }

        // Smooth each bucket with its immediate neighbors to avoid splitting a dominant color across a 15-degree bucket edge.
        var bestIndex = 0
        var bestClusterScore: CGFloat = -1
        for i in 0..<bucketCount {
            let left = (i - 1 + bucketCount) % bucketCount
            let right = (i + 1) % bucketCount
            let score = buckets[i].weight + 0.35 * (buckets[left].weight + buckets[right].weight)
            if score > bestClusterScore {
                bestClusterScore = score
                bestIndex = i
            }
        }
        guard bestClusterScore > 0 else {
            return nil
        }

        let leftIndex = (bestIndex - 1 + bucketCount) % bucketCount
        let rightIndex = (bestIndex + 1) % bucketCount
        let clusterIndices = [leftIndex, bestIndex, rightIndex]

        var totalWeight: CGFloat = 0
        var sumR: CGFloat = 0
        var sumG: CGFloat = 0
        var sumB: CGFloat = 0
        for idx in clusterIndices {
            let factor: CGFloat = (idx == bestIndex) ? 1.0 : 0.45
            totalWeight += buckets[idx].weight * factor
            sumR += buckets[idx].redSum * factor
            sumG += buckets[idx].greenSum * factor
            sumB += buckets[idx].blueSum * factor
        }
        guard totalWeight > 0 else {
            return nil
        }

        let dominantHSB = rgbToHSB(r: sumR / totalWeight, g: sumG / totalWeight, b: sumB / totalWeight)
        return clampForHeaderContrast(hue: dominantHSB.hue, saturation: dominantHSB.saturation, brightness: dominantHSB.brightness)
    }

    /// Draws `image` into an offscreen 16×16 premultiplied sRGB RGBA byte buffer.
    /// - Parameter image: Source application icon to rasterize.
    /// - Returns: 1024-byte RGBA buffer (`16 * 16 * 4`), or `nil` if the CoreGraphics context cannot be created.
    private func renderSampleBitmap(from image: NSImage) -> [UInt8]? {
        let dim = Self.sampleDimension
        let bytesPerRow = dim * 4
        var buffer = [UInt8](repeating: 0, count: dim * bytesPerRow)

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &buffer,
                  width: dim,
                  height: dim,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.interpolationQuality = .medium
        let targetRect = CGRect(x: 0, y: 0, width: dim, height: dim)
        var proposedRect = NSRect(x: 0, y: 0, width: 64, height: 64)
        if let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) {
            ctx.draw(cgImage, in: targetRect)
        } else {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            image.draw(in: targetRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSGraphicsContext.restoreGraphicsState()
        }
        return buffer
    }

    /// Clamps hue/saturation/brightness into a refined macOS card-header palette that preserves white-text legibility.
    /// - Parameters:
    ///   - hue: Dominant hue in `[0, 1)`.
    ///   - saturation: Sampled saturation in `[0, 1]`.
    ///   - brightness: Sampled brightness in `[0, 1]`.
    /// - Returns: sRGB `NSColor` clamped against muddy low-saturation, overly harsh neon, and low white-text contrast.
    private func clampForHeaderContrast(hue: CGFloat, saturation: CGFloat, brightness: CGFloat) -> NSColor {
        let clampedSaturation = min(max(saturation, 0.50), 0.72)
        var clampedBrightness = min(max(brightness, 0.48), 0.70)

        // Bright perceptual hues (yellow, lime, cyan) need lower HSB brightness to meet WCAG AA contrast with white text.
        var rgb = hsbToRGB(h: hue, s: clampedSaturation, b: clampedBrightness)
        let luminance = relativeLuminance(r: rgb.r, g: rgb.g, b: rgb.b)

        if luminance > Self.maxHeaderRelativeLuminance {
            var low: CGFloat = 0.36
            var high: CGFloat = clampedBrightness
            let adjustedSat = min(clampedSaturation + 0.06, 0.78)
            for _ in 0..<8 {
                let mid = (low + high) * 0.5
                let candidate = hsbToRGB(h: hue, s: adjustedSat, b: mid)
                if relativeLuminance(r: candidate.r, g: candidate.g, b: candidate.b) > Self.maxHeaderRelativeLuminance {
                    high = mid
                } else {
                    low = mid
                }
            }
            clampedBrightness = low
            rgb = hsbToRGB(h: hue, s: adjustedSat, b: clampedBrightness)
        } else if luminance < 0.05 {
            clampedBrightness = max(clampedBrightness, 0.54)
            rgb = hsbToRGB(h: hue, s: clampedSaturation, b: clampedBrightness)
        }

        return NSColor(srgbRed: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1.0)
    }

    /// Converts normalized sRGB channels in `[0, 1]` to HSB components in `[0, 1]`.
    /// - Parameters:
    ///   - r: Red channel in `[0, 1]`.
    ///   - g: Green channel in `[0, 1]`.
    ///   - b: Blue channel in `[0, 1]`.
    /// - Returns: Tuple of `(hue, saturation, brightness)`.
    private func rgbToHSB(r: CGFloat, g: CGFloat, b: CGFloat) -> (hue: CGFloat, saturation: CGFloat, brightness: CGFloat) {
        let maxVal = max(r, max(g, b))
        let minVal = min(r, min(g, b))
        let delta = maxVal - minVal

        let brightness = maxVal
        let saturation = maxVal > 0 ? (delta / maxVal) : 0

        var hue: CGFloat = 0
        if delta > 0 {
            if maxVal == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxVal == g {
                hue = ((b - r) / delta) + 2.0
            } else {
                hue = ((r - g) / delta) + 4.0
            }
            hue /= 6.0
            if hue < 0 { hue += 1.0 }
        }
        return (hue, saturation, brightness)
    }

    /// Converts HSB components in `[0, 1]` to normalized sRGB channels in `[0, 1]`.
    /// - Parameters:
    ///   - h: Hue in `[0, 1)`.
    ///   - s: Saturation in `[0, 1]`.
    ///   - b: Brightness in `[0, 1]`.
    /// - Returns: Tuple of `(r, g, b)` sRGB components.
    private func hsbToRGB(h: CGFloat, s: CGFloat, b: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let c = b * s
        let sector = h * 6.0
        let x = c * (1.0 - abs(sector.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = b - c

        let (r1, g1, b1): (CGFloat, CGFloat, CGFloat)
        switch sector {
        case 0..<1: (r1, g1, b1) = (c, x, 0)
        case 1..<2: (r1, g1, b1) = (x, c, 0)
        case 2..<3: (r1, g1, b1) = (0, c, x)
        case 3..<4: (r1, g1, b1) = (0, x, c)
        case 4..<5: (r1, g1, b1) = (x, 0, c)
        default: (r1, g1, b1) = (c, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }

    /// Computes WCAG 2.1 relative luminance for normalized sRGB channels to evaluate contrast against white text.
    /// - Parameters:
    ///   - r: Red channel in `[0, 1]`.
    ///   - g: Green channel in `[0, 1]`.
    ///   - b: Blue channel in `[0, 1]`.
    /// - Returns: Relative luminance in `[0, 1]`.
    private func relativeLuminance(r: CGFloat, g: CGFloat, b: CGFloat) -> CGFloat {
        func linearize(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? (channel / 12.92) : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    private func fallbackIcon(size: CGFloat, sizeKey: Int) -> NSImage {
        let cacheKey = "__clipjet.fallback__@\(sizeKey)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let config = NSImage.SymbolConfiguration(pointSize: size * 0.78, weight: .regular)
        let image: NSImage
        if let symbol = NSImage(systemSymbolName: Self.fallbackSymbolName, accessibilityDescription: "Clipboard")?
            .withSymbolConfiguration(config) {
            image = resize(symbol, to: size, preserveAspectRatio: true)
            image.isTemplate = true
        } else {
            image = NSImage(size: NSSize(width: size, height: size))
        }

        cache.setObject(image, forKey: cacheKey)
        return image
    }

    /// Renders `source` lazily into a `size×size` image so AppKit draws at the active display scale factor.
    private func resize(_ source: NSImage, to size: CGFloat, preserveAspectRatio: Bool = false) -> NSImage {
        let targetSize = NSSize(width: size, height: size)
        let resized = NSImage(size: targetSize, flipped: false) { dstRect in
            NSGraphicsContext.current?.imageInterpolation = .high
            let drawRect: NSRect
            if preserveAspectRatio, source.size.width > 0, source.size.height > 0 {
                // Center non-square SF Symbols inside the square target bounds without stretching.
                let scale = min(dstRect.width / source.size.width, dstRect.height / source.size.height)
                let width = source.size.width * scale
                let height = source.size.height * scale
                drawRect = NSRect(
                    x: dstRect.midX - width / 2,
                    y: dstRect.midY - height / 2,
                    width: width,
                    height: height
                )
            } else {
                drawRect = dstRect
            }
            source.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            return true
        }
        resized.isTemplate = source.isTemplate
        return resized
    }
}
