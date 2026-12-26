import CNDI
import CoreVideo

/// Copies received UYVY frames into IOSurface backed pixel buffers.
struct NDIPixelBuffers {
    private var pool: CVPixelBufferPool?
    private var size = (width: 0, height: 0)

    /// Nil when the frame is not usable UYVY or no buffer could be made.
    mutating func makeBuffer(from video: cndi_video) -> CVPixelBuffer? {
        // UYVA keeps alpha in a second plane after the UYVY lines, so copying those lines drops it.
        guard video.fourcc == CNDI_FOURCC_UYVY || video.fourcc == CNDI_FOURCC_UYVA,
              let source = video.data, video.width > 0, video.height > 0 else { return nil }
        let width = Int(video.width), rows = Int(video.height)
        let rowBytes = (width + 1) / 2 * 4
        let stride = video.stride == 0 ? rowBytes : Int(video.stride)
        guard stride >= rowBytes else { return nil }
        let field: NDIField = video.scan == Int32(CNDI_SCAN_FIELD_0.rawValue) ? .upper
            : video.scan == Int32(CNDI_SCAN_FIELD_1.rawValue) ? .lower : .whole
        let height = field == .whole ? rows : rows * 2

        if pool == nil || size != (width, height) {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_422YpCbCr8,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any],
                kCVPixelBufferMetalCompatibilityKey: true,
            ]
            var created: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &created) == kCVReturnSuccess else { return nil }
            pool = created
            size = (width, height)
        }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        copyLines(from: source, sourceStride: stride,
                  to: base.assumingMemoryBound(to: UInt8.self), destinationStride: CVPixelBufferGetBytesPerRow(buffer),
                  rowBytes: rowBytes, rows: rows, field: field)
        tag(buffer, width: width, height: height, pictureAspect: Double(video.picture_aspect))
        return buffer
    }

    private func tag(_ buffer: CVPixelBuffer, width: Int, height: Int, pictureAspect: Double) {
        // NDI defines the matrix by resolution.
        let matrix = width > 1920 || height > 1080 ? kCVImageBufferYCbCrMatrix_ITU_R_2020
            : width > 720 || height > 576 ? kCVImageBufferYCbCrMatrix_ITU_R_709_2
            : kCVImageBufferYCbCrMatrix_ITU_R_601_4
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)

        let pixelAspect = pictureAspect > 0 ? pictureAspect * Double(height) / Double(width) : 1
        if abs(pixelAspect - 1) > 0.01 {
            let ratio: [CFString: Any] = [
                kCVImageBufferPixelAspectRatioHorizontalSpacingKey: Int((pixelAspect * 10000).rounded()),
                kCVImageBufferPixelAspectRatioVerticalSpacingKey: 10000,
            ]
            CVBufferSetAttachment(buffer, kCVImageBufferPixelAspectRatioKey, ratio as CFDictionary, .shouldPropagate)
        } else {
            CVBufferRemoveAttachment(buffer, kCVImageBufferPixelAspectRatioKey)
        }
    }
}
