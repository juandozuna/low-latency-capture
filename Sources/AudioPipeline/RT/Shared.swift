import os

/// A value shared with real-time threads. They only ever try the lock, so they never wait.
final class Shared<Value> {
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private let value = UnsafeMutablePointer<Value>.allocate(capacity: 1)

    /// `Value` must be plain data (no references), so that copying it never allocates.
    init(_ initial: Value) {
        lock.initialize(to: os_unfair_lock())
        value.initialize(to: initial)
    }

    deinit {
        lock.deallocate()
        value.deinitialize(count: 1)
        value.deallocate()
    }

    /// Real-time side. Returns false, doing nothing, when the lock is taken.
    @discardableResult
    func tryAccess(_ body: (inout Value) -> Void) -> Bool {
        guard os_unfair_lock_trylock(lock) else { return false }
        body(&value.pointee)
        os_unfair_lock_unlock(lock)
        return true
    }

    /// Control side only.
    @discardableResult
    func access<T>(_ body: (inout Value) -> T) -> T {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return body(&value.pointee)
    }
}
