import AppKit
import Combine
import ScreenCaptureKit

@MainActor
final class PluginPreviewStore: ObservableObject {
    private let worker = DispatchQueue(label: "StageInsert.preview", qos: .utility)
    private var images: [UInt64: CGImage] = [:]
    private var order: [UInt64] = []
    private var generations: [UInt64: UUID] = [:]
    private var bytes = 0

    private var enabled: Bool { UserDefaults.standard.object(forKey: "rack.showPreviews") as? Bool ?? true }
    private var enhanced: Bool { UserDefaults.standard.bool(forKey: "rack.allowScreenCapturePreviews") }

    func image(_ id: UInt64) -> CGImage? {
        guard let image = images[id] else { return nil }
        if order.last != id {
            order.removeAll { $0 == id }
            order.append(id)
        }
        return image
    }

    func invalidate(_ id: UInt64) {
        generations[id] = nil
        guard let image = images.removeValue(forKey: id) else { return }
        bytes -= image.bytesPerRow * image.height
        order.removeAll { $0 == id }
        objectWillChange.send()
    }

    func copy(_ source: Slot?, to target: Slot?) {
        guard let source, let target, let frame = image(source.instanceID) else { return }
        store(frame, target.instanceID)
    }

    private func store(_ image: CGImage, _ id: UInt64) {
        invalidate(id)
        images[id] = image
        order.append(id)
        bytes += image.bytesPerRow * image.height
        while order.count > 128 || bytes > 32 * 1024 * 1024 { invalidate(order[0]) }
        objectWillChange.send()
    }

    func capture(_ id: UInt64, host: NSView, completion: @escaping () -> Void) {
        guard enabled, let panel = host.window, panel.isVisible, !host.isHiddenOrHasHiddenAncestor,
              !host.visibleRect.isEmpty, panel.windowNumber > 0 else { completion(); return }
        host.layoutSubtreeIfNeeded()
        let rect = host.bounds
        let pixels = host.convertToBacking(rect)
        guard rect.width > 0, rect.height > 0, pixels.width <= 8192, pixels.height <= 8192,
              pixels.width * pixels.height <= 12_000_000 else { completion(); return }
        host.displayIfNeeded()
        let token = UUID()
        generations[id] = token
        let native = snapshot(host, rect)
        let allowGPU = enhanced
        let number = panel.windowNumber
        let region = host.convert(rect, to: nil)
        let size = panel.frame.size
        let deadline = ContinuousClock.now + .milliseconds(250)
        if !allowGPU { completion() }
        Task { [weak panel] in
            defer {
                if generations[id] == token { generations[id] = nil }
                if allowGPU { completion() }
            }
            var frame = await thumbnail(native)
            if frame == nil, generations[id] == token, allowGPU, enabled, enhanced,
               ContinuousClock.now < deadline, panel?.isVisible == true,
               let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
               let window = content.windows.first(where: { $0.windowID == number }),
               generations[id] == token, enabled, enhanced, ContinuousClock.now < deadline,
               panel?.isVisible == true, panel?.frame.size == size, panel?.windowNumber == number {
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                config.sourceRect = CGRect(x: region.minX, y: size.height - region.maxY,
                                           width: region.width, height: region.height)
                let scale = min(512 / region.width, 288 / region.height)
                config.width = max(1, Int(region.width * scale))
                config.height = max(1, Int(region.height * scale))
                let shot = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                if enabled && enhanced { frame = await thumbnail(shot) }
            }
            if generations[id] == token, let frame { store(frame, id) }
        }
    }

    private func snapshot(_ host: NSView, _ rect: CGRect) -> CGImage? {
        if let bitmap = host.bitmapImageRepForCachingDisplay(in: rect) {
            host.cacheDisplay(in: rect, to: bitmap)
            if let image = bitmap.cgImage { return image }
        }
        guard let layer = host.layer, let context = Self.context(Int(rect.width), Int(rect.height)) else { return nil }
        layer.render(in: context)
        return context.makeImage()
    }

    private nonisolated static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private func thumbnail(_ image: CGImage?) async -> CGImage? {
        guard let image else { return nil }
        return await withCheckedContinuation { result in
            worker.async { result.resume(returning: Self.process(image)) }
        }
    }

    private nonisolated static func process(_ image: CGImage) -> CGImage? {
        let scale = min(1, 512 / Double(image.width), 288 / Double(image.height))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let out = context(w, h), let probe = context(32, 18), let data = probe.data else { return nil }
        out.interpolationQuality = .high
        out.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let small = out.makeImage() else { return nil }
        probe.draw(small, in: CGRect(x: 0, y: 0, width: 32, height: 18))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, squares = 0.0, count = 0.0
        for i in stride(from: 0, to: 32 * 18 * 4, by: 4) where pixels[i+3] >= 128 {
            let y = 0.213 * Double(pixels[i]) + 0.715 * Double(pixels[i+1]) + 0.072 * Double(pixels[i+2])
            sum += y
            squares += y * y
            count += 1
        }
        guard count >= 144, sum / count > 4, squares / count - pow(sum / count, 2) > 9 else { return nil }
        return small
    }
}
