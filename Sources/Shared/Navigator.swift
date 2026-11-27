import Foundation
import simd

/// One leg of a real-sky voyage: from where the ship is to a close pass by a
/// named star. Speed is proportional to the distance from the nearer end, so
/// the ship slips away from one star and glides into the next, and every trip
/// takes about the same time no matter how far apart the stars are.
struct Trip: Sendable {
    /// The star being visited, or nil when the ship is only leaving (before a warp).
    var destination: NamedStar?
    /// Set when this leg goes to a planet of `destination` rather than the star itself.
    var planet: Planet?
    var destinationPosition: SIMD3<Double>
    /// The point beside the star that the ship flies through.
    var aimPoint: SIMD3<Double>
    /// Closest approach to the star's center.
    var flybyDistance: Double
    var departure: SIMD3<Double>
    /// Distance added to the departure leg so a trip doesn't start from a standstill.
    var departureEase: Double
    /// Exponential rates (1/s) at which the distance from the last star grows
    /// and the distance to the next one shrinks.
    var leaveRate: Double
    var arriveRate: Double
    /// Within this distance of the aim point the ship slows to `lingerRate`,
    /// so a planet has time to grow from a dot to a world (0 = no lingering).
    var lingerDistance: Double = 0
    static let lingerRate: Double = 0.28

    static let maxSpeed: Double = 180
    /// Leaving is quick (the star you leave is behind you); arriving is
    /// slower, so the destination has time to grow from a point to a disc.
    static let leaveDuration: Double = 9
    static let arriveDuration: Double = 24

    /// Target speed at `position`.
    func speed(at position: SIMD3<Double>) -> Double {
        let leaving = leaveRate * (simd_distance(position, departure) + departureEase)
        guard destination != nil else { return min(leaving, Self.maxSpeed) }
        let remaining = max(simd_distance(position, aimPoint), flybyDistance)
        var arriving = arriveRate * remaining
        if lingerDistance > 0 {
            arriving = min(arriving, Self.lingerRate * remaining + arriveRate * max(remaining - lingerDistance, 0))
        }
        return min(leaving, arriving, Self.maxSpeed)
    }

    /// True once the ship has passed its aim point, measured along the route
    /// (so a destination that starts out behind the ship isn't skipped).
    func isComplete(position: SIMD3<Double>) -> Bool {
        guard destination != nil else { return false }
        let toAim = aimPoint - position
        return simd_length(toAim) < flybyDistance * 0.25 || simd_dot(toAim, aimPoint - departure) < 0
    }
}

/// Chooses which named stars to visit and plans trips between them.
struct Navigator: Sendable {
    let catalog: StarCatalog
    private var rng: SplitMix64
    private var recent: [Int] = []
    /// Stars visited on earlier legs of the journey; they're picked less often.
    var visited: Set<Int> = []

    init(catalog: StarCatalog, seed: UInt64) {
        self.catalog = catalog
        rng = SplitMix64(seed: seed ^ 0x0A71_6A70_0000_0003)
    }

    /// Pick a destination near `position`: closer and more luminous stars are
    /// likelier, and recently visited ones are skipped.
    mutating func chooseDestination(from position: SIMD3<Double>) -> NamedStar? {
        if recent.isEmpty, visited.isEmpty {
            // The first trip of a journey goes somewhere famous.
            let famous = ["Rigil Kentaurus", "Sirius", "Procyon", "Altair", "Vega", "Fomalhaut"]
            let choices = catalog.destinations.filter { famous.contains($0.name) }
            if let first = choices.randomElement(using: &rng) {
                remember(first)
                return first
            }
        }
        let ly = StarCatalog.unitsPerLightYear
        var candidates: [(NamedStar, Double)] = []
        for named in catalog.destinations where !recent.contains(named.index) {
            let star = catalog.star(named)
            let distance = simd_distance(star.position, position)
            guard distance > 3 * ly, distance < 400 * ly else { continue }
            let nearness = 1 / pow(1 + distance / (60 * ly), 2)
            let brilliance = 1 + min(max(-star.absoluteMagnitude, 0), 8) * 0.3
            let novelty = visited.contains(named.index) ? 0.15 : 1
            candidates.append((named, nearness * brilliance * novelty))
        }
        guard !candidates.isEmpty else {
            recent.removeAll()
            return catalog.destinations.randomElement(using: &rng)
        }
        let total = candidates.reduce(0) { $0 + $1.1 }
        var pick = Double.random(in: 0..<total, using: &rng)
        var choice = candidates[candidates.count - 1].0
        for (named, weight) in candidates {
            if pick < weight { choice = named; break }
            pick -= weight
        }
        remember(choice)
        return choice
    }

    /// Any destination in the catalog (used when warping back from deep space),
    /// favoring luminous stars.
    mutating func randomDestination() -> NamedStar? {
        let candidates = catalog.destinations.filter { !recent.contains($0.index) }
        guard !candidates.isEmpty else { return catalog.destinations.randomElement(using: &rng) }
        let weights = candidates.map {
            (1 + min(max(-catalog.star($0).absoluteMagnitude, 0), 8) * 0.5) * (visited.contains($0.index) ? 0.15 : 1)
        }
        var pick = Double.random(in: 0..<weights.reduce(0, +), using: &rng)
        for (named, weight) in zip(candidates, weights) {
            if pick < weight {
                remember(named)
                return named
            }
            pick -= weight
        }
        return candidates.last
    }

    private mutating func remember(_ named: NamedStar) {
        recent.append(named.index)
        if recent.count > 16 { recent.removeFirst() }
    }

    /// Plan a trip from `position` (heading `forward`) to `destination`.
    /// `departureEase` sets the starting speed: rate × ease.
    mutating func trip(to destination: NamedStar, from position: SIMD3<Double>,
                       forward: SIMD3<Double>, departureEase: Double,
                       arriveDuration: Double = Trip.arriveDuration) -> Trip {
        let star = catalog.star(destination)
        let toStar = star.position - position
        let distance = simd_length(toStar)
        let direction = toStar / max(distance, 1e-12)
        // Pass the star on a random side, close enough that it fills part of the view.
        var side = simd_cross(direction, randomUnitVector())
        if simd_length(side) < 1e-6 { side = simd_cross(direction, SIMD3(0, 0, 1)) }
        side = simd_normalize(side)
        let flyby = star.radius * Double.random(in: 9...16, using: &rng)
        let ease = max(departureEase, flyby)
        let half = distance / 2
        return Trip(destination: destination,
                    destinationPosition: star.position,
                    aimPoint: star.position + side * flyby,
                    flybyDistance: flyby,
                    departure: position,
                    departureEase: ease,
                    leaveRate: min(max(log(max(half / ease, 2)) / Trip.leaveDuration, 0.3), 3),
                    arriveRate: min(max(log(max(half / flyby, 2)) / arriveDuration, 0.15), 1.5))
    }

    /// Plan a leg from `position` to a close pass by `planet`.
    mutating func trip(toPlanet planet: Planet, of star: NamedStar, from position: SIMD3<Double>,
                       departureEase: Double) -> Trip {
        let toPlanet = planet.center - position
        let distance = simd_length(toPlanet)
        let direction = toPlanet / max(distance, 1e-12)
        var side = simd_cross(direction, randomUnitVector())
        if simd_length(side) < 1e-6 { side = simd_cross(direction, SIMD3(0, 0, 1)) }
        side = simd_normalize(side)
        // Close enough that the planet fills much of the view, outside the rings.
        let flyby = planet.radius * Double.random(in: 3.2...4.5, using: &rng)
        let ease = max(departureEase, flyby)
        let half = distance / 2
        var trip = Trip(destination: star,
                        destinationPosition: planet.center,
                        aimPoint: planet.center + side * flyby,
                        flybyDistance: flyby,
                        departure: position,
                        departureEase: ease,
                        leaveRate: min(max(log(max(half / ease, 2)) / Trip.leaveDuration, 0.3), 3),
                        arriveRate: min(max(log(max(half / flyby, 2)) / Trip.arriveDuration, 0.15), 1.5))
        trip.planet = planet
        trip.lingerDistance = planet.radius * 150
        return trip
    }

    /// A trip that only leaves (used before warping out of the real sky).
    func departure(from position: SIMD3<Double>, forward: SIMD3<Double>, departureEase: Double) -> Trip {
        Trip(destination: nil,
             destinationPosition: position + forward * 1e6,
             aimPoint: position + forward * 1e6,
             flybyDistance: 1,
             departure: position,
             departureEase: departureEase,
             leaveRate: 1.3,
             arriveRate: 1)
    }

    private mutating func randomUnitVector() -> SIMD3<Double> {
        let z = Double.random(in: -1...1, using: &rng)
        let angle = Double.random(in: 0..<(2 * .pi), using: &rng)
        let r = sqrt(1 - z * z)
        return SIMD3(r * cos(angle), r * sin(angle), z)
    }
}
