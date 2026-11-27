import Metal

/// GPU objects shared by every view in the process: compiling shaders,
/// generating stars and loading the catalog happen once, no matter how many
/// displays there are.
@MainActor
final class MetalContext {
    static let shared: MetalContext? = MetalContext()

    static let pixelFormat: MTLPixelFormat = .bgra8Unorm_srgb
    /// Every launch flies through the same sky until step 5 adds nightly seeds.
    static let skySeed: UInt64 = 0x5747_4152_4649_454C

    let device: MTLDevice
    let queue: MTLCommandQueue
    let starPipeline: MTLRenderPipelineState
    let catalogPipeline: MTLRenderPipelineState
    let closeStarPipeline: MTLRenderPipelineState
    let overlayPipeline: MTLRenderPipelineState
    let nebulaPipeline: MTLRenderPipelineState
    let nebulaCompositePipeline: MTLRenderPipelineState
    let cometPipeline: MTLRenderPipelineState
    /// Comet particles drawn into the reduced-size layer.
    let cometSoftPipeline: MTLRenderPipelineState
    let planetPipeline: MTLRenderPipelineState
    let asteroidPipeline: MTLRenderPipelineState
    let lensPipeline: MTLRenderPipelineState
    let diskPipeline: MTLRenderPipelineState
    /// Depth test for asteroids, which are drawn in a pass with a depth buffer.
    let asteroidDepth: MTLDepthStencilState
    static let depthPixelFormat: MTLPixelFormat = .depth32Float
    /// Tiling 3D noise that gives nebulae their shape.
    let noiseTexture: MTLTexture
    /// Nebulae and soft comet particles are drawn into a smaller texture of this format.
    static let nebulaPixelFormat: MTLPixelFormat = .rgba16Float
    let starBuffer: MTLBuffer
    let starCount: Int
    /// Real stars; nil if the catalog couldn't be loaded.
    let catalogBuffer: MTLBuffer?
    let catalogCount: Int

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue

        do {
            // Fast math lets the compiler reorder arithmetic, which breaks the
            // split high/low positions that place nearby stars precisely (a star a
            // few AU away would jump by tens of pixels from frame to frame). Stars
            // use a library compiled with safe math; everything else keeps fast math.
            let safe = MTLCompileOptions()
            if #available(macOS 15.0, *) {
                safe.mathMode = .safe
            } else {
                safe.fastMathEnabled = false
            }
            let precise = try device.makeLibrary(source: Shaders.source, options: safe)
            let library = try device.makeLibrary(source: Shaders.source, options: nil)
            starPipeline = try Self.pipeline(device: device, library: precise, label: "Stars",
                                             vertex: "starVertex", fragment: "starFragment", blend: .additive)
            catalogPipeline = try Self.pipeline(device: device, library: precise, label: "Catalog",
                                                vertex: "catalogVertex", fragment: "starFragment", blend: .additive)
            closeStarPipeline = try Self.pipeline(device: device, library: library, label: "Close Star",
                                                  vertex: "screenVertex", fragment: "closeStarFragment", blend: .over)
            overlayPipeline = try Self.pipeline(device: device, library: library, label: "Overlay",
                                                vertex: "screenVertex", fragment: "overlayFragment", blend: .additive)
            nebulaPipeline = try Self.pipeline(device: device, library: library, label: "Nebula",
                                               vertex: "screenVertex", fragment: "nebulaFragment",
                                               blend: .premultiplied, format: Self.nebulaPixelFormat)
            nebulaCompositePipeline = try Self.pipeline(device: device, library: library, label: "Nebula Composite",
                                                        vertex: "screenVertex", fragment: "nebulaCompositeFragment",
                                                        blend: .over)
            cometPipeline = try Self.pipeline(device: device, library: library, label: "Comet",
                                              vertex: "cometVertex", fragment: "cometFragment", blend: .additive)
            cometSoftPipeline = try Self.pipeline(device: device, library: library, label: "Comet (soft)",
                                                  vertex: "cometVertex", fragment: "cometFragment",
                                                  blend: .additive, format: Self.nebulaPixelFormat)
            planetPipeline = try Self.pipeline(device: device, library: library, label: "Planet",
                                               vertex: "screenVertex", fragment: "planetFragment", blend: .over)
            asteroidPipeline = try Self.pipeline(device: device, library: library, label: "Asteroids",
                                                 vertex: "asteroidVertex", fragment: "asteroidFragment",
                                                 blend: .over, depth: true)
            lensPipeline = try Self.pipeline(device: device, library: library, label: "Lens",
                                             vertex: "screenVertex", fragment: "lensFragment", blend: .over)
            diskPipeline = try Self.pipeline(device: device, library: library, label: "Disk",
                                             vertex: "screenVertex", fragment: "diskFragment",
                                             blend: .premultiplied, format: Self.nebulaPixelFormat)
            let depth = MTLDepthStencilDescriptor()
            depth.depthCompareFunction = .less
            depth.isDepthWriteEnabled = true
            guard let depthState = device.makeDepthStencilState(descriptor: depth) else { return nil }
            asteroidDepth = depthState
            guard let noise = try Self.makeNoise(device: device, queue: queue, library: library) else { return nil }
            noiseTexture = noise
        } catch {
            NSLog("Starfield: failed to build shaders: \(error)")
            return nil
        }

        let stars = StarField.generate(seed: Self.skySeed)
        guard let buffer = Self.makeBuffer(device: device, stars, label: "Stars") else { return nil }
        starBuffer = buffer
        starCount = stars.count

        let catalog = StarCatalog.shared?.vertices() ?? []
        catalogBuffer = catalog.isEmpty ? nil : Self.makeBuffer(device: device, catalog, label: "Catalog")
        catalogCount = catalogBuffer == nil ? 0 : catalog.count
    }

    private static func makeBuffer<T>(device: MTLDevice, _ items: [T], label: String) -> MTLBuffer? {
        let buffer = items.withUnsafeBytes { bytes in
            device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }
        buffer?.label = label
        return buffer
    }

    private enum Blend {
        /// Output adds light to what's already drawn.
        case additive
        /// Premultiplied color over what's drawn, with alpha as coverage.
        case over
        /// Like `over`, but alpha accumulates too (for drawing into an offscreen layer).
        case premultiplied
    }

    /// Generate the 64³ noise texture on the GPU.
    private static func makeNoise(device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary) throws -> MTLTexture? {
        guard let function = library.makeFunction(name: "makeNoise") else { return nil }
        let pipeline = try device.makeComputePipelineState(function: function)
        let size = 64
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba8Unorm
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor),
              let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeComputeCommandEncoder() else { return nil }
        texture.label = "Nebula Noise"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        let group = MTLSize(width: 4, height: 4, depth: 4)
        encoder.dispatchThreadgroups(MTLSize(width: size / 4, height: size / 4, depth: size / 4),
                                     threadsPerThreadgroup: group)
        encoder.endEncoding()
        buffer.commit()
        return texture
    }

    private static func pipeline(device: MTLDevice, library: MTLLibrary, label: String,
                                 vertex: String, fragment: String, blend: Blend,
                                 format: MTLPixelFormat = pixelFormat,
                                 depth: Bool = false) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = label
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = format
        if depth { descriptor.depthAttachmentPixelFormat = depthPixelFormat }
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = blend == .additive ? .one : .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = blend == .premultiplied ? .one : .zero
        attachment.destinationAlphaBlendFactor = blend == .premultiplied ? .oneMinusSourceAlpha : .one
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
