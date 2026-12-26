import CaptureContracts
import CoreVideo

/// rgb = rows · (yuv - offset), with yuv as normalized 8-bit samples.
struct ColorConversion: Equatable {
    var red: SIMD3<Float>
    var green: SIMD3<Float>
    var blue: SIMD3<Float>
    var offset: SIMD3<Float>
    var luma: SIMD3<Float>

    static func make(matrix: ColorMatrix, range: ColorRange) -> ColorConversion {
        let kr: Double = matrix == .bt601 ? 0.299 : 0.2126
        let kb: Double = matrix == .bt601 ? 0.114 : 0.0722
        let kg = 1 - kr - kb
        let limited = range == .limited
        let y = limited ? 255.0 / 219 : 1
        let c = limited ? 255.0 / 224 : 1
        func row(_ cb: Double, _ cr: Double) -> SIMD3<Float> { SIMD3(Float(y), Float(cb * c), Float(cr * c)) }
        return ColorConversion(
            red: row(0, 2 * (1 - kr)),
            green: row(-2 * kb * (1 - kb) / kg, -2 * kr * (1 - kr) / kg),
            blue: row(2 * (1 - kb), 0),
            offset: SIMD3(limited ? 16.0 / 255 : 0, 128.0 / 255, 128.0 / 255),
            luma: SIMD3(Float(kr), Float(kg), Float(kb)))
    }

    static func resolve(range: ColorRange, pixelFormat: OSType) -> ColorRange {
        guard range == .auto else { return range }
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_32BGRA: return .full
        default: return .limited
        }
    }

    static func resolve(matrix: ColorMatrix, buffer: CVPixelBuffer) -> ColorMatrix {
        guard matrix == .auto else { return matrix }
        let tagged = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil) as? String
        if tagged == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String { return .bt709 }
        if tagged == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String { return .bt601 }
        return CVPixelBufferGetHeight(buffer) >= 720 ? .bt709 : .bt601
    }
}
