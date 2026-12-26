import Foundation

enum NDIField { case whole, upper, lower }

/// One copy from the NDI buffer. A single field is line doubled to twice `rows`.
/// `destination` must hold `rows` lines, or `rows * 2` for a field.
func copyLines(from source: UnsafePointer<UInt8>, sourceStride: Int,
               to destination: UnsafeMutablePointer<UInt8>, destinationStride: Int,
               rowBytes: Int, rows: Int, field: NDIField) {
    func copy(_ line: Int, to out: Int) {
        memcpy(destination + out * destinationStride, source + line * sourceStride, rowBytes)
    }
    switch field {
    case .whole:
        for line in 0..<rows { copy(line, to: line) }
    case .upper:
        for line in 0..<rows { copy(line, to: line * 2); copy(line, to: line * 2 + 1) }
    case .lower:
        // Shifted down one line so the picture does not bounce between fields.
        if rows > 0 { copy(0, to: 0) }
        for line in 0..<rows {
            copy(line, to: line * 2 + 1)
            if line * 2 + 2 < rows * 2 { copy(line, to: line * 2 + 2) }
        }
    }
}

/// Planar float to interleaved, scaled by `gain`. Writes `frames * channels` samples.
func interleave(planar: UnsafeRawPointer, channelStride: Int, frames: Int, channels: Int,
                gain: Float, into output: UnsafeMutablePointer<Float>) {
    for channel in 0..<channels {
        let plane = (planar + channel * channelStride).assumingMemoryBound(to: Float.self)
        for frame in 0..<frames { output[frame * channels + channel] = plane[frame] * gain }
    }
}
