import CNDI
import CaptureContracts
import CoreVideo
import Foundation
import Testing
@testable import NDIBridge

private let missingRuntime = NDIRuntime(paths: ["/nonexistent/libndi.dylib"])

@Test func planarBecomesInterleavedAndScaled() {
    // Two channels of three samples, with one unused sample of padding per plane.
    let planar: [Float] = [1, 2, 3, -100, 4, 5, 6, -100]
    var output = [Float](repeating: 0, count: 6)
    planar.withUnsafeBytes { source in
        output.withUnsafeMutableBufferPointer { out in
            interleave(planar: source.baseAddress!, channelStride: 16, frames: 3, channels: 2, gain: 0.5, into: out.baseAddress!)
        }
    }
    #expect(output == [0.5, 2, 1, 2.5, 1.5, 3])
}

private func copied(_ source: [UInt8], field: NDIField, outputRows: Int) -> [UInt8] {
    // Source: two lines, stride 3, 2 bytes used. Destination stride 4.
    var output = [UInt8](repeating: 0, count: outputRows * 4)
    source.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { out in
            copyLines(from: input.baseAddress!, sourceStride: 3, to: out.baseAddress!, destinationStride: 4,
                      rowBytes: 2, rows: 2, field: field)
        }
    }
    return output
}

@Test func copyRespectsBothStrides() {
    #expect(copied([1, 2, 9, 3, 4, 9], field: .whole, outputRows: 2) == [1, 2, 0, 0, 3, 4, 0, 0])
}

@Test func fieldsAreLineDoubled() {
    #expect(copied([1, 2, 9, 3, 4, 9], field: .upper, outputRows: 4) == [1, 2, 0, 0, 1, 2, 0, 0, 3, 4, 0, 0, 3, 4, 0, 0])
    #expect(copied([1, 2, 9, 3, 4, 9], field: .lower, outputRows: 4) == [1, 2, 0, 0, 1, 2, 0, 0, 1, 2, 0, 0, 3, 4, 0, 0])
}

@Test func uyvaBecomesUYVYPixelBuffer() throws {
    // 4x2 pixels: two UYVY lines of 8 bytes, then the alpha plane that must be ignored.
    let data: [UInt8] = Array(0..<16) + [UInt8](repeating: 0xFF, count: 8)
    try data.withUnsafeBufferPointer { pointer in
        var video = cndi_video()
        video.width = 4
        video.height = 2
        video.fourcc = CNDI_FOURCC_UYVA
        video.scan = Int32(CNDI_SCAN_PROGRESSIVE.rawValue)
        video.data = pointer.baseAddress
        var buffers = NDIPixelBuffers()
        let made = buffers.makeBuffer(from: video)
        let buffer = try #require(made)
        #expect(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_422YpCbCr8)
        #expect(CVPixelBufferGetIOSurface(buffer) != nil)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let second = base + CVPixelBufferGetBytesPerRow(buffer)
        #expect(Array(UnsafeBufferPointer(start: second, count: 8)) == Array(8..<16))
    }
}

@Test func fieldFormatRunsAtFieldRate() {
    var video = cndi_video()
    video.width = 1920
    video.height = 540
    video.rate_numerator = 30000
    video.rate_denominator = 1001
    video.scan = Int32(CNDI_SCAN_FIELD_1.rawValue)
    let format = ndiVideoFormat(video, height: 1080)
    #expect(format.height == 1080)
    #expect(abs(format.frameRate - 59.94) < 0.01)
}

@Test func deviceIDComesFromTheSourceNameOnly() {
    let first = ndiDescriptor(name: "PC (Game)", webControl: nil)
    let later = ndiDescriptor(name: "PC (Game)", webControl: URL(string: "http://10.0.0.2/"))
    #expect(first.id == later.id)
    #expect(first.id.rawValue == "ndi:PC (Game)")
    #expect(first.kind == .ndi)
    #expect(later.edidSupport == .managedByEncoder(URL(string: "http://10.0.0.2/")))
}

@Test func sourceListIgnoresOrderAndDuplicates() {
    #expect(normalizedSourceNames(["b", "a", "b", ""]) == normalizedSourceNames(["a", "b"]))
    #expect(normalizedSourceNames(["a"]) != normalizedSourceNames(["a", "b"]))
}

@Test func missingRuntimeIsReported() throws {
    #expect(missingRuntime.status == .missing)
    #expect(!missingRuntime.failure.isEmpty)
    let factory = NDICaptureSourceFactory(receiverName: "test", audioFullScale: 10,
                                          runtime: missingRuntime, webControl: NDIWebControlStore())
    #expect(throws: CaptureError.runtimeMissing(missingRuntime.failure)) {
        _ = try factory.makeSource(for: ndiDescriptor(name: "PC (Game)", webControl: nil))
    }
}

@Test func missingRuntimeListsNothing() async {
    let catalog = NDICatalog(runtime: missingRuntime, webControl: NDIWebControlStore())
    var iterator = catalog.devices().makeAsyncIterator()
    #expect(await iterator.next() == [])
}

private let testFormat = VideoFormat(width: 1920, height: 1080, frameRate: 60, pixelFormat: 0, codec: .ndi)

@Test func pictureLossAndReturn() {
    var monitor = NDIPictureMonitor(startedAt: 0)
    #expect(monitor.video(format: testFormat, at: 0.1) == [.started(testFormat)])
    #expect(monitor.tick(connected: true, at: 0.5).isEmpty)
    #expect(monitor.tick(connected: true, at: 1.2) == [.noPicture])
    #expect(monitor.tick(connected: true, at: 1.3).isEmpty)
    #expect(monitor.video(format: testFormat, at: 1.4) == [.pictureRestored])
}

@Test func disconnectAndReconnect() {
    var monitor = NDIPictureMonitor(startedAt: 0)
    _ = monitor.video(format: testFormat, at: 0.1)
    #expect(monitor.tick(connected: false, at: 0.2).isEmpty)
    #expect(monitor.tick(connected: false, at: 1.3) == [.disconnected])
    #expect(monitor.tick(connected: false, at: 3).isEmpty)
    #expect(monitor.video(format: testFormat, at: 4) == [.started(testFormat)])
}
