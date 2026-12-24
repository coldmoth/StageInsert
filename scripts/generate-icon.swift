#!/usr/bin/env swift
import AppKit
import CoreGraphics

let root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("App/Resources", isDirectory: true)
let files = FileManager.default
let temporary = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
let iconset = temporary.appendingPathComponent("StageInsert.iconset", isDirectory: true)
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? files.removeItem(at: temporary) }
try files.createDirectory(at: resources, withIntermediateDirectories: true)

func color(_ hex: UInt32) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func render(size: Int) throws -> Data {
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CocoaError(.coderInvalidValue) }
    context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)

    func fill(_ bounds: CGRect, radius: CGFloat, hex: UInt32) {
        context.setFillColor(color(hex))
        context.addPath(CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius,
                               transform: nil))
        context.fillPath()
    }

    fill(CGRect(x: 96, y: 96, width: 832, height: 832), radius: 190, hex: 0x34373D)
    fill(CGRect(x: 104, y: 104, width: 816, height: 816), radius: 182, hex: 0x1C1D20)

    for (index, lit) in [3, 5, 4].enumerated() {
        let x = CGFloat(258 + index * 180)
        fill(CGRect(x: x, y: 234, width: 148, height: 556), radius: 24, hex: 0x131417)
        fill(CGRect(x: x + 24, y: 668, width: 100, height: 58), radius: 10, hex: 0x545962)
        for segment in 0..<5 {
            let tint: UInt32 = segment >= lit ? 0x2F3339 : (segment == 4 ? 0xB28A4D : 0x639B7D)
            fill(CGRect(x: x + 24, y: CGFloat(286 + segment * 68), width: 100, height: 46),
                 radius: 6, hex: tint)
        }
    }

    guard let image = context.makeImage(),
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { throw CocoaError(.coderInvalidValue) }
    return png
}

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let name = "icon_\(points)x\(points)\(suffix).png"
        try render(size: points * scale).write(to: iconset.appendingPathComponent(name))
    }
}

let output = resources.appendingPathComponent("StageInsert.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
