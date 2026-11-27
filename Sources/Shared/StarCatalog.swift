import Foundation
import simd

/// A real star from the bundled HYG-derived catalog.
struct CatalogStar: Sendable {
    /// Position in world units (see `StarCatalog.unitsPerParsec`), equatorial axes.
    var position: SIMD3<Double>
    /// Absolute visual magnitude.
    var absoluteMagnitude: Double
    /// B−V color index.
    var colorIndex: Double

    /// Surface temperature from the B−V color index (Ballesteros 2012).
    var kelvin: Double {
        let bv = min(max(colorIndex, -0.4), 2.0)
        return 4600 * (1 / (0.92 * bv + 1.7) + 1 / (0.92 * bv + 0.62))
    }

    /// Luminosity relative to the Sun (visual band).
    var solarLuminosity: Double { pow(10, 0.4 * (4.83 - absoluteMagnitude)) }

    /// Radius in world units, from luminosity and temperature (Stefan–Boltzmann).
    var radius: Double {
        let solarRadii = sqrt(solarLuminosity) * pow(5772 / kelvin, 2)
        return min(max(solarRadii, 0.1), 1500) * StarCatalog.solarRadius
    }

    /// Brightness factor for the shader: flux at distance d is `flux / d²`.
    var flux: Float { Float(pow(10, -0.4 * absoluteMagnitude)) }
}

/// A star with a proper name, from `names.json`.
struct NamedStar: Decodable, Sendable {
    var index: Int
    var name: String
    var constellation: String
    var magnitude: Double
    var spectrum: String
    /// Bright enough (from Earth) to be worth flying to.
    var destination: Bool
}

/// One catalog star as the GPU sees it. Layout must match `CatalogStar` in `Shaders.swift`.
/// Positions are split into high and low floats so nearby stars stay precise
/// far from the origin.
struct CatalogVertex {
    var positionHigh: SIMD4<Float>   // xyz, w flux
    var positionLow: SIMD4<Float>    // xyz, w unused
    var colorPhase: SIMD4<Float>     // rgb linear color, w phase
}

/// The real stars around the Sun, loaded from the app or saver bundle.
final class StarCatalog: Sendable {
    /// One light-year in world units. At this scale the procedural star field
    /// has about the real density of stars near the Sun.
    static let unitsPerLightYear = 8.7
    static let unitsPerParsec = unitsPerLightYear * 3.261_56
    static let solarRadius = 7.3544e-8 * unitsPerLightYear
    /// Shader exposure that maps apparent magnitude 6 to a barely visible star.
    static let exposure: Float = Float(5.02 * 100 * unitsPerParsec * unitsPerParsec)

    static let shared: StarCatalog? = StarCatalog(bundle: Bundle(for: StarCatalog.self))

    let stars: [CatalogStar]
    let named: [NamedStar]
    let destinations: [NamedStar]
    let sol: NamedStar?

    init?(bundle: Bundle) {
        guard let starsURL = bundle.url(forResource: "stars", withExtension: "bin", subdirectory: "Catalog"),
              let namesURL = bundle.url(forResource: "names", withExtension: "json", subdirectory: "Catalog"),
              let data = try? Data(contentsOf: starsURL),
              let namesData = try? Data(contentsOf: namesURL),
              let named = try? JSONDecoder().decode([NamedStar].self, from: namesData),
              data.count >= 12,
              data.prefix(4) == Data("STRS".utf8) else { return nil }

        let count = Int(data.loadLittleEndianUInt32(at: 8))
        let recordSize = 20
        guard data.count >= 12 + count * recordSize else { return nil }

        var stars: [CatalogStar] = []
        stars.reserveCapacity(count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let base = 12 + i * recordSize
                func float(_ field: Int) -> Double {
                    Double(Float(bitPattern: raw.loadUnaligned(fromByteOffset: base + field * 4, as: UInt32.self).littleEndian))
                }
                stars.append(CatalogStar(
                    position: SIMD3(float(0), float(1), float(2)) * Self.unitsPerParsec,
                    absoluteMagnitude: float(3),
                    colorIndex: float(4)
                ))
            }
        }
        self.stars = stars
        self.named = named.filter { $0.index < stars.count }
        destinations = self.named.filter(\.destination)
        sol = self.named.first { $0.name == "Sol" }
    }

    func star(_ named: NamedStar) -> CatalogStar { stars[named.index] }

    /// GPU records for every star, with colors computed from temperature.
    func vertices() -> [CatalogVertex] {
        var cache: [Int: SIMD3<Float>] = [:]
        var rng = SplitMix64(seed: 0xCA7A_1060)
        return stars.map { star in
            let key = Int(star.kelvin / 50)
            let color = cache[key] ?? {
                let c = StarColor.forKelvin(Double(key) * 50)
                cache[key] = c
                return c
            }()
            let high = SIMD3<Float>(star.position)
            let low = SIMD3<Float>(star.position - SIMD3<Double>(high))
            return CatalogVertex(
                positionHigh: SIMD4(high, star.flux),
                positionLow: SIMD4(low, 0),
                colorPhase: SIMD4(color, Float.random(in: 0..<1, using: &rng))
            )
        }
    }
}

/// Display colors for stars: blackbody color with a little extra saturation.
enum StarColor {
    static func forKelvin(_ kelvin: Double) -> SIMD3<Float> {
        let base = Blackbody.linearSRGB(kelvin: kelvin)
        let luma = simd_dot(base, SIMD3(0.2126, 0.7152, 0.0722))
        return simd_clamp(simd_mix(SIMD3(repeating: luma), base, SIMD3(repeating: 1.35)),
                          .zero, SIMD3(repeating: 1))
    }
}

/// Splits a double-precision position into high and low floats for the GPU.
func splitPosition(_ p: SIMD3<Double>) -> (high: SIMD3<Float>, low: SIMD3<Float>) {
    let high = SIMD3<Float>(p)
    return (high, SIMD3<Float>(p - SIMD3<Double>(high)))
}

private extension Data {
    func loadLittleEndianUInt32(at offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian }
    }
}
