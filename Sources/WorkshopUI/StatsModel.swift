import CaptureContracts
import Foundation

struct StatsMetric: Equatable, Identifiable {
    var label: String
    var value: String
    var spoken: String
    var id: String { label }
}

struct StatsPoint: Equatable, Identifiable {
    /// Zero is now, negative is the past.
    var secondsAgo: Double
    var frameAge: Double
    /// Nil while audio is stopped.
    var drift: Double?
    var id: Double { secondsAgo }
}

enum StatsText {
    static let missing = "–"
    static let frameAgeNote = "Frame age runs from the frame reaching the app to it being shown. It leaves out the card and USB delay."

    static func metrics(_ sample: StatsSample?) -> [StatsMetric] {
        let video = sample?.video
        let audio = sample.flatMap { $0.audio.isRunning ? $0.audio : nil }
        func number(_ label: String, _ value: Double?, _ digits: Int, _ unit: String, _ spokenUnit: String) -> StatsMetric {
            guard let value else { return StatsMetric(label: label, value: missing, spoken: "no data") }
            let text = value.formatted(.number.precision(.fractionLength(digits)))
            return StatsMetric(label: label, value: "\(text) \(unit)", spoken: "\(text) \(spokenUnit)")
        }
        func count(_ label: String, _ value: Int?) -> StatsMetric {
            let text = value.map(String.init)
            return StatsMetric(label: label, value: text ?? missing, spoken: text ?? "no data")
        }
        return [
            number("Capture", video?.captureFPS, 1, "fps", "frames per second"),
            number("Shown", video?.presentFPS, 1, "fps", "frames per second"),
            count("Dropped", video?.dropped),
            count("Repeated", video?.repeated),
            number("Frame age", video?.frameAgeMilliseconds, 1, "ms", "milliseconds"),
            number("Audio delay", audio?.latencyMilliseconds, 1, "ms", "milliseconds"),
            number("Clock drift", audio?.clockDriftPPM, 0, "ppm", "parts per million"),
            count("Underruns", audio?.underruns),
        ]
    }

    static func history(_ samples: [StatsSample], seconds: Double = 60) -> [StatsPoint] {
        guard let now = samples.last?.time else { return [] }
        return samples.compactMap {
            let ago = $0.time.timeIntervalSince(now)
            guard ago >= -seconds else { return nil }
            return StatsPoint(secondsAgo: ago, frameAge: $0.video.frameAgeMilliseconds,
                              drift: $0.audio.isRunning ? $0.audio.clockDriftPPM : nil)
        }
    }

    /// The card is normally not the display the window is on, so prefer another one.
    static func testDisplay(chosen: UInt32?, displays: [DisplayInfo], current: UInt32?) -> UInt32? {
        if let chosen, displays.contains(where: { $0.id == chosen }) { return chosen }
        return (displays.first { $0.id != current } ?? displays.first)?.id
    }

    static func milliseconds(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(1)))) ms"
    }
}
