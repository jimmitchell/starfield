import Metal

/// GPU objects shared by every view in the process: compiling shaders and
/// generating stars happens once, no matter how many displays there are.
@MainActor
final class MetalContext {
    static let shared: MetalContext? = MetalContext()

    static let pixelFormat: MTLPixelFormat = .bgra8Unorm_srgb
    /// Every launch flies through the same sky until step 5 adds nightly seeds.
    static let skySeed: UInt64 = 0x5747_4152_4649_454C

    let device: MTLDevice
    let queue: MTLCommandQueue
    let starPipeline: MTLRenderPipelineState
    let overlayPipeline: MTLRenderPipelineState
    let starBuffer: MTLBuffer
    let starCount: Int

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue

        do {
            let library = try device.makeLibrary(source: Shaders.source, options: nil)
            starPipeline = try Self.additivePipeline(device: device, library: library, label: "Stars",
                                                     vertex: "starVertex", fragment: "starFragment")
            overlayPipeline = try Self.additivePipeline(device: device, library: library, label: "Overlay",
                                                        vertex: "overlayVertex", fragment: "overlayFragment")
        } catch {
            NSLog("Starfield: failed to build shaders: \(error)")
            return nil
        }

        let stars = StarField.generate(seed: Self.skySeed)
        guard let buffer = stars.withUnsafeBytes({ bytes in
            device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
        }) else { return nil }
        buffer.label = "Stars"
        starBuffer = buffer
        starCount = stars.count
    }

    /// A pipeline whose output adds light to what's already drawn.
    private static func additivePipeline(device: MTLDevice, library: MTLLibrary, label: String,
                                         vertex: String, fragment: String) throws -> MTLRenderPipelineState {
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
        attachment.destinationRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .zero
        attachment.destinationAlphaBlendFactor = .one
        return try device.makeRenderPipelineState(descriptor: descriptor)
    }
}
