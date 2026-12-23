import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Programmatic generator for the original ClipJet macOS `.icns` app icon.
/// Renders a 1024x1024 obsidian/indigo squircle housing a stacked clipboard-card deck
/// and a luminous speed-chevron emblem, then packages every required `.iconset` size.
enum ClipJetIconGenerator {
    /// Master canvas size in pixels (`icon_512x512@2x.png`).
    private static let masterSize = 1024

    /// Specification for a single image file inside an Apple `.iconset` directory.
    private struct IconVariant {
        let filename: String
        let pixelSize: Int
    }

    private static let variants: [IconVariant] = [
        IconVariant(filename: "icon_16x16.png", pixelSize: 16),
        IconVariant(filename: "icon_16x16@2x.png", pixelSize: 32),
        IconVariant(filename: "icon_32x32.png", pixelSize: 32),
        IconVariant(filename: "icon_32x32@2x.png", pixelSize: 64),
        IconVariant(filename: "icon_128x128.png", pixelSize: 128),
        IconVariant(filename: "icon_128x128@2x.png", pixelSize: 256),
        IconVariant(filename: "icon_256x256.png", pixelSize: 256),
        IconVariant(filename: "icon_256x256@2x.png", pixelSize: 512),
        IconVariant(filename: "icon_512x512.png", pixelSize: 512),
        IconVariant(filename: "icon_512x512@2x.png", pixelSize: 1024),
    ]

    /// Entry point that validates CLI arguments, renders all PNG variants, and invokes `iconutil`.
    /// - Parameter arguments: Command-line arguments where `arguments[1]` is the destination `.icns` path,
    ///   and optional `--master <png>` / `--preview <png>` flags override input or emit a 1024x1024 preview PNG.
    static func run(arguments: [String]) throws {
        guard arguments.count >= 2, !arguments[1].trimmingCharacters(in: .whitespaces).isEmpty else {
            fputs("Usage: swift scripts/generate-icon.swift <output-path.icns> [--master <master.png>] [--preview <preview.png>]\n", stderr)
            exit(1)
        }

        let outputURL = URL(fileURLWithPath: arguments[1]).standardizedFileURL
        var masterOverridePath: String?
        var previewOutPath: String?
        var argIndex = 2
        while argIndex < arguments.count {
            if arguments[argIndex] == "--master", argIndex + 1 < arguments.count {
                masterOverridePath = arguments[argIndex + 1]
                argIndex += 2
            } else if arguments[argIndex] == "--preview", argIndex + 1 < arguments.count {
                previewOutPath = arguments[argIndex + 1]
                argIndex += 2
            } else {
                argIndex += 1
            }
        }

        let fileManager = FileManager.default
        let tempRoot = fileManager.temporaryDirectory
            .appendingPathComponent("clipjet-icon-\(UUID().uuidString)", isDirectory: true)
        let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset", isDirectory: true)

        try fileManager.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
        defer {
            try? fileManager.removeItem(at: tempRoot)
        }

        let masterSourceURL = resolveMasterArtworkURL(scriptPath: arguments[0], overridePath: masterOverridePath)
        let masterImage: CGImage?
        if let masterSourceURL, let masked = renderMaskedMasterArtwork(from: masterSourceURL) {
            masterImage = masked
        } else {
            masterImage = renderMasterImage()
        }

        guard let masterImage else {
            throw NSError(
                domain: "ClipJetIconGenerator",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to render 1024x1024 master CGImage."]
            )
        }

        if let previewOutPath {
            let previewURL = URL(fileURLWithPath: previewOutPath).standardizedFileURL
            try fileManager.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try writePNG(image: masterImage, to: previewURL)
        }

        for variant in variants {
            let scaled = variant.pixelSize == masterSize
                ? masterImage
                : try downsample(image: masterImage, to: variant.pixelSize)
            let pngURL = iconsetURL.appendingPathComponent(variant.filename)
            try writePNG(image: scaled, to: pngURL)
        }

        let outputDir = outputURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: outputDir, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: outputURL.path) {
            try fileManager.removeItem(at: outputURL)
        }

        // Let Apple's iconutil pack the iconset into a multi-resolution .icns container.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(
                domain: "ClipJetIconGenerator",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "iconutil failed: \(errText.trimmingCharacters(in: .whitespacesAndNewlines))"]
            )
        }

        print("Generated \(outputURL.path)")
    }

    /// Resolves `Resources/AppIconMaster.png` relative to the script path or an explicit `--master` override.
    private static func resolveMasterArtworkURL(scriptPath: String, overridePath: String?) -> URL? {
        let fm = FileManager.default
        if let overridePath, !overridePath.isEmpty {
            let url = URL(fileURLWithPath: overridePath).standardizedFileURL
            return fm.fileExists(atPath: url.path) ? url : nil
        }
        let scriptURL = URL(fileURLWithPath: scriptPath).standardizedFileURL
        let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
        let candidate = repoRoot.appendingPathComponent("Resources/AppIconMaster.png")
        return fm.fileExists(atPath: candidate.path) ? candidate : nil
    }

    /// Composites the high-resolution master icon artwork inside Apple's standard 824x824 continuous squircle mask
    /// on a 1024x1024 transparent canvas with soft Dock grounding shadow and subtle top glass rim highlight.
    private static func renderMaskedMasterArtwork(from url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let rawImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let ctx = makeBitmapContext(size: masterSize) else {
            return nil
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        // Official macOS HIG app icon safe tile: 824x824 centered inside 1024x1024 transparent canvas.
        let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824)
        let squirclePath = makeSquirclePath(in: bodyRect, cornerRadius: 186)

        // Soft Apple-style bottom grounding shadow behind the squircle tile.
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -18),
            blur: 32,
            color: rgba(0.04, 0.06, 0.14, 0.30)
        )
        ctx.addPath(squirclePath)
        ctx.setFillColor(rgba(0.95, 0.96, 0.98, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        // Clip artwork to the continuous squircle with a gentle 4% optical crop to preserve generous minimalist breathing room.
        ctx.saveGState()
        ctx.addPath(squirclePath)
        ctx.clip()

        let srcW = CGFloat(rawImage.width)
        let srcH = CGFloat(rawImage.height)
        let insetRatio: CGFloat = 0.04
        let cropRect = CGRect(
            x: srcW * insetRatio,
            y: srcH * insetRatio,
            width: srcW * (1.0 - insetRatio * 2.0),
            height: srcH * (1.0 - insetRatio * 2.0)
        )
        let drawImage = rawImage.cropping(to: cropRect) ?? rawImage
        ctx.draw(drawImage, in: bodyRect)

        // Subtle inner rim + delicate dark hairline so both light and dark squircle tiles stay crisp on any wallpaper.
        ctx.addPath(makeSquirclePath(in: bodyRect.insetBy(dx: 2.0, dy: 2.0), cornerRadius: 184.0))
        ctx.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.45))
        ctx.setLineWidth(2.5)
        ctx.strokePath()
        ctx.addPath(makeSquirclePath(in: bodyRect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 185.25))
        ctx.setStrokeColor(rgba(0.0, 0.0, 0.0, 0.09))
        ctx.setLineWidth(1.5)
        ctx.strokePath()
        ctx.restoreGState()

        return ctx.makeImage()
    }

    /// Creates a deterministic RGBA CoreGraphics bitmap context independent of screen backing scale.
    private static func makeBitmapContext(size: Int) -> CGContext? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// Renders the full-resolution ClipJet icon artwork on a 1024x1024 transparent canvas.
    private static func renderMasterImage() -> CGImage? {
        guard let ctx = makeBitmapContext(size: masterSize) else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let canvas = CGFloat(masterSize)

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // macOS app-icon grid uses ~10% transparent padding around an 824x824 squircle body.
        let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824)
        let squirclePath = makeSquirclePath(in: bodyRect, cornerRadius: 186)

        // Outer soft drop shadow grounding the tile on the Dock.
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -20),
            blur: 38,
            color: rgba(0.02, 0.03, 0.10, 0.58)
        )
        ctx.addPath(squirclePath)
        ctx.setFillColor(rgba(0.05, 0.06, 0.14, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        // Clip interior artwork to the squircle silhouette.
        ctx.saveGState()
        ctx.addPath(squirclePath)
        ctx.clip()

        // Base dark obsidian-to-indigo diagonal background gradient.
        let bgColors = [
            rgba(0.04, 0.05, 0.11, 1.0),
            rgba(0.09, 0.10, 0.25, 1.0),
            rgba(0.16, 0.13, 0.38, 1.0),
        ] as CFArray
        if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.56, 1.0]) {
            ctx.drawLinearGradient(
                bgGradient,
                start: CGPoint(x: bodyRect.minX, y: bodyRect.minY),
                end: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }

        // Upper-right cyan-indigo radial halo.
        let topGlowColors = [
            rgba(0.22, 0.68, 1.00, 0.36),
            rgba(0.36, 0.34, 0.96, 0.12),
            rgba(0.06, 0.07, 0.16, 0.00),
        ] as CFArray
        if let topGlow = CGGradient(colorsSpace: colorSpace, colors: topGlowColors, locations: [0.0, 0.45, 1.0]) {
            ctx.drawRadialGradient(
                topGlow,
                startCenter: CGPoint(x: 720, y: 760),
                startRadius: 20,
                endCenter: CGPoint(x: 720, y: 760),
                endRadius: 480,
                options: []
            )
        }

        // Lower-left violet ambient bloom.
        let bottomGlowColors = [
            rgba(0.58, 0.30, 0.98, 0.28),
            rgba(0.24, 0.15, 0.55, 0.00),
        ] as CFArray
        if let bottomGlow = CGGradient(colorsSpace: colorSpace, colors: bottomGlowColors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                bottomGlow,
                startCenter: CGPoint(x: 280, y: 240),
                startRadius: 10,
                endCenter: CGPoint(x: 280, y: 240),
                endRadius: 420,
                options: []
            )
        }

        // Draw subtle stacked clipboard cards fanned behind the hero card.
        drawBackCard(in: ctx)
        drawMiddleCard(in: ctx, colorSpace: colorSpace)
        drawFrontClipboardCard(in: ctx, colorSpace: colorSpace)

        // Draw the luminous double-chevron "jet" emblem across the hero card.
        drawSpeedChevronEmblem(in: ctx, colorSpace: colorSpace)

        // Crisp inner bevel stroke along the squircle perimeter.
        ctx.addPath(squirclePath)
        ctx.setStrokeColor(rgba(0.70, 0.78, 1.00, 0.22))
        ctx.setLineWidth(4.0)
        ctx.strokePath()

        ctx.restoreGState()

        // Slight top-edge specular rim above the body edge.
        ctx.saveGState()
        let innerRimRect = bodyRect.insetBy(dx: 3, dy: 3)
        ctx.addPath(makeSquirclePath(in: innerRimRect, cornerRadius: 183))
        ctx.setStrokeColor(rgba(0.32, 0.44, 0.98, 0.20))
        ctx.setLineWidth(2.0)
        ctx.strokePath()
        ctx.restoreGState()

        _ = canvas
        return ctx.makeImage()
    }

    /// Returns a non-optional sRGB `CGColor` convenience value.
    private static func rgba(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1.0) -> CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// Builds a smooth continuous-corner squircle path approximating Apple's icon mask.
    private static func makeSquirclePath(in rect: CGRect, cornerRadius r: CGFloat) -> CGPath {
        // NSBezierPath rounded rects match macOS visual proportions closely with slight smoothing via cubic bends.
        let path = CGMutablePath()
        let x0 = rect.minX
        let x1 = rect.maxX
        let y0 = rect.minY
        let y1 = rect.maxY
        let k: CGFloat = r * 1.12
        let handle: CGFloat = r * 0.44

        path.move(to: CGPoint(x: x0 + k, y: y0))
        path.addLine(to: CGPoint(x: x1 - k, y: y0))
        path.addCurve(to: CGPoint(x: x1, y: y0 + k), control1: CGPoint(x: x1 - handle, y: y0), control2: CGPoint(x: x1, y: y0 + handle))
        path.addLine(to: CGPoint(x: x1, y: y1 - k))
        path.addCurve(to: CGPoint(x: x1 - k, y: y1), control1: CGPoint(x: x1, y: y1 - handle), control2: CGPoint(x: x1 - handle, y: y1))
        path.addLine(to: CGPoint(x: x0 + k, y: y1))
        path.addCurve(to: CGPoint(x: x0, y: y1 - k), control1: CGPoint(x: x0 + handle, y: y1), control2: CGPoint(x: x0, y: y1 - handle))
        path.addLine(to: CGPoint(x: x0, y: y0 + k))
        path.addCurve(to: CGPoint(x: x0 + k, y: y0), control1: CGPoint(x: x0, y: y0 + handle), control2: CGPoint(x: x0 + handle, y: y0))
        path.closeSubpath()
        return path
    }

    /// Draws the rear tilted card in the clipboard stack.
    private static func drawBackCard(in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 512, y: 500)
        ctx.rotate(by: -0.17)
        let cardRect = CGRect(x: -200, y: -230, width: 400, height: 470)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 46, cornerHeight: 46, transform: nil)

        ctx.setShadow(
            offset: CGSize(width: 0, height: -14),
            blur: 28,
            color: rgba(0.02, 0.02, 0.08, 0.45)
        )
        ctx.addPath(cardPath)
        ctx.setFillColor(rgba(0.22, 0.21, 0.52, 0.58))
        ctx.fillPath()

        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.addPath(cardPath)
        ctx.setStrokeColor(rgba(0.55, 0.52, 1.00, 0.30))
        ctx.setLineWidth(3.0)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Draws the middle card tilted slightly to the opposite side to convey layered depth.
    private static func drawMiddleCard(in ctx: CGContext, colorSpace: CGColorSpace) {
        ctx.saveGState()
        ctx.translateBy(x: 528, y: 506)
        ctx.rotate(by: 0.11)
        let cardRect = CGRect(x: -205, y: -238, width: 410, height: 486)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 46, cornerHeight: 46, transform: nil)

        ctx.setShadow(
            offset: CGSize(width: 0, height: -16),
            blur: 30,
            color: rgba(0.01, 0.02, 0.08, 0.52)
        )
        ctx.addPath(cardPath)
        ctx.clip()

        let midColors = [
            rgba(0.18, 0.26, 0.62, 0.80),
            rgba(0.26, 0.46, 0.90, 0.62),
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: midColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: cardRect.minX, y: cardRect.minY),
                end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.translateBy(x: 528, y: 506)
        ctx.rotate(by: 0.11)
        let outlinePath = CGPath(roundedRect: cardRect, cornerWidth: 46, cornerHeight: 46, transform: nil)
        ctx.addPath(outlinePath)
        ctx.setStrokeColor(rgba(0.46, 0.82, 1.00, 0.40))
        ctx.setLineWidth(3.0)
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// Draws the front frosted clipboard card with a metallic top clip bar and minimal content lines.
    private static func drawFrontClipboardCard(in ctx: CGContext, colorSpace: CGColorSpace) {
        let cardRect = CGRect(x: 304, y: 248, width: 416, height: 500)
        let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 48, cornerHeight: 48, transform: nil)

        // Elevated shadow underneath the foreground card.
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -20),
            blur: 36,
            color: rgba(0.01, 0.02, 0.09, 0.64)
        )
        ctx.addPath(cardPath)
        ctx.setFillColor(rgba(0.10, 0.13, 0.28, 0.94))
        ctx.fillPath()
        ctx.restoreGState()

        // Glass gradient fill inside the front card.
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.clip()

        let frontColors = [
            rgba(0.11, 0.14, 0.30, 0.96),
            rgba(0.17, 0.21, 0.44, 0.92),
            rgba(0.22, 0.29, 0.56, 0.90),
        ] as CFArray
        if let frontGrad = CGGradient(colorsSpace: colorSpace, colors: frontColors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(
                frontGrad,
                start: CGPoint(x: cardRect.minX, y: cardRect.minY),
                end: CGPoint(x: cardRect.maxX, y: cardRect.maxY),
                options: []
            )
        }

        // Faint subtle text bars near the top/bottom of the card for instant clipboard recognition.
        ctx.setFillColor(rgba(0.76, 0.85, 1.00, 0.18))
        let lines = [
            CGRect(x: 360, y: 618, width: 220, height: 18),
            CGRect(x: 360, y: 344, width: 280, height: 16),
            CGRect(x: 360, y: 306, width: 196, height: 16),
        ]
        for rect in lines {
            let linePath = CGPath(roundedRect: rect, cornerWidth: rect.height / 2, cornerHeight: rect.height / 2, transform: nil)
            ctx.addPath(linePath)
            ctx.fillPath()
        }
        ctx.restoreGState()

        // Crisp luminous card border.
        ctx.saveGState()
        ctx.addPath(cardPath)
        ctx.setStrokeColor(rgba(0.58, 0.80, 1.00, 0.50))
        ctx.setLineWidth(4.0)
        ctx.strokePath()
        ctx.restoreGState()

        // Top clipboard fastener clasp bar.
        let clipRect = CGRect(x: 416, y: 710, width: 192, height: 64)
        let clipPath = CGPath(roundedRect: clipRect, cornerWidth: 26, cornerHeight: 26, transform: nil)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -8),
            blur: 18,
            color: rgba(0.02, 0.04, 0.12, 0.55)
        )
        ctx.addPath(clipPath)
        ctx.setFillColor(rgba(0.22, 0.28, 0.54, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()
        let clipColors = [
            rgba(0.30, 0.44, 0.86, 1.0),
            rgba(0.56, 0.84, 1.00, 1.0),
        ] as CFArray
        if let clipGrad = CGGradient(colorsSpace: colorSpace, colors: clipColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                clipGrad,
                start: CGPoint(x: clipRect.midX, y: clipRect.minY),
                end: CGPoint(x: clipRect.midX, y: clipRect.maxY),
                options: []
            )
        }
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.setStrokeColor(rgba(0.88, 0.96, 1.00, 0.65))
        ctx.setLineWidth(2.5)
        ctx.strokePath()
        // Center indicator pill inside the clip bar.
        let slotRect = CGRect(x: 478, y: 734, width: 68, height: 14)
        ctx.addPath(CGPath(roundedRect: slotRect, cornerWidth: 7, cornerHeight: 7, transform: nil))
        ctx.setFillColor(rgba(0.08, 0.12, 0.28, 0.72))
        ctx.fillPath()
        ctx.restoreGState()
    }

    /// Draws a stylized glowing double speed chevron floating at the center of the foreground card.
    private static func drawSpeedChevronEmblem(in ctx: CGContext, colorSpace: CGColorSpace) {
        let primaryChevron = makeChevronPath(centerX: 546, centerY: 492, halfHeight: 92, width: 78, thickness: 40)
        let trailingChevron = makeChevronPath(centerX: 462, centerY: 492, halfHeight: 68, width: 58, thickness: 30)

        // Outer cyan glow pass behind the primary chevron.
        ctx.saveGState()
        ctx.setShadow(
            offset: .zero,
            blur: 32,
            color: rgba(0.22, 0.88, 1.00, 0.88)
        )
        ctx.addPath(primaryChevron)
        ctx.setFillColor(rgba(0.30, 0.86, 1.00, 1.0))
        ctx.fillPath()
        ctx.restoreGState()

        // Trailing secondary chevron with softer indigo-cyan opacity.
        ctx.saveGState()
        ctx.setShadow(
            offset: .zero,
            blur: 22,
            color: rgba(0.46, 0.44, 1.00, 0.70)
        )
        ctx.addPath(trailingChevron)
        ctx.clip()
        let trailColors = [
            rgba(0.56, 0.42, 1.00, 0.88),
            rgba(0.30, 0.84, 1.00, 0.94),
        ] as CFArray
        if let trailGrad = CGGradient(colorsSpace: colorSpace, colors: trailColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                trailGrad,
                start: CGPoint(x: 410, y: 420),
                end: CGPoint(x: 520, y: 560),
                options: []
            )
        }
        ctx.restoreGState()

        // Primary forward chevron gradient fill (electric cyan to luminous ice-white).
        ctx.saveGState()
        ctx.addPath(primaryChevron)
        ctx.clip()
        let leadColors = [
            rgba(0.24, 0.74, 1.00, 1.0),
            rgba(0.38, 0.95, 1.00, 1.0),
            rgba(0.92, 0.99, 1.00, 1.0),
        ] as CFArray
        if let leadGrad = CGGradient(colorsSpace: colorSpace, colors: leadColors, locations: [0.0, 0.58, 1.0]) {
            ctx.drawLinearGradient(
                leadGrad,
                start: CGPoint(x: 485, y: 400),
                end: CGPoint(x: 615, y: 585),
                options: []
            )
        }
        ctx.restoreGState()
    }

    /// Constructs a crisp forward-pointing rounded-join chevron polygon.
    private static func makeChevronPath(centerX: CGFloat, centerY: CGFloat, halfHeight: CGFloat, width: CGFloat, thickness: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let left = centerX - width * 0.55
        let tip = centerX + width * 0.45
        path.move(to: CGPoint(x: left, y: centerY + halfHeight))
        path.addLine(to: CGPoint(x: left + thickness, y: centerY + halfHeight))
        path.addLine(to: CGPoint(x: tip + thickness * 0.65, y: centerY))
        path.addLine(to: CGPoint(x: left + thickness, y: centerY - halfHeight))
        path.addLine(to: CGPoint(x: left, y: centerY - halfHeight))
        path.addLine(to: CGPoint(x: tip - thickness * 0.35, y: centerY))
        path.closeSubpath()
        return path
    }

    /// High-quality CoreGraphics downsample from the master image to an exact pixel dimension.
    private static func downsample(image: CGImage, to size: Int) throws -> CGImage {
        guard let ctx = makeBitmapContext(size: size) else {
            throw NSError(
                domain: "ClipJetIconGenerator",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap context for size \(size)."]
            )
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let scaled = ctx.makeImage() else {
            throw NSError(
                domain: "ClipJetIconGenerator",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Failed to produce downsampled CGImage for size \(size)."]
            )
        }
        return scaled
    }

    /// Encodes a `CGImage` directly to a PNG file using ImageIO.
    private static func writePNG(image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(
                domain: "ClipJetIconGenerator",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Failed to create PNG destination at \(url.path)."]
            )
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(
                domain: "ClipJetIconGenerator",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Failed to finalize PNG write at \(url.path)."]
            )
        }
    }
}

do {
    try ClipJetIconGenerator.run(arguments: CommandLine.arguments)
} catch {
    fputs("Error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
