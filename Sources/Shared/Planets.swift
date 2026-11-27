import Foundation
import simd

/// A giant planet orbiting one of the stars the ship visits, often with rings.
struct Planet: Sendable {
    var name: String
    var center: SIMD3<Double>
    /// World units.
    var radius: Double
    /// Turns the planet's own axes (pole along z) into world axes.
    var rotation: simd_quatd
    /// Cloud-band colors: two alternating bands and a highlight.
    var bandA: SIMD3<Float>
    var bandB: SIMD3<Float>
    var highlight: SIMD3<Float>
    var bandCount: Float
    /// Ring inner and outer radius in planet radii, and opacity (0 = no rings).
    var ringInner: Float
    var ringOuter: Float
    var ringOpacity: Float
    var ringColor: SIMD3<Float>
    var seed: Float
    /// The star that lights it.
    var starPosition: SIMD3<Double>
    var starColor: SIMD3<Float>
}

/// Makes planets for the stars on the route.
struct PlanetMaker: Sendable {
    private var rng: SplitMix64

    init(seed: UInt64) {
        rng = SplitMix64(seed: seed ^ 0x91A2_E7B5_0000_0005)
    }

    mutating func chance(_ p: Double) -> Bool {
        Double.random(in: 0..<1, using: &rng) < p
    }

    /// A planet of `star` for a ship heading toward the star along `arrival`.
    /// The ship visits the planet first: it sits well off to the side of the
    /// star, so it's seen partly lit, with a terminator, and its star beside it.
    mutating func planet(orbiting star: CatalogStar, named: String, arrival: SIMD3<Double>) -> Planet {
        let au = StarCatalog.unitsPerLightYear / 63_241
        let distance = Double.random(in: 3...9, using: &rng) * au
        var side = simd_cross(arrival, randomUnitVector())
        if simd_length(side) < 1e-6 { side = simd_cross(arrival, SIMD3(0, 0, 1)) }
        side = simd_normalize(side)
        // Angle from the ship's side of the star: past 90° the planet is a
        // little beyond the star, and seen gibbous.
        let angle = Double.random(in: 1.75...2.15, using: &rng)
        let offset: SIMD3<Double> = arrival * -cos(angle) + side * sin(angle)
        let center: SIMD3<Double> = star.position + offset * distance

        // Tilt the rings toward the ship so they're seen open, not edge-on.
        var across = simd_cross(arrival, randomUnitVector())
        if simd_length(across) < 1e-6 { across = simd_cross(arrival, SIMD3(0, 1, 0)) }
        across = simd_normalize(across)
        let tilt = Double.random(in: 0.5...1.15, using: &rng)
        let pole = simd_normalize(arrival * cos(tilt) + across * sin(tilt))
        let rotation = simd_quatd(from: SIMD3(0, 0, 1), to: pole)
            * simd_quatd(angle: .random(in: 0..<(2 * .pi), using: &rng), axis: SIMD3(0, 0, 1))

        let palette = Self.palettes.randomElement(using: &rng)!
        let ringed = chance(0.7)
        let inner = Float.random(in: 1.25...1.5, using: &rng)
        return Planet(
            name: "\(named) b",
            center: center,
            radius: StarCatalog.solarRadius * Double.random(in: 0.07...0.14, using: &rng),
            rotation: rotation,
            bandA: palette.0, bandB: palette.1, highlight: palette.2,
            bandCount: Float.random(in: 7...14, using: &rng),
            ringInner: inner,
            ringOuter: inner + Float.random(in: 0.6...1.0, using: &rng),
            ringOpacity: ringed ? Float.random(in: 0.65...0.95, using: &rng) : 0,
            ringColor: Bool.random(using: &rng) ? SIMD3(0.88, 0.82, 0.7) : SIMD3(0.78, 0.8, 0.84),
            seed: Float.random(in: 0..<64, using: &rng),
            starPosition: star.position,
            starColor: StarColor.forKelvin(star.kelvin))
    }

    /// Band colors (two bands and a highlight): Jupiter, Saturn, Neptune,
    /// Uranus, and a rust-colored world.
    private static let palettes: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
        (SIMD3(0.82, 0.68, 0.5), SIMD3(0.55, 0.38, 0.26), SIMD3(0.95, 0.9, 0.8)),
        (SIMD3(0.88, 0.8, 0.58), SIMD3(0.74, 0.63, 0.44), SIMD3(0.96, 0.9, 0.74)),
        (SIMD3(0.28, 0.45, 0.9), SIMD3(0.18, 0.3, 0.72), SIMD3(0.6, 0.78, 1.0)),
        (SIMD3(0.55, 0.82, 0.84), SIMD3(0.45, 0.72, 0.78), SIMD3(0.72, 0.92, 0.92)),
        (SIMD3(0.72, 0.4, 0.26), SIMD3(0.5, 0.27, 0.2), SIMD3(0.9, 0.66, 0.46)),
    ]

    private mutating func randomUnitVector() -> SIMD3<Double> {
        let z = Double.random(in: -1...1, using: &rng)
        let angle = Double.random(in: 0..<(2 * .pi), using: &rng)
        let r = sqrt(1 - z * z)
        return SIMD3(r * cos(angle), r * sin(angle), z)
    }
}
