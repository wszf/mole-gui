#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconSetDir = rootDir
    .appendingPathComponent("Sources/MoleGUIApp/Resources/Assets.xcassets/AppIcon.appiconset")
let accentDir = rootDir
    .appendingPathComponent("Sources/MoleGUIApp/Resources/Assets.xcassets/AccentColor.colorset")
let assetsDir = rootDir
    .appendingPathComponent("Sources/MoleGUIApp/Resources/Assets.xcassets")

try FileManager.default.createDirectory(at: iconSetDir, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: accentDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> NSImage {
    let s = CGFloat(size)
    let image = NSImage(size: NSSize(width: s, height: s))
    image.lockFocus()
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        image.unlockFocus()
        return image
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    let inset = s * 0.08
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = rect.width * 0.225
    let squirclePath = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    // Soft outer shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.015), blur: s * 0.04, color: NSColor(calibratedRed: 0.03, green: 0.01, blue: 0.12, alpha: 0.45).cgColor)
    ctx.addPath(squirclePath)
    ctx.setFillColor(NSColor(calibratedRed: 0.11, green: 0.10, blue: 0.42, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for internal gradients & highlights
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    // Deep indigo to electric violet diagonal gradient (DESIGN.md palette)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bgColors = [
        NSColor(calibratedRed: 0.07, green: 0.04, blue: 0.22, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.216, green: 0.227, blue: 0.667, alpha: 1.0).cgColor, // #373AAA
        NSColor(calibratedRed: 0.424, green: 0.388, blue: 1.0, alpha: 1.0).cgColor     // #6C63FF
    ] as CFArray
    let bgLocations: [CGFloat] = [0.0, 0.55, 1.0]
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: bgLocations) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: rect.minX, y: rect.minY),
            end: CGPoint(x: rect.maxX, y: rect.maxY),
            options: []
        )
    }

    // Subtle radial cyan glow at top-right
    let glowColors = [
        NSColor(calibratedRed: 0.239, green: 0.839, blue: 0.961, alpha: 0.35).cgColor, // #3DD6F5
        NSColor(calibratedRed: 0.239, green: 0.839, blue: 0.961, alpha: 0.0).cgColor
    ] as CFArray
    if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glowGrad,
            startCenter: CGPoint(x: rect.maxX * 0.82, y: rect.maxY * 0.82),
            startRadius: 0,
            endCenter: CGPoint(x: rect.maxX * 0.82, y: rect.maxY * 0.82),
            endRadius: rect.width * 0.65,
            options: []
        )
    }

    // Subtle inner ring track
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    let ringRadius = rect.width * 0.32
    let lineWidth = rect.width * 0.085

    ctx.saveGState()
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.14).cgColor)
    ctx.setLineWidth(lineWidth)
    ctx.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // Glowing cyan-to-white progress arc (270 degrees)
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: s * 0.035, color: NSColor(calibratedRed: 0.239, green: 0.839, blue: 0.961, alpha: 0.75).cgColor)
    let arcPath = CGMutablePath()
    arcPath.addArc(center: center, radius: ringRadius, startAngle: .pi * 0.5, endAngle: -.pi * 0.92, clockwise: true)
    let strokedArc = arcPath.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 10)
    ctx.addPath(strokedArc)
    ctx.clip()
    let arcColors = [
        NSColor(calibratedRed: 0.239, green: 0.839, blue: 0.961, alpha: 1.0).cgColor, // #3DD6F5
        NSColor(calibratedRed: 0.76, green: 0.95, blue: 1.0, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.424, green: 0.388, blue: 1.0, alpha: 1.0).cgColor
    ] as CFArray
    if let arcGrad = CGGradient(colorsSpace: colorSpace, colors: arcColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(
            arcGrad,
            start: CGPoint(x: rect.minX, y: rect.maxY),
            end: CGPoint(x: rect.maxX, y: rect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Four-point clean sparkle star in the center + small satellite sparkle
    func drawSparkle(at pt: CGPoint, radius r: CGFloat, color: NSColor) {
        let p = CGMutablePath()
        let inner = r * 0.24
        p.move(to: CGPoint(x: pt.x, y: pt.y + r))
        p.addQuadCurve(to: CGPoint(x: pt.x + r, y: pt.y), control: CGPoint(x: pt.x + inner, y: pt.y + inner))
        p.addQuadCurve(to: CGPoint(x: pt.x, y: pt.y - r), control: CGPoint(x: pt.x + inner, y: pt.y - inner))
        p.addQuadCurve(to: CGPoint(x: pt.x - r, y: pt.y), control: CGPoint(x: pt.x - inner, y: pt.y - inner))
        p.addQuadCurve(to: CGPoint(x: pt.x, y: pt.y + r), control: CGPoint(x: pt.x - inner, y: pt.y + inner))
        p.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: r * 0.35, color: NSColor.white.withAlphaComponent(0.6).cgColor)
        ctx.addPath(p)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    drawSparkle(at: CGPoint(x: center.x - rect.width * 0.02, y: center.y - rect.width * 0.01), radius: rect.width * 0.165, color: .white)
    drawSparkle(at: CGPoint(x: center.x + rect.width * 0.125, y: center.y + rect.width * 0.125), radius: rect.width * 0.068, color: NSColor(calibratedRed: 0.72, green: 0.96, blue: 1.0, alpha: 0.95))

    // Crisp 1px-ish inner glass rim
    ctx.addPath(squirclePath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
    ctx.setLineWidth(max(1.5, s * 0.008))
    ctx.strokePath()

    ctx.restoreGState()
    image.unlockFocus()
    return image
}

func savePNG(_ image: NSImage, to url: URL, pixelSize: Int) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "IconGen", code: 1)
    }
    rep.size = NSSize(width: pixelSize, height: pixelSize)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "IconGen", code: 2)
    }
    try data.write(to: url)
}

let specs: [(name: String, pts: String, scale: String, px: Int)] = [
    ("icon_16x16.png", "16x16", "1x", 16),
    ("icon_16x16@2x.png", "16x16", "2x", 32),
    ("icon_32x32.png", "32x32", "1x", 32),
    ("icon_32x32@2x.png", "32x32", "2x", 64),
    ("icon_128x128.png", "128x128", "1x", 128),
    ("icon_128x128@2x.png", "128x128", "2x", 256),
    ("icon_256x256.png", "256x256", "1x", 256),
    ("icon_256x256@2x.png", "256x256", "2x", 512),
    ("icon_512x512.png", "512x512", "1x", 512),
    ("icon_512x512@2x.png", "512x512", "2x", 1024),
]

let master = renderIcon(size: 1024)
var entries: [[String: String]] = []
for spec in specs {
    try savePNG(master, to: iconSetDir.appendingPathComponent(spec.name), pixelSize: spec.px)
    entries.append([
        "filename": spec.name,
        "idiom": "mac",
        "scale": spec.scale,
        "size": spec.pts,
    ])
}

let appIconContents: [String: Any] = [
    "images": entries,
    "info": ["author": "xcode", "version": 1],
]
let appIconJSON = try JSONSerialization.data(withJSONObject: appIconContents, options: [.prettyPrinted, .sortedKeys])
try appIconJSON.write(to: iconSetDir.appendingPathComponent("Contents.json"))

let rootContents = """
{
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try rootContents.write(to: assetsDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

let accentContents = """
{
  "colors" : [
    {
      "color" : {
        "color-space" : "srgb",
        "components" : {
          "alpha" : "1.000",
          "blue" : "0.902",
          "green" : "0.329",
          "red" : "0.357"
        }
      },
      "idiom" : "universal"
    },
    {
      "appearances" : [
        {
          "appearance" : "luminosity",
          "value" : "dark"
        }
      ],
      "color" : {
        "color-space" : "srgb",
        "components" : {
          "alpha" : "1.000",
          "blue" : "1.000",
          "green" : "0.388",
          "red" : "0.424"
        }
      },
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}
"""
try accentContents.write(to: accentDir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Generated MoleGUI AppIcon and AccentColor assets.")
