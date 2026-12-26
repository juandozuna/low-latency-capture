import Foundation

public enum DisplayMode: String, Sendable, Codable, CaseIterable { case lowestLatency, smooth }
public enum ScalingMode: String, Sendable, Codable, CaseIterable { case fit, fill, integer, oneToOne }
public enum ScalingFilter: String, Sendable, Codable, CaseIterable { case sharp, smooth }
public enum ColorRange: String, Sendable, Codable, CaseIterable { case auto, limited, full }
public enum ColorMatrix: String, Sendable, Codable, CaseIterable { case auto, bt601, bt709 }
public enum AspectOverride: String, Sendable, Codable, CaseIterable { case source, ratio16x9, ratio4x3, ratio21x9 }

/// Source pixels removed from each edge.
public struct CropInsets: Sendable, Codable, Equatable {
    public var top = 0, bottom = 0, left = 0, right = 0
    public init(top: Int = 0, bottom: Int = 0, left: Int = 0, right: Int = 0) {
        self.top = top; self.bottom = bottom; self.left = left; self.right = right
    }
}

public struct VideoSettings: Sendable, Codable, Equatable {
    public var format: VideoFormat?
    public var displayMode: DisplayMode = .lowestLatency
    public var scaling: ScalingMode = .fit
    public var filter: ScalingFilter = .sharp
    public var range: ColorRange = .auto
    public var matrix: ColorMatrix = .auto
    public var aspect: AspectOverride = .source
    public var crop = CropInsets()
    /// Each from -1 to 1. Zero leaves the picture untouched.
    public var brightness: Double = 0
    public var contrast: Double = 0
    public var saturation: Double = 0
    public init() {}
}

public enum DownmixMode: String, Sendable, Codable, CaseIterable { case auto, stereo, off }

public struct AudioSettings: Sendable, Codable, Equatable {
    /// Core Audio UIDs. Nil input means the device paired with the card, nil output means the system default.
    public var inputUID: String?
    public var outputUID: String?
    public var volume: Double = 1
    public var isMuted = false
    /// Hardware buffer in frames.
    public var bufferFrames: Int = 128
    /// Positive delays audio. Negative values are clamped to what the buffer allows, since video is never delayed.
    public var offsetMilliseconds: Double = 0
    public var downmix: DownmixMode = .auto
    public init() {}
}

public struct DeviceProfile: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var video: VideoSettings
    public var audio: AudioSettings
    public init(id: UUID = UUID(), name: String, video: VideoSettings = .init(), audio: AudioSettings = .init()) {
        self.id = id; self.name = name; self.video = video; self.audio = audio
    }
}
