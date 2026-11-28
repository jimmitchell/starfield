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
    var camHigh: SIMD4<Float>
    var camLow: SIMD4<Float>
    var hiddenWeight: SIMD4<Float>
}

/// Values for drawing one close star as a disc. Layout must match `CloseStarUniforms` in `Shaders.swift`.
struct CloseStarUniforms {
    var center: SIMD4<Float>
    var color: SIMD4<Float>
    var viewport: SIMD4<Float>
}

/// Values for the full-screen glow and flash. Layout must match `OverlayUniforms` in `Shaders.swift`.
struct OverlayUniforms {
    var flash: SIMD4<Float>
    var glow: SIMD4<Float>
    var glowCenter: SIMD4<Float>
}

/// Values for ray-marching one nebula. Layout must match `NebulaUniforms` in `Shaders.swift`.
struct NebulaUniforms {
    var cameraToLocal: simd_float4x4
    var origin: SIMD4<Float>
    var viewport: SIMD4<Float>
    var inner: SIMD4<Float>
    var outer: SIMD4<Float>
    var stretch: SIMD4<Float>
    var noiseOffset: SIMD4<Float>
}

/// Values for drawing one comet. Layout must match `CometUniforms` in `Shaders.swift`.
struct CometUniforms {
    var viewRot: simd_float4x4
    var head: SIMD4<Float>
    var antisun: SIMD4<Float>
    var lag: SIMD4<Float>
    var viewport: SIMD4<Float>
    var layer: SIMD4<Float>
}

/// Values for ray-tracing one planet. Layout must match `PlanetUniforms` in `Shaders.swift`.
struct PlanetUniforms {
    var cameraToLocal: simd_float4x4
    var origin: SIMD4<Float>
    var viewport: SIMD4<Float>
    var light: SIMD4<Float>
    var lightColor: SIMD4<Float>
    var bandA: SIMD4<Float>
    var bandB: SIMD4<Float>
    var highlight: SIMD4<Float>
    var ringColor: SIMD4<Float>
}

/// Values for drawing one asteroid field. Layout must match `AsteroidUniforms` in `Shaders.swift`.
struct AsteroidUniforms {
    var viewRot: simd_float4x4
    var start: SIMD4<Float>
    var axis: SIMD4<Float>
    var side: SIMD4<Float>
    var light: SIMD4<Float>
    var lightColor: SIMD4<Float>
    var viewport: SIMD4<Float>
}

/// Values for the black hole lens pass. Layout must match `LensUniforms` in `Shaders.swift`.
struct LensUniforms {
    var hole: SIMD4<Float>
    var lens: SIMD4<Float>
    var viewport: SIMD4<Float>
}

/// Values for ray-tracing a black hole's disk. Layout must match `DiskUniforms` in `Shaders.swift`.
struct DiskUniforms {
    var cameraToHole: simd_float4x4
    var origin: SIMD4<Float>
    var viewport: SIMD4<Float>
    var disk: SIMD4<Float>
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
    /// Overall brightness of nebulae and comets.
    var nebulaBrightness: Float = 0.16
    var cometBrightness: Float = 1

    /// Nebulae are ray-marched at reduced size; this caps the longer side.
    private static let nebulaMaxSize = 768
    private static let cometInstances = 2 + 700 + 1300
    private var nebulaTexture: MTLTexture?
    private var depthTexture: MTLTexture?
    /// The scene with a margin on every side, for the black hole lens to bend.
    private var wideTexture: MTLTexture?
    private var diskTexture: MTLTexture?
    /// Margin around the screen, as a fraction of its longer side.
    private static let lensMargin: Float = 0.2
    private static let diskMaxSize = 1024

    init(context: MetalContext) {
        self.context = context
    }

    /// Encode a full frame into `target`, clearing it first.
    /// How the camera looks out for one frame.
    private struct Camera {
        var focal: Float
        var window: simd_quatf
        var cameraToWorld: simd_quatf
    }

    func encode(ship: ShipFrame,
                into target: MTLTexture,
                commandBuffer: MTLCommandBuffer,
                pointScale: Float) {
        let width = Float(target.width), height = Float(target.height)

        // The view widens in hyperspace. Side windows turn by the same proportion
        // so neighboring displays still meet at their edges.
        let vfov = WindowOffset.verticalFOV * ship.fovScale
        let focal = (height / 2) / tan(vfov / 2)
        let aspect = width / height
        let yawScale = horizontalFOV(vfov, aspect) / WindowOffset.horizontalFOV(aspect: aspect)
        let window = WindowOffset(yaw: windowOffset.yaw * yawScale,
                                  pitch: windowOffset.pitch * ship.fovScale).rotation
        let camera = Camera(focal: focal, window: window, cameraToWorld: ship.orientation * window)

        // Near a black hole the scene is drawn with a margin around the screen,
        // then bent onto the screen by the lens pass.
        if style == .cinematic, let hole = ship.blackHoles.first,
           let wide = wideTarget(width: target.width, height: target.height) {
            encodeScene(ship: ship, into: wide, camera: camera, commandBuffer: commandBuffer, pointScale: pointScale)
            let disk = drawDisk(hole, camera: camera, width: target.width, height: target.height,
                                time: ship.time, commandBuffer: commandBuffer)
            drawLens(hole, scene: wide, disk: disk, camera: camera, into: target, commandBuffer: commandBuffer)
        } else {
            encodeScene(ship: ship, into: target, camera: camera, commandBuffer: commandBuffer, pointScale: pointScale)
        }
    }

    /// Draw everything into `target`, whose center is the center of view.
    private func encodeScene(ship: ShipFrame, into target: MTLTexture, camera: Camera,
                             commandBuffer: MTLCommandBuffer, pointScale: Float) {
        let width = Float(target.width), height = Float(target.height)
        let classic = style == .classic
        let focal = camera.focal
        let window = camera.window
        let cameraToWorld = camera.cameraToWorld
        let view = cameraToWorld.inverse

        // Nebulae and soft comet light first, into their own smaller texture.
        let soft = classic ? nil : drawSoftLayer(ship: ship, view: view, cameraToWorld: cameraToWorld,
                                                 focal: focal, pointScale: pointScale,
                                                 width: target.width, height: target.height,
                                                 commandBuffer: commandBuffer)

        guard var encoder = makePass(target: target, clear: true, depth: nil, commandBuffer: commandBuffer) else { return }
        let discs = classic ? [] : closeStarDiscs(ship: ship, view: view, focal: focal,
                                                  width: width, height: height, pointScale: pointScale)
        // Catalog stars drawn as discs fade from the point-star pass as their discs fade in.
        let hidden = discs.map(\.catalogIndex) + [-1, -1]
        let hiddenWeights = discs.map(\.pointFade) + [0, 0]

        var uniforms = StarUniforms(
            viewRot: simd_float4x4(view),
            viewRotPrev: simd_float4x4((ship.shutterOrientation * window).inverse),
            camPos: SIMD4(ship.boxPosition, Float(StarField.boxSize)),
            camDelta: SIMD4(ship.shutterDisplacement, ship.time),
            viewport: SIMD4(width, height, focal, pointScale),
            params: SIMD4(classic ? 1 : 0, exposure, fadeStart, streakGain),
            region: SIMD4(ship.region.tint, ship.region.brightness),
            effects: SIMD4(ship.warp, ship.region.density, ship.realSky, StarCatalog.exposure),
            camHigh: SIMD4(ship.positionHigh, hidden[0]),
            camLow: SIMD4(ship.positionLow, hidden[1]),
            hiddenWeight: SIMD4(hiddenWeights[0], hiddenWeights[1], 0, 0)
        )

        encoder.setRenderPipelineState(context.starPipeline)
        encoder.setVertexBuffer(context.starBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<StarUniforms>.stride, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: context.starCount)

        if ship.realSky > 0, let catalog = context.catalogBuffer {
            encoder.setRenderPipelineState(context.catalogPipeline)
            encoder.setVertexBuffer(catalog, offset: 0, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: context.catalogCount)
        }

        if let soft {
            var viewport = SIMD4<Float>(width, height, 0, 0)
            encoder.setRenderPipelineState(context.nebulaCompositePipeline)
            encoder.setFragmentBytes(&viewport, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
            encoder.setFragmentTexture(soft, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        if !classic, !ship.comets.isEmpty {
            encoder.setRenderPipelineState(context.cometPipeline)
            drawComets(ship.comets, view: view, focal: focal, width: width, height: height,
                       pointScale: pointScale, softLayer: false, encoder: encoder)
        }

        // Asteroids need a depth buffer, so they get a pass of their own.
        if !classic, !ship.asteroidFields.isEmpty, let depth = depthTarget(width: target.width, height: target.height) {
            encoder.endEncoding()
            guard let rocks = makePass(target: target, clear: false, depth: depth, commandBuffer: commandBuffer) else { return }
            rocks.setRenderPipelineState(context.asteroidPipeline)
            rocks.setDepthStencilState(context.asteroidDepth)
            rocks.setFragmentTexture(context.noiseTexture, index: 0)
            for field in ship.asteroidFields {
                var uniforms = AsteroidUniforms(
                    viewRot: simd_float4x4(view),
                    start: SIMD4(field.relativeStart, field.length),
                    axis: SIMD4(field.axis, field.radius),
                    side: SIMD4(field.side, field.seed),
                    light: SIMD4(field.toLight, ship.time),
                    lightColor: SIMD4(field.lightColor, field.visibility),
                    viewport: SIMD4(width, height, focal, pointScale))
                rocks.setVertexBytes(&uniforms, length: MemoryLayout<AsteroidUniforms>.stride, index: 1)
                rocks.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: field.count)
            }
            rocks.endEncoding()
            guard let rest = makePass(target: target, clear: false, depth: nil, commandBuffer: commandBuffer) else { return }
            encoder = rest
        }

        // Star discs and planets, farthest first, so a planet can pass in front of its star.
        var bodies: [(distance: Float, draw: (MTLRenderCommandEncoder) -> Void)] = []
        for disc in discs {
            var uniforms = disc.uniforms
            bodies.append((disc.distance, { encoder in
                encoder.setRenderPipelineState(self.context.closeStarPipeline)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CloseStarUniforms>.stride, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }))
        }
        if !classic {
            for planet in ship.planets {
                guard let (uniforms, scissor) = planetUniforms(planet, ship: ship, view: view, cameraToWorld: cameraToWorld,
                                                               focal: focal, width: width, height: height) else { continue }
                var values = uniforms
                bodies.append((simd_length(planet.relativeCenter), { encoder in
                    encoder.setRenderPipelineState(self.context.planetPipeline)
                    encoder.setFragmentBytes(&values, length: MemoryLayout<PlanetUniforms>.stride, index: 0)
                    encoder.setFragmentTexture(self.context.noiseTexture, index: 0)
                    encoder.setScissorRect(scissor)
                    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                    encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: target.width, height: target.height))
                }))
            }
        }
        for body in bodies.sorted(by: { $0.distance > $1.distance }) {
            body.draw(encoder)
        }

        if !classic, ship.flash > 0.002 || ship.glow > 0.002 {
            var overlay = overlayUniforms(ship: ship, window: window, focal: focal, width: width, height: height)
            encoder.setRenderPipelineState(context.overlayPipeline)
            encoder.setFragmentBytes(&overlay, length: MemoryLayout<OverlayUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
    }

    /// A texture the size of the screen plus the lens margin on every side.
    private func wideTarget(width: Int, height: Int) -> MTLTexture? {
        let margin = Int((Self.lensMargin * Float(max(width, height))).rounded())
        let w = width + 2 * margin, h = height + 2 * margin
        if wideTexture?.width != w || wideTexture?.height != h {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: MetalContext.pixelFormat, width: w, height: h, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            wideTexture = context.device.makeTexture(descriptor: descriptor)
            wideTexture?.label = "Scene With Margin"
        }
        return wideTexture
    }

    /// Ray-trace the black hole's disk into a reduced-size texture.
    private func drawDisk(_ hole: BlackHoleFrame, camera: Camera, width: Int, height: Int,
                          time: Float, commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        let scale = max(1, Double(max(width, height)) / Double(Self.diskMaxSize))
        let w = max(1, Int((Double(width) / scale).rounded(.up)))
        let h = max(1, Int((Double(height) / scale).rounded(.up)))
        if diskTexture?.width != w || diskTexture?.height != h {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: MetalContext.nebulaPixelFormat, width: w, height: h, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            diskTexture = context.device.makeTexture(descriptor: descriptor)
            diskTexture?.label = "Black Hole Disk"
        }
        guard let texture = diskTexture else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.label = "Black Hole Disk"
        let toHole = hole.rotation.inverse
        var uniforms = DiskUniforms(
            cameraToHole: simd_float4x4(toHole * camera.cameraToWorld),
            origin: SIMD4(toHole.act(-hole.relativeCenter) / hole.schwarzschildRadius, time),
            viewport: SIMD4(Float(w), Float(h), camera.focal * Float(h) / Float(height), 0),
            disk: SIMD4(hole.diskInner, hole.diskOuter, hole.diskBrightness * hole.visibility, hole.seed))
        encoder.setRenderPipelineState(context.diskPipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<DiskUniforms>.stride, index: 0)
        encoder.setFragmentTexture(context.noiseTexture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return texture
    }

    /// Bend the scene around the hole onto the screen and add the disk.
    private func drawLens(_ hole: BlackHoleFrame, scene: MTLTexture, disk: MTLTexture?, camera: Camera,
                          into target: MTLTexture, commandBuffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Black Hole Lens"
        let relative = camera.cameraToWorld.inverse.act(hole.relativeCenter)
        let distance = simd_length(relative)
        let rs = hole.schwarzschildRadius
        // Einstein angle² = 2 rs / D; the shadow is about 2.6 rs across in angle.
        let einstein = 2 * rs / distance * hole.visibility
        let shadow = atan(2.6 * rs / distance) * hole.visibility
        var uniforms = LensUniforms(
            hole: SIMD4(relative / distance, shadow),
            lens: SIMD4(einstein, camera.focal, 0.5 * hole.visibility, 0),
            viewport: SIMD4(Float(target.width), Float(target.height), Float(scene.width), Float(scene.height)))
        encoder.setRenderPipelineState(context.lensPipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<LensUniforms>.stride, index: 0)
        encoder.setFragmentTexture(scene, index: 0)
        encoder.setFragmentTexture(disk, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func makePass(target: MTLTexture, clear: Bool, depth: MTLTexture?,
                          commandBuffer: MTLCommandBuffer) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = clear ? .clear : .load
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if let depth {
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.storeAction = .dontCare
            pass.depthAttachment.clearDepth = 1
        }
        let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass)
        encoder?.label = depth == nil ? "Starfield" : "Asteroids"
        return encoder
    }

    private func depthTarget(width: Int, height: Int) -> MTLTexture? {
        if depthTexture?.width != width || depthTexture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: MetalContext.depthPixelFormat, width: width, height: height, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .private
            depthTexture = context.device.makeTexture(descriptor: descriptor)
        }
        return depthTexture
    }

    /// Uniforms for one planet, and the screen rectangle it (with its rings)
    /// can cover. Nil when it's behind the camera or off screen.
    private func planetUniforms(_ planet: PlanetFrame, ship: ShipFrame, view: simd_quatf, cameraToWorld: simd_quatf,
                                focal: Float, width: Float, height: Float) -> (PlanetUniforms, MTLScissorRect)? {
        let bound = planet.radius * max(planet.ringOpacity > 0 ? planet.ringOuter : 1, 1.1) * 1.05
        let center = view.act(planet.relativeCenter)
        var rect = MTLScissorRect(x: 0, y: 0, width: Int(width), height: Int(height))
        if simd_length(center) > bound * 1.05 {
            // Bound the planet with the screen box of a cube around it.
            var minX = Float.infinity, maxX = -Float.infinity, minY = Float.infinity, maxY = -Float.infinity
            var crossesCamera = false
            for i in 0..<8 {
                let corner = center + SIMD3<Float>(i & 1 == 0 ? -bound : bound,
                                                   i & 2 == 0 ? -bound : bound,
                                                   i & 4 == 0 ? -bound : bound)
                if corner.z > -1e-3 * bound { crossesCamera = true; break }
                let p = SIMD2(corner.x, corner.y) * (focal / -corner.z)
                minX = min(minX, width / 2 + p.x); maxX = max(maxX, width / 2 + p.x)
                minY = min(minY, height / 2 - p.y); maxY = max(maxY, height / 2 - p.y)
            }
            if !crossesCamera {
                let x0 = Int(max(minX.rounded(.down), 0)), x1 = Int(min(maxX.rounded(.up), width))
                let y0 = Int(max(minY.rounded(.down), 0)), y1 = Int(min(maxY.rounded(.up), height))
                guard x1 > x0, y1 > y0 else { return nil }
                rect = MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
            } else if center.z > bound {
                return nil
            }
        }
        let toLocal = planet.rotation.inverse
        let uniforms = PlanetUniforms(
            cameraToLocal: simd_float4x4(toLocal * cameraToWorld),
            origin: SIMD4(toLocal.act(-planet.relativeCenter) / planet.radius, ship.time),
            viewport: SIMD4(width, height, focal, 0),
            light: SIMD4(toLocal.act(planet.toStar), 0),
            lightColor: SIMD4(planet.starColor, planet.ringInner),
            bandA: SIMD4(planet.bandA, planet.ringOuter),
            bandB: SIMD4(planet.bandB, planet.ringOpacity),
            highlight: SIMD4(planet.highlight, planet.seed),
            ringColor: SIMD4(planet.ringColor, planet.bandCount))
        return (uniforms, rect)
    }

    private func drawComets(_ comets: [CometFrame], view: simd_quatf, focal: Float, width: Float, height: Float,
                            pointScale: Float, softLayer: Bool, encoder: MTLRenderCommandEncoder) {
        for comet in comets {
            var uniforms = CometUniforms(
                viewRot: simd_float4x4(view),
                head: SIMD4(comet.relativeHead, comet.tailLength),
                antisun: SIMD4(comet.antisun, comet.brightness * cometBrightness),
                lag: SIMD4(comet.lag, Float(comet.seed & 0xFFFF)),
                viewport: SIMD4(width, height, focal, pointScale),
                layer: SIMD4(softLayer ? 1 : 0, 0, 0, 0))
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<CometUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4,
                                   instanceCount: Self.cometInstances)
        }
    }

    /// Draw the visible nebulae (farthest first) and the large, soft comet
    /// particles into the reduced-size texture. Returns nil when there's nothing to draw.
    private func drawSoftLayer(ship: ShipFrame, view: simd_quatf, cameraToWorld: simd_quatf, focal: Float,
                               pointScale: Float, width: Int, height: Int,
                               commandBuffer: MTLCommandBuffer) -> MTLTexture? {
        guard !ship.nebulae.isEmpty || !ship.comets.isEmpty else { return nil }
        let scale = max(1, Double(max(width, height)) / Double(Self.nebulaMaxSize))
        let w = max(1, Int((Double(width) / scale).rounded(.up)))
        let h = max(1, Int((Double(height) / scale).rounded(.up)))
        if nebulaTexture?.width != w || nebulaTexture?.height != h {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: MetalContext.nebulaPixelFormat, width: w, height: h, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            nebulaTexture = context.device.makeTexture(descriptor: descriptor)
            nebulaTexture?.label = "Soft Layer"
        }
        guard let texture = nebulaTexture else { return nil }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.label = "Soft Layer"
        encoder.setRenderPipelineState(context.nebulaPipeline)
        encoder.setFragmentTexture(context.noiseTexture, index: 0)
        let lowFocal = focal * Float(h) / Float(height)
        for nebula in ship.nebulae.sorted(by: { simd_length($0.relativeCenter) > simd_length($1.relativeCenter) }) {
            let toLocal = nebula.rotation.inverse
            var uniforms = NebulaUniforms(
                cameraToLocal: simd_float4x4(toLocal * cameraToWorld),
                origin: SIMD4(toLocal.act(-nebula.relativeCenter) / nebula.radius, ship.time),
                viewport: SIMD4(Float(w), Float(h), lowFocal, 0),
                inner: SIMD4(nebula.inner, nebula.brightness * nebulaBrightness),
                outer: SIMD4(nebula.outer, nebula.dust),
                stretch: SIMD4(1 / nebula.stretch, 0),
                noiseOffset: SIMD4(nebula.noiseOffset, 0.65))
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<NebulaUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if !ship.comets.isEmpty {
            encoder.setRenderPipelineState(context.cometSoftPipeline)
            drawComets(ship.comets, view: view, focal: focal, width: Float(width), height: Float(height),
                       pointScale: pointScale, softLayer: true, encoder: encoder)
        }
        encoder.endEncoding()
        return texture
    }

    /// Close stars big enough on screen to draw as discs, nearest last.
    private func closeStarDiscs(ship: ShipFrame, view: simd_quatf, focal: Float,
                                width: Float, height: Float, pointScale: Float)
        -> [(catalogIndex: Float, distance: Float, pointFade: Float, uniforms: CloseStarUniforms)] {
        let stars = ship.closeStars.sorted { simd_length($0.relative) > simd_length($1.relative) }
        return stars.compactMap { star in
            let distance = simd_length(star.relative)
            let v = view.act(star.relative)
            // Skip stars far off-axis: their projections blow up and lose precision.
            guard distance > star.radius, -v.z / distance > 0.15 else { return nil }
            let angularRadius = asin(min(star.radius / distance, 1))
            let radiusPx = tan(angularRadius) / (-v.z / distance) * focal
            // Small discs cross-fade with the point-star pass, which draws a
            // tiny star better; there's no visible switch from one to the other.
            guard radiusPx > 1.5 * pointScale else { return nil }
            let discWeight = smoothstep(1.5 * pointScale, 5 * pointScale, radiusPx)
            // The point version lingers until the growing disc is as bright as it was.
            let pointFade = smoothstep(3 * pointScale, 12 * pointScale, radiusPx)
            let limit = 4 * max(width, height)
            let px = simd_clamp(SIMD2(v.x, v.y) * (focal / -v.z), SIMD2(repeating: -limit), SIMD2(repeating: limit))
            // Glare follows the star's true size (not its stretched projection
            // near the edge of view) and fades out well before the off-axis
            // cutoff above, so it never switches off abruptly.
            let trueRadiusPx = tan(angularRadius) * focal
            let facing = -v.z / distance
            let glare = smoothstep(2 * pointScale, 90 * pointScale, trueRadiusPx) * 0.4 * smoothstep(0.15, 0.55, facing)
            return (Float(star.catalogIndex), distance, pointFade, CloseStarUniforms(
                center: SIMD4(width / 2 + px.x, height / 2 - px.y, radiusPx, glare),
                color: SIMD4(star.color, 1),
                viewport: SIMD4(width, height, 4 * pointScale, discWeight)
            ))
        }
    }

    private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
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
