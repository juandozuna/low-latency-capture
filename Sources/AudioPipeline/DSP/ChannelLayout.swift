import AudioToolbox

/// Turns any form of AudioChannelLayout (descriptions, tag or bitmap) into one label per channel.
enum ChannelLayout {
    static func labels(_ raw: UnsafeRawPointer, size: Int) throws -> [AudioChannelLabel] {
        let header = MemoryLayout<AudioChannelLayout>.offset(of: \AudioChannelLayout.mChannelDescriptions)!
        guard size >= header else { throw DolbyDecoder.Failure(operation: "read channel layout", status: -50) }
        let layout = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        let tag = layout.pointee.mChannelLayoutTag
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            let count = min(Int(layout.pointee.mNumberChannelDescriptions),
                            (size - header) / MemoryLayout<AudioChannelDescription>.stride)
            let first = (raw + header).assumingMemoryBound(to: AudioChannelDescription.self)
            return (0..<count).map { first[$0].mChannelLabel }
        }
        if tag == kAudioChannelLayoutTag_UseChannelBitmap {
            var bitmap = layout.pointee.mChannelBitmap
            return try expand(kAudioFormatProperty_ChannelLayoutForBitmap, &bitmap)
        }
        var value = tag
        return try expand(kAudioFormatProperty_ChannelLayoutForTag, &value)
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
        guard status == noErr,
              raw.assumingMemoryBound(to: AudioChannelLayout.self).pointee.mChannelLayoutTag
                == kAudioChannelLayoutTag_UseChannelDescriptions
        else { throw DolbyDecoder.Failure(operation: "expand channel layout", status: status) }
        return try labels(raw, size: Int(size))
    }
}
