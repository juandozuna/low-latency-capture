import CNDI
import CaptureContracts
import Foundation

public enum NDIRuntimeStatus: Sendable, Equatable {
    case available(version: String)
    case missing
}

/// The loaded library, or the reason it could not be loaded.
final class NDIRuntime: @unchecked Sendable {
    static let shared = NDIRuntime()

    let library: OpaquePointer?
    let failure: String

    /// Nil paths mean the standard search order.
    init(paths: [String]? = nil) {
        var error = [CChar](repeating: 0, count: 512)
        if let paths {
            let copies = paths.map { strdup($0) }
            defer { copies.forEach { free($0) } }
            let pointers = copies.map { UnsafePointer($0) }
            library = pointers.withUnsafeBufferPointer { cndi_open_paths($0.baseAddress, $0.count, &error, error.count) }
        } else {
            library = cndi_open(&error, error.count)
        }
        failure = library == nil ? String(decoding: error.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) : ""
    }

    var status: NDIRuntimeStatus {
        guard let library else { return .missing }
        return .available(version: String(cString: cndi_version(library)))
    }

    func requireLibrary() throws -> OpaquePointer {
        guard let library else { throw CaptureError.runtimeMissing(failure) }
        return library
    }
}
