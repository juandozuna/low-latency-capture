import AppKit
import CaptureContracts
import Metal
import os
import QuartzCore

/// Flashes a patch on the display that feeds the card and times its return through capture.
///
/// The number is: the flash frame's `presentedTime` on that display to the arrival in the app of the
/// first captured frame showing it. It includes HDMI output and scanout down to the middle of the
/// screen, the wait for the card's next frame, card processing and encoding, the transfer, decoding by
/// macOS and delivery to the app. It excludes this app drawing and showing the captured frame (see
/// `VideoStatus.frameAgeMilliseconds`), the viewing display's own lag, and anything before the flash
/// is handed to the screen (input devices, game logic, rendering). It is not a button-to-photon figure.
/// If the system reports no `presentedTime`, the time of its callback is used instead.
@MainActor public final class FlashLatencyTester: LatencyTester {
    public nonisolated var probe: any FrameSink { lumaProbe }
    private nonisolated let lumaProbe = LumaProbe()
    private var running = false

    /// Added to the dark level, on a 0...1 luma scale. Black to white is about 0.86 in video range.
    private static let rise = 0.3
    private static let timeout = 1.0

    public init() {}

    public func run(on screen: NSScreen, samples: Int) async throws -> LatencyResult {
        // A second test cannot share the probe.
        guard !running else { throw LatencyTestError.cancelled }
        running = true
        defer { running = false }

        let flash = try FlashWindow(screen: screen)
        lumaProbe.activate(true)
        defer {
            lumaProbe.activate(false)
            flash.close()
        }

        do {
            try await flash.show(white: false)
            try await Task.sleep(for: .milliseconds(500))
            var results: [Double] = []
            var rejected = 0
            while results.count < max(samples, 1) {
                let dark = try await darkLevel()
                try await Task.sleep(for: .milliseconds(Int.random(in: 100...300)))
                lumaProbe.arm(threshold: dark + Self.rise)
                let shown = try await flash.show(white: true)
                let seen = try await wait { self.lumaProbe.seen }
                try await flash.show(white: false)
                let milliseconds = (seen - shown) * 1000
                if milliseconds > 0 {
                    results.append(milliseconds)
                } else {
                    // Brightness that arrived before the flash was not the flash.
                    rejected += 1
                    if rejected > 3 { throw LatencyTestError.flashNotSeen }
                }
            }
            return LatencyResult(samples: results)
        } catch is CancellationError {
            throw LatencyTestError.cancelled
        }
    }

    /// Waits for a frame captured from now on that is dark enough to flash against.
    private func darkLevel() async throws -> Double {
        let start = CACurrentMediaTime()
        try await Task.sleep(for: .milliseconds(150))
        return try await wait {
            guard let reading = self.lumaProbe.latest, reading.arrivalTime > start, reading.luma < 0.5 else { return nil }
            return reading.luma
        }
    }

    private func wait(for value: () -> Double?) async throws -> Double {
        let deadline = CACurrentMediaTime() + Self.timeout
        while true {
            if let value = value() { return value }
            if CACurrentMediaTime() > deadline { throw LatencyTestError.flashNotSeen }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
}

extension LatencyResult {
    /// `samples` must not be empty.
    init(samples: [Double]) {
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
        self.init(medianMilliseconds: median, minimumMilliseconds: sorted[0],
                  maximumMilliseconds: sorted[sorted.count - 1], samples: sorted.count)
    }
}

@MainActor private final class FlashWindow {
    private let window: NSWindow
    private let layer = CAMetalLayer()
    private let queue: any MTLCommandQueue

    init(screen: NSScreen) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw CaptureError.system("This Mac has no Metal device.")
        }
        self.queue = queue
        window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.backgroundColor = .black
        window.setFrame(screen.frame, display: false)

        let content = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        content.wantsLayer = true
        window.contentView = content
        // The centre half of the screen, far larger than the region the probe reads.
        let size = screen.frame.size
        layer.frame = CGRect(x: size.width / 4, y: size.height / 4, width: size.width / 2, height: size.height / 2)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = true
        layer.drawableSize = CGSize(width: layer.frame.width * screen.backingScaleFactor,
                                    height: layer.frame.height * screen.backingScaleFactor)
        content.layer?.addSublayer(layer)
        window.orderFrontRegardless()
    }

    func close() { window.close() }

    /// Returns when the patch reached the screen, on the host clock.
    @discardableResult func show(white: Bool) async throws -> Double {
        guard let drawable = layer.nextDrawable(), let commandBuffer = queue.makeCommandBuffer() else {
            throw CaptureError.system("The test window cannot draw.")
        }
        let pass = MTLRenderPassDescriptor()
        let level = white ? 1.0 : 0.0
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: level, green: level, blue: level, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw CaptureError.system("The test window cannot draw.")
        }
        encoder.endEncoding()

        let presented = OSAllocatedUnfairLock<Double?>(initialState: nil)
        drawable.addPresentedHandler { drawable in
            let time = drawable.presentedTime > 0 ? drawable.presentedTime : CACurrentMediaTime()
            presented.withLock { $0 = time }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()

        let deadline = CACurrentMediaTime() + 1
        while true {
            if let time = presented.withLock({ $0 }) { return time }
            // The window is not being shown, so it cannot reach the card.
            if CACurrentMediaTime() > deadline { throw LatencyTestError.flashNotSeen }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
}
