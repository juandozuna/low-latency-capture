import CaptureContracts
import Testing
@testable import DeviceDiscovery

/// Configuration descriptor of an eba4:7588 card, read with the no-open call.
private let card: [UInt8] = {
    let hex = """
    090253010401008064080b0002010000040904000000010100040924010001290001010c24020101020002000000000b
    24060201020300030000092403030101000200090401000001020001090401010101020000072401030101000b240201
    0202100180bb0009058301b00104000007250100000100080b02020e03000509040200000e0100050d240100014f0040
    787d01010311240201010200000000000000000200001d24060292423946d00ce34a87833133f9eaaa3b0a010104ff03
    0000000b2405030200000200000009240304010100030009040300000e0200000e240101630082000401010101000b24
    06010201010000020022240701028007380400ec1d2000ec1d2000a41f000a8b0200020a8b0200151605002224070202
    0005d00200ec1d2000ec1d2000100e000a8b0200020a8b02001516050006240d01010409040301010e02000007058201
    001401
    """.filter(\.isHexDigit)
    return stride(from: 0, to: hex.count, by: 2).map {
        UInt8(hex.dropFirst($0).prefix(2), radix: 16)!
    }
}()

/// A VideoStreaming interface followed by the given class descriptors.
private func streaming(_ descriptors: [UInt8]...) -> [UInt8] {
    [9, 4, 1, 0, 1, 0x0E, 2, 0, 0] + descriptors.flatMap { $0 }
}

private func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }

struct UVCDescriptorsTests {
    @Test func readsTheCard() {
        #expect(card.count == 339)
        #expect(UVCDescriptors.wireFormats(from: UVCDescriptors.frames(inConfiguration: card)) == [
            WireFormat(codec: .mjpeg, width: 1920, height: 1080, frameRates: [60, 30]),
            WireFormat(codec: .mjpeg, width: 1280, height: 720, frameRates: [60, 30]),
        ])
    }

    @Test func survivesTruncationAtEveryByte() {
        for length in 0..<card.count {
            #expect(UVCDescriptors.frames(inConfiguration: Array(card.prefix(length))).count <= 4)
        }
    }

    @Test func stopsAtBadLengths() {
        #expect(UVCDescriptors.frames(inConfiguration: streaming([0, 0x24, 7])).isEmpty)
        #expect(UVCDescriptors.frames(inConfiguration: streaming([200, 0x24, 7])).isEmpty)
    }

    @Test func skipsFrameWithMoreIntervalsThanBytes() {
        let format: [UInt8] = [11, 0x24, 0x06, 1, 1, 0, 1, 0, 0, 0, 0]
        var frame: [UInt8] = [30, 0x24, 0x07, 1, 0, 0x80, 7, 0x38, 4] + [UInt8](repeating: 0, count: 16) + [9] + le32(333_333)
        #expect(UVCDescriptors.frames(inConfiguration: streaming(format, frame)).isEmpty)
        frame[25] = 1
        #expect(UVCDescriptors.frames(inConfiguration: streaming(format, frame)).map(\.frameRates) == [[30]])
    }

    @Test func readsFrameBasedContinuousIntervals() {
        let format: [UInt8] = [28, 0x24, 0x10, 1, 1] + Array("H264".utf8) + [UInt8](repeating: 0, count: 19)
        let frame: [UInt8] = [38, 0x24, 0x11, 1, 0, 0x80, 7, 0x38, 4] + [UInt8](repeating: 0, count: 12)
            + [0] + [UInt8](repeating: 0, count: 4) + le32(166_666) + le32(666_666) + le32(166_666)
        let frames = UVCDescriptors.frames(inConfiguration: streaming(format, frame))
        #expect(frames.map(\.codec) == [.h264])
        #expect(frames.first?.frameRates.first == 60)
        #expect(frames.first?.frameRates.last == 15)
    }

    @Test func ignoresVideoControlSubtypes() {
        // Subtype 6 is an extension unit here, not an MJPEG format.
        let control: [UInt8] = [9, 4, 0, 0, 1, 0x0E, 1, 0, 0]
        let unit: [UInt8] = [11, 0x24, 0x06, 2, 0, 0, 0, 0, 0, 0, 0]
        #expect(UVCDescriptors.frames(inConfiguration: control + unit).isEmpty)
    }
}
