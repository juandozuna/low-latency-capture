import CaptureContracts
import Testing
@testable import DeviceDiscovery

private let card = USBIdentity(vendorID: 0xEBA4, productID: 0x7588, locationID: 0x0113_0000)

private func input(_ token: String, model: String = "Card:EBA4:7588", channels: Int = 2) -> Matching.AudioInput {
    Matching.AudioInput(uid: "AppleUSBAudioEngine:Maker:Card:\(token):1", modelUID: model, channels: channels)
}

struct MatchingTests {
    @Test func parsesUniqueIDWithDroppedZeros() {
        #expect(Matching.usbIdentity(fromUniqueID: "0x1130000eba47588") == card)
        #expect(Matching.usbIdentity(fromUniqueID: "0x01130000eba47588") == card)
    }

    @Test(arguments: ["", "0x", "0xeba47588", "1130000eba47588", "0x1130000eba4758g", "0x+130000eba47588",
                      "0x101130000eba47588", "C7C2EA62-70D0-47CC-9264-E3D200000001"])
    func rejectsOtherUniqueIDs(_ id: String) {
        #expect(Matching.usbIdentity(fromUniqueID: id) == nil)
    }

    @Test func pairsAudioBySerialOrLocation() {
        let bySerial = input("HU123450"), byLocation = input("1130000")
        #expect(Matching.audioInput(for: card, serial: "HU123450", others: [], inputs: [bySerial]) == bySerial)
        #expect(Matching.audioInput(for: card, serial: nil, others: [], inputs: [byLocation]) == byLocation)
    }

    @Test func refusesUncertainAudio() {
        let twin = USBIdentity(vendorID: 0xEBA4, productID: 0x7588, locationID: 0x0114_0000)
        #expect(Matching.audioInput(for: card, serial: "HU123450", others: [(twin, "HU123450")], inputs: [input("HU123450")]) == nil)
        #expect(Matching.audioInput(for: card, serial: nil, others: [], inputs: [input("1140000")]) == nil)
        #expect(Matching.audioInput(for: card, serial: "A", others: [], inputs: [input("A", model: "Other:0001:0002")]) == nil)
        #expect(Matching.audioInput(for: card, serial: "A", others: [], inputs: [input("A", channels: 0)]) == nil)
    }

    @Test func edidSupportByUSBID() {
        func support(_ vendor: UInt16, _ product: UInt16) -> EDIDSupport {
            Matching.edidSupport(for: USBIdentity(vendorID: vendor, productID: product, locationID: 0))
        }
        #expect(support(0x534D, 0x2109) == .writable(.ms2109EEPROM))
        guard case .experimental(.ms2130Flash, let risk) = support(0x345F, 0x2130) else {
            Issue.record("MS2130 writing must be experimental"); return
        }
        #expect(risk.contains("never been tested"))
        guard case .readOnly = support(0xEBA4, 0x7588) else { Issue.record("not read-only"); return }
    }

    @Test func warningRules() {
        let mjpeg = WireFormat(codec: .mjpeg, width: 1920, height: 1080, frameRates: [60])
        let raw = WireFormat(codec: .uncompressed, width: 640, height: 480, frameRates: [30])
        func warnings(_ wire: [WireFormat], speed: UInt64? = 480_000_000, bcd: Int? = 0x0200,
                      audio: String? = "uid") -> Set<DeviceWarning> {
            Matching.warnings(wireFormats: wire, linkSpeed: speed, bcdUSB: bcd,
                              edidSupport: .readOnly(reason: ""), audioDeviceUID: audio)
        }
        #expect(warnings([mjpeg]) == [.compressedOnly])
        #expect(warnings([mjpeg, raw]) == [])
        #expect(warnings([]) == [.unreadableDetails])
        #expect(warnings([raw], bcd: 0x0210) == [.slowLink])
        #expect(warnings([raw], speed: 5_000_000_000, bcd: 0x0320) == [])
        #expect(warnings([raw], audio: nil) == [.noAudioDevice])
    }

    @Test func formatsAreBestFirstWithWireCodec() {
        let v420: UInt32 = 0x3432_3076, yuvs: UInt32 = 0x7975_7673
        let frames = [
            UVCFrame(codec: .mjpeg, width: 1920, height: 1080, frameRates: [60, 30]),
            UVCFrame(codec: .uncompressed, fourCC: "YUY2", width: 1920, height: 1080, frameRates: [30]),
        ]
        let formats = Matching.formats(from: [
            Matching.Mode(width: 1280, height: 720, pixelFormat: v420, frameRates: [60]),
            Matching.Mode(width: 1920, height: 1080, pixelFormat: yuvs, frameRates: [30]),
            Matching.Mode(width: 1920, height: 1080, pixelFormat: v420, frameRates: [30, 60.00024]),
        ], frames: frames)
        #expect(formats.map(\.shortName) == ["1080p60", "1080p30", "1080p30", "720p60"])
        #expect(Set(formats.filter { $0.pixelFormat == yuvs }.map(\.codec)) == [.uncompressed])
        #expect(formats.first?.codec == .mjpeg)
        #expect(formats.last?.codec == .unknown)
    }
}
