import CaptureContracts
import Foundation

/// One frame descriptor of a UVC VideoStreaming interface.
struct UVCFrame: Equatable {
    var codec: WireCodec
    /// GUID prefix of an uncompressed or frame-based format, for example "YUY2".
    var fourCC: String?
    var width: Int
    var height: Int
    var frameRates: [Double]
}

/// Reads video modes out of a USB configuration descriptor. Malformed input yields fewer frames, never a trap.
enum UVCDescriptors {
    static func frames(inConfiguration bytes: [UInt8]) -> [UVCFrame] {
        var frames: [UVCFrame] = []
        var inStreaming = false
        var format: (codec: WireCodec, fourCC: String?, frameSubtype: UInt8)?
        var offset = 0
        let end = bytes.count >= 4 && bytes[1] == 0x02 ? min(bytes.count, le16(bytes, 2)) : bytes.count

        while offset + 2 <= end {
            let length = Int(bytes[offset])
            guard length >= 2, offset + length <= end else { break }
            let d = Array(bytes[offset..<offset + length])
            offset += length

            if d[1] == 0x04 { // interface: Video (0x0E), VideoStreaming (0x02)
                inStreaming = length >= 9 && d[5] == 0x0E && d[6] == 0x02
                format = nil
                continue
            }
            // Class subtypes overlap between VideoControl and VideoStreaming, so only the latter counts.
            guard inStreaming, d[1] == 0x24, length >= 3 else { continue }
            switch d[2] {
            case 0x04: // uncompressed
                let fourCC = guidPrefix(d)
                format = fourCC.map { (.uncompressed, $0, 0x05) }
            case 0x06: // MJPEG
                format = (.mjpeg, nil, 0x07)
            case 0x10: // frame based
                let fourCC = guidPrefix(d)
                let codec: WireCodec = switch fourCC {
                case "H264": .h264
                case "HEVC", "H265": .hevc
                default: .unknown
                }
                format = (codec, fourCC, 0x11)
            case 0x05, 0x07, 0x11:
                guard let format, format.frameSubtype == d[2], length >= 26 else { continue }
                // Frame-based descriptors keep the interval count at 21, the others at 25.
                let rates = frameRates(d, countAt: d[2] == 0x11 ? 21 : 25)
                let width = le16(d, 5), height = le16(d, 7)
                guard width > 0, height > 0, !rates.isEmpty else { continue }
                frames.append(UVCFrame(codec: format.codec, fourCC: format.fourCC, width: width, height: height, frameRates: rates))
            case 0x03, 0x0D: break // still image frame, colour matching
            default: format = nil // a format we do not read; its frames are not ours
            }
        }
        return frames
    }

    /// Frames grouped by codec and size, in descriptor order.
    static func wireFormats(from frames: [UVCFrame]) -> [WireFormat] {
        var result: [WireFormat] = []
        for frame in frames {
            if let i = result.firstIndex(where: { $0.codec == frame.codec && $0.width == frame.width && $0.height == frame.height }) {
                result[i].frameRates = Set(result[i].frameRates + frame.frameRates).sorted(by: >)
            } else {
                result.append(WireFormat(codec: frame.codec, width: frame.width, height: frame.height,
                                         frameRates: Set(frame.frameRates).sorted(by: >)))
            }
        }
        return result
    }

    /// Intervals are in 100 ns units. A count of zero means min, max and step follow.
    private static func frameRates(_ d: [UInt8], countAt: Int) -> [Double] {
        let count = Int(d[countAt])
        if count > 0 {
            guard 26 + 4 * count <= d.count else { return [] }
            return (0..<count).compactMap { rate(le32(d, 26 + 4 * $0)) }
        }
        guard d.count >= 38 else { return [] }
        let minimum = le32(d, 26), maximum = le32(d, 30), step = le32(d, 34)
        guard minimum > 0, maximum >= minimum, let fastest = rate(minimum), let slowest = rate(maximum) else { return [] }
        // A continuous range is reported as its ends plus the common rates it can reach.
        let common = [240.0, 144, 120, 100, 60, 50, 30, 25, 24, 15, 10, 5].filter { fps in
            let interval = Int((10_000_000 / fps).rounded())
            guard interval >= minimum, interval <= maximum else { return false }
            guard step > 0 else { return true }
            let remainder = (interval - minimum) % step
            return min(remainder, step - remainder) <= 1
        }
        return Set([fastest, slowest] + common).sorted(by: >)
    }

    static func rate(_ interval: Int) -> Double? {
        interval > 0 ? (10_000_000_000 / Double(interval)).rounded() / 1000 : nil
    }

    private static func guidPrefix(_ d: [UInt8]) -> String? {
        d.count >= 21 ? String(decoding: d[5..<9], as: UTF8.self) : nil
    }

    private static func le16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) | Int(d[i + 1]) << 8 }
    private static func le32(_ d: [UInt8], _ i: Int) -> Int { le16(d, i) | le16(d, i + 2) << 16 }
}
