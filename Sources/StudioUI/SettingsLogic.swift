import CaptureContracts
import Foundation

struct Resolution: Hashable {
    var width: Int
    var height: Int
    var label: String { "\(width) x \(height)" }
}

/// Choices come only from what the device lists.
enum FormatPicker {
    static func resolutions(_ formats: [VideoFormat]) -> [Resolution] {
        Set(formats.map { Resolution(width: $0.width, height: $0.height) })
            .sorted { ($0.width * $0.height, $0.width) > ($1.width * $1.height, $1.width) }
    }

    static func frameRates(_ formats: [VideoFormat], at resolution: Resolution) -> [Double] {
        Set(matching(formats, resolution).map(\.frameRate)).sorted(by: >)
    }

    /// Keeps the nearest available frame rate (the higher one on a tie), and the codec when possible.
    static func format(for resolution: Resolution, in formats: [VideoFormat], current: VideoFormat?) -> VideoFormat? {
        let rates = frameRates(formats, at: resolution)
        guard var rate = rates.first else { return nil }
        if let wanted = current?.frameRate {
            // `rates` is descending and min keeps the first of equals.
            rate = rates.min { abs($0 - wanted) < abs($1 - wanted) } ?? rate
        }
        return best(matching(formats, resolution).filter { $0.frameRate == rate }, current: current)
    }

    static func format(frameRate: Double, at resolution: Resolution, in formats: [VideoFormat], current: VideoFormat?) -> VideoFormat? {
        best(matching(formats, resolution).filter { $0.frameRate == frameRate }, current: current)
    }

    private static func matching(_ formats: [VideoFormat], _ resolution: Resolution) -> [VideoFormat] {
        formats.filter { $0.width == resolution.width && $0.height == resolution.height }
    }

    private static func best(_ candidates: [VideoFormat], current: VideoFormat?) -> VideoFormat? {
        candidates.first { $0.codec == current?.codec && $0.pixelFormat == current?.pixelFormat }
            ?? candidates.first { $0.codec == current?.codec }
            ?? candidates.first
    }
}

enum CropEdge: String, CaseIterable {
    case top, bottom, left, right

    var label: String { rawValue.capitalized }

    var keyPath: WritableKeyPath<CropInsets, Int> {
        switch self {
        case .top: return \.top
        case .bottom: return \.bottom
        case .left: return \.left
        case .right: return \.right
        }
    }

    /// A quarter per edge, so half of the picture always remains.
    func limit(for format: VideoFormat) -> Int {
        let length = (self == .top || self == .bottom) ? format.height : format.width
        return (length / 4) & ~1
    }
}

extension CropInsets {
    /// Even values only, because 4:2:0 pictures cannot be cut on odd pixels.
    func clamped(to format: VideoFormat) -> CropInsets {
        var result = self
        for edge in CropEdge.allCases {
            result[keyPath: edge.keyPath] = min(max(result[keyPath: edge.keyPath], 0), edge.limit(for: format)) & ~1
        }
        return result
    }
}

extension VideoSettings {
    func choosing(_ format: VideoFormat) -> VideoSettings {
        var copy = self
        copy.format = format
        copy.crop = crop.clamped(to: format)
        return copy
    }

    func resettingColorAdjustments() -> VideoSettings {
        var copy = self
        copy.brightness = 0
        copy.contrast = 0
        copy.saturation = 0
        return copy
    }
}

extension AudioSettings {
    static let volumeStep = 0.05

    func adjustingVolume(by delta: Double) -> AudioSettings {
        var copy = self
        copy.volume = min(max(volume + delta, 0), 1)
        copy.isMuted = false
        return copy
    }

    func togglingMute() -> AudioSettings {
        var copy = self
        copy.isMuted.toggle()
        return copy
    }

    var volumeText: String { isMuted ? "Muted" : "\(Int((volume * 100).rounded())) %" }
}

enum BufferSizes {
    static let standard = [64, 128, 256, 512, 1024]

    /// Sizes both devices accept, plus the current one so the picker always has a selection.
    static func choices(input: AudioDevice?, output: AudioDevice?, current: Int) -> [Int] {
        let ranges = [input, output].compactMap { $0?.bufferFrameRange }
        let allowed = standard.filter { size in ranges.allSatisfy { $0.contains(size) } }
        return Set(allowed).union([current]).sorted()
    }

    static func label(frames: Int, sampleRate: Double) -> String {
        let rate = sampleRate > 0 ? sampleRate : 48_000
        let ms = (Double(frames) / rate * 1000).formatted(.number.precision(.fractionLength(1)))
        let assumed = sampleRate > 0 ? "" : " at 48 kHz"
        return "\(frames) frames, \(ms) ms\(assumed)"
    }
}

enum Meter {
    static let labels = ["L", "R", "C", "LFE", "Ls", "Rs", "Lb", "Rb"]
    static let floor = -60.0

    static func activeChannels(_ status: AudioStatus) -> Int {
        guard status.isRunning else { return 0 }
        switch status.format {
        case .pcm(let n), .dolbyDigital(let n), .dolbyDigitalPlus(let n): return min(n, labels.count)
        case .unsupported: return 0
        case .none: return min(status.peaks.count, labels.count)
        }
    }

    static func decibels(_ peak: Float) -> Double {
        peak > 0 ? max(floor, 20 * log10(Double(peak))) : floor
    }

    /// 0...1 bar height.
    static func level(_ peak: Float) -> Double {
        min(max(1 - decibels(peak) / floor, 0), 1)
    }

    static func valueText(_ peak: Float) -> String {
        let db = decibels(peak)
        return db <= floor ? "Silent" : "\(Int(db.rounded())) dB"
    }
}
