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
            let library = try device.makeLibrary(source: Shaders.source, options: nil)
            starPipeline = try Self.pipeline(device: device, library: library, label: "Stars",
                                             vertex: "starVertex", fragment: "starFragment", blend: .additive)
            catalogPipeline = try Self.pipeline(device: device, library: library, label: "Catalog",
                                                vertex: "catalogVertex", fragment: "starFragment", blend: .additive)
            closeStarPipeline = try Self.pipeline(device: device, library: library, label: "Close Star",
                                                  vertex: "screenVertex", fragment: "closeStarFragment", blend: .over)
            overlayPipeline = try Self.pipeline(device: device, library: library, label: "Overlay",
                                                vertex: "screenVertex", fragment: "overlayFragment", blend: .additive)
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
    }

    private static func pipeline(device: MTLDevice, library: MTLLibrary, label: String,
                                 vertex: String, fragment: String, blend: Blend) throws -> MTLRenderPipelineState {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = label
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = pixelFormat
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = blend == .additive ? .one : .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .zero
        attachment.destinationAlphaBlendFactor = .one
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
