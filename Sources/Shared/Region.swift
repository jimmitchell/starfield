import Foundation
import simd

/// The look of the part of space the ship is in. Each warp jump arrives
/// somewhere new, with its own color cast and star density.
struct Region: Equatable, Sendable {
    var name: String
    /// Multiplies star colors. Kept subtle so stars still read as stars.
    var tint: SIMD3<Float>
    /// Fraction of the star field that is drawn, 0...1.
    var density: Float
    /// Overall brightness multiplier.
    var brightness: Float
    /// Color of the arrival flash and hyperspace glow.
    var glowColor: SIMD3<Float>

    /// The real sky around the Sun. The procedural field only adds faint
    /// background stars here, so the real constellations stand out.
    static let home = Region(name: "Home", tint: SIMD3(1, 1, 1), density: 0.6, brightness: 0.25,
                             glowColor: SIMD3(0.45, 0.62, 1.0))

    private static let palettes: [Region] = [
        Region(name: "Blue Reach", tint: SIMD3(0.82, 0.92, 1.15), density: 0.9, brightness: 1.1,
               glowColor: SIMD3(0.4, 0.6, 1.0)),
        Region(name: "Amber Drift", tint: SIMD3(1.15, 0.96, 0.78), density: 0.6, brightness: 1.0,
               glowColor: SIMD3(1.0, 0.7, 0.4)),
        Region(name: "Rose Cluster", tint: SIMD3(1.12, 0.86, 0.96), density: 1.0, brightness: 1.15,
               glowColor: SIMD3(1.0, 0.5, 0.7)),
        Region(name: "Teal Shoals", tint: SIMD3(0.86, 1.06, 1.06), density: 0.8, brightness: 1.0,
               glowColor: SIMD3(0.35, 0.95, 0.9)),
        Region(name: "The Sparse", tint: SIMD3(1, 1, 1), density: 0.4, brightness: 1.25,
               glowColor: SIMD3(0.8, 0.85, 1.0)),
        Region(name: "Ember Field", tint: SIMD3(1.18, 0.88, 0.72), density: 0.95, brightness: 0.95,
               glowColor: SIMD3(1.0, 0.45, 0.25)),
    ]

    /// A random region different from `current`, with a little variation so
    /// repeat visits don't look identical.
    static func random(differentFrom current: Region, using rng: inout SplitMix64) -> Region {
        var choice: Region
        repeat {
            choice = palettes[Int.random(in: 0..<palettes.count, using: &rng)]
        } while choice.name == current.name
        choice.density = min(1, max(0.3, choice.density + Float.random(in: -0.1...0.1, using: &rng)))
        choice.brightness *= Float.random(in: 0.92...1.08, using: &rng)
        return choice
    }
}
