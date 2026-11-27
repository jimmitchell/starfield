import Foundation
import simd

/// What the ship is trying to do right now. The ship eases toward these
/// targets, so changing them never causes a sudden jolt.
struct FlightTargets: Sendable {
    /// Forward speed, world units per second.
    var speed: Double
    /// Ship-local turn rates in radians per second: x = pitch, y = yaw (positive left), z = roll.
    var turnRate: SIMD3<Double> = .zero
    /// Sideways and vertical slide in ship space, world units per second.
    var strafe: SIMD2<Double> = .zero
    /// How far the ship rolls into a turn, radians of bank per radian/second of yaw.
    var bankPerYaw: Double = 4
}

enum ManeuverKind: String, CaseIterable, Sendable {
    case cruise, bankingTurn, climb, drift, surge, warp
}

struct Maneuver: Sendable {
    var kind: ManeuverKind
    var duration: Double
    var targets: FlightTargets
}

/// Chooses the sequence of maneuvers from a seed, so a given seed always
/// produces the same flight.
struct FlightDirector: Sendable {
    static let cruiseSpeed: Double = 70

    private var rng: SplitMix64
    /// Starts as `.warp` so the first maneuver is a calm cruise.
    private var lastKind: ManeuverKind = .warp
    private var secondsUntilWarp: Double

    init(seed: UInt64) {
        rng = SplitMix64(seed: seed ^ 0xF11E_D1EC_7000_0001)
        secondsUntilWarp = Double.random(in: 60...100, using: &rng)
    }

    /// The next maneuver. Warps come every few minutes; between them the
    /// director avoids doing the same thing twice in a row.
    mutating func next() -> Maneuver {
        if secondsUntilWarp <= 0 {
            secondsUntilWarp = Double.random(in: 150...300, using: &rng)
            lastKind = .warp
            return Maneuver(kind: .warp, duration: 0, targets: FlightTargets(speed: Self.cruiseSpeed))
        }
        // After a warp, settle into a cruise before anything else.
        let kind: ManeuverKind = lastKind == .warp ? .cruise : pickKind()
        let maneuver = make(kind)
        lastKind = kind
        secondsUntilWarp -= maneuver.duration
        return maneuver
    }

    /// A list of the upcoming maneuvers and their start times, for debugging.
    static func preview(seed: UInt64, count: Int) -> [(start: Double, maneuver: Maneuver)] {
        var director = FlightDirector(seed: seed)
        var start = 0.0
        var result: [(Double, Maneuver)] = []
        for _ in 0..<count {
            let maneuver = director.next()
            result.append((start, maneuver))
            start += maneuver.kind == .warp ? WarpSequence.typicalDuration : maneuver.duration
        }
        return result
    }

    private mutating func pickKind() -> ManeuverKind {
        let weights: [(ManeuverKind, Double)] = [
            (.cruise, 26), (.bankingTurn, 32), (.climb, 12), (.drift, 14), (.surge, 16),
        ]
        while true {
            let total = weights.reduce(0) { $0 + $1.1 }
            var pick = Double.random(in: 0..<total, using: &rng)
            for (kind, weight) in weights {
                if pick < weight {
                    if kind != lastKind { return kind }
                    break
                }
                pick -= weight
            }
        }
    }

    private mutating func make(_ kind: ManeuverKind) -> Maneuver {
        let side: Double = Bool.random(using: &rng) ? 1 : -1
        let cruise = Self.cruiseSpeed
        switch kind {
        case .cruise:
            return Maneuver(kind: kind, duration: .random(in: 10...20, using: &rng),
                            targets: FlightTargets(speed: cruise * .random(in: 0.85...1.15, using: &rng)))
        case .bankingTurn:
            var targets = FlightTargets(speed: cruise * .random(in: 0.9...1.2, using: &rng))
            targets.turnRate = SIMD3<Double>(.random(in: -0.015...0.015, using: &rng),
                                     side * .random(in: 0.05...0.13, using: &rng),
                                     0)
            return Maneuver(kind: kind, duration: .random(in: 8...15, using: &rng), targets: targets)
        case .climb:
            var targets = FlightTargets(speed: cruise * .random(in: 0.9...1.1, using: &rng))
            targets.turnRate = SIMD3<Double>(side * .random(in: 0.03...0.07, using: &rng),
                                     .random(in: -0.02...0.02, using: &rng),
                                     0)
            return Maneuver(kind: kind, duration: .random(in: 6...10, using: &rng), targets: targets)
        case .drift:
            var targets = FlightTargets(speed: cruise * .random(in: 0.2...0.35, using: &rng))
            targets.turnRate = SIMD3<Double>(0, 0, side * .random(in: 0.03...0.07, using: &rng))
            targets.strafe = SIMD2<Double>(.random(in: -8...8, using: &rng), .random(in: -5...5, using: &rng))
            targets.bankPerYaw = 0
            return Maneuver(kind: kind, duration: .random(in: 12...20, using: &rng), targets: targets)
        case .surge:
            return Maneuver(kind: kind, duration: .random(in: 5...8, using: &rng),
                            targets: FlightTargets(speed: cruise * .random(in: 2.3...3.2, using: &rng)))
        case .warp:
            return Maneuver(kind: kind, duration: 0, targets: FlightTargets(speed: cruise))
        }
    }
}

/// The phases of a hyperspace jump, as a function of time since it began.
struct WarpSequence: Sendable {
    static let chargeDuration = 2.2
    static let accelerateDuration = 1.4
    static let arriveDuration = 1.6
    static let warpSpeed: Double = 5000
    static let typicalDuration = chargeDuration + accelerateDuration + 4 + arriveDuration

    /// How long the ship stays in hyperspace, chosen per jump.
    let hyperspaceDuration: Double
    /// Ship speed when the jump began.
    let startSpeed: Double
    private(set) var elapsed: Double = 0
    private(set) var hasArrived = false

    init(hyperspaceDuration: Double, startSpeed: Double) {
        self.hyperspaceDuration = hyperspaceDuration
        self.startSpeed = startSpeed
    }

    var arrivalTime: Double { Self.chargeDuration + Self.accelerateDuration + hyperspaceDuration }

    /// Distance the ship still travels after dropping out of hyperspace, while
    /// it slows from warp speed (the integral of `speed` over the arrival phase).
    static var arrivalRunOut: Double {
        let cruise = FlightDirector.cruiseSpeed
        return cruise * arriveDuration + (warpSpeed - cruise) / 7 * (1 - exp(-7 * arriveDuration))
    }
    var isFinished: Bool { elapsed >= arrivalTime + Self.arriveDuration }

    /// Advance; returns true on the frame the ship drops out of hyperspace.
    mutating func advance(by dt: Double) -> Bool {
        elapsed += dt
        if !hasArrived && elapsed >= arrivalTime {
            hasArrived = true
            return true
        }
        return false
    }

    /// Speed the ship is held to (warp speed is too abrupt for easing).
    var speed: Double {
        let t = elapsed
        let charge = Self.chargeDuration, accel = Self.accelerateDuration
        let low = FlightDirector.cruiseSpeed * 0.45
        if t < charge {
            let s = t / charge
            return startSpeed + (low - startSpeed) * smooth(s)
        }
        if t < charge + accel {
            let s = (t - charge) / accel
            return low + (Self.warpSpeed - low) * s * s * s
        }
        if t < arrivalTime { return Self.warpSpeed }
        let u = t - arrivalTime
        return FlightDirector.cruiseSpeed + (Self.warpSpeed - FlightDirector.cruiseSpeed) * exp(-u * 7)
    }

    /// 0 = normal space, 1 = full hyperspace (long streaks, blue shift, wide view).
    var intensity: Double {
        let t = elapsed
        let start = Self.chargeDuration
        if t < start { return 0 }
        if t < start + Self.accelerateDuration { return smooth((t - start) / Self.accelerateDuration) }
        if t < arrivalTime { return 1 }
        return 1 - smooth(min((t - arrivalTime) / 0.7, 1))
    }

    /// Glow gathering ahead of the ship while charging and in hyperspace.
    var glow: Double {
        let t = elapsed
        if t < Self.chargeDuration { return 0.5 * smooth(t / Self.chargeDuration) }
        if t < arrivalTime {
            let pulse = 0.08 * sin((t - Self.chargeDuration) * 5)
            return 0.5 + 0.35 * intensity + pulse
        }
        return max(0, 0.85 * (1 - (t - arrivalTime) / 0.4))
    }

    private func smooth(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }
}
