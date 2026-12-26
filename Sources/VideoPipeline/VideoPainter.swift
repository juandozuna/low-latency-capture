import CaptureContracts
import CoreVideo
import Metal

private struct VideoUniforms {
    var rect = SIMD4<Float>.zero
    var uvRect = SIMD4<Float>.zero
    var uvClamp = SIMD4<Float>.zero
    var size = SIMD4<Float>.zero
    var red = SIMD4<Float>.zero
    var green = SIMD4<Float>.zero
    var blue = SIMD4<Float>.zero
    var offset = SIMD4<Float>.zero
    var luma = SIMD4<Float>.zero
    var adjust = SIMD4<Float>.zero
    var mode = SIMD4<Int32>.zero
}

/// Draws one frame into a texture. Not thread safe: one owner thread.
final class VideoPainter {
    static let pixelFormat = MTLPixelFormat.bgra8Unorm
    private static let dimGain: Float = 0.4

    let device: any MTLDevice
    private let pipeline: any MTLRenderPipelineState
    private let cache: CVMetalTextureCache

    init(device: any MTLDevice) throws {
        self.device = device
        do {
            let library = try device.makeLibrary(source: VideoShaders.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "videoVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "videoFragment")
            descriptor.colorAttachments[0].pixelFormat = Self.pixelFormat
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw CaptureError.system("Metal setup failed: \(error.localizedDescription)")
        }
        var cache: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
        guard status == kCVReturnSuccess, let cache else { throw CaptureError.system("Metal texture cache failed: \(status)") }
        self.cache = cache
    }

    func flush() { CVMetalTextureCacheFlush(cache, 0) }

    /// A nil frame clears to black. The textures stay alive until the command buffer completes.
    func encode(_ frame: CapturedFrame?, settings: VideoSettings, dimmed: Bool,
                into target: any MTLTexture, commandBuffer: any MTLCommandBuffer) throws {
        var draw: (VideoUniforms, [CVMetalTexture])?
        if let frame { draw = try prepare(frame.pixelBuffer, settings: settings, dimmed: dimmed, target: target) }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw CaptureError.system("No Metal encoder.")
        }
        if let draw {
            var uniforms = draw.0
            let textures = draw.1
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<VideoUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<VideoUniforms>.stride, index: 0)
            for (index, texture) in textures.enumerated() {
                encoder.setFragmentTexture(CVMetalTextureGetTexture(texture), index: index)
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            commandBuffer.addCompletedHandler { _ in withExtendedLifetime(textures) {} }
        }
        encoder.endEncoding()
    }

    private func prepare(_ buffer: CVPixelBuffer, settings: VideoSettings, dimmed: Bool,
                         target: any MTLTexture) throws -> (VideoUniforms, [CVMetalTexture])? {
        let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let layoutCode: Int32
        let textures: [CVMetalTexture]
        switch pixelFormat {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            layoutCode = 0
            textures = [try texture(buffer, .r8Unorm, plane: 0), try texture(buffer, .rg8Unorm, plane: 1)]
        case kCVPixelFormatType_422YpCbCr8:
            layoutCode = 1
            textures = [try texture(buffer, .bgrg422, plane: 0)]
        case kCVPixelFormatType_32BGRA:
            layoutCode = 2
            textures = [try texture(buffer, .bgra8Unorm, plane: 0)]
        default:
            throw CaptureError.formatNotSupported
        }
        guard let layout = VideoGeometry.layout(
            sourceWidth: width, sourceHeight: height, crop: settings.crop, aspect: settings.aspect,
            scaling: settings.scaling, drawableWidth: target.width, drawableHeight: target.height)
        else { return nil }

        let range = ColorConversion.resolve(range: settings.range, pixelFormat: pixelFormat)
        let matrix = ColorConversion.resolve(matrix: settings.matrix, buffer: buffer)
        let color = ColorConversion.make(matrix: matrix, range: range)

        var u = VideoUniforms()
        let destination = layout.destination, source = layout.source
        let targetW = Double(target.width), targetH = Double(target.height)
        u.rect = SIMD4(Float(destination.minX / targetW * 2 - 1), Float(1 - destination.minY / targetH * 2),
                       Float(destination.maxX / targetW * 2 - 1), Float(1 - destination.maxY / targetH * 2))
        u.uvRect = SIMD4(Float(source.minX), Float(source.minY), Float(source.maxX), Float(source.maxY))
        // Half a texel inside the crop, so filtering never reads cropped pixels.
        u.uvClamp = u.uvRect + SIMD4(0.5 / Float(width), 0.5 / Float(height), -0.5 / Float(width), -0.5 / Float(height))
        u.size = SIMD4(Float(width), Float(height), Float(layout.scaleX), Float(layout.scaleY))
        u.red = SIMD4(color.red, 0)
        u.green = SIMD4(color.green, 0)
        u.blue = SIMD4(color.blue, 0)
        u.offset = SIMD4(color.offset, 0)
        u.luma = SIMD4(color.luma, 0)
        u.adjust = SIMD4(Float(settings.brightness), Float(settings.contrast), Float(settings.saturation),
                         dimmed ? Self.dimGain : 1)
        let filter: Int32 = switch settings.filter {
        case .smooth: 2
        case .sharp: layout.isIntegerScale ? 0 : 1
        }
        let adjusts = settings.brightness != 0 || settings.contrast != 0 || settings.saturation != 0
        u.mode = SIMD4(layoutCode, filter, adjusts ? 1 : 0, 0)
        return (u, textures)
    }

    private func texture(_ buffer: CVPixelBuffer, _ format: MTLPixelFormat, plane: Int) throws -> CVMetalTexture {
        let planar = CVPixelBufferIsPlanar(buffer)
        let width = planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
        var texture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, format, width, height, plane, &texture)
        guard status == kCVReturnSuccess, let texture else {
            throw CaptureError.system("Frame has no Metal texture (\(status)). It may lack IOSurface backing.")
        }
        return texture
    }
}
