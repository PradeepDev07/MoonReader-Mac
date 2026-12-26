import AppKit
import CoreGraphics
import Foundation

struct IconSpec {
    let filename: String
    let points: Int
    let scale: Int
    let icnsTag: String
    var pixels: Int { points * scale }
}

let specs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", points: 16, scale: 1, icnsTag: "icp4"),
    IconSpec(filename: "icon_16x16@2x.png", points: 16, scale: 2, icnsTag: "ic11"),
    IconSpec(filename: "icon_32x32.png", points: 32, scale: 1, icnsTag: "icp5"),
    IconSpec(filename: "icon_32x32@2x.png", points: 32, scale: 2, icnsTag: "ic12"),
    IconSpec(filename: "icon_128x128.png", points: 128, scale: 1, icnsTag: "ic07"),
    IconSpec(filename: "icon_128x128@2x.png", points: 128, scale: 2, icnsTag: "ic13"),
    IconSpec(filename: "icon_256x256.png", points: 256, scale: 1, icnsTag: "ic08"),
    IconSpec(filename: "icon_256x256@2x.png", points: 256, scale: 2, icnsTag: "ic14"),
    IconSpec(filename: "icon_512x512.png", points: 512, scale: 1, icnsTag: "ic09"),
    IconSpec(filename: "icon_512x512@2x.png", points: 512, scale: 2, icnsTag: "ic10"),
]

func renderIcon(spec: IconSpec) -> Data? {
    let pixels = spec.pixels
    let s = CGFloat(pixels)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.current = context
    let cg = context.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // macOS app icon safe margin (~100/1024 inset -> 824/1024 squircle tile)
    let inset = s * (100.0 / 1024.0)
    let tileRect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let cornerRadius = tileRect.width * 0.2237
    let tilePath = NSBezierPath(roundedRect: tileRect, xRadius: cornerRadius, yRadius: cornerRadius)

    // Soft outer drop shadow
    cg.saveGState()
    let shadow = NSShadow()
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.018)
    shadow.shadowBlurRadius = s * 0.036
    shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.42)
    shadow.set()
    NSColor(calibratedRed: 0.07, green: 0.11, blue: 0.24, alpha: 1.0).setFill()
    tilePath.fill()
    cg.restoreGState()

    // Clip to macOS squircle tile
    cg.saveGState()
    tilePath.addClip()

    // Deep midnight-indigo background gradient
    let bgGradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.21, alpha: 1.0),
        NSColor(calibratedRed: 0.10, green: 0.17, blue: 0.37, alpha: 1.0),
        NSColor(calibratedRed: 0.15, green: 0.26, blue: 0.52, alpha: 1.0),
    ])!
    bgGradient.draw(in: tileRect, angle: 115)

    // Subtle warm moonlight radial glow behind the moon & book
    let glowCenter = CGPoint(x: s * 0.48, y: s * 0.63)
    if let glow = NSGradient(colors: [
        NSColor(calibratedRed: 1.0, green: 0.87, blue: 0.50, alpha: 0.22),
        NSColor(calibratedRed: 0.45, green: 0.62, blue: 0.98, alpha: 0.05),
        NSColor.clear,
    ]) {
        glow.draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: s * 0.38, options: [])
    }

    // Subtle stars (only drawn at >= 64px for crispness)
    if pixels >= 64 {
        let stars: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (0.24, 0.74, 0.010, 0.75),
            (0.74, 0.76, 0.008, 0.65),
            (0.78, 0.63, 0.012, 0.80),
            (0.22, 0.59, 0.007, 0.55),
        ]
        for (nx, ny, nr, alpha) in stars {
            let r = s * nr
            let rect = CGRect(x: s * nx - r, y: s * ny - r, width: r * 2, height: r * 2)
            NSColor(calibratedRed: 1.0, green: 0.95, blue: 0.78, alpha: alpha).setFill()
            NSBezierPath(ovalIn: rect).fill()
        }
    }

    // Luminous Crescent Moon using a transparency layer + .clear cutout
    let moonCenter = CGPoint(x: s * 0.50, y: s * 0.64)
    let moonRadius = s * 0.185
    let outerCircleRect = CGRect(
        x: moonCenter.x - moonRadius,
        y: moonCenter.y - moonRadius,
        width: moonRadius * 2,
        height: moonRadius * 2
    )
    let outerCircle = NSBezierPath(ovalIn: outerCircleRect)

    let cutoutCenter = CGPoint(x: moonCenter.x + moonRadius * 0.42, y: moonCenter.y + moonRadius * 0.24)
    let cutoutRadius = moonRadius * 0.82
    let cutoutCircle = NSBezierPath(ovalIn: CGRect(
        x: cutoutCenter.x - cutoutRadius,
        y: cutoutCenter.y - cutoutRadius,
        width: cutoutRadius * 2,
        height: cutoutRadius * 2
    ))

    cg.saveGState()
    cg.setShadow(
        offset: CGSize(width: 0, height: 0),
        blur: s * 0.045,
        color: NSColor(calibratedRed: 1.0, green: 0.82, blue: 0.35, alpha: 0.55).cgColor
    )
    cg.beginTransparencyLayer(auxiliaryInfo: nil)

    cg.saveGState()
    outerCircle.addClip()
    let moonGradient = NSGradient(colors: [
        NSColor(calibratedRed: 1.00, green: 0.95, blue: 0.74, alpha: 1.0),
        NSColor(calibratedRed: 0.97, green: 0.73, blue: 0.28, alpha: 1.0),
    ])!
    moonGradient.draw(in: outerCircleRect, angle: -45)
    cg.restoreGState()

    cg.saveGState()
    cg.setBlendMode(.clear)
    NSColor.black.setFill()
    cutoutCircle.fill()
    cg.restoreGState()

    cg.endTransparencyLayer()
    cg.restoreGState()

    // Open Book resting cleanly in the lower half
    let spineX = s * 0.50
    let bookBottomY = s * 0.22
    let bookTopY = s * 0.45
    let halfWidth = s * 0.26
    let lift = s * 0.040

    // Cover backing under the pages
    let coverPath = NSBezierPath()
    coverPath.move(to: CGPoint(x: spineX, y: bookBottomY - s * 0.024))
    coverPath.curve(
        to: CGPoint(x: spineX - halfWidth - s * 0.020, y: bookBottomY + lift * 0.32),
        controlPoint1: CGPoint(x: spineX - halfWidth * 0.45, y: bookBottomY - s * 0.022),
        controlPoint2: CGPoint(x: spineX - halfWidth * 0.85, y: bookBottomY + lift * 0.08)
    )
    coverPath.line(to: CGPoint(x: spineX - halfWidth - s * 0.020, y: bookTopY + lift * 0.22))
    coverPath.line(to: CGPoint(x: spineX + halfWidth + s * 0.020, y: bookTopY + lift * 0.22))
    coverPath.line(to: CGPoint(x: spineX + halfWidth + s * 0.020, y: bookBottomY + lift * 0.32))
    coverPath.curve(
        to: CGPoint(x: spineX, y: bookBottomY - s * 0.024),
        controlPoint1: CGPoint(x: spineX + halfWidth * 0.85, y: bookBottomY + lift * 0.08),
        controlPoint2: CGPoint(x: spineX + halfWidth * 0.45, y: bookBottomY - s * 0.022)
    )
    coverPath.close()

    cg.saveGState()
    let bookShadow = NSShadow()
    bookShadow.shadowOffset = NSSize(width: 0, height: -s * 0.015)
    bookShadow.shadowBlurRadius = s * 0.032
    bookShadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.48)
    bookShadow.set()
    NSColor(calibratedRed: 0.22, green: 0.36, blue: 0.64, alpha: 1.0).setFill()
    coverPath.fill()
    cg.restoreGState()

    // Left Page
    let leftPage = NSBezierPath()
    leftPage.move(to: CGPoint(x: spineX, y: bookBottomY))
    leftPage.curve(
        to: CGPoint(x: spineX - halfWidth, y: bookBottomY + lift),
        controlPoint1: CGPoint(x: spineX - halfWidth * 0.38, y: bookBottomY + lift * 1.15),
        controlPoint2: CGPoint(x: spineX - halfWidth * 0.72, y: bookBottomY + lift * 1.15)
    )
    leftPage.line(to: CGPoint(x: spineX - halfWidth, y: bookTopY + lift))
    leftPage.curve(
        to: CGPoint(x: spineX, y: bookTopY),
        controlPoint1: CGPoint(x: spineX - halfWidth * 0.72, y: bookTopY + lift * 1.15),
        controlPoint2: CGPoint(x: spineX - halfWidth * 0.38, y: bookTopY + lift * 1.15)
    )
    leftPage.close()

    let leftGradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.99, green: 0.98, blue: 0.94, alpha: 1.0),
        NSColor(calibratedRed: 0.92, green: 0.89, blue: 0.83, alpha: 1.0),
    ])!
    leftGradient.draw(in: leftPage, angle: 0)

    // Right Page
    let rightPage = NSBezierPath()
    rightPage.move(to: CGPoint(x: spineX, y: bookBottomY))
    rightPage.curve(
        to: CGPoint(x: spineX + halfWidth, y: bookBottomY + lift),
        controlPoint1: CGPoint(x: spineX + halfWidth * 0.38, y: bookBottomY + lift * 1.15),
        controlPoint2: CGPoint(x: spineX + halfWidth * 0.72, y: bookBottomY + lift * 1.15)
    )
    rightPage.line(to: CGPoint(x: spineX + halfWidth, y: bookTopY + lift))
    rightPage.curve(
        to: CGPoint(x: spineX, y: bookTopY),
        controlPoint1: CGPoint(x: spineX + halfWidth * 0.72, y: bookTopY + lift * 1.15),
        controlPoint2: CGPoint(x: spineX + halfWidth * 0.38, y: bookTopY + lift * 1.15)
    )
    rightPage.close()

    let rightGradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.91, green: 0.88, blue: 0.82, alpha: 1.0),
        NSColor(calibratedRed: 0.99, green: 0.98, blue: 0.95, alpha: 1.0),
    ])!
    rightGradient.draw(in: rightPage, angle: 0)

    // Subtle page text lines (for crisp reader identity at >= 128px)
    if pixels >= 128 {
        NSColor(calibratedRed: 0.52, green: 0.55, blue: 0.62, alpha: 0.28).setStroke()
        let lineWidth = max(1.0, s * 0.008)
        let steps = 8
        func pageArch(_ t: CGFloat) -> CGFloat {
            lift * (1.0 - pow(1.0 - t, 1.7))
        }
        for row in 0..<4 {
            let yBase = bookTopY - s * 0.045 - CGFloat(row) * s * 0.036

            let leftLine = NSBezierPath()
            for step in 0...steps {
                let t = 0.16 + (0.78 - 0.16) * (CGFloat(step) / CGFloat(steps))
                let pt = CGPoint(x: spineX - halfWidth * t, y: yBase + pageArch(t))
                if step == 0 { leftLine.move(to: pt) } else { leftLine.line(to: pt) }
            }
            leftLine.lineWidth = lineWidth
            leftLine.lineCapStyle = .round
            leftLine.stroke()

            let rightEndT: CGFloat = (row == 3) ? 0.54 : 0.78
            let rightLine = NSBezierPath()
            for step in 0...steps {
                let t = 0.16 + (rightEndT - 0.16) * (CGFloat(step) / CGFloat(steps))
                let pt = CGPoint(x: spineX + halfWidth * t, y: yBase + pageArch(t))
                if step == 0 { rightLine.move(to: pt) } else { rightLine.line(to: pt) }
            }
            rightLine.lineWidth = lineWidth
            rightLine.lineCapStyle = .round
            rightLine.stroke()
        }
    }

    // Center spine crease
    let spineLine = NSBezierPath()
    spineLine.move(to: CGPoint(x: spineX, y: bookBottomY))
    spineLine.line(to: CGPoint(x: spineX, y: bookTopY))
    spineLine.lineWidth = max(1.0, s * 0.006)
    NSColor(calibratedRed: 0.54, green: 0.51, blue: 0.47, alpha: 0.48).setStroke()
    spineLine.stroke()

    // Coral bookmark ribbon peeking from right page bottom
    let ribbonX = spineX + halfWidth * 0.38
    let ribbonPath = NSBezierPath()
    ribbonPath.move(to: CGPoint(x: ribbonX, y: bookBottomY + lift * 0.82))
    ribbonPath.line(to: CGPoint(x: ribbonX + s * 0.042, y: bookBottomY + lift * 0.82))
    ribbonPath.line(to: CGPoint(x: ribbonX + s * 0.042, y: bookBottomY - s * 0.056))
    ribbonPath.line(to: CGPoint(x: ribbonX + s * 0.021, y: bookBottomY - s * 0.032))
    ribbonPath.line(to: CGPoint(x: ribbonX, y: bookBottomY - s * 0.056))
    ribbonPath.close()
    NSColor(calibratedRed: 0.93, green: 0.41, blue: 0.27, alpha: 1.0).setFill()
    ribbonPath.fill()

    // Crisp subtle inner bezel highlight on squircle tile
    NSColor(calibratedWhite: 1.0, alpha: 0.14).setStroke()
    tilePath.lineWidth = max(1.0, s * 0.004)
    tilePath.stroke()

    cg.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    rep.size = NSSize(width: spec.points, height: spec.points)
    return rep.representation(using: .png, properties: [:])
}

func appendBigEndianUInt32(_ value: UInt32, to data: inout Data) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

let args = CommandLine.arguments
guard args.count == 2 else {
    fputs("Usage: swift generate-app-icon.swift <output.iconset|output.icns>\n", stderr)
    exit(1)
}
let outPath = args[1]

if outPath.hasSuffix(".icns") {
    var chunks = Data()
    for spec in specs {
        guard let png = renderIcon(spec: spec) else {
            fputs("Failed to render \(spec.filename)\n", stderr)
            exit(1)
        }
        guard let tagBytes = spec.icnsTag.data(using: .ascii), tagBytes.count == 4 else {
            fputs("Invalid icns tag \(spec.icnsTag)\n", stderr)
            exit(1)
        }
        chunks.append(tagBytes)
        appendBigEndianUInt32(UInt32(8 + png.count), to: &chunks)
        chunks.append(png)
    }

    var icns = Data("icns".utf8)
    appendBigEndianUInt32(UInt32(8 + chunks.count), to: &icns)
    icns.append(chunks)

    let outURL = URL(fileURLWithPath: outPath)
    try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try icns.write(to: outURL)
    print("Generated \(outURL.path) (\(icns.count) bytes)")
} else {
    let iconsetURL = URL(fileURLWithPath: outPath, isDirectory: true)
    try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

    for spec in specs {
        guard let data = renderIcon(spec: spec) else {
            fputs("Failed to render \(spec.filename)\n", stderr)
            exit(1)
        }
        let outURL = iconsetURL.appendingPathComponent(spec.filename)
        try data.write(to: outURL)
    }
    print("Generated \(specs.count) iconset PNGs in \(iconsetURL.path)")
}
