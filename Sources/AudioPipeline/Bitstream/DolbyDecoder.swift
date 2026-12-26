import AudioToolbox

/// AC-3 / E-AC-3 to float in WAVE order through AudioConverter. Not real-time safe; one thread at a time.
final class DolbyDecoder {
    struct Failure: Error, Equatable {
        var operation: String
        var status: OSStatus
    }

    struct Block {
        var frames: Int
        var sampleRate: Double
        /// 2, 6 or 8.
        var channels: Int
    }

    static let maxFrames = 4096

    private struct Config: Equatable {
        var enhanced: Bool
        var sampleRate: Double
        var channels: Int
    }

    private struct PacketSource {
        var data: UnsafeMutableRawPointer?
        var size: UInt32 = 0
        var channels: UInt32 = 0
        var description: UnsafeMutablePointer<AudioStreamPacketDescription>
    }

    private static let noMoreData: OSStatus = 0x6E6F_6D64 // 'nomd'

    private var converter: AudioConverterRef?
    private var config: Config?
    private var decodedChannels = 0
    private var matrix = MixMatrix(outputs: 0, inputs: 0)
    private var layoutSize = 2
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: maxFrames * ChannelMap.slots)
    private let source = UnsafeMutablePointer<PacketSource>.allocate(capacity: 1)

    init() {
        let description = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
        source.initialize(to: PacketSource(description: description))
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
        source.pointee.description.deallocate()
        source.deallocate()
        scratch.deallocate()
    }

    /// Forget decoder history after a gap in the stream.
    func reset() {
        if let converter { AudioConverterReset(converter) }
    }

    /// Decodes one burst payload into `output` (8 floats per frame, room for `maxFrames`).
    func decode(_ payload: UnsafeMutableBufferPointer<UInt8>, into output: UnsafeMutablePointer<Float>) throws -> Block {
        guard let frame = SyncFrame.parse(UnsafeBufferPointer(payload)) else {
            throw Failure(operation: "parse Dolby syncframe", status: kAudioConverterErr_InvalidInputSize)
        }
        try configure(for: frame)
        guard let converter, let config else {
            throw Failure(operation: "create Dolby decoder", status: kAudioConverterErr_FormatNotSupported)
        }

        source.pointee.data = UnsafeMutableRawPointer(payload.baseAddress)
        source.pointee.size = UInt32(payload.count)
        source.pointee.channels = UInt32(config.channels)

        var frames = UInt32(Self.maxFrames)
        var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
            mNumberChannels: UInt32(decodedChannels),
            mDataByteSize: UInt32(Self.maxFrames * decodedChannels * MemoryLayout<Float>.stride),
            mData: UnsafeMutableRawPointer(scratch)))
        let status = AudioConverterFillComplexBuffer(converter, { _, packets, list, description, user in
            let source = user!.assumingMemoryBound(to: PacketSource.self)
            guard source.pointee.size > 0 else {
                packets.pointee = 0
                return DolbyDecoder.noMoreData
            }
            packets.pointee = 1
            list.pointee.mBuffers.mData = source.pointee.data
            list.pointee.mBuffers.mDataByteSize = source.pointee.size
            list.pointee.mBuffers.mNumberChannels = source.pointee.channels
            source.pointee.description.pointee = AudioStreamPacketDescription(
                mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: source.pointee.size)
            description?.pointee = source.pointee.description
            source.pointee.size = 0
            return noErr
        }, UnsafeMutableRawPointer(source), &frames, &list, nil)
        guard status == noErr || status == Self.noMoreData else {
            throw Failure(operation: "decode Dolby", status: status)
        }

        for n in 0..<Int(frames) {
            for slot in 0..<ChannelMap.slots {
                var value: Float = 0
                for input in 0..<decodedChannels { value += matrix[slot, input] * scratch[n * decodedChannels + input] }
                output[n * ChannelMap.slots + slot] = value
            }
        }
        return Block(frames: Int(frames), sampleRate: config.sampleRate, channels: layoutSize)
    }

    private func configure(for frame: SyncFrame) throws {
        let channels = frame.hasDependentSubstream ? 8 : frame.channels
        let wanted = Config(enhanced: frame.isEnhanced, sampleRate: frame.sampleRate, channels: channels)
        if wanted == config, converter != nil { return }
        do {
            try open(wanted)
        } catch where frame.hasDependentSubstream {
            // Fall back to the independent substream when 7.1 is refused.
            try open(Config(enhanced: true, sampleRate: frame.sampleRate, channels: frame.channels))
        }
        // Remember what was asked for, so a fallback is not retried on every burst.
        config = wanted
    }

    private func open(_ wanted: Config) throws {
        if let converter { AudioConverterDispose(converter) }
        converter = nil
        config = nil

        var input = AudioStreamBasicDescription(
            mSampleRate: wanted.sampleRate, mFormatID: wanted.enhanced ? kAudioFormatEnhancedAC3 : kAudioFormatAC3,
            mFormatFlags: 0, mBytesPerPacket: 0, mFramesPerPacket: 1536, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(wanted.channels), mBitsPerChannel: 0, mReserved: 0)
        let bytes = UInt32(wanted.channels * MemoryLayout<Float>.stride)
        var output = AudioStreamBasicDescription(
            mSampleRate: wanted.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: bytes, mFramesPerPacket: 1,
            mBytesPerFrame: bytes, mChannelsPerFrame: UInt32(wanted.channels), mBitsPerChannel: 32, mReserved: 0)
        var created: AudioConverterRef?
        let status = AudioConverterNew(&input, &output, &created)
        guard status == noErr, let created else {
            throw Failure(operation: "create Dolby decoder", status: status)
        }
        do {
            let labels = try Self.outputLabels(of: created)
            guard labels.count == wanted.channels else {
                throw Failure(operation: "read decoder layout", status: kAudioConverterErr_FormatNotSupported)
            }
            matrix = ChannelMap.waveMatrix(labels: labels)
        } catch {
            AudioConverterDispose(created)
            throw error
        }
        converter = created
        config = wanted
        decodedChannels = wanted.channels
        layoutSize = ChannelMap.layoutChannels(of: matrix)
    }

    private static func outputLabels(of converter: AudioConverterRef) throws -> [AudioChannelLabel] {
        var size: UInt32 = 0
        var status = AudioConverterGetPropertyInfo(converter, kAudioConverterOutputChannelLayout, &size, nil)
        guard status == noErr, size > 0 else { throw Failure(operation: "read decoder layout", status: status) }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { raw.deallocate() }
        status = AudioConverterGetProperty(converter, kAudioConverterOutputChannelLayout, &size, raw)
        guard status == noErr else { throw Failure(operation: "read decoder layout", status: status) }
        return try ChannelLayout.labels(raw, size: Int(size))
    }
}
