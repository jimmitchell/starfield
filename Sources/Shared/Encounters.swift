import Foundation
import simd

/// The kinds of set piece the ship can come across in deep space.
enum EncounterKind: String, CaseIterable, Sendable {
    case nebula, comet, asteroids, blackHole
}

/// A glowing cloud of gas and dust, big enough to fly through.
struct Nebula: Sendable {
    var center: SIMD3<Double>
    /// Bounding radius, world units.
    var radius: Double
    /// Turns the nebula's own axes into world axes.
    var rotation: simd_quatd
    /// Ellipsoid semi-axes as fractions of `radius` (each at most 1).
    var stretch: SIMD3<Float>
    /// Emission colors: `inner` near the core, `outer` toward the edges.
    var inner: SIMD3<Float>
    var outer: SIMD3<Float>
    /// Where in the noise this nebula's shape comes from.
    var noiseOffset: SIMD3<Float>
    /// How much dark dust there is, 0...1.
    var dust: Float
    var brightness: Float
}

/// A comet: a bright head with a straight blue gas tail pointing away from
/// its (unseen) sun and a broader, curved dust tail.
struct Comet: Sendable {
    var head: SIMD3<Double>
    var tailLength: Double
    /// Unit vector pointing away from the comet's sun; the gas tail lies along it.
    var antisun: SIMD3<Double>
    /// Unit vector, perpendicular to `antisun`, that the dust tail curves toward.
    var lag: SIMD3<Double>
    var seed: UInt32
    var brightness: Float
}

/// A long band of tumbling rocks lying across the ship's path.
struct AsteroidField: Sendable {
    /// One end of the field's center line; the ship enters here.
    var start: SIMD3<Double>
    /// Unit vector along the field.
    var axis: SIMD3<Double>
    /// Unit vector across it (with `axis`, fixes the field's frame).
    var side: SIMD3<Double>
    var length: Double
    var radius: Double
    /// Unit vector toward the light that falls on the rocks.
    var toLight: SIMD3<Double>
    var lightColor: SIMD3<Float>
    var seed: Float
    var count: Int
}

/// A black hole with a glowing accretion disk. It bends the light of the stars
/// behind it, and the ship passes just above its disk.
struct BlackHole: Sendable {
    var center: SIMD3<Double>
    /// Schwarzschild radius (the event horizon), world units.
    var schwarzschildRadius: Double
    /// Turns the hole's own axes (disk normal along z) into world axes.
    var rotation: simd_quatd
    /// Disk inner and outer radius, in Schwarzschild radii.
    var diskInner: Float
    var diskOuter: Float
    var diskBrightness: Float
    var seed: Float
}

/// One set piece on the route, with the point the ship steers through.
struct Encounter: Sendable {
    enum Body: Sendable {
        case nebula(Nebula)
        case comet(Comet)
        case asteroids(AsteroidField)
        case blackHole(BlackHole)
    }

    var body: Body
    var aimPoint: SIMD3<Double>
    /// Fully visible within `fadeNear` of `center`, invisible beyond `fadeFar`.
    var center: SIMD3<Double>
    var fadeNear: Double
    var fadeFar: Double
    var age: Double = 0
    /// Set once the ship has flown past the aim point.
    var passed = false
    /// Set once its caption has been posted.
    var announced = false

    var kind: EncounterKind {
        switch body {
        case .nebula: .nebula
        case .comet: .comet
        case .asteroids: .asteroids
        case .blackHole: .blackHole
        }
    }

    /// Visibility, 0...1: fades with distance, and fades in over its first seconds.
    func visibility(from position: SIMD3<Double>) -> Double {
        let distance = simd_distance(position, center)
        let t = min(max((fadeFar - distance) / (fadeFar - fadeNear), 0), 1)
        let appear = min(age / 2, 1)
        return t * t * (3 - 2 * t) * appear * appear * (3 - 2 * appear)
    }
}

/// Decides which set pieces appear and places them ahead of the ship.
struct EncounterScheduler: Sendable {
    private var rng: SplitMix64
    private var lastKind: EncounterKind?

    init(seed: UInt64) {
        rng = SplitMix64(seed: seed ^ 0xE4C0_0471_E500_0004)
    }

    /// True with probability `p`.
    mutating func chance(_ p: Double) -> Bool {
        Double.random(in: 0..<1, using: &rng) < p
    }

    /// Seconds to wait before the next set piece.
    mutating func gap(_ sights: Amount = .normal) -> Double {
        .random(in: 15...40, using: &rng) * sights.pick(2.2, 1, 0.55)
    }

    /// A kind different from the last one when there's a choice.
    mutating func nextKind() -> EncounterKind {
        let choices = EncounterKind.allCases.filter { $0 != lastKind }
        return choices.randomElement(using: &rng) ?? .nebula
    }

    /// Place a set piece ahead of a ship at `position` flying along `forward`.
    /// `close` puts it near enough to be in full view at once (used right
    /// after a warp, when the arrival flash hides it appearing).
    mutating func make(_ kind: EncounterKind, position: SIMD3<Double>, forward: SIMD3<Double>,
                       up: SIMD3<Double>, region: Region, close: Bool) -> Encounter {
        lastKind = kind
        let right = simd_normalize(simd_cross(forward, up))
        let trueUp = simd_cross(right, forward)
        func perpendicular() -> SIMD3<Double> {
            let angle = Double.random(in: 0..<(2 * .pi), using: &rng)
            return right * cos(angle) + trueUp * sin(angle)
        }

        switch kind {
        case .nebula:
            let radius = Double.random(in: 450...800, using: &rng)
            let ahead = radius + (close ? Double.random(in: 650...950, using: &rng)
                                        : Double.random(in: 1700...2000, using: &rng))
            let drift: Double = radius * Double.random(in: 0...0.25, using: &rng)
            let center = position + forward * ahead + perpendicular() * drift
            let palette = Self.nebulaPalettes.randomElement(using: &rng)!
            // Lean the colors a little toward the region's own glow.
            let inner = simd_mix(palette.0, region.glowColor, SIMD3(repeating: 0.1))
            let nebula = Nebula(
                center: center,
                radius: radius,
                rotation: randomRotation(),
                stretch: SIMD3(1, Float.random(in: 0.55...0.9, using: &rng), Float.random(in: 0.65...1, using: &rng)),
                inner: inner,
                outer: palette.1,
                noiseOffset: SIMD3(Float.random(in: 0..<64, using: &rng),
                                   Float.random(in: 0..<64, using: &rng),
                                   Float.random(in: 0..<64, using: &rng)),
                dust: Float.random(in: 0.3...1, using: &rng),
                brightness: Float.random(in: 0.85...1.15, using: &rng))
            return Encounter(body: .nebula(nebula),
                             aimPoint: center + perpendicular() * (radius * Double.random(in: 0.1...0.45, using: &rng)),
                             center: center,
                             fadeNear: radius + 1100,
                             fadeFar: radius + 2000)

        case .comet:
            let length = Double.random(in: 220...360, using: &rng)
            let ahead = close ? Double.random(in: 900...1100, using: &rng) : Double.random(in: 2000...2200, using: &rng)
            let side = perpendicular()
            let head = position + forward * ahead - side * length * 0.3
            // The tail crosses the view, leaning a little toward or away from the ship.
            let lean = Double.random(in: -0.5...0.5, using: &rng)
            let antisun = simd_normalize(side + forward * lean)
            var lag = simd_normalize(simd_cross(forward, antisun))
            if Bool.random(using: &rng) { lag = -lag }
            // Usually pass beside the head; sometimes fly right through the tail.
            let aim: SIMD3<Double>
            if chance(0.3) {
                let along: Double = length * Double.random(in: 0.3...0.55, using: &rng)
                aim = head + antisun * along + lag * (length * 0.08)
            } else {
                let back: Double = length * Double.random(in: 0.2...0.4, using: &rng)
                let offset: Double = length * Double.random(in: -0.15...0.15, using: &rng)
                aim = head - antisun * back + simd_cross(antisun, lag) * offset
            }
            let comet = Comet(head: head, tailLength: length, antisun: antisun, lag: lag,
                              seed: UInt32.random(in: 0...UInt32.max, using: &rng),
                              brightness: Float.random(in: 0.85...1.15, using: &rng))
            let center = head + antisun * length * 0.3
            return Encounter(body: .comet(comet), aimPoint: aim, center: center,
                             fadeNear: 1500, fadeFar: 2350)

        case .asteroids:
            let length = Double.random(in: 1600...2400, using: &rng)
            let ahead = close ? Double.random(in: 250...450, using: &rng) : Double.random(in: 1300...1500, using: &rng)
            let axis = simd_normalize(forward + perpendicular() * 0.15)
            let start = position + forward * ahead
            let side = simd_normalize(simd_cross(axis, trueUp))
            // Light from the side, a little behind, so the rocks show a terminator.
            let lightDirection: SIMD3<Double> = forward * -0.25 + perpendicular()
            let tint = simd_mix(SIMD3<Float>(1.0, 0.93, 0.82), region.glowColor, SIMD3(repeating: 0.2))
            let field = AsteroidField(
                start: start, axis: axis, side: side, length: length,
                radius: Double.random(in: 170...250, using: &rng),
                toLight: simd_normalize(lightDirection),
                lightColor: tint,
                seed: Float.random(in: 0..<64, using: &rng),
                count: 2200)
            let center = start + axis * (length / 2)
            return Encounter(body: .asteroids(field), aimPoint: start + axis * length, center: center,
                             fadeNear: length / 2 + 1500, fadeFar: length / 2 + 2500)

        case .blackHole:
            let rs = Double.random(in: 2.5...3.5, using: &rng)
            let ahead = close ? Double.random(in: 1100...1300, using: &rng) : Double.random(in: 2300...2500, using: &rng)
            let center = position + forward * ahead + perpendicular() * (rs * .random(in: 0...8, using: &rng))
            // The disk lies level in the view and is seen nearly edge-on from the
            // approach: the classic look, with its far side bent over the top.
            let elevation = Double.random(in: 0.035...0.12, using: &rng)
            let tilt = Double.random(in: -0.25...0.25, using: &rng)
            let level = simd_normalize(trueUp * cos(tilt) + right * sin(tilt))
            let normal = simd_normalize(level * cos(elevation) - forward * sin(elevation))
            let rotation = simd_quatd(from: SIMD3(0, 0, 1), to: normal)
                * simd_quatd(angle: .random(in: 0..<(2 * .pi), using: &rng), axis: SIMD3(0, 0, 1))
            let hole = BlackHole(center: center, schwarzschildRadius: rs, rotation: rotation,
                                 diskInner: 3, diskOuter: Float.random(in: 10...14, using: &rng),
                                 diskBrightness: Float.random(in: 0.9...1.1, using: &rng),
                                 seed: Float.random(in: 0..<64, using: &rng))
            // Pass beside the disk, just above its plane, so it stays nearly
            // edge-on, close enough for the bending to fill the view.
            let sideways = simd_normalize(simd_cross(normal, forward))
            let side: Double = Bool.random(using: &rng) ? 1 : -1
            let aim = center + sideways * (side * rs * Double.random(in: 17...22, using: &rng))
                + normal * (rs * Double.random(in: 1...2.5, using: &rng))
            return Encounter(body: .blackHole(hole), aimPoint: aim, center: center,
                             fadeNear: 1900, fadeFar: 2700)
        }
    }

    /// Emission colors (core, edges): hydrogen red with oxygen teal, and other
    /// combinations seen in real nebulae.
    private static let nebulaPalettes: [(SIMD3<Float>, SIMD3<Float>)] = [
        (SIMD3(1.0, 0.18, 0.28), SIMD3(0.1, 0.7, 0.95)),
        (SIMD3(1.0, 0.2, 0.75), SIMD3(0.2, 0.3, 1.0)),
        (SIMD3(1.0, 0.6, 0.2), SIMD3(0.95, 0.15, 0.35)),
        (SIMD3(0.1, 0.95, 0.7), SIMD3(0.25, 0.4, 1.0)),
        (SIMD3(0.35, 0.55, 1.0), SIMD3(0.75, 0.25, 1.0)),
    ]

    private mutating func randomRotation() -> simd_quatd {
        let axis = simd_normalize(SIMD3<Double>(.random(in: -1...1, using: &rng),
                                                .random(in: -1...1, using: &rng),
                                                .random(in: -1...1, using: &rng)) + SIMD3(0, 0, 1e-6))
        return simd_quatd(angle: .random(in: 0..<(2 * .pi), using: &rng), axis: axis)
    }
}
