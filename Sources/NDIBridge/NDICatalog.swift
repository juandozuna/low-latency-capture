import CNDI
import CaptureContracts
import Foundation

/// Lists NDI sources on the network. Empty when the NDI library is missing.
public final class NDICatalog: DeviceCatalog {
    public static var runtimeStatus: NDIRuntimeStatus { NDIRuntime.shared.status }

    private let discovery: NDIDiscovery

    public convenience init() { self.init(runtime: .shared, webControl: .shared) }

    init(runtime: NDIRuntime, webControl: NDIWebControlStore) {
        discovery = NDIDiscovery(runtime: runtime, webControl: webControl)
    }

    deinit { discovery.stop() }

    public func devices() -> AsyncStream<[DeviceDescriptor]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [DeviceDescriptor].self, bufferingPolicy: .bufferingNewest(1))
        let id = discovery.add(continuation)
        continuation.onTermination = { [weak discovery] _ in discovery?.remove(id) }
        return stream
    }

    public func rescan() async { discovery.publish() }
}

extension DeviceID {
    /// The source name is all NDI offers that survives a restart of the sender; its address does not.
    static func ndi(sourceName: String) -> DeviceID { DeviceID(rawValue: "ndi:" + sourceName) }
}

/// The sorted, de-duplicated list of source names.
func normalizedSourceNames(_ names: [String]) -> [String] {
    Set(names.filter { !$0.isEmpty }).sorted()
}

func ndiDescriptor(name: String, webControl: URL?) -> DeviceDescriptor {
    DeviceDescriptor(id: .ndi(sourceName: name), kind: .ndi, name: name, edidSupport: .managedByEncoder(webControl))
}

/// Owns the finder thread, so the thread never keeps the catalog alive.
private final class NDIDiscovery: @unchecked Sendable {
    private let runtime: NDIRuntime
    private let webControl: NDIWebControlStore
    private let observerID = UUID()
    private let lock = NSLock()
    private var names: [String] = []
    private var subscribers: [UUID: AsyncStream<[DeviceDescriptor]>.Continuation] = [:]
    private var started = false
    private var stopped = false

    init(runtime: NDIRuntime, webControl: NDIWebControlStore) {
        self.runtime = runtime
        self.webControl = webControl
        webControl.observe(observerID) { [weak self] in self?.publish() }
    }

    func add(_ continuation: AsyncStream<[DeviceDescriptor]>.Continuation) -> UUID {
        let id = UUID()
        let startNow = lock.withLock {
            subscribers[id] = continuation
            continuation.yield(descriptors())
            defer { started = true }
            return !started
        }
        if startNow, let library = runtime.library {
            let thread = Thread { [self] in run(library) }
            thread.name = "ndi-discovery"
            thread.start()
        }
        return id
    }

    func remove(_ id: UUID) { lock.withLock { subscribers[id] = nil } }

    func publish() {
        lock.withLock {
            let list = descriptors()
            subscribers.values.forEach { $0.yield(list) }
        }
    }

    func stop() {
        webControl.removeObserver(observerID)
        let finished = lock.withLock {
            stopped = true
            defer { subscribers = [:] }
            return Array(subscribers.values)
        }
        finished.forEach { $0.finish() }
    }

    /// Call with the lock held.
    private func descriptors() -> [DeviceDescriptor] {
        names.map { ndiDescriptor(name: $0, webControl: webControl.url(for: .ndi(sourceName: $0))) }
    }

    private func run(_ library: OpaquePointer) {
        guard let finder = cndi_finder_create(library) else {
            NSLog("NDI discovery could not start")
            // Lets the next subscriber try again.
            lock.withLock { started = false }
            return
        }
        defer { cndi_finder_destroy(finder) }
        while !lock.withLock({ stopped }) {
            _ = cndi_finder_wait(finder, 500)
            var count: UInt32 = 0
            let sources = cndi_finder_sources(finder, &count)
            let found = normalizedSourceNames((0..<Int(count)).compactMap { index in
                sources?[index].name.map { String(cString: $0) }
            })
            if lock.withLock({ () -> Bool in
                guard found != names else { return false }
                names = found
                return true
            }) { publish() }
        }
    }
}
