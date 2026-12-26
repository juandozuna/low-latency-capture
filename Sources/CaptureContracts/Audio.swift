import Foundation

public enum DetectedAudioFormat: Sendable, Equatable {
    case none
    case pcm(channels: Int)
    case dolbyDigital(channels: Int)
    case dolbyDigitalPlus(channels: Int)
    /// Recognised but not playable, for example "DTS" or "Dolby TrueHD". Output stays muted.
    case unsupported(String)
}

public struct AudioDevice: Sendable, Equatable, Identifiable {
    public var uid: String
    public var name: String
    public var inputChannels: Int
    public var outputChannels: Int
    public var sampleRate: Double
    public var bufferFrameRange: ClosedRange<Int>
    public var id: String { uid }
    public init(uid: String, name: String, inputChannels: Int, outputChannels: Int, sampleRate: Double, bufferFrameRange: ClosedRange<Int>) {
        self.uid = uid; self.name = name; self.inputChannels = inputChannels; self.outputChannels = outputChannels
        self.sampleRate = sampleRate; self.bufferFrameRange = bufferFrameRange
    }
}

/// Whether the input's own volume leaves samples untouched, which Dolby detection needs.
public enum InputGainState: Sendable, Equatable {
    case unity
    case adjusted
    case muted
    case unknown
}

public struct AudioStatus: Sendable, Equatable {
    public var isRunning = false
    public var format: DetectedAudioFormat = .none
    public var sampleRate: Double = 0
    /// Peak per channel, 0...1, WAVE order (L R C LFE Ls Rs Lrs Rrs).
    public var peaks: [Float] = []
    /// Total audio delay added by the app and both device buffers.
    public var latencyMilliseconds: Double = 0
    /// How far the two device clocks differ, in parts per million.
    public var clockDriftPPM: Double = 0
    public var underruns: Int = 0
    /// What the devices really use. Larger than requested when one refused the size.
    public var bufferFrames: Int = 0
    /// Unless `.unity`, Dolby cannot be recognised and would be heard as noise.
    public var inputGain: InputGainState = .unknown
    public init() {}
}

public enum AudioEngineError: Error, Sendable, Equatable {
    case permissionDenied
    case deviceNotFound(String)
    case formatNotSupported
    case system(operation: String, status: Int32)
}

public protocol AudioEngine: AnyObject, Sendable {
    /// Full list at once, then on every change.
    func devices() -> AsyncStream<[AudioDevice]>
    /// Plays from a Core Audio input. `fallbackInputUID` is the device paired with the card.
    func start(settings: AudioSettings, fallbackInputUID: String?) async throws
    /// Plays from audio pushed into the returned sink (NDI).
    func startExternal(settings: AudioSettings) async throws -> any AudioSink
    /// Where external audio goes. Always valid: samples are dropped while nothing plays them.
    var externalSink: any AudioSink { get }
    /// Applies changes live. Only a device or buffer change may interrupt sound.
    func update(settings: AudioSettings) async throws
    func stop() async
    /// Problems while running, including a recovery that failed.
    func errors() -> AsyncStream<AudioEngineError>
    /// Cheap snapshot, safe to poll at 30 Hz.
    func status() -> AudioStatus
}
