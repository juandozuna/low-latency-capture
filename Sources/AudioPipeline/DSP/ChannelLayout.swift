import AudioToolbox

/// Turns any form of AudioChannelLayout (descriptions, tag or bitmap) into one label per channel.
enum ChannelLayout {
    private static let header = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelDescriptions)!

    static func labels(_ raw: UnsafeRawPointer, size: Int) throws -> [AudioChannelLabel] {
        guard size >= header else { throw DolbyDecoder.Failure(operation: "read channel layout", status: -50) }
        let layout = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        let tag = layout.pointee.mChannelLayoutTag
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions { return described(raw, size: size) }
        if tag == kAudioChannelLayoutTag_UseChannelBitmap {
            var bitmap = layout.pointee.mChannelBitmap
            return try expand(kAudioFormatProperty_ChannelLayoutForBitmap, &bitmap)
        }
        var value = tag
        return try expand(kAudioFormatProperty_ChannelLayoutForTag, &value)
    }

    private static func described(_ raw: UnsafeRawPointer, size: Int) -> [AudioChannelLabel] {
        let layout = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        let count = min(Int(layout.pointee.mNumberChannelDescriptions),
                        (size - header) / MemoryLayout<AudioChannelDescription>.stride)
        let first = (raw + header).assumingMemoryBound(to: AudioChannelDescription.self)
        return (0..<count).map { first[$0].mChannelLabel }
    }

    private static func expand<Specifier>(_ property: AudioFormatPropertyID,
                                          _ specifier: inout Specifier) throws -> [AudioChannelLabel] {
        let specifierSize = UInt32(MemoryLayout<Specifier>.size)
        var size: UInt32 = 0
        var status = withUnsafeBytes(of: &specifier) {
            AudioFormatGetPropertyInfo(property, specifierSize, $0.baseAddress, &size)
        }
        guard status == noErr, size > 0 else {
            throw DolbyDecoder.Failure(operation: "expand channel layout", status: status)
        }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        status = withUnsafeBytes(of: &specifier) {
            AudioFormatGetProperty(property, specifierSize, $0.baseAddress, &size, raw)
        }
        // The expanded layout has its descriptions filled in but keeps the original tag.
        guard status == noErr, Int(size) > header else {
            throw DolbyDecoder.Failure(operation: "expand channel layout", status: status)
        }
        return described(raw, size: Int(size))
    }
}
