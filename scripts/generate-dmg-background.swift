#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Usage: swift scripts/generate-dmg-background.swift <output-dir> [--signed]
// Writes dmg-background.png (660x400) and dmg-background@2x.png (1320x800).

let args = Array(CommandLine.arguments.dropFirst())
guard let outputDirArg = args.first else {
    fputs("Usage: generate-dmg-background.swift <output-dir> [--signed]\n", stderr)
    exit(2)
}
let isSigned = args.contains("--signed")
let outputDir = URL(fileURLWithPath: outputDirArg, isDirectory: true)
try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

let widthPt: CGFloat = 660
let heightPt: CGFloat = 400

func cgColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    CGColor(
        red: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: alpha
    )
}

func nsColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: alpha
    )
}

func render(scale: Int) throws -> Data {
    let pixelW = Int(widthPt) * scale
    let pixelH = Int(heightPt) * scale
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelW,
        pixelsHigh: pixelH,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw CocoaError(.coderInvalidValue)
    }
    rep.size = NSSize(width: widthPt, height: heightPt)

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw CocoaError(.coderInvalidValue)
    }
    NSGraphicsContext.current = nsCtx
    let ctx = nsCtx.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.setAllowsFontSmoothing(true)
    ctx.setShouldSmoothFonts(true)

    // 1. Matte graphite vertical gradient background (matches StageInsert icon palette)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    let bgColors = [cgColor(0x1E2025), cgColor(0x16171B)] as CFArray
    if let gradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: heightPt),
            end: CGPoint(x: 0, y: 0),
            options: []
        )
    }

    // Subtle top hairline
    ctx.setFillColor(cgColor(0x34373D, alpha: 0.7))
    ctx.fill(CGRect(x: 0, y: heightPt - 1, width: widthPt, height: 1))

    // Helper: convert top-down Y (Finder/dmgbuild coordinates) to CoreGraphics bottom-up Y
    func yCG(_ yTop: CGFloat) -> CGFloat { heightPt - yTop }

    // 2. Header text
    let titlePara = NSMutableParagraphStyle()
    titlePara.alignment = .center

    let titleAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 19, weight: .semibold),
        .foregroundColor: nsColor(0xE8EAEE),
        .paragraphStyle: titlePara,
        .kern: 0.3
    ]
    NSAttributedString(string: "StageInsert", attributes: titleAttr)
        .draw(in: CGRect(x: 0, y: yCG(56), width: widthPt, height: 26))

    let subAttr: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .regular),
        .foregroundColor: nsColor(0x8D94A0),
        .paragraphStyle: titlePara
    ]
    NSAttributedString(string: "Drag StageInsert to Applications to install", attributes: subAttr)
        .draw(in: CGRect(x: 0, y: yCG(80), width: widthPt, height: 18))

    // 3. Subtle drop-target frame around Applications icon + bottom label (icon centered at 475, 188)
    let targetWidth: CGFloat = 156
    let targetHeight: CGFloat = 176
    let targetTop: CGFloat = 112
    let targetRect = CGRect(
        x: 475 - targetWidth / 2,
        y: yCG(targetTop + targetHeight),
        width: targetWidth,
        height: targetHeight
    )
    let targetPath = CGPath(roundedRect: targetRect, cornerWidth: 24, cornerHeight: 24, transform: nil)
    ctx.saveGState()
    ctx.setFillColor(cgColor(0x131417, alpha: 0.55))
    ctx.addPath(targetPath)
    ctx.fillPath()
    ctx.setStrokeColor(cgColor(0x34373D, alpha: 0.95))
    ctx.setLineWidth(1.25)
    ctx.setLineDash(phase: 0, lengths: [6, 5])
    ctx.addPath(targetPath)
    ctx.strokePath()
    ctx.restoreGState()

    // 4. Clean pro-audio directional arrow between (185, 188) and (475, 188)
    let arrowY = yCG(188)
    let arrowStartX: CGFloat = 286
    let arrowEndX: CGFloat = 374
    let headSize: CGFloat = 11

    ctx.saveGState()
    ctx.setStrokeColor(cgColor(0x639B7D, alpha: 0.95))
    ctx.setLineWidth(2.5)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    ctx.beginPath()
    ctx.move(to: CGPoint(x: arrowStartX, y: arrowY))
    ctx.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
    ctx.move(to: CGPoint(x: arrowEndX - headSize, y: arrowY + headSize))
    ctx.addLine(to: CGPoint(x: arrowEndX, y: arrowY))
    ctx.addLine(to: CGPoint(x: arrowEndX - headSize, y: arrowY - headSize))
    ctx.strokePath()
    ctx.restoreGState()

    // 5. Footer hint for unsigned ad-hoc builds
    if !isSigned {
        let pillWidth: CGFloat = 520
        let pillHeight: CGFloat = 28
        let pillRect = CGRect(
            x: (widthPt - pillWidth) / 2,
            y: yCG(372),
            width: pillWidth,
            height: pillHeight
        )
        let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.setFillColor(cgColor(0x131417, alpha: 0.85))
        ctx.addPath(pillPath)
        ctx.fillPath()
        ctx.setStrokeColor(cgColor(0x2B2E35, alpha: 1.0))
        ctx.setLineWidth(1.0)
        ctx.addPath(pillPath)
        ctx.strokePath()

        let hintAttr: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: nsColor(0x8D94A0),
            .paragraphStyle: titlePara
        ]
        NSAttributedString(
            string: "Unsigned build · First launch: xattr -cr /Applications/StageInsert.app",
            attributes: hintAttr
        ).draw(in: CGRect(x: pillRect.minX, y: pillRect.minY + 6, width: pillRect.width, height: 16))
    }

    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw CocoaError(.coderInvalidValue)
    }
    return png
}

try render(scale: 1).write(to: outputDir.appendingPathComponent("dmg-background.png"))
try render(scale: 2).write(to: outputDir.appendingPathComponent("dmg-background@2x.png"))
