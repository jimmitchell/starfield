import Metal
import simd

/// Per-frame values for the star shader. Layout must match `Uniforms` in `Shaders.swift`.
struct StarUniforms {
    var viewRot: simd_float4x4
    var viewRotPrev: simd_float4x4
    var camPos: SIMD4<Float>
    var camDelta: SIMD4<Float>
    var viewport: SIMD4<Float>
    var params: SIMD4<Float>
}

/// Draws one view of the voyage into a texture.
@MainActor
final class StarfieldRenderer {
    let context: MetalContext
    var style: StarfieldStyle = .cinematic
    var windowOffset: WindowOffset = .forward

    /// Brightness scale: how bright a star of luminosity 1 looks at distance 1.
    var exposure: Float = 5000
    /// Fraction of the visible radius at which distant stars begin to fade in.
    var fadeStart: Float = 0.5
    /// Streak length relative to true motion blur over one shutter interval.
    var streakGain: Float = 1.25

    init(context: MetalContext) {
        self.context = context
    }

    /// Encode a full frame into `target`, clearing it first.
    func encode(ship: ShipFrame,
                into target: MTLTexture,
                commandBuffer: MTLCommandBuffer,
                pointScale: Float) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Starfield"

        let width = Float(target.width), height = Float(target.height)
        let focal = (height / 2) / tan(WindowOffset.verticalFOV / 2)
        let window = windowOffset.rotation
        let viewNow = simd_float4x4((ship.orientation * window).inverse)
        let viewPrev = simd_float4x4((ship.shutterOrientation * window).inverse)

        var uniforms = StarUniforms(
            viewRot: viewNow,
            viewRotPrev: viewPrev,
            camPos: SIMD4(ship.position, Float(StarField.boxSize)),
            camDelta: SIMD4(ship.shutterDisplacement, ship.time),
            viewport: SIMD4(width, height, focal, pointScale),
            params: SIMD4(style == .classic ? 1 : 0, exposure, fadeStart, streakGain)
        )

        encoder.setRenderPipelineState(context.starPipeline)
        encoder.setVertexBuffer(context.starBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StarUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: context.starCount)
        encoder.endEncoding()
    }
}
