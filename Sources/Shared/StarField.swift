import Foundation
import simd

/// One star as the GPU sees it. Layout must match `Star` in `Shaders.swift`.
struct StarVertex {
    /// xyz: position inside the repeating box; w: luminosity.
    var posLum: SIMD4<Float>
    /// rgb: linear color; w: random phase in [0, 1) for twinkle.
    var colorPhase: SIMD4<Float>
}

/// A procedurally generated volume of stars that repeats in every direction,
/// so the ship can fly forever through a fixed-size buffer.
enum StarField {
    /// Edge length of the repeating cube, in world units.
    static let boxSize: Double = 2000
    static let starCount = 48_000

    /// Spectral classes, weighted to look like a naked-eye sky rather than a
    /// true census (which would be almost all faint red dwarfs).
    private static let classes: [(weight: Double, kelvin: ClosedRange<Double>, luminosityBias: Double)] = [
        (0.06, 10_000...30_000, 1.2),   // O / B
        (0.14, 7_500...10_000, 0.7),    // A
        (0.18, 6_000...7_500, 0.3),     // F
        (0.20, 5_200...6_000, 0.0),     // G
        (0.24, 3_700...5_200, -0.2),    // K
        (0.18, 2_600...3_700, -0.4),    // M
    ]

    static func generate(seed: UInt64, count: Int = starCount) -> [StarVertex] {
        var rng = SplitMix64(seed: seed)
        let box = Float(boxSize)
        let palette = ColorCache()
        var stars: [StarVertex] = []
        stars.reserveCapacity(count)
        let totalWeight = classes.reduce(0) { $0 + $1.weight }

        for _ in 0..<count {
            let position = SIMD3<Float>(
                Float.random(in: 0..<box, using: &rng),
                Float.random(in: 0..<box, using: &rng),
                Float.random(in: 0..<box, using: &rng)
            )
            var pick = Double.random(in: 0..<totalWeight, using: &rng)
            var spectral = classes[classes.count - 1]
            for candidate in classes {
                if pick < candidate.weight { spectral = candidate; break }
                pick -= candidate.weight
            }
            let kelvin = Double.random(in: spectral.kelvin, using: &rng)
            // Log-normal brightness: most stars faint, a few brilliant.
            let luminosity = Float(exp(rng.nextGaussian() * 0.9 + spectral.luminosityBias))
            let color = palette.color(kelvin: kelvin)
            let phase = Float.random(in: 0..<1, using: &rng)
            stars.append(StarVertex(
                posLum: SIMD4(position, luminosity),
                colorPhase: SIMD4(color, phase)
            ))
        }
        return stars
    }

    /// Blackbody colors are costly to integrate, so quantize temperatures to 50 K steps.
    private final class ColorCache {
        private var cache: [Int: SIMD3<Float>] = [:]

        func color(kelvin: Double) -> SIMD3<Float> {
            let key = Int(kelvin / 50)
            if let cached = cache[key] { return cached }
            let base = Blackbody.linearSRGB(kelvin: Double(key) * 50)
            // Real star colors are subtle; nudge saturation so they read on screen.
            let luma = simd_dot(base, SIMD3(0.2126, 0.7152, 0.0722))
            let boosted = simd_clamp(simd_mix(SIMD3(repeating: luma), base, SIMD3(repeating: 1.35)), .zero, SIMD3(repeating: 1))
            cache[key] = boosted
            return boosted
        }
    }
}

/// Small, fast, deterministic random generator so a seed always yields the same sky.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Standard normal sample (Box–Muller).
    mutating func nextGaussian() -> Double {
        let u1 = Double.random(in: Double.ulpOfOne..<1, using: &self)
        let u2 = Double.random(in: 0..<1, using: &self)
        return sqrt(-2 * log(u1)) * cos(2 * .pi * u2)
    }
}
