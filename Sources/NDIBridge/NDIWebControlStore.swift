import CaptureContracts
import Foundation

/// Carries encoder web page URLs from a running source to the catalog.
final class NDIWebControlStore: @unchecked Sendable {
    static let shared = NDIWebControlStore()

    private let lock = NSLock()
    private var urls: [DeviceID: URL] = [:]
    private var observers: [UUID: @Sendable () -> Void] = [:]

    func url(for id: DeviceID) -> URL? { lock.withLock { urls[id] } }

    func set(_ url: URL?, for id: DeviceID) {
        let notify: [@Sendable () -> Void] = lock.withLock {
            guard urls[id] != url else { return [] }
            urls[id] = url
            return Array(observers.values)
        }
        notify.forEach { $0() }
    }

    func observe(_ id: UUID, _ handler: @escaping @Sendable () -> Void) { lock.withLock { observers[id] = handler } }
    func removeObserver(_ id: UUID) { lock.withLock { observers[id] = nil } }
}
