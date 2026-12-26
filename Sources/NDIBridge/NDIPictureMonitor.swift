import CaptureContracts

/// Turns frame arrivals and connection state into capture events.
struct NDIPictureMonitor {
    static let timeout = 1.0

    private var format: VideoFormat?
    private var lastVideo: Double
    private var lostSince: Double?
    private var everConnected = false
    private var noPicture = false
    private var disconnected = false

    init(startedAt: Double) { lastVideo = startedAt }

    mutating func video(format new: VideoFormat, at time: Double) -> [CaptureEvent] {
        var events: [CaptureEvent] = []
        let restarted = format != new || disconnected
        if restarted { events.append(.started(new)) }
        if noPicture { events.append(.pictureRestored) }
        format = new
        lastVideo = time
        lostSince = nil
        everConnected = true
        noPicture = false
        disconnected = false
        return events
    }

    mutating func tick(connected: Bool, at time: Double) -> [CaptureEvent] {
        if connected {
            everConnected = true
            lostSince = nil
        } else if everConnected {
            if lostSince == nil { lostSince = time }
            if !disconnected, time - (lostSince ?? time) >= Self.timeout {
                disconnected = true
                return [.disconnected]
            }
        }
        // A short drop is reported as disconnected, not as a missing picture.
        if !noPicture, !disconnected, lostSince == nil, time - lastVideo >= Self.timeout {
            noPicture = true
            return [.noPicture]
        }
        return []
    }
}
