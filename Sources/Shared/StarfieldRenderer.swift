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
    var region: SIMD4<Float>
    var effects: SIMD4<Float>
}

/// Values for the full-screen glow and flash. Layout must match `OverlayUniforms` in `Shaders.swift`.
struct OverlayUniforms {
    var flash: SIMD4<Float>
    var glow: SIMD4<Float>
    var glowCenter: SIMD4<Float>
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
        let classic = style == .classic

        // The view widens in hyperspace. Side windows turn by the same proportion
        // so neighboring displays still meet at their edges.
        let vfov = WindowOffset.verticalFOV * ship.fovScale
        let focal = (height / 2) / tan(vfov / 2)
        let aspect = width / height
        let yawScale = horizontalFOV(vfov, aspect) / WindowOffset.horizontalFOV(aspect: aspect)
        let window = WindowOffset(yaw: windowOffset.yaw * yawScale,
                                  pitch: windowOffset.pitch * ship.fovScale).rotation

        var uniforms = StarUniforms(
            viewRot: simd_float4x4((ship.orientation * window).inverse),
            viewRotPrev: simd_float4x4((ship.shutterOrientation * window).inverse),
            camPos: SIMD4(ship.position, Float(StarField.boxSize)),
            camDelta: SIMD4(ship.shutterDisplacement, ship.time),
            viewport: SIMD4(width, height, focal, pointScale),
            params: SIMD4(classic ? 1 : 0, exposure, fadeStart, streakGain),
            region: SIMD4(ship.region.tint, ship.region.brightness),
            effects: SIMD4(ship.warp, ship.region.density, 0, 0)
        )

        encoder.setRenderPipelineState(context.starPipeline)
        encoder.setVertexBuffer(context.starBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StarUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: context.starCount)

        if !classic, ship.flash > 0.002 || ship.glow > 0.002 {
            var overlay = overlayUniforms(ship: ship, window: window, focal: focal, width: width, height: height)
            encoder.setRenderPipelineState(context.overlayPipeline)
            encoder.setFragmentBytes(&overlay, length: MemoryLayout<OverlayUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
    }

    private func overlayUniforms(ship: ShipFrame, window: simd_quatf, focal: Float,
                                 width: Float, height: Float) -> OverlayUniforms {
        // Where the ship's direction of travel appears in this window.
        let ahead = window.inverse.act(SIMD3<Float>(0, 0, -1))
        var center = SIMD2<Float>(width / 2, height / 2)
        var inView: Float = 0
        if ahead.z < -0.05 {
            let px = SIMD2(ahead.x, ahead.y) * (focal / -ahead.z)
            center = SIMD2(width / 2 + px.x, height / 2 - px.y)
            inView = 1
        } else {
            // The point ahead is out of view (a side window): light comes in
            // from beyond the edge that faces forward.
            let toward = simd_length(SIMD2(ahead.x, ahead.y)) > 1e-4
                ? simd_normalize(SIMD2(ahead.x, ahead.y)) : SIMD2<Float>(0, 0)
            center = SIMD2(width / 2 + toward.x * width * 0.7, height / 2 - toward.y * height * 0.7)
        }
        let color = ship.region.glowColor
        return OverlayUniforms(
            flash: SIMD4(color * 0.5 + SIMD3(repeating: 0.2), 0) * ship.flash * 0.55,
            glow: SIMD4(color, 0) * ship.glow * 0.22,
            glowCenter: SIMD4(center.x, center.y, height * 0.32, inView)
        )
    }

    private func horizontalFOV(_ vfov: Float, _ aspect: Float) -> Float {
        2 * atan(tan(vfov / 2) * aspect)
    }
}
