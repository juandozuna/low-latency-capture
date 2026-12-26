import CaptureContracts
import CoreVideo

func makeBuffer(_ format: OSType, width: Int = 64, height: Int = 36) -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
                                       kCVPixelBufferMetalCompatibilityKey: true]
    CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &buffer)
    return buffer!
}

/// Writes the same bytes, repeated, across one plane.
func fill(_ buffer: CVPixelBuffer, plane: Int = 0, _ pattern: [UInt8]) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let planar = CVPixelBufferIsPlanar(buffer)
    let base = planar ? CVPixelBufferGetBaseAddressOfPlane(buffer, plane)! : CVPixelBufferGetBaseAddress(buffer)!
    let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) : CVPixelBufferGetBytesPerRow(buffer)
    let rows = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
    let bytes = base.assumingMemoryBound(to: UInt8.self)
    for y in 0..<rows {
        for x in 0..<stride { bytes[y * stride + x] = pattern[x % pattern.count] }
    }
}

func frame(_ buffer: CVPixelBuffer, sequence: UInt64 = 1, arrival: Double = 1) -> CapturedFrame {
    CapturedFrame(pixelBuffer: buffer, arrivalTime: arrival, sourceTime: nil, sequence: sequence)
}
