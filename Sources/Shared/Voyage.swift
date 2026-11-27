import Foundation
import QuartzCore
import simd

/// A star close enough to draw as a disc rather than a point.
struct CloseStar {
    /// Star center relative to the camera, world units (computed in double precision).
    var relative: SIMD3<Float>
    var radius: Float
    var color: SIMD3<Float>
    var catalogIndex: Int
}

/// Everything the renderer needs about the ship for one frame.
struct ShipFrame {
    /// Camera position inside the repeating procedural star box.
    var boxPosition: SIMD3<Float>
    /// Absolute camera position for the star catalog, split for precision.
    var positionHigh: SIMD3<Float>
    var positionLow: SIMD3<Float>
    /// How far the camera moved during the shutter interval (for motion streaks).
    var shutterDisplacement: SIMD3<Float>
    var orientation: simd_quatf
    /// Orientation at the start of the shutter interval.
    var shutterOrientation: simd_quatf
    /// Seconds of flight, wrapped to keep float precision for animation.
    var time: Float
    /// 0 = normal space, 1 = full hyperspace.
    var warp: Float
    /// Brightness of the arrival flash, 0...1.
    var flash: Float
    /// Brightness of the glow ahead of the ship, 0...1.
    var glow: Float
    /// Field-of-view multiplier (widens during warp).
    var fovScale: Float
    var region: Region
    /// 1 while the real star catalog is visible.
    var realSky: Float
    var closeStars: [CloseStar]
}

/// The ship's journey. One instance is shared by every display in the process,
/// so each screen is a window onto the same flight.
///
/// The journey alternates between the real sky (flying between named stars
/// from the catalog, starting at the Sun) and deep space (procedural regions,
/// with the maneuvers chosen by `FlightDirector`), linked by warp jumps.
@MainActor
final class Voyage {
    static let shared = Voyage(seed: MetalContext.skySeed)

    enum Phase { case realSky, deepSpace }
    private enum WarpTarget { case deepSpace, home }

    /// Longest shutter displacement used for streaks; keeps hyperspace streaks
    /// inside the repeating star box.
    private static let maxShutterDisplacement: Double = 450

    private(set) var elapsed: Double = 0
    /// Absolute position in world units (the Sun is at the origin).
    private(set) var position = SIMD3<Double>.zero
    private(set) var speed: Double = FlightDirector.cruiseSpeed
    private(set) var region: Region = .home
    private(set) var phase: Phase = .deepSpace
    private(set) var maneuver: Maneuver
    private(set) var trip: Trip?

    private var director: FlightDirector
    private var navigator: Navigator?
    private var rng: SplitMix64
    private var maneuverElapsed: Double = 0
    private var warpSequence: WarpSequence?
    private var warpTarget: WarpTarget = .deepSpace
    private var tripsLeft = 0
    private var deepSpaceRemaining: Double = 0
    private var previousStar: NamedStar?
    /// Chosen ahead of time (the first destination, while passing the Sun).
    private var nextDestination: NamedStar?
    private var forceNextLeg = false

    /// Heading the ship is flying; bank is applied on top for the view.
    private var heading = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
    private var turnRate = SIMD3<Double>.zero
    private var strafe = SIMD2<Double>.zero
    private var bank: Double = 0
    private var bankRate: Double = 0
    private var flash: Double = 0
    /// Extra rotation that turns the view toward a star sweeping past.
    private var gaze = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
    private var velocity = SIMD3<Double>.zero
    private var angularVelocity = SIMD3<Double>.zero

    private var lastHostTime: CFTimeInterval?

    init(seed: UInt64) {
        director = FlightDirector(seed: seed)
        rng = SplitMix64(seed: seed ^ 0x5E61_0700_0000_0002)
        maneuver = director.next()
        if let catalog = StarCatalog.shared {
            navigator = Navigator(catalog: catalog, seed: seed)
            beginAtSol(catalog)
        } else {
            // Without the catalog, stay in deep space.
            region = Region.random(differentFrom: .home, using: &rng)
            deepSpaceRemaining = .infinity
        }
    }

    var isWarping: Bool { warpSequence != nil }

    /// A one-line description of what the ship is doing, for the preview app.
    var status: String {
        if warpSequence != nil {
            return warpTarget == .home ? "Warping home" : "Warping"
        }
        let ly = StarCatalog.unitsPerLightYear
        switch phase {
        case .realSky:
            guard let trip, let destination = trip.destination else { return "Leaving the neighborhood" }
            let distance = simd_distance(position, trip.destinationPosition) / ly
            let distanceText = distance < 0.05
                ? String(format: "%.1f AU", distance * 63_241)
                : String(format: "%.1f ly", distance)
            return "→ \(destination.name) · \(distanceText) · \(String(format: "%.2f", speed / ly)) ly/s"
        case .deepSpace:
            let home = navigator != nil && deepSpaceRemaining.isFinite
                ? String(format: " · home in %.0f s", max(deepSpaceRemaining, 0)) : ""
            return "\(region.name) · \(maneuver.kind.rawValue)\(home)"
        }
    }

    /// Advance to a display's target time. Several displays call this each
    /// refresh; time only moves forward, so the ship advances once.
    func advance(toHostTime hostTime: CFTimeInterval) {
        guard let last = lastHostTime else {
            lastHostTime = hostTime
            return
        }
        guard hostTime > last else { return }
        lastHostTime = hostTime
        // Cap the step so waking from sleep or a stall doesn't teleport the ship.
        step(by: min(hostTime - last, 0.1))
    }

    /// Start a warp jump now (preview app shortcut). From the real sky it goes
    /// to deep space; from deep space it goes home.
    func beginWarp() {
        guard warpSequence == nil else { return }
        startWarp(to: phase == .realSky || navigator == nil ? .deepSpace : .home)
    }

    /// Move on now: the next maneuver, or the next star (preview app shortcut).
    func skipManeuver() {
        guard warpSequence == nil else { return }
        if phase == .realSky {
            forceNextLeg = true
        } else {
            maneuverElapsed = maneuver.duration
        }
    }

    /// Advance by a fixed amount of time (also used for deterministic snapshots).
    func step(by dt: Double) {
        elapsed += dt
        var targets = FlightTargets(speed: speed)
        var turnSmoothing = 2.5

        if var sequence = warpSequence {
            if sequence.advance(by: dt) { arriveFromWarp() }
            speed = sequence.speed
            warpSequence = sequence.isFinished ? nil : sequence
            if warpSequence == nil { warpFinished() }
            turnSmoothing = 0.8
        } else {
            switch phase {
            case .realSky:
                targets = navigate(dt)
                turnSmoothing = 0.8
            case .deepSpace:
                targets = flyDeepSpace(dt)
                speed += (targets.speed - speed) * ease(dt, seconds: 2.0)
            }
        }

        // Momentum: ease toward the targets rather than jumping to them.
        turnRate += (targets.turnRate - turnRate) * ease(dt, seconds: turnSmoothing)
        strafe += (targets.strafe - strafe) * ease(dt, seconds: 3.0)

        let bankTarget = min(max(turnRate.y * targets.bankPerYaw, -0.6), 0.6)
        let newBank = bank + (bankTarget - bank) * ease(dt, seconds: 1.6)
        bankRate = (newBank - bank) / dt
        bank = newBank

        let turnAngle = simd_length(turnRate) * dt
        if turnAngle > 1e-12 {
            heading = simd_normalize(heading * simd_quatd(angle: turnAngle, axis: simd_normalize(turnRate)))
        }

        velocity = heading.act(SIMD3(strafe.x, strafe.y, -speed))
        angularVelocity = heading.act(turnRate) + forward * bankRate
        position += velocity * dt

        flash *= exp(-dt / 0.35)
        updateGaze(dt)
    }

    /// Turn the view part of the way toward a nearby star as the ship sweeps
    /// past it, so the flyby happens on screen, then ease back to forward.
    private func updateGaze(_ dt: Double) {
        var target = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
        if phase == .realSky, warpSequence == nil, let catalog = StarCatalog.shared {
            var best: (weight: Double, rotation: simd_quatd)?
            for named in [trip?.destination, previousStar].compactMap({ $0 }) {
                let star = catalog.star(named)
                let toStar = star.position - position
                let distance = simd_length(toStar)
                let direction = toStar / distance
                let angle = acos(min(max(simd_dot(forward, direction), -1), 1))
                let angularRadius = star.radius / distance
                let weight = smoothstep(0.003, 0.02, angularRadius) * smoothstep(1.9, 1.2, angle)
                guard weight > 0, best == nil || weight > best!.weight else { continue }
                let axis = simd_cross(forward, direction)
                guard simd_length(axis) > 1e-9 else { continue }
                let turn = min(angle, 0.75) * 0.7 * weight
                best = (weight, simd_quatd(angle: turn, axis: simd_normalize(axis)))
            }
            if let best { target = best.rotation }
        }
        gaze = simd_slerp(gaze, target, ease(dt, seconds: 1.2))
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    func frame(shutter: Double) -> ShipFrame {
        let orientation = gaze * heading * simd_quatd(angle: bank, axis: SIMD3(0, 0, 1))
        let spin = simd_length(angularVelocity) * shutter
        let earlier = spin > 1e-9
            ? simd_quatd(angle: -spin, axis: simd_normalize(angularVelocity)) * orientation
            : orientation
        var displacement = velocity * shutter
        let length = simd_length(displacement)
        if length > Self.maxShutterDisplacement {
            displacement *= Self.maxShutterDisplacement / length
        }
        let box = StarField.boxSize
        let boxed = position - box * floor(position / box)
        let split = splitPosition(position)
        let warp = warpSequence?.intensity ?? 0
        return ShipFrame(
            boxPosition: SIMD3<Float>(boxed),
            positionHigh: split.high,
            positionLow: split.low,
            shutterDisplacement: SIMD3<Float>(displacement),
            orientation: simd_quatf(vector: SIMD4<Float>(orientation.vector)),
            shutterOrientation: simd_quatf(vector: SIMD4<Float>(earlier.vector)),
            time: Float(elapsed.truncatingRemainder(dividingBy: 3600)),
            warp: Float(warp),
            flash: Float(flash),
            glow: Float(warpSequence?.glow ?? 0),
            fovScale: Float(1 + 0.28 * warp),
            region: region,
            realSky: phase == .realSky ? 1 : 0,
            closeStars: closeStars()
        )
    }

    // MARK: Real sky

    private var forward: SIMD3<Double> { heading.act(SIMD3(0, 0, -1)) }

    /// Start in the outer solar system, falling past the Sun before heading
    /// out to the first destination.
    private func beginAtSol(_ catalog: StarCatalog) {
        guard var navigator, let sol = catalog.sol,
              let first = navigator.chooseDestination(from: .zero) else { return }
        let sun = catalog.star(sol)
        let direction = simd_normalize(catalog.star(first).position - sun.position)
        let astronomicalUnit = StarCatalog.unitsPerLightYear / 63_241
        position = sun.position - direction * 25 * astronomicalUnit
        heading = Self.orientation(lookingAlong: direction)
        trip = navigator.trip(to: sol, from: position, forward: direction,
                              departureEase: .greatestFiniteMagnitude / 4, arriveDuration: 14)
        nextDestination = first
        self.navigator = navigator
        speed = trip?.speed(at: position) ?? speed
        tripsLeft = 1 + Int.random(in: 2...4, using: &rng)
        phase = .realSky
        region = .home
    }

    private func navigate(_ dt: Double) -> FlightTargets {
        guard var navigator, var trip else { return FlightTargets(speed: speed) }

        if forceNextLeg || trip.isComplete(position: position, forward: forward) {
            forceNextLeg = false
            if trip.destination != nil {
                previousStar = trip.destination
                tripsLeft -= 1
            }
            if tripsLeft > 0, let next = nextDestination ?? navigator.chooseDestination(from: position) {
                nextDestination = nil
                trip = navigator.trip(to: next, from: position, forward: forward, departureEase: trip.flybyDistance)
            } else {
                trip = navigator.departure(from: position, forward: forward, departureEase: trip.flybyDistance)
            }
            self.navigator = navigator
            self.trip = trip
        }

        // Leaving for deep space: warp once the ship is back up to cruising speed.
        if trip.destination == nil, speed >= FlightDirector.cruiseSpeed * 0.9 {
            startWarp(to: .deepSpace)
        }

        // Steer toward the aim point, slowing while facing away from it.
        let toAim = trip.aimPoint - position
        let desired = simd_normalize(toAim)
        let axis = simd_cross(forward, desired)
        let sine = simd_length(axis)
        let cosine = simd_dot(forward, desired)
        let angle = atan2(sine, cosine)
        var turnWorld = SIMD3<Double>.zero
        if angle > 1e-6 {
            let unitAxis = sine > 1e-9 ? axis / sine : heading.act(SIMD3(0, 1, 0))
            turnWorld = unitAxis * min(angle * 0.9, 0.35)
        }
        let alignment = pow(max((cosine + 1) / 2, 0.1), 2)
        let targetSpeed = trip.speed(at: position) * alignment
        speed += (targetSpeed - speed) * ease(dt, seconds: 0.3)

        var targets = FlightTargets(speed: targetSpeed)
        targets.turnRate = heading.inverse.act(turnWorld)
        targets.bankPerYaw = 3
        return targets
    }

    private func closeStars() -> [CloseStar] {
        guard phase == .realSky, let catalog = StarCatalog.shared else { return [] }
        return [trip?.destination, previousStar].compactMap { named in
            guard let named else { return nil }
            let star = catalog.star(named)
            return CloseStar(relative: SIMD3<Float>(star.position - position),
                             radius: Float(star.radius),
                             color: StarColor.forKelvin(star.kelvin),
                             catalogIndex: named.index)
        }
    }

    // MARK: Deep space

    private func flyDeepSpace(_ dt: Double) -> FlightTargets {
        deepSpaceRemaining -= dt
        if deepSpaceRemaining <= 0, navigator != nil {
            startWarp(to: .home)
            return maneuver.targets
        }
        maneuverElapsed += dt
        if maneuverElapsed >= maneuver.duration {
            maneuver = director.next()
            maneuverElapsed = 0
            if maneuver.kind == .warp { startWarp(to: .deepSpace) }
        }
        return maneuver.targets
    }

    // MARK: Warps

    private func startWarp(to target: WarpTarget) {
        warpTarget = target
        warpSequence = WarpSequence(hyperspaceDuration: .random(in: 3...5, using: &rng), startSpeed: speed)
        maneuver = Maneuver(kind: .warp, duration: 0, targets: FlightTargets(speed: speed))
    }

    /// The moment the ship drops out of hyperspace; the flash hides the switch.
    private func arriveFromWarp() {
        flash = 1
        switch warpTarget {
        case .deepSpace:
            if phase == .realSky {
                deepSpaceRemaining = .random(in: 120...240, using: &rng)
            }
            phase = .deepSpace
            region = Region.random(differentFrom: region, using: &rng)
            trip = nil
            previousStar = nil
        case .home:
            guard var navigator, let destination = navigator.randomDestination() else { return }
            let star = navigator.catalog.star(destination)
            // Arrive a few light-years short of the star, allowing for the
            // distance covered while slowing from warp speed.
            let distance = Double.random(in: 6...14, using: &rng) * StarCatalog.unitsPerLightYear
            position = star.position - forward * (distance + WarpSequence.arrivalRunOut)
            trip = navigator.trip(to: destination, from: position, forward: forward, departureEase: .greatestFiniteMagnitude / 4)
            self.navigator = navigator
            previousStar = nil
            tripsLeft = Int.random(in: 2...4, using: &rng)
            phase = .realSky
            region = .home
        }
    }

    private func warpFinished() {
        if phase == .deepSpace {
            maneuver = director.next()
            maneuverElapsed = 0
        }
    }

    // MARK: Helpers

    /// Fraction of the remaining distance to cover this step for an
    /// exponential approach with the given time constant.
    private func ease(_ dt: Double, seconds: Double) -> Double {
        1 - exp(-dt / seconds)
    }

    /// Orientation whose camera looks along `direction`, with celestial north up.
    static func orientation(lookingAlong direction: SIMD3<Double>) -> simd_quatd {
        let f = simd_normalize(direction)
        var right = simd_cross(f, SIMD3(0, 0, 1))
        if simd_length(right) < 1e-6 { right = simd_cross(f, SIMD3(0, 1, 0)) }
        right = simd_normalize(right)
        let up = simd_cross(right, f)
        return simd_quatd(simd_double3x3(columns: (right, up, -f)))
    }
}
