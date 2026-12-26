import AppKit
import CaptureContracts
import Metal
import QuartzCore

@MainActor public final class MetalVideoPresenter: VideoPresenter {
    public var view: NSView { videoView }
    public nonisolated var sink: any FrameSink { renderer }

    private nonisolated let renderer: VideoRenderer
    private let videoView: VideoView

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw CaptureError.system("This Mac has no Metal device.") }
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = VideoPainter.pixelFormat
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.backgroundColor = .black
        layer.contentsGravity = .resizeAspect
        // sRGB shows code values as a gamma 2.2 monitor would. The 709 space would lift the shadows.
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.maximumDrawableCount = 2
        layer.displaySyncEnabled = false
        layer.allowsNextDrawableTimeout = true
        renderer = try VideoRenderer(layer: layer, device: device)
        videoView = VideoView(renderer: renderer)
    }

    deinit { renderer.update { $0.quit = true } }

    public func apply(_ settings: VideoSettings) {
        renderer.update { $0.settings = settings; $0.redraw = true }
    }

    public func setFrozen(_ frozen: Bool) {
        renderer.update { $0.frozen = frozen; $0.redraw = true }
    }

    public func clear() { renderer.clear() }

    public nonisolated func status() -> VideoStatus { renderer.stats.status(at: CACurrentMediaTime()) }
}

private final class VideoView: NSView {
    private let renderer: VideoRenderer
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var asleep = false

    init(renderer: VideoRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, sleeping) in [(NSWorkspace.willSleepNotification, true), (NSWorkspace.screensDidSleepNotification, true),
                                 (NSWorkspace.didWakeNotification, false), (NSWorkspace.screensDidWakeNotification, false)] {
            observe(workspace, name) { view in
                view.asleep = sleeping
                view.updateVisibility()
                if !sleeping { view.renderer.update { $0.flush = true } }
            }
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didChangeScreenNotification] {
            observe(.default, name) { view in
                view.updateSize()
                view.updateVisibility()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    deinit { observers.forEach { $0.0.removeObserver($0.1) } }

    override func makeBackingLayer() -> CALayer { renderer.layer }
    override var isOpaque: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSize()
        updateVisibility()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor (VideoView) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            let object = note.object as AnyObject?
            MainActor.assumeIsolated {
                guard let self else { return }
                if let window = object as? NSWindow, window !== self.window { return }
                body(self)
            }
        }
        observers.append((center, token))
    }

    private func updateSize() {
        let size = convertToBacking(bounds.size)
        layer?.contentsScale = window?.backingScaleFactor ?? 1
        renderer.update { $0.drawableSize = size; $0.redraw = true }
    }

    private func updateVisibility() {
        let visible = !asleep && window?.occlusionState.contains(.visible) == true
        renderer.update {
            if visible && !$0.visible { $0.redraw = true }
            $0.visible = visible
        }
    }
}
