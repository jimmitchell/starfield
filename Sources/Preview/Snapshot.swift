import AppKit
import Metal
import UniformTypeIdentifiers

/// Renders one frame of the voyage off screen and writes it as a PNG.
@MainActor
enum Snapshot {
    static func run(arguments: [String]) -> Int32 {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        guard let path = value("--snapshot") else {
            print("usage: --snapshot out.png [--time s] [--style cinematic|classic] [--size WxH] [--scale n] [--look left|forward|right]")
            return 2
        }
        let time = value("--time").flatMap(Double.init) ?? 8
        let scale = value("--scale").flatMap(Float.init) ?? 2
        let size = value("--size")?.split(separator: "x").compactMap { Int($0) } ?? []
        let width = size.count == 2 ? size[0] : 1920
        let height = size.count == 2 ? size[1] : 1080
        let style: StarfieldStyle = value("--style") == "classic" ? .classic : .cinematic

        guard let context = MetalContext.shared else {
            print("Metal is not available")
            return 1
        }

        let voyage = Voyage()
        let fps = 60.0
        for _ in 0..<Int(time * fps) { voyage.step(by: 1 / fps) }

        let renderer = StarfieldRenderer(context: context)
        renderer.style = style
        let hfov = WindowOffset.horizontalFOV(aspect: Float(width) / Float(height))
        switch value("--look") {
        case "left": renderer.windowOffset = WindowOffset(yaw: hfov, pitch: 0)
        case "right": renderer.windowOffset = WindowOffset(yaw: -hfov, pitch: 0)
        default: break
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: MetalContext.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        descriptor.storageMode = context.device.hasUnifiedMemory ? .shared : .managed
        guard let texture = context.device.makeTexture(descriptor: descriptor),
              let commandBuffer = context.queue.makeCommandBuffer() else { return 1 }

        renderer.encode(ship: voyage.frame(shutter: 1 / fps), into: texture, commandBuffer: commandBuffer, pointScale: scale)
        if texture.storageMode == .managed, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(&pixels, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)

        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: info, provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                                UTType.png.identifier as CFString, 1, nil)
        else { return 1 }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return 1 }
        print("Wrote \(path)")
        return 0
    }
}
