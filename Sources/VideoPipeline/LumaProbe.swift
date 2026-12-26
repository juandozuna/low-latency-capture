import CaptureContracts
import CoreVideo
import os
import QuartzCore

/// Mean luma of the centre of a frame, 0...1 as encoded. Nil for formats it cannot read.
enum Luma {
    static func centre(of buffer: CVPixelBuffer, fraction: Double = 0.1) -> Double? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let planar: Bool
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: planar = true
        case kCVPixelFormatType_422YpCbCr8, kCVPixelFormatType_32BGRA: planar = false
        default: return nil
        }
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, 0) : CVPixelBufferGetBaseAddress(buffer)
        else { return nil }
        let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) : CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let w = max(Int(Double(width) * fraction), 1), h = max(Int(Double(height) * fraction), 1)
        let x0 = (width - w) / 2, y0 = (height - h) / 2
        let bytes = base.assumingMemoryBound(to: UInt8.self)

        var sum = 0.0, count = 0
        for y in Swift.stride(from: y0, to: y0 + h, by: 4) {
            let row = bytes + y * stride
            for x in Swift.stride(from: x0, to: x0 + w, by: 4) {
                switch format {
                case kCVPixelFormatType_422YpCbCr8: sum += Double(row[x * 2 + 1])
                case kCVPixelFormatType_32BGRA:
                    sum += 0.0722 * Double(row[x * 4]) + 0.7152 * Double(row[x * 4 + 1]) + 0.2126 * Double(row[x * 4 + 2])
                default: sum += Double(row[x])
                }
                count += 1
            }
        }
        return sum / Double(count) / 255
    }
}

/// Watches captured frames for the flash.
final class LumaProbe: FrameSink {
    struct Reading {
        var luma: Double
        var arrivalTime: Double
    }

    private struct State {
        var active = false
        var latest: Reading?
        var threshold: Double?
        var seen: Double?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func receive(_ frame: CapturedFrame) {
        guard state.withLock({ $0.active }), let luma = Luma.centre(of: frame.pixelBuffer) else { return }
        state.withLock {
            $0.latest = Reading(luma: luma, arrivalTime: frame.arrivalTime)
            if let threshold = $0.threshold, luma > threshold {
                $0.seen = frame.arrivalTime
                $0.threshold = nil
            }
        }
    }

    func activate(_ active: Bool) { state.withLock { $0 = State(active: active) } }
    /// Remembers the arrival time of the first frame brighter than `threshold`.
    func arm(threshold: Double) { state.withLock { $0.threshold = threshold; $0.seen = nil } }
    var latest: Reading? { state.withLock { $0.latest } }
    var seen: Double? { state.withLock { $0.seen } }
}
