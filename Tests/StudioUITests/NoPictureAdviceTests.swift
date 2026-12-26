import CaptureContracts
import Testing
@testable import StudioUI

struct NoPictureAdviceTests {
    private let card = DeviceDescriptor(id: DeviceID(rawValue: "a"), kind: .usb, name: "Card", edidSupport: .readOnly(reason: ""))

    @Test func soundMeansTheCardIsStuck() {
        var audio = AudioStatus()
        audio.isRunning = true
        audio.peaks = [0.05, 0.04]
        #expect(DeviceText.noPictureAdvice(device: card, audio: audio).contains("Sound still arrives"))
    }

    @Test func silenceProvesNothing() {
        var audio = AudioStatus()
        audio.isRunning = true
        audio.peaks = [0, 0]
        #expect(DeviceText.noPictureAdvice(device: card, audio: audio).contains("HDCP"))
    }
}
