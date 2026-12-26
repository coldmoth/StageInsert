import AppKit
import Combine
import ScreenCaptureKit

@MainActor
final class PluginPreviewStore: ObservableObject {
    private let worker = DispatchQueue(label: "StageInsert.preview", qos: .utility)
    private var images: [UInt64: CGImage] = [:]
    private var order: [UInt64] = []
    private var capturedIDs: Set<UInt64> = []
    private var generations: [UInt64: UUID] = [:]
    private var bytes = 0
    private var fallbackByIdentifier: [String: CGImage] = [:]
    private var fallbackOrder: [String] = []
    private var fallbackBytes = 0
    var onCapture: ((UInt64, CGImage) -> Void)?
    @Published private(set) var gpuCaptureRecommended = false
    @Published private(set) var screenCapturePermissionMissing = false
    @Published private(set) var lastCaptureDiagnostic: String?
    private var screenCaptureDeclinedInSession = false
    private var shareableContentTask: Task<SCShareableContent, Error>?

    private var enabled: Bool { UserDefaults.standard.object(forKey: "rack.showPreviews") as? Bool ?? true }
    private var enhanced: Bool { UserDefaults.standard.bool(forKey: "rack.allowScreenCapturePreviews") }

    func recheckScreenCapturePermission() {
        screenCapturePermissionMissing = screenCaptureDeclinedInSession || !CGPreflightScreenCaptureAccess()
    }

    @MainActor
    func requestScreenCapturePermission() {
        screenCaptureDeclinedInSession = false
        _ = CGRequestScreenCaptureAccess()
        screenCapturePermissionMissing = !CGPreflightScreenCaptureAccess()
    }

    func resetScreenCaptureDecline() {
        screenCaptureDeclinedInSession = false
        recheckScreenCapturePermission()
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func resetGPURecommendation() {
        if gpuCaptureRecommended { gpuCaptureRecommended = false }
    }

    func image(_ id: UInt64, pluginIdentifier: String? = nil) -> CGImage? {
        guard let image = images[id] else {
            guard let pluginIdentifier, let fallback = fallbackByIdentifier[pluginIdentifier] else { return nil }
            if fallbackOrder.last != pluginIdentifier {
                fallbackOrder.removeAll { $0 == pluginIdentifier }
                fallbackOrder.append(pluginIdentifier)
            }
            return fallback
        }
        if order.last != id {
            order.removeAll { $0 == id }
            order.append(id)
        }
        return image
    }

    func hasCapturedFrame(_ id: UInt64) -> Bool { capturedIDs.contains(id) }

    func cancelCapture(_ id: UInt64) {
        generations[id] = nil
    }

    func invalidate(_ id: UInt64) {
        generations[id] = nil
        capturedIDs.remove(id)
        guard let image = images.removeValue(forKey: id) else { return }
        bytes -= image.bytesPerRow * image.height
        order.removeAll { $0 == id }
        objectWillChange.send()
    }

    func copy(_ source: Slot?, to target: Slot?) {
        guard let source, let target, let frame = image(source.instanceID) else { return }
        store(frame, target.instanceID)
    }

    func remember(_ image: CGImage, pluginIdentifier: String?) {
        guard let pluginIdentifier, !pluginIdentifier.isEmpty else { return }
        if let old = fallbackByIdentifier.updateValue(image, forKey: pluginIdentifier) {
            fallbackBytes -= old.bytesPerRow * old.height
            fallbackOrder.removeAll { $0 == pluginIdentifier }
        }
        fallbackBytes += image.bytesPerRow * image.height
        fallbackOrder.append(pluginIdentifier)
        while fallbackOrder.count > 64 || fallbackBytes > 16 * 1024 * 1024 {
            if let evicted = fallbackByIdentifier.removeValue(forKey: fallbackOrder.removeFirst()) {
                fallbackBytes -= evicted.bytesPerRow * evicted.height
            }
        }
    }

    func storeShared(_ image: CGImage, for instanceID: UInt64, pluginIdentifier: String?) {
        remember(image, pluginIdentifier: pluginIdentifier)
        store(image, instanceID)
    }

    private func store(_ image: CGImage, _ id: UInt64) {
        if let old = images.updateValue(image, forKey: id) {
            bytes -= old.bytesPerRow * old.height
            order.removeAll { $0 == id }
        }
        order.append(id)
        bytes += image.bytesPerRow * image.height
        while order.count > 128 || bytes > 32 * 1024 * 1024 { invalidate(order[0]) }
        objectWillChange.send()
    }

    private func storeCapture(_ image: CGImage, _ id: UInt64) {
        store(image, id)
        if images[id] != nil { capturedIDs.insert(id) }
        resetGPURecommendation()
        onCapture?(id, image)
    }

    func capture(_ id: UInt64, host: NSView, isClosing: Bool = false, completion: @escaping () -> Void = {}) {
        guard enabled, let panel = host.window, panel.isVisible, !host.isHiddenOrHasHiddenAncestor,
              !host.visibleRect.isEmpty, panel.windowNumber > 0 else { completion(); return }
        host.layoutSubtreeIfNeeded()
        let rect = host.bounds
        let pixels = host.convertToBacking(rect)
        guard rect.width > 0, rect.height > 0, pixels.width <= 8192, pixels.height <= 8192,
              pixels.width * pixels.height <= 12_000_000 else { completion(); return }
        host.displayIfNeeded()
        generations[id] = nil
        let deadline = ContinuousClock.now + .milliseconds(isClosing ? 1400 : 3500)
        if let frame = snapshot(host, rect) {
            storeCapture(frame, id)
            completion()
            return
        }

        guard enhanced else {
            if !gpuCaptureRecommended { gpuCaptureRecommended = true }
            completion()
            return
        }

        guard CGPreflightScreenCaptureAccess(), !screenCaptureDeclinedInSession else {
            if !screenCapturePermissionMissing { screenCapturePermissionMissing = true }
            completion()
            return
        }

        let number = panel.windowNumber
        let panelFrame = panel.frame
        let region = panel.convertToScreen(host.convert(rect, to: nil))
        // The host excludes the title bar and editor toolbar. Flip its origin for CGImage.
        let crop = CGRect(x: (region.minX - panelFrame.minX) / panelFrame.width,
                          y: (panelFrame.maxY - region.maxY) / panelFrame.height,
                          width: region.width / panelFrame.width,
                          height: region.height / panelFrame.height)
        let token = UUID()
        generations[id] = token
        Task { [weak panel] in
            defer {
                if generations[id] == token { generations[id] = nil }
                completion()
            }
            @MainActor func captureIsCurrent() -> Bool {
                generations[id] == token && enabled && ContinuousClock.now < deadline
                    && panel?.isVisible == true && panel?.windowNumber == number
                    && panel?.frame.size == panelFrame.size
            }

            guard captureIsCurrent() else { return }
            do {
                let content = try await fetchShareableContent()
                guard captureIsCurrent() else { return }
                guard let window = content.windows.first(where: { $0.windowID == number }) else {
                    lastCaptureDiagnostic = "Plugin window is unavailable for capture."
                    return
                }
                guard enhanced else { return }

                let filter = SCContentFilter(desktopIndependentWindow: window)
                let config = SCStreamConfiguration()
                config.showsCursor = false
                config.ignoreShadowsSingleWindow = true
                config.scalesToFit = true
                let size = window.frame.size
                guard size.width > 0, size.height > 0 else { return }
                let scale = min(2, 1280 / max(size.width, size.height))
                config.width = max(1, Int(size.width * scale))
                config.height = max(1, Int(size.height * scale))
                let shot = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard captureIsCurrent() else { return }
                screenCaptureDeclinedInSession = false
                screenCapturePermissionMissing = false
                lastCaptureDiagnostic = nil
                guard let frame = await thumbnail(shot, crop: crop), captureIsCurrent() else { return }
                storeCapture(frame, id)
            } catch {
                guard captureIsCurrent() else { return }
                let failure = error as NSError
                let isPermissionError = !CGPreflightScreenCaptureAccess()
                    || (failure.domain == SCStreamErrorDomain && failure.code == SCStreamError.userDeclined.rawValue)
                if isPermissionError { screenCaptureDeclinedInSession = true }
                screenCapturePermissionMissing = isPermissionError
                lastCaptureDiagnostic = "\(failure.localizedDescription) (\(failure.domain) \(failure.code))"
            }
        }
    }

    private func fetchShareableContent() async throws -> SCShareableContent {
        if let existing = shareableContentTask {
            return try await existing.value
        }
        let task = Task {
            try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        }
        shareableContentTask = task
        defer { shareableContentTask = nil }
        return try await task.value
    }

    private func snapshot(_ view: NSView, _ rect: CGRect, remainingDepth: Int = 5) -> CGImage? {
        guard !view.isHiddenOrHasHiddenAncestor else { return nil }
        if let frame = nativeFrame(view, rect) { return frame }
        guard remainingDepth > 0 else { return nil }
        for subview in view.subviews {
            if let frame = snapshot(subview, subview.bounds, remainingDepth: remainingDepth - 1) { return frame }
        }
        return nil
    }

    private func nativeFrame(_ view: NSView, _ rect: CGRect) -> CGImage? {
        let pixels = view.convertToBacking(rect)
        guard !view.isHiddenOrHasHiddenAncestor, rect.width > 0, rect.height > 0,
              pixels.width <= 8192, pixels.height <= 8192, pixels.width * pixels.height <= 12_000_000 else { return nil }
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) {
            view.cacheDisplay(in: rect, to: bitmap)
            if let image = bitmap.cgImage, let frame = Self.process(image) { return frame }
        }
        guard let layer = view.layer else { return nil }
        let scale = min(1, 512 / rect.width, 288 / rect.height)
        let width = max(1, Int((rect.width * scale).rounded()))
        let height = max(1, Int((rect.height * scale).rounded()))
        guard let context = Self.context(width, height) else { return nil }
        if layer.isGeometryFlipped {
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: CGFloat(width) / rect.width, y: -CGFloat(height) / rect.height)
        } else {
            context.scaleBy(x: CGFloat(width) / rect.width, y: CGFloat(height) / rect.height)
        }
        layer.render(in: context)
        return context.makeImage().flatMap(Self.process)
    }

    private nonisolated static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
    }

    private func thumbnail(_ image: CGImage, crop: CGRect) async -> CGImage? {
        return await withCheckedContinuation { result in
            worker.async {
                let width = CGFloat(image.width), height = CGFloat(image.height)
                let bounds = CGRect(x: 0, y: 0, width: width, height: height)
                let rect = CGRect(x: crop.minX * width, y: crop.minY * height,
                                  width: crop.width * width, height: crop.height * height)
                    .integral.intersection(bounds)
                let cropped = rect.isEmpty ? nil : image.cropping(to: rect)
                result.resume(returning: Self.process(cropped ?? image))
            }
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
