import Foundation
import LLCCore

/// A failure reported by the C core.
public enum CoreError: Error, Sendable, Equatable, LocalizedError {
    case invalidArgument
    case bufferTooSmall
    /// Checksums or structure are wrong.
    case badData
    /// A layout or mode the core does not understand. Nothing was changed.
    case unsupported

    public var errorDescription: String? {
        switch self {
        case .invalidArgument: "The request contains a value that is not allowed."
        case .bufferTooSmall: "There is not enough room for the result."
        case .badData: "The data is damaged: its checksums or structure are wrong."
        case .unsupported: "This format is not supported. Nothing was changed."
        }
    }

    static func check(_ status: llc_status) throws {
        switch status {
        case LLC_OK: return
        case LLC_ERR_BUFFER_TOO_SMALL: throw CoreError.bufferTooSmall
        case LLC_ERR_BAD_DATA: throw CoreError.badData
        case LLC_ERR_UNSUPPORTED: throw CoreError.unsupported
        default: throw CoreError.invalidArgument
        }
    }
}
