import CaptureContracts
import Metal
import os
import QuartzCore

/// Owns the render thread. Every draw and drawable property change happens there.
final class VideoRenderer: NSObject, FrameSink, CAMetalDisplayLinkDelegate, @unchecked Sendable {
    struct Requests {
        var settings = VideoSettings()
        var drawableSize = CGSize.zero
        var visible = false
        var frozen = false
        var clear = false
        var redraw = true
        var flush = false
        var quit = false
    }

    private static let log = Logger(subsystem: "VideoPipeline", category: "render")

    let layer: CAMetalLayer
    let stats = VideoStats()
    private let mailbox = FrameMailbox()
    private let requests = OSAllocatedUnfairLock(initialState: Requests())
    private let painter: VideoPainter
    private let queue: any MTLCommandQueue

    // Set once before init returns.
    private var runLoop: CFRunLoop!
    private var signalSource: CFRunLoopSource!

    // Render thread only.
    private var state = Requests()
    private var current: CapturedFrame?
    private var currentIsNew = false
    private var link: CAMetalDisplayLink?
    private var failing = false

    init(layer: CAMetalLayer, device: any MTLDevice) throws {
        self.layer = layer
        painter = try VideoPainter(device: device)
        guard let queue = device.makeCommandQueue() else { throw CaptureError.system("No Metal command queue.") }
        self.queue = queue
        super.init()

        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { self.run(ready) }
        thread.name = "video.render"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    // MARK: Any thread

    func receive(_ frame: CapturedFrame) {
        stats.arrived(at: frame.arrivalTime)
        if mailbox.put(frame) { stats.dropped() }
        signal()
    }

    func update(_ change: @Sendable (inout Requests) -> Void) {
        requests.withLock { change(&$0) }
        signal()
    }

    /// Empties the slot here so a frame sent after this call is still shown.
    func clear() {
        _ = mailbox.take()
        update { $0.clear = true; $0.redraw = true }
    }

    private func signal() {
        CFRunLoopSourceSignal(signalSource)
        CFRunLoopWakeUp(runLoop)
    }

    // MARK: Render thread

    private func run(_ ready: DispatchSemaphore) {
        var context = CFRunLoopSourceContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        context.perform = { info in
            Unmanaged<VideoRenderer>.fromOpaque(info!).takeUnretainedValue().wake()
        }
        runLoop = CFRunLoopGetCurrent()
        signalSource = CFRunLoopSourceCreate(nil, 0, &context)
        CFRunLoopAddSource(runLoop, signalSource, .commonModes)
        ready.signal()
        while !state.quit {
            autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, 1e9, true) }
        }
        link?.invalidate()
        CFRunLoopSourceInvalidate(signalSource)
    }

    private func wake() {
        state = requests.withLock { requests in
            var copy = requests
            copy.redraw = requests.redraw || state.redraw
            requests.clear = false
            requests.redraw = false
            requests.flush = false
            return copy
        }
        if state.quit {
            CFRunLoopStop(runLoop)
            return
        }
        if state.clear {
            current = nil
            currentIsNew = false
            painter.flush()
        }
        if state.flush { painter.flush() }
        configure()

        if let link {
            link.isPaused = !state.visible
            if !state.visible { absorbFrame() }
            return
        }
        guard state.visible else {
            absorbFrame()
            return
        }
        guard state.redraw || mailbox.hasFrame, layer.drawableSize.width >= 1, layer.drawableSize.height >= 1 else { return }
        guard let drawable = layer.nextDrawable() else {
            retryLater()
            return
        }
        // Taken after the wait for a drawable, so it is the newest.
        takeFrame()
        draw(into: drawable)
    }

    private func configure() {
        if state.drawableSize.width >= 1, state.drawableSize.height >= 1, layer.drawableSize != state.drawableSize {
            layer.drawableSize = state.drawableSize
            state.redraw = true
        }
        let smooth = state.settings.displayMode == .smooth
        if smooth, link == nil {
            layer.displaySyncEnabled = true
            layer.maximumDrawableCount = 3
            let link = CAMetalDisplayLink(metalLayer: layer)
            link.preferredFrameLatency = 1
            link.delegate = self
            link.add(to: .current, forMode: .common)
            self.link = link
        } else if !smooth {
            if let link {
                link.invalidate()
                self.link = nil
                state.redraw = true
            }
            if layer.displaySyncEnabled { layer.displaySyncEnabled = false }
            if layer.maximumDrawableCount != 2 { layer.maximumDrawableCount = 2 }
        }
    }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        autoreleasepool {
            guard state.visible else { return }
            takeFrame()
            if !currentIsNew, current != nil, !state.frozen, !state.redraw { stats.repeated() }
            draw(into: update.drawable)
        }
    }

    private func takeFrame() {
        if let frame = mailbox.take() {
            current = frame
            currentIsNew = true
        }
    }

    /// Keeps the newest frame while nothing is shown. Its age would be meaningless later.
    private func absorbFrame() {
        takeFrame()
        currentIsNew = false
    }

    private func draw(into drawable: any CAMetalDrawable) {
        guard let commandBuffer = queue.makeCommandBuffer() else { return failed("No Metal command buffer.") }
        do {
            try painter.encode(current, settings: state.settings, dimmed: state.frozen,
                               into: drawable.texture, commandBuffer: commandBuffer)
        } catch {
            current = nil
            currentIsNew = false
            let detail = if case .system(let text)? = error as? CaptureError { text } else { "The frame format is not supported." }
            return failed(detail)
        }
        let arrival = currentIsNew ? current?.arrivalTime : nil
        drawable.addPresentedHandler { [stats] drawable in
            // Zero means the drawable was never shown.
            if drawable.presentedTime > 0 { stats.presented(at: drawable.presentedTime, arrival: arrival) }
        }
        commandBuffer.addCompletedHandler { [stats] buffer in
            if let error = buffer.error { stats.failed(error.localizedDescription) } else { stats.succeeded() }
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        currentIsNew = false
        state.redraw = false
        failing = false
    }

    private func failed(_ message: String) {
        stats.failed(message)
        if !failing { Self.log.error("\(message, privacy: .public)") }
        failing = true
    }

    private func retryLater() {
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 0.02, 0, 0, 0) { [weak self] _ in
            self?.signal()
        }
        CFRunLoopAddTimer(runLoop, timer, .commonModes)
    }
}
