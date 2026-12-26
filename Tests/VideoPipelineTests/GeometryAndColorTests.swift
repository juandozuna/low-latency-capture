import CaptureContracts
import CoreGraphics
import CoreVideo
import Testing
@testable import VideoPipeline

private func layout(_ scaling: ScalingMode, _ width: Int, _ height: Int,
                    aspect: AspectOverride = .source, crop: CropInsets = .init()) -> VideoLayout {
    VideoGeometry.layout(sourceWidth: 1920, sourceHeight: 1080, crop: crop, aspect: aspect,
                         scaling: scaling, drawableWidth: width, drawableHeight: height)!
}

@Test func fitLetterboxes() {
    let result = layout(.fit, 2560, 1600)
    #expect(result.destination == CGRect(x: 0, y: 80, width: 2560, height: 1440))
    #expect(!result.isIntegerScale)
}

@Test func fillCoversAndOverflows() {
    #expect(layout(.fill, 1920, 1200).destination == CGRect(x: -107, y: 0, width: 2133, height: 1200))
}

@Test func integerScaleAndItsFallback() {
    let doubled = layout(.integer, 4000, 2400)
    #expect(doubled.destination == CGRect(x: 80, y: 120, width: 3840, height: 2160))
    #expect(doubled.isIntegerScale)
    #expect(layout(.integer, 960, 540).destination == CGRect(x: 0, y: 0, width: 960, height: 540))
}

@Test func oneToOneKeepsSourcePixels() {
    let result = layout(.oneToOne, 1280, 720)
    #expect(result.destination == CGRect(x: -320, y: -180, width: 1920, height: 1080))
    #expect(result.isIntegerScale)
}

@Test func cropAndAspectOverride() {
    let cropped = layout(.fit, 1920, 1080, crop: CropInsets(left: 240, right: 240))
    #expect(cropped.source == CGRect(x: 0.125, y: 0, width: 0.75, height: 1))
    #expect(cropped.destination == CGRect(x: 240, y: 0, width: 1440, height: 1080))
    #expect(layout(.fit, 1920, 1080, aspect: .ratio4x3).destination == CGRect(x: 240, y: 0, width: 1440, height: 1080))
}

@Test func emptyDrawableHasNoLayout() {
    #expect(VideoGeometry.layout(sourceWidth: 1920, sourceHeight: 1080, crop: .init(), aspect: .source,
                                 scaling: .fit, drawableWidth: 0, drawableHeight: 0) == nil)
}

private func close(_ value: Float, _ expected: Float) -> Bool { abs(value - expected) < 0.0005 }

@Test func bt709LimitedCoefficients() {
    let c = ColorConversion.make(matrix: .bt709, range: .limited)
    #expect(close(c.red.x, 1.164384) && close(c.red.z, 1.792741))
    #expect(close(c.green.y, -0.213249) && close(c.green.z, -0.532909))
    #expect(close(c.blue.y, 2.112402))
    #expect(close(c.offset.x, 16.0 / 255))
}

@Test func bt601Coefficients() {
    let limited = ColorConversion.make(matrix: .bt601, range: .limited)
    #expect(close(limited.red.z, 1.596027) && close(limited.blue.y, 2.017232))
    #expect(close(limited.green.y, -0.391762) && close(limited.green.z, -0.812968))
    let full = ColorConversion.make(matrix: .bt601, range: .full)
    #expect(close(full.red.x, 1) && close(full.red.z, 1.402) && close(full.blue.y, 1.772))
    #expect(full.offset.x == 0)
}

@Test func automaticRangeAndMatrix() {
    #expect(ColorConversion.resolve(range: .auto, pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) == .limited)
    #expect(ColorConversion.resolve(range: .auto, pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) == .full)
    #expect(ColorConversion.resolve(range: .auto, pixelFormat: kCVPixelFormatType_32BGRA) == .full)
    #expect(ColorConversion.resolve(range: .full, pixelFormat: kCVPixelFormatType_422YpCbCr8) == .full)

    let sd = makeBuffer(kCVPixelFormatType_422YpCbCr8, width: 720, height: 480)
    #expect(ColorConversion.resolve(matrix: .auto, buffer: sd) == .bt601)
    CVBufferSetAttachment(sd, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    #expect(ColorConversion.resolve(matrix: .auto, buffer: sd) == .bt709)
    #expect(ColorConversion.resolve(matrix: .auto, buffer: makeBuffer(kCVPixelFormatType_32BGRA, width: 1280, height: 720)) == .bt709)
}
