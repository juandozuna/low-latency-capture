import CaptureContracts
import CoreAudio
import Foundation

/// Thin typed layer over the AudioObject property calls.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw AudioEngineError.system(operation: operation, status: status) }
    }

    static func has(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(object, &address)
    }

    /// For fixed-size plain values.
    static func get<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ initial: T,
                       _ operation: String) throws -> T {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!)
        }
        try check(status, operation)
        return value
    }

    static func set<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: T,
                       _ operation: String) throws {
        var address = address
        let status = withUnsafeBytes(of: value) {
            AudioObjectSetPropertyData(object, &address, 0, nil, UInt32($0.count), $0.baseAddress!)
        }
        try check(status, operation)
    }

    static func string(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                       _ operation: String) throws -> String {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), operation)
        return (value?.takeRetainedValue() as String?) ?? ""
    }

    /// Variable-size property as raw bytes.
    static func data<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ operation: String,
                        _ body: (UnsafeMutableRawPointer, Int) throws -> T) throws -> T {
        var address = address
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size), operation)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size),
                                                   alignment: 16)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: max(Int(size), MemoryLayout<AudioBufferList>.size))
        if size > 0 { try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, raw), operation) }
        return try body(raw, Int(size))
    }

    static func objects(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
                        _ operation: String) throws -> [AudioObjectID] {
        try data(object, address, operation) { raw, size in
            let first = raw.assumingMemoryBound(to: AudioObjectID.self)
            return Array(UnsafeBufferPointer(start: first, count: size / MemoryLayout<AudioObjectID>.stride))
        }
    }
}

/// Removes itself on deinit. The C callback only carries a token, so a late call finds nothing.
final class HALListener {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [Int: @Sendable () -> Void] = [:]
    nonisolated(unsafe) private static var lastToken = 0

    private static let callback: AudioObjectPropertyListenerProc = { _, _, _, client in
        let token = Int(bitPattern: client)
        lock.lock()
        let handler = handlers[token]
        lock.unlock()
        handler?()
        return noErr
    }

    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let token: Int

    init(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, queue: DispatchQueue,
         handler: @escaping @Sendable () -> Void) throws {
        self.object = object
        self.address = address
        Self.lock.lock()
        Self.lastToken += 1
        token = Self.lastToken
        Self.handlers[token] = { queue.async(execute: handler) }
        Self.lock.unlock()
        let status = AudioObjectAddPropertyListener(object, &self.address, Self.callback,
                                                    UnsafeMutableRawPointer(bitPattern: token))
        try HAL.check(status, "watch audio device")
    }

    deinit {
        // Fails when the device is already gone, which also removes the listener.
        _ = AudioObjectRemovePropertyListener(object, &address, Self.callback, UnsafeMutableRawPointer(bitPattern: token))
        Self.lock.lock()
        Self.handlers[token] = nil
        Self.lock.unlock()
    }
}
