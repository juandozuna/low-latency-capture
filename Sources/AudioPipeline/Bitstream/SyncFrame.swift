/// Header of the first AC-3 / E-AC-3 syncframe in a burst, enough to configure a decoder.
struct SyncFrame: Equatable {
    var isEnhanced: Bool
    var sampleRate: Double
    /// Channels of the independent substream, LFE included.
    var channels: Int
    /// An E-AC-3 dependent substream follows, which is how Dolby Digital Plus carries 7.1.
    var hasDependentSubstream = false

    private static let acmodChannels = [2, 1, 2, 3, 3, 4, 4, 5]
    private static let rates: [Double] = [48000, 44100, 32000]

    static func parse(_ data: UnsafeBufferPointer<UInt8>) -> SyncFrame? {
        guard data.count >= 8, data[0] == 0x0B, data[1] == 0x77 else { return nil }
        var bit = 16
        func read(_ count: Int) -> Int {
            var value = 0
            for _ in 0..<count {
                value = value << 1 | Int(data[bit >> 3] >> (7 - bit & 7) & 1)
                bit += 1
            }
            return value
        }
        let bsid = Int(data[5] >> 3)
        if bsid <= 10 {
            bit = 32
            let fscod = read(2)
            guard fscod < 3 else { return nil }
            bit = 48
            let acmod = read(3)
            if acmod & 1 != 0 && acmod != 1 { bit += 2 }
            if acmod & 4 != 0 { bit += 2 }
            if acmod == 2 { bit += 2 }
            // bsid 9 and 10 are the half and quarter rate variants.
            let rate = rates[fscod] / Double(1 << max(0, bsid - 8))
            return SyncFrame(isEnhanced: false, sampleRate: rate, channels: acmodChannels[acmod] + read(1))
        }
        guard bsid <= 16 else { return nil }
        bit = 18
        _ = read(3)
        let size = (read(11) + 1) * 2
        let fscod = read(2)
        let second = read(2)
        if fscod == 3 && second == 3 { return nil }
        let rate = fscod == 3 ? rates[second] / 2 : rates[fscod]
        let acmod = read(3)
        var frame = SyncFrame(isEnhanced: true, sampleRate: rate, channels: acmodChannels[acmod] + read(1))
        var offset = size
        while offset + 4 <= data.count, data[offset] == 0x0B, data[offset + 1] == 0x77 {
            if data[offset + 2] >> 6 == 1 { frame.hasDependentSubstream = true; break }
            offset += ((Int(data[offset + 2] & 7) << 8 | Int(data[offset + 3])) + 1) * 2
        }
        return frame
    }
}
