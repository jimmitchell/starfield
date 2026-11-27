import AppKit
import Metal
import UniformTypeIdentifiers
import simd

/// Renders one frame of the voyage off screen and writes it as a PNG.
@MainActor
enum Snapshot {
    static func run(arguments: [String]) -> Int32 {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        if arguments.contains("--schedule") {
            for (start, maneuver) in FlightDirector.preview(seed: MetalContext.skySeed, count: 30) {
                print(String(format: "%7.1fs  %@  %.1fs", start, maneuver.kind.rawValue, maneuver.duration))
            }
            return 0
        }
        // --trace start end: print where the close stars appear on screen, each frame.
        if let index = arguments.firstIndex(of: "--trace"), index + 2 < arguments.count,
           let start = Double(arguments[index + 1]), let end = Double(arguments[index + 2]) {
            let voyage = Voyage(seed: value("--seed").flatMap { UInt64($0) } ?? MetalContext.skySeed)
            voyage.alwaysPlanets = arguments.contains("--planets")
            let fps = 60.0
            let focal = 540 / tan(Double(WindowOffset.verticalFOV) / 2)
            var t = 0.0
            while t < end {
                voyage.step(by: 1 / fps)
                t += 1 / fps
                guard t >= start else { continue }
                let frame = voyage.frame(shutter: 1 / fps)
                var line = String(format: "%7.3f %-40@", t, voyage.status as NSString)
                if arguments.contains("--speed"), let trip = voyage.trip {
                    let remaining = simd_distance(voyage.position, trip.aimPoint)
                    line += String(format: "  speed %.4e remaining %.4e target %.4e ratio %.3f",
                                   voyage.speed, remaining, trip.speed(at: voyage.position), voyage.speed / remaining)
                }
                if arguments.contains("--quat") {
                    let q = frame.orientation.vector
                    line += String(format: "  q %.9f %.9f %.9f %.9f", q.x, q.y, q.z, q.w)
                }
                for star in frame.closeStars {
                    let v = frame.orientation.inverse.act(star.relative)
                    let d = simd_length(star.relative)
                    let x = Double(v.x / -v.z) * focal, y = Double(v.y / -v.z) * focal
                    let r = Double(asin(min(star.radius / d, 1))) / Double(-v.z / d) * focal
                    line += String(format: "  #%d x %8.1f y %8.1f r %7.1f", star.catalogIndex, x, y, v.z < 0 ? r : -1)
                }
                if let aim = voyage.encounterAimRelative {
                    let v = frame.orientation.inverse.act(aim)
                    line += String(format: "  aim x %8.1f y %8.1f%@", Double(v.x / -v.z) * focal,
                                   Double(v.y / -v.z) * focal, v.z > 0 ? " (behind)" : "")
                }
                print(line)
            }
            return 0
        }
        guard let path = value("--snapshot") else {
            print("usage: --snapshot out.png [--time s] [--warp s] [--style cinematic|classic] [--size WxH] [--scale n] [--look left|forward|right] [--encounter nebula|comet|asteroids|blackHole [--after s]] [--planets] [--hole elevation,distance] [--seed n] [--frames n] [--bench]")
            print("       --schedule   (list the first maneuvers)")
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

        let voyage = Voyage(seed: value("--seed").flatMap { UInt64($0) } ?? MetalContext.skySeed)
        // --planets: every star has a planet (for testing).
        voyage.alwaysPlanets = arguments.contains("--planets")
        let fps = 60.0
        for _ in 0..<Int(time * fps) { voyage.step(by: 1 / fps) }
        // --warp s: start a jump after --time, then fly s more seconds into it.
        if let warpTime = value("--warp").flatMap(Double.init) {
            voyage.beginWarp()
            for _ in 0..<Int(warpTime * fps) { voyage.step(by: 1 / fps) }
        }
        // --encounter nebula|comet: go find one (warping to deep space if
        // needed), then fly --after s more seconds.
        if let name = value("--encounter") {
            voyage.startEncounter(EncounterKind(rawValue: name))
            var guardSteps = 0
            while voyage.isWarping, guardSteps < 60 * 30 {
                voyage.step(by: 1 / fps)
                guardSteps += 1
            }
            let after = value("--after").flatMap(Double.init) ?? 0
            for _ in 0..<Int(after * fps) { voyage.step(by: 1 / fps) }
        }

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

        var ship = voyage.frame(shutter: 1 / fps)
        // --hole elevation,distance: a test black hole straight ahead, seen from
        // `elevation` degrees above its disk at `distance` Schwarzschild radii.
        if let spec = value("--hole")?.split(separator: ",").compactMap({ Float($0) }), spec.count == 2 {
            let rs: Float = 3
            let elevation = spec[0] * .pi / 180
            let normal = SIMD3<Float>(0, cos(elevation), sin(elevation))
            ship.blackHoles = [BlackHoleFrame(
                relativeCenter: ship.orientation.act(SIMD3(0, 0, -spec[1] * rs)),
                schwarzschildRadius: rs,
                rotation: ship.orientation * simd_quatf(from: SIMD3(0, 0, 1), to: normal),
                diskInner: 3, diskOuter: 12, diskBrightness: 1, seed: 5, visibility: 1)]
            ship.nebulae = []; ship.comets = []; ship.asteroidFields = []; ship.planets = []
        }
        renderer.encode(ship: ship, into: texture, commandBuffer: commandBuffer, pointScale: scale)
        if texture.storageMode == .managed, let blit = commandBuffer.makeBlitCommandEncoder() {
            blit.synchronize(resource: texture)
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        var gpuMilliseconds = (commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000
        // --bench: time 60 more frames once the GPU has warmed up and report the median.
        if arguments.contains("--bench") {
            var samples: [Double] = []
            for _ in 0..<60 {
                voyage.step(by: 1 / fps)
                guard let buffer = context.queue.makeCommandBuffer() else { break }
                renderer.encode(ship: voyage.frame(shutter: 1 / fps), into: texture, commandBuffer: buffer, pointScale: scale)
                buffer.commit()
                buffer.waitUntilCompleted()
                samples.append((buffer.gpuEndTime - buffer.gpuStartTime) * 1000)
            }
            gpuMilliseconds = samples.sorted()[samples.count / 2]
        }

        // --frames n: write n consecutive frames (at 60 per second) as path-0000.png, path-0001.png, …
        if let count = value("--frames").flatMap(Int.init), count > 0 {
            let base = (path as NSString).deletingPathExtension
            for index in 0..<count {
                if index > 0 {
                    voyage.step(by: 1 / fps)
                    guard let buffer = context.queue.makeCommandBuffer() else { return 1 }
                    renderer.encode(ship: voyage.frame(shutter: 1 / fps), into: texture, commandBuffer: buffer, pointScale: scale)
                    if texture.storageMode == .managed, let blit = buffer.makeBlitCommandEncoder() {
                        blit.synchronize(resource: texture)
                        blit.endEncoding()
                    }
                    buffer.commit()
                    buffer.waitUntilCompleted()
                }
                guard writePNG(texture, to: String(format: "%@-%04d.png", base, index)) else { return 1 }
            }
            print("Wrote \(count) frames to \(base)-NNNN.png — \(voyage.status)")
            return 0
        }
        guard writePNG(texture, to: path) else { return 1 }
        print("Wrote \(path) (GPU \(String(format: "%.2f", gpuMilliseconds)) ms) — \(voyage.status)")
        return 0
    }

    private static func writePNG(_ texture: MTLTexture, to path: String) -> Bool {
        let width = texture.width, height = texture.height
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
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
