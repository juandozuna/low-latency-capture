import CaptureContracts
import CoreAudioTypes

/// Output-by-input gain matrix, row major.
struct MixMatrix: Equatable {
    let outputs: Int
    let inputs: Int
    var gains: [Float]

    init(outputs: Int, inputs: Int) {
        self.outputs = outputs
        self.inputs = inputs
        gains = Array(repeating: 0, count: outputs * inputs)
    }

    subscript(output: Int, input: Int) -> Float {
        get { gains[output * inputs + input] }
        set { gains[output * inputs + input] = newValue }
    }
}

/// WAVE slots used everywhere inside the module: L R C LFE Ls Rs Lrs Rrs.
enum ChannelMap {
    static let slots = 8
    static let minus3dB: Float = 0.70710678
    static let maxOutputs = 32

    /// Layout size (2, 6 or 8) used for an input with `channels` channels. Mono becomes 2.
    static func layoutChannels(_ channels: Int) -> Int {
        channels >= 8 ? 8 : channels >= 6 ? 6 : 2
    }

    /// Maps a decoder's channel order, given as Core Audio labels, to the 8 WAVE slots.
    static func waveMatrix(labels: [AudioChannelLabel]) -> MixMatrix {
        var matrix = MixMatrix(outputs: slots, inputs: labels.count)
        let hasSide = labels.contains {
            $0 == kAudioChannelLabel_LeftSurround || $0 == kAudioChannelLabel_LeftSurroundDirect
        }
        for (input, label) in labels.enumerated() {
            switch label {
            case kAudioChannelLabel_Left: matrix[0, input] = 1
            case kAudioChannelLabel_Right: matrix[1, input] = 1
            case kAudioChannelLabel_Center, kAudioChannelLabel_Mono: matrix[2, input] = 1
            case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2: matrix[3, input] = 1
            case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_LeftSurroundDirect: matrix[4, input] = 1
            case kAudioChannelLabel_RightSurround, kAudioChannelLabel_RightSurroundDirect: matrix[5, input] = 1
            case kAudioChannelLabel_RearSurroundLeft: matrix[hasSide ? 6 : 4, input] = 1
            case kAudioChannelLabel_RearSurroundRight: matrix[hasSide ? 7 : 5, input] = 1
            case kAudioChannelLabel_CenterSurround:
                matrix[4, input] = minus3dB
                matrix[5, input] = minus3dB
            default: break
            }
        }
        return matrix
    }

    /// Smallest layout that holds every slot the matrix feeds.
    static func layoutChannels(of matrix: MixMatrix) -> Int {
        var highest = 0
        for slot in 0..<matrix.outputs where (0..<matrix.inputs).contains(where: { matrix[slot, $0] != 0 }) {
            highest = slot
        }
        return highest >= 6 ? 8 : highest >= 2 ? 6 : 2
    }

    /// Device channel for each WAVE slot according to the device's preferred layout.
    static func positions(labels: [AudioChannelLabel]) -> [Int?] {
        func find(_ wanted: AudioChannelLabel...) -> Int? {
            for label in wanted {
                if let index = labels.firstIndex(of: label) { return index }
            }
            return nil
        }
        let sideLeft = find(kAudioChannelLabel_LeftSurround, kAudioChannelLabel_LeftSurroundDirect)
        let sideRight = find(kAudioChannelLabel_RightSurround, kAudioChannelLabel_RightSurroundDirect)
        let rearLeft = find(kAudioChannelLabel_RearSurroundLeft)
        let rearRight = find(kAudioChannelLabel_RearSurroundRight)
        return [
            find(kAudioChannelLabel_Left), find(kAudioChannelLabel_Right),
            find(kAudioChannelLabel_Center), find(kAudioChannelLabel_LFEScreen),
            sideLeft ?? rearLeft, sideRight ?? rearRight,
            sideLeft == nil ? nil : rearLeft, sideRight == nil ? nil : rearRight,
        ]
    }

    /// Matrix from the 8 WAVE slots to the device channels.
    /// - Parameters:
    ///   - source: 2, 6 or 8.
    ///   - labels: preferred layout of the device, one per channel (may be unknown).
    ///   - stereoPair: the device's preferred stereo channels, zero based.
    static func outputMatrix(source: Int, outputs: Int, labels: [AudioChannelLabel],
                             stereoPair: (Int, Int), mode: DownmixMode) -> MixMatrix {
        let count = min(outputs, maxOutputs)
        var matrix = MixMatrix(outputs: count, inputs: slots)
        guard count > 0 else { return matrix }
        let found = positions(labels: Array(labels.prefix(count)))
        let needed = 0..<min(source, slots)

        if mode == .off {
            let known = found.contains { $0 != nil }
            for slot in needed {
                if known {
                    if let output = found[slot] { matrix[output, slot] = 1 }
                } else if slot < count {
                    matrix[slot, slot] = 1
                }
            }
            return matrix
        }

        if mode == .auto, source > 2 {
            let targets = needed.compactMap { found[$0] }
            if targets.count == needed.count, Set(targets).count == targets.count {
                for slot in needed { matrix[found[slot]!, slot] = 1 }
                return matrix
            }
            // 7.1 on a 5.1 system: the rear pair joins the surrounds, 3 dB down like every BS.775 fold.
            let main = (0..<6).compactMap { found[$0] }
            if source == 8, main.count == 6, Set(main).count == 6 {
                for slot in 0..<6 { matrix[main[slot], slot] = 1 }
                matrix[main[4], 6] = minus3dB
                matrix[main[5], 7] = minus3dB
                return matrix
            }
        }

        // ITU-R BS.775 Lo/Ro, LFE left out.
        var left: [Float] = [1, 0, minus3dB, 0, minus3dB, 0, minus3dB, 0]
        var right: [Float] = [0, 1, minus3dB, 0, 0, minus3dB, 0, minus3dB]
        for slot in source..<max(source, slots) { left[slot] = 0; right[slot] = 0 }

        if count == 1 {
            for slot in 0..<slots { matrix[0, slot] = (left[slot] + right[slot]) * 0.5 }
            return matrix
        }
        var pair = (found[0], found[1])
        if pair.0 == nil || pair.1 == nil {
            let preferred = stereoPair.0 != stereoPair.1 && (0..<count).contains(stereoPair.0)
                && (0..<count).contains(stereoPair.1)
            pair = preferred ? (stereoPair.0, stereoPair.1) : (0, 1)
        }
        for slot in 0..<slots {
            matrix[pair.0!, slot] = left[slot]
            matrix[pair.1!, slot] = right[slot]
        }
        return matrix
    }
}
