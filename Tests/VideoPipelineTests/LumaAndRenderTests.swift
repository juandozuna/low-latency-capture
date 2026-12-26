import CaptureContracts
import CoreVideo
import Metal
import Testing
@testable import VideoPipeline

@Test func lumaOfEachInputFormat() {
    let video = makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    fill(video, [235])
    #expect(abs(Luma.centre(of: video)! - 235.0 / 255) < 0.001)

    let uyvy = makeBuffer(kCVPixelFormatType_422YpCbCr8)
    fill(uyvy, [128, 16, 128, 16])
    #expect(abs(Luma.centre(of: uyvy)! - 16.0 / 255) < 0.001)

    let bgra = makeBuffer(kCVPixelFormatType_32BGRA)
    fill(bgra, [255, 255, 255, 255])
    #expect(abs(Luma.centre(of: bgra)! - 1) < 0.001)

    #expect(Luma.centre(of: makeBuffer(kCVPixelFormatType_32ARGB)) == nil)
}

@Test func probeReportsTheFirstBrightFrame() {
    let probe = LumaProbe()
    let dark = makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    let bright = makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
    fill(dark, [16])
    fill(bright, [235])

    probe.receive(frame(bright))
    #expect(probe.latest == nil)

    probe.activate(true)
    probe.receive(frame(dark, arrival: 1))
    probe.arm(threshold: 0.36)
    probe.receive(frame(dark, arrival: 2))
    #expect(probe.seen == nil)
    probe.receive(frame(bright, arrival: 3))
    probe.receive(frame(bright, arrival: 4))
    #expect(probe.seen == 3)
}

/// Draws into an offscreen texture of the source's size and returns the BGRA bytes of one pixel.
private func render(_ buffer: CVPixelBuffer, settings: VideoSettings = .init(), dimmed: Bool = false) throws -> [UInt8] {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let painter = try VideoPainter(device: device)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: VideoPainter.pixelFormat, width: CVPixelBufferGetWidth(buffer),
        height: CVPixelBufferGetHeight(buffer), mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
    let target = try #require(device.makeTexture(descriptor: descriptor))
    let commandBuffer = try #require(device.makeCommandQueue()?.makeCommandBuffer())
    try painter.encode(frame(buffer), settings: settings, dimmed: dimmed, into: target, commandBuffer: commandBuffer)
    if !device.hasUnifiedMemory {
        let blit = try #require(commandBuffer.makeBlitCommandEncoder())
        blit.synchronize(resource: target)
        blit.endEncoding()
    }
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    var pixel = [UInt8](repeating: 0, count: 4)
    target.getBytes(&pixel, bytesPerRow: target.width * 4,
                    from: MTLRegionMake2D(target.width / 2, target.height / 2, 1, 1), mipmapLevel: 0)
    return pixel
}

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct RenderTests {
    @Test func bgraPassesThroughBitExact() throws {
        let buffer = makeBuffer(kCVPixelFormatType_32BGRA)
        fill(buffer, [17, 99, 201, 255])
        #expect(try render(buffer) == [17, 99, 201, 255])
        #expect(try render(buffer, dimmed: true)[2] < 100)
    }

    @Test func videoRangeWhiteAndBlack() throws {
        for (luma, expected) in [(UInt8(235), UInt8(255)), (16, 0)] {
            let buffer = makeBuffer(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            fill(buffer, plane: 0, [luma])
            fill(buffer, plane: 1, [128])
            #expect(try render(buffer) == [expected, expected, expected, 255])
        }
    }

    @Test func uyvyComponentOrder() throws {
        // BT.709 limited red: Y 63, Cb 102, Cr 240.
        let buffer = makeBuffer(kCVPixelFormatType_422YpCbCr8)
        fill(buffer, [102, 63, 240, 63])
        let pixel = try render(buffer, settings: {
            var settings = VideoSettings()
            settings.matrix = .bt709
            return settings
        }())
        #expect(pixel[2] > 250 && pixel[1] < 5 && pixel[0] < 5)
    }
}
