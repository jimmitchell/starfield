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
    var nebulae: [NebulaFrame] = []
    var comets: [CometFrame] = []
    var planets: [PlanetFrame] = []
    var asteroidFields: [AsteroidFrame] = []
    var blackHoles: [BlackHoleFrame] = []
}

/// A black hole as the renderer sees it, relative to the camera.
struct BlackHoleFrame {
    var relativeCenter: SIMD3<Float>
    var schwarzschildRadius: Float
    var rotation: simd_quatf
    var diskInner: Float
    var diskOuter: Float
    var diskBrightness: Float
    var seed: Float
    /// Fades the bending and the disk in from a distance.
    var visibility: Float
}

/// A planet as the renderer sees it, relative to the camera.
struct PlanetFrame {
    var relativeCenter: SIMD3<Float>
    var radius: Float
    var rotation: simd_quatf
    /// Unit vector from the planet toward its star, world axes.
    var toStar: SIMD3<Float>
    var starColor: SIMD3<Float>
    var bandA: SIMD3<Float>
    var bandB: SIMD3<Float>
    var highlight: SIMD3<Float>
    var bandCount: Float
    var ringInner: Float
    var ringOuter: Float
    var ringOpacity: Float
    var ringColor: SIMD3<Float>
    var seed: Float
}

/// An asteroid field as the renderer sees it, relative to the camera.
struct AsteroidFrame {
    /// Start of the field's center line, relative to the camera.
    var relativeStart: SIMD3<Float>
    var axis: SIMD3<Float>
    var side: SIMD3<Float>
    var length: Float
    var radius: Float
    var toLight: SIMD3<Float>
    var lightColor: SIMD3<Float>
    var seed: Float
    var count: Int
    var visibility: Float
}

/// A nebula as the renderer sees it, relative to the camera.
struct NebulaFrame {
    var relativeCenter: SIMD3<Float>
    var radius: Float
    var rotation: simd_quatf
    var stretch: SIMD3<Float>
    var inner: SIMD3<Float>
    var outer: SIMD3<Float>
    var noiseOffset: SIMD3<Float>
    var dust: Float
    /// Includes how far it has faded in.
    var brightness: Float
}

/// A comet as the renderer sees it, relative to the camera.
struct CometFrame {
    var relativeHead: SIMD3<Float>
    var tailLength: Float
    var antisun: SIMD3<Float>
    var lag: SIMD3<Float>
    var seed: UInt32
    /// Includes how far it has faded in.
    var brightness: Float
}

/// The ship's journey. One instance is shared by every display in the process,
/// so each screen is a window onto the same flight.
///
/// The journey alternates between the real sky (flying between named stars
/// from the catalog, starting at the Sun) and deep space (procedural regions,
/// with the maneuvers chosen by `FlightDirector`), linked by warp jumps.
@MainActor
final class Voyage {
    /// The voyage every display shows. A new one starts each session.
    private(set) static var shared: Voyage = newSession()
    private static var lastActive: CFTimeInterval = 0
    /// How long the screen saver must be idle before the next start counts as a new session.
    private static let sessionGap: CFTimeInterval = 30
    /// Set by the host from the Options; read as the flight goes.
    static var tuning = FlightTuning()

    /// Call when a display starts drawing: after a long enough pause, a new
    /// session begins (the saver's process can live across many sessions).
    static func beginSessionIfIdle() {
        let now = CACurrentMediaTime()
        // Also start over if the journey became available after this voyage
        // began (the System Settings thumbnail doesn't record one).
        if (lastActive > 0 && now - lastActive > sessionGap) || (shared.journey == nil && Journey.shared != nil) {
            startNewSession()
        }
        lastActive = now
    }

    /// Call each frame while drawing.
    static func markActive() {
        lastActive = CACurrentMediaTime()
    }

    /// End this session (saving the journey) and start the next.
    static func startNewSession() {
        shared.saveJourney()
        shared = newSession()
    }

    private static func newSession() -> Voyage {
        guard let journey = Journey.shared else { return Voyage(seed: MetalContext.skySeed) }
        return Voyage(seed: journey.beginSession(), journey: journey)
    }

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

    private var planetMaker: PlanetMaker
    /// Planets near the route (the current system's and the last one's).
    private var planets: [Planet] = []
    /// Give every star a planet (preview and snapshot testing).
    var alwaysPlanets = false

    private var scheduler: EncounterScheduler
    /// The set piece the ship is approaching or has just passed (deep space only).
    private(set) var encounter: Encounter?
    private var nextEncounterIn: Double = 20
    /// A set piece asked for from the real sky, placed on arrival in deep space.
    private var pendingEncounter: EncounterKind?
    /// A region hop the director asked for while a set piece was ahead.
    private var pendingRegionHop = false
    /// True while the ship is steering toward a set piece rather than following the director.
    private var steeringToEncounter = false

    /// Heading the ship is flying; bank is applied on top for the view.
    private var heading = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
    private var turnRate = SIMD3<Double>.zero
    private var strafe = SIMD2<Double>.zero
    private var bank: Double = 0
    private var flash: Double = 0
    /// Extra rotation that turns the view toward a star sweeping past.
    private var gaze = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
    private var velocity = SIMD3<Double>.zero
    /// The view, smoothed in two stages so its turning never changes abruptly
    /// (the heading, bank and gaze are each eased, but their sum can still lurch).
    private var view: simd_quatd?
    private var viewStage: simd_quatd?
    /// World-space angular velocity of the smoothed view (for motion streaks).
    private var angularVelocity = SIMD3<Double>.zero
    /// Seconds since the current real-sky leg began; turns ease in over the first few.
    private var legAge: Double = 0
    /// When the ship moves on from a star, the view turns from where it was
    /// looking to the new heading in one smooth motion, starting from here.
    private var handoff: (from: simd_quatd, spin: SIMD3<Double>, age: Double)?
    private static let handoffDuration = 4.5
    /// The view target from the last step, and how fast it was turning (world axes).
    private var lastTarget: simd_quatd?
    private var targetSpin = SIMD3<Double>.zero
    /// How quickly the view's turn at the hand-off coasts to a stop, seconds.
    private static let handoffCoast = 1.0

    private var lastHostTime: CFTimeInterval?

    private let journey: Journey?
    private var journeySaveTimer: Double = 0
    /// Where a resumed journey picks up: the next star is chosen near this one.
    private var resumeStar: Int?
    /// The caption for what the ship is passing; `id` changes with each new one.
    private(set) var caption: Caption?
    private var captionCount = 0
    /// Captions wait their turn, so one isn't replaced before it can be read.
    private var captionQueue: [Caption] = []
    private var captionShownAt: Double = -.infinity
    /// Set once the current leg's planet has been named.
    private var planetAnnounced = false

    init(seed: UInt64, journey: Journey? = nil) {
        self.journey = journey
        director = FlightDirector(seed: seed)
        rng = SplitMix64(seed: seed ^ 0x5E61_0700_0000_0002)
        scheduler = EncounterScheduler(seed: seed)
        planetMaker = PlanetMaker(seed: seed)
        maneuver = director.next()
        if let catalog = StarCatalog.shared {
            navigator = Navigator(catalog: catalog, seed: seed)
            navigator?.visited = Set(journey?.record.starsVisited ?? [])
            if let journey, let last = journey.record.lastStar, last < catalog.stars.count {
                resume(near: last, journey: journey)
            } else {
                beginAtSol(catalog)
            }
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
            let name = trip.planet?.name ?? destination.name
            let distance = simd_distance(position, trip.destinationPosition) / ly
            let distanceText = distance < 0.05
                ? String(format: "%.1f AU", distance * 63_241)
                : String(format: "%.1f ly", distance)
            return "→ \(name) · \(distanceText) · \(String(format: "%.2f", speed / ly)) ly/s"
        case .deepSpace:
            let home = navigator != nil && deepSpaceRemaining.isFinite
                ? String(format: " · home in %.0f s", max(deepSpaceRemaining, 0)) : ""
            let sight = encounter.map { " · \($0.kind.rawValue)\($0.passed ? " behind" : " ahead")" } ?? ""
            return "\(region.name) · \(maneuver.kind.rawValue)\(sight)\(home)"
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

    /// Show a set piece now (preview app shortcut). From the real sky the ship
    /// warps to deep space first and finds it on arrival.
    func startEncounter(_ kind: EncounterKind? = nil) {
        guard warpSequence == nil else { return }
        let kind = kind ?? scheduler.nextKind()
        if phase == .realSky {
            pendingEncounter = kind
            startWarp(to: .deepSpace)
        } else {
            placeEncounter(kind, close: true)
        }
    }

    /// Advance by a fixed amount of time (also used for deterministic snapshots).
    func step(by dt: Double) {
        elapsed += dt
        encounter?.age += dt
        showNextCaption()
        if let journey {
            // Hyperspace isn't counted as it's flown; a jump between real
            // places counts its straight-line distance on arrival instead.
            if warpSequence == nil { journey.traveled(units: speed * dt) }
            journeySaveTimer += dt
            if journeySaveTimer > 20 {
                journeySaveTimer = 0
                journey.save()
            }
        }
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
                turnSmoothing = Self.steeringLag
            case .deepSpace:
                targets = flyDeepSpace(dt)
                if steeringToEncounter { turnSmoothing = Self.steeringLag }
                speed += (targets.speed - speed) * ease(dt, seconds: 2.0)
            }
        }

        // Momentum: ease toward the targets rather than jumping to them.
        turnRate += (targets.turnRate - turnRate) * ease(dt, seconds: turnSmoothing)
        strafe += (targets.strafe - strafe) * ease(dt, seconds: 3.0)

        let bankTarget = min(max(turnRate.y * targets.bankPerYaw, -0.6), 0.6)
        let newBank = bank + (bankTarget - bank) * ease(dt, seconds: 1.6)
        bank = newBank

        let turnAngle = simd_length(turnRate) * dt
        if turnAngle > 1e-12 {
            heading = simd_normalize(heading * simd_quatd(angle: turnAngle, axis: simd_normalize(turnRate)))
        }

        velocity = heading.act(SIMD3(strafe.x, strafe.y, -speed))
        position += velocity * dt

        flash *= exp(-dt / 0.35)
        updateGaze(dt)
        updateView(dt)
    }

    private func updateView(_ dt: Double) {
        var target = gaze * heading * simd_quatd(angle: bank, axis: SIMD3(0, 0, 1))
        if var current = handoff {
            current.age += dt
            let x = min(current.age / Self.handoffDuration, 1)
            // The old view keeps turning as it was, coasting to a stop, while
            // the new heading takes over (smootherstep: no sudden change in speed).
            var from = current.from
            let rate = simd_length(current.spin)
            if rate > 1e-9 {
                let coast = rate * Self.handoffCoast * (1 - exp(-current.age / Self.handoffCoast))
                from = simd_quatd(angle: coast, axis: current.spin / rate) * from
            }
            target = simd_slerp(from, target, x * x * x * (x * (x * 6 - 15) + 10))
            handoff = x >= 1 ? nil : current
        }
        if let lastTarget { targetSpin = Self.spin(from: lastTarget, to: target, dt: dt) }
        lastTarget = target
        guard let previous = view, let stage = viewStage else {
            view = target
            viewStage = target
            return
        }
        let newStage = simd_slerp(stage, target, ease(dt, seconds: Self.viewSmoothing))
        let newView = simd_normalize(simd_slerp(previous, newStage, ease(dt, seconds: Self.viewSmoothing)))
        angularVelocity = Self.spin(from: previous, to: newView, dt: dt)
        viewStage = newStage
        view = newView
    }

    /// World-space angular velocity that turns `a` into `b` over `dt`.
    private static func spin(from a: simd_quatd, to b: simd_quatd, dt: Double) -> SIMD3<Double> {
        var change = b * a.inverse
        if change.real < 0 { change = simd_quatd(vector: -change.vector) }
        let angle = 2 * atan2(simd_length(change.imag), change.real)
        return angle > 1e-12 ? simd_normalize(change.imag) * (angle / dt) : .zero
    }

    /// Time constant of each of the two view-smoothing stages, seconds.
    private static let viewSmoothing = 0.35

    /// Turn the view part of the way toward a nearby star as the ship sweeps
    /// past it, so the flyby happens on screen, then ease back to forward.
    private func updateGaze(_ dt: Double) {
        var target = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
        if warpSequence == nil, phase == .deepSpace, let encounter, case .blackHole(let hole) = encounter.body {
            // Watch a black hole as the ship sweeps past it.
            let toHole = hole.center - position
            let distance = simd_length(toHole)
            let direction = toHole / distance
            let angle = acos(min(max(simd_dot(forward, direction), -1), 1))
            // Keep watching through the closest approach; let go once it's behind.
            let weight = smoothstep(2.6, 1.9, angle)
            let axis = simd_cross(forward, direction)
            if weight > 0, simd_length(axis) > 1e-9 {
                target = simd_quatd(angle: min(angle, 1.25) * 0.85 * weight, axis: simd_normalize(axis))
            }
        } else if phase == .realSky, warpSequence == nil, let catalog = StarCatalog.shared {
            var best: (weight: Double, rotation: simd_quatd)?
            // Only the body ahead: once it's passed, the hand-off turns the view away from it.
            var bodies: [(position: SIMD3<Double>, radius: Double)] = []
            if let planet = trip?.planet {
                bodies.append((planet.center, planet.radius))
            } else if let named = trip?.destination {
                let star = catalog.star(named)
                bodies.append((star.position, star.radius))
            }
            for body in bodies {
                let toBody = body.position - position
                let distance = simd_length(toBody)
                let direction = toBody / distance
                let angle = acos(min(max(simd_dot(forward, direction), -1), 1))
                let angularRadius = body.radius / distance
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
        let orientation = view ?? gaze * heading * simd_quatd(angle: bank, axis: SIMD3(0, 0, 1))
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
            closeStars: closeStars(),
            nebulae: nebulaFrames(),
            comets: cometFrames(),
            planets: planetFrames(),
            asteroidFields: asteroidFrames(),
            blackHoles: blackHoleFrames()
        )
    }

    // MARK: Real sky

    private var forward: SIMD3<Double> { heading.act(SIMD3(0, 0, -1)) }

    /// Real-sky steering: turn rate per radian off course, and how long the
    /// turn rate takes to follow (gain × lag = 1/4 for critical damping).
    private static let steeringGain = 0.6
    private static let steeringLag = 1 / (4 * steeringGain)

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
        tripsLeft = 1 + Int.random(in: Self.tuning.deepSpace.pick(3...6, 2...4, 1...3), using: &rng)
        phase = .realSky
        region = .home
        post(Describe.sun())
    }

    /// Pick the journey up where the last session left off: start in
    /// hyperspace and drop out near a star close to the last one visited.
    private func resume(near index: Int, journey: Journey) {
        resumeStar = index
        if let catalog = StarCatalog.shared { position = catalog.stars[index].position }
        phase = .deepSpace
        region = .home
        deepSpaceRemaining = .infinity
        var sequence = WarpSequence(hyperspaceDuration: .random(in: 2.5...3.5, using: &rng),
                                    startSpeed: FlightDirector.cruiseSpeed)
        _ = sequence.advance(by: WarpSequence.chargeDuration + WarpSequence.accelerateDuration)
        warpSequence = sequence
        warpTarget = .home
        speed = sequence.speed
        post(Describe.journey(journey.record))
    }

    /// Save the journey now (when the screen saver stops).
    func saveJourney() {
        journey?.save()
    }

    private func post(_ new: Caption) {
        captionQueue.append(new)
        // Only the latest two matter if several pile up.
        if captionQueue.count > 2 { captionQueue.removeFirst() }
        showNextCaption()
    }

    private func showNextCaption() {
        guard !captionQueue.isEmpty else { return }
        let spacing = (caption?.hold ?? 0) + CaptionOverlay.fadeIn + 0.8
        guard elapsed - captionShownAt >= spacing else { return }
        captionCount += 1
        var next = captionQueue.removeFirst()
        next.id = captionCount
        caption = next
        captionShownAt = elapsed
    }

    /// Name the destination of a new leg. On the way to a star's planet the
    /// star is named first; the planet is named as the ship nears it.
    private func announce(_ trip: Trip) {
        guard let named = trip.destination, let catalog = StarCatalog.shared else { return }
        planetAnnounced = false
        if named.index == catalog.sol?.index {
            post(Describe.sun())
        } else {
            post(Describe.star(named, catalog: catalog))
        }
    }

    private func navigate(_ dt: Double) -> FlightTargets {
        guard var navigator, var trip else { return FlightTargets(speed: speed) }
        legAge += dt

        if forceNextLeg || trip.isComplete(position: position) {
            forceNextLeg = false
            let leavingPlanet = trip.planet != nil
            if let star = trip.destination, !leavingPlanet {
                previousStar = star
                tripsLeft -= 1
                journey?.visited(star: star.index)
                navigator.visited.insert(star.index)
            }
            if leavingPlanet { journey?.passedPlanet() }
            if let lastTarget { handoff = (lastTarget, targetSpin, 0) }
            legAge = 0
            if leavingPlanet, let star = trip.destination {
                // On from the planet to its star: a short hop, so a quicker arrival.
                trip = navigator.trip(to: star, from: position, forward: forward,
                                      departureEase: trip.flybyDistance, arriveDuration: 12)
            } else if tripsLeft > 0, let next = nextDestination ?? navigator.chooseDestination(from: position) {
                nextDestination = nil
                trip = plannedTrip(to: next, navigator: &navigator, departureEase: trip.flybyDistance)
            } else {
                trip = navigator.departure(from: position, forward: forward, departureEase: trip.flybyDistance)
            }
            self.navigator = navigator
            self.trip = trip
            // After a planet the star has already been named.
            if !leavingPlanet { announce(trip) }
        }
        if let planet = trip.planet, !planetAnnounced,
           simd_distance(position, trip.aimPoint) < trip.lingerDistance * 2, let star = trip.destination {
            planetAnnounced = true
            post(Describe.planet(planet, star: star.name))
        }

        // Leaving for deep space: warp once the ship is back up to cruising speed.
        if trip.destination == nil, speed >= FlightDirector.cruiseSpeed * 0.9 {
            startWarp(to: .deepSpace)
        }

        // Steer toward the aim point, slowing while facing away from it. The
        // gain and the lag in turn rate are matched (critically damped), so the
        // destination glides to the center of the view without overshooting.
        let toAim = trip.aimPoint - position
        let desired = simd_normalize(toAim)
        let axis = simd_cross(forward, desired)
        let sine = simd_length(axis)
        let cosine = simd_dot(forward, desired)
        let angle = atan2(sine, cosine)
        var turnWorld = SIMD3<Double>.zero
        if angle > 1e-6 {
            let unitAxis = sine > 1e-9 ? axis / sine : heading.act(SIMD3(0, 1, 0))
            // Ease into the turn at the start of a leg, so the view doesn't lurch.
            let maxTurn = 0.35 * smoothstep(0, 3, legAge)
            turnWorld = unitAxis * min(angle * Self.steeringGain, maxTurn)
        }
        let alignment = pow(max((cosine + 1) / 2, 0.1), 2)
        let targetSpeed = trip.speed(at: position) * alignment
        // Slowing down follows the target closely: with an exponential arrival,
        // a lag longer than 1/(4 × arrival rate) makes the ship overshoot.
        speed += (targetSpeed - speed) * ease(dt, seconds: targetSpeed < speed ? 0.1 : 0.3)

        var targets = FlightTargets(speed: targetSpeed)
        targets.turnRate = heading.inverse.act(turnWorld)
        targets.bankPerYaw = 1.5
        return targets
    }

    /// A trip to `star`, which about half the time goes by way of one of its planets.
    private func plannedTrip(to star: NamedStar, navigator: inout Navigator, departureEase: Double) -> Trip {
        if let catalog = StarCatalog.shared, alwaysPlanets || planetMaker.chance(Self.tuning.sights.pick(0.3, 0.5, 0.75)) {
            let arrival = simd_normalize(catalog.star(star).position - position)
            let planet = planetMaker.planet(orbiting: catalog.star(star), named: star.name, arrival: arrival)
            planets.append(planet)
            if planets.count > 2 { planets.removeFirst() }
            return navigator.trip(toPlanet: planet, of: star, from: position, departureEase: departureEase)
        }
        return navigator.trip(to: star, from: position, forward: forward, departureEase: departureEase)
    }

    private func planetFrames() -> [PlanetFrame] {
        guard phase == .realSky else { return [] }
        return planets.compactMap { planet in
            let relative = planet.center - position
            // Skip planets too far away to see (well under a pixel).
            guard planet.radius * 3 / simd_length(relative) > 2e-4 else { return nil }
            return PlanetFrame(relativeCenter: SIMD3<Float>(relative),
                               radius: Float(planet.radius),
                               rotation: simd_quatf(vector: SIMD4<Float>(planet.rotation.vector)),
                               toStar: SIMD3<Float>(simd_normalize(planet.starPosition - planet.center)),
                               starColor: planet.starColor,
                               bandA: planet.bandA, bandB: planet.bandB, highlight: planet.highlight,
                               bandCount: planet.bandCount,
                               ringInner: planet.ringInner, ringOuter: planet.ringOuter,
                               ringOpacity: planet.ringOpacity, ringColor: planet.ringColor,
                               seed: planet.seed)
        }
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
        updateEncounter(dt)
        // Warps wait until the ship is past the set piece ahead.
        let busy = encounter.map { !$0.passed } ?? false
        if deepSpaceRemaining <= 0, navigator != nil, !busy {
            startWarp(to: .home)
            return maneuver.targets
        }
        if pendingRegionHop, !busy {
            pendingRegionHop = false
            startWarp(to: .deepSpace)
            return maneuver.targets
        }
        maneuverElapsed += dt
        if maneuverElapsed >= maneuver.duration {
            maneuver = director.next()
            maneuverElapsed = 0
            if maneuver.kind == .warp {
                if busy {
                    pendingRegionHop = true
                    maneuver = Maneuver(kind: .cruise, duration: 6,
                                        targets: FlightTargets(speed: FlightDirector.cruiseSpeed))
                } else {
                    startWarp(to: .deepSpace)
                }
            }
        }
        steeringToEncounter = false
        guard let encounter, !encounter.passed else { return maneuver.targets }

        // Steer through the set piece, keeping the maneuver's roll and pace.
        steeringToEncounter = true
        var targets = maneuver.targets
        let desired = simd_normalize(encounter.aimPoint - position)
        let axis = simd_cross(forward, desired)
        let sine = simd_length(axis)
        let angle = atan2(sine, simd_dot(forward, desired))
        var turnWorld = SIMD3<Double>.zero
        if angle > 1e-6, sine > 1e-9 {
            turnWorld = axis / sine * min(angle * Self.steeringGain, 0.15)
        }
        targets.turnRate = heading.inverse.act(turnWorld) + SIMD3(0, 0, maneuver.targets.turnRate.z)
        targets.bankPerYaw = 1.5
        targets.speed = max(targets.speed, FlightDirector.cruiseSpeed * 0.85)
        targets.strafe *= 0.3
        if case .blackHole(let hole) = encounter.body {
            // Slow down near a black hole, so the bending has time to unfold.
            let distance = simd_distance(position, hole.center) / hole.schwarzschildRadius
            targets.speed = min(targets.speed, max(3, distance * 0.16) * hole.schwarzschildRadius)
            targets.strafe = .zero
        }
        return targets
    }

    private func updateEncounter(_ dt: Double) {
        guard var current = encounter else {
            nextEncounterIn -= dt
            if nextEncounterIn <= 0 {
                // Leave time to reach it before heading home.
                if deepSpaceRemaining > 45 {
                    placeEncounter(scheduler.nextKind(), close: false)
                } else {
                    nextEncounterIn = 10
                }
            }
            return
        }
        if !current.passed, simd_dot(current.aimPoint - position, forward) < 0 {
            current.passed = true
            journey?.saw(current.kind)
        }
        if !current.announced, current.visibility(from: position) > 0.6 {
            current.announced = true
            post(Describe.setPiece(current.kind))
        }
        if current.passed, simd_distance(position, current.center) > current.fadeFar {
            encounter = nil
            nextEncounterIn = scheduler.gap(Self.tuning.sights)
        } else {
            encounter = current
        }
    }

    /// Put a set piece ahead of the ship. `runOut` allows for distance the
    /// ship will still cover before it's under its own steering (after a warp).
    private func placeEncounter(_ kind: EncounterKind, close: Bool, runOut: Double = 0) {
        var placed = scheduler.make(kind, position: position + forward * runOut, forward: forward,
                                    up: heading.act(SIMD3(0, 1, 0)), region: region, close: close)
        placed.age = 0
        encounter = placed
    }

    private func nebulaFrames() -> [NebulaFrame] {
        guard let encounter, case .nebula(let nebula) = encounter.body else { return [] }
        let visibility = encounter.visibility(from: position)
        guard visibility > 0.001 else { return [] }
        return [NebulaFrame(relativeCenter: SIMD3<Float>(nebula.center - position),
                            radius: Float(nebula.radius),
                            rotation: simd_quatf(vector: SIMD4<Float>(nebula.rotation.vector)),
                            stretch: nebula.stretch,
                            inner: nebula.inner,
                            outer: nebula.outer,
                            noiseOffset: nebula.noiseOffset,
                            dust: nebula.dust,
                            brightness: nebula.brightness * Float(visibility))]
    }

    /// Where the set piece's aim point is, relative to the ship (for tracing).
    var encounterAimRelative: SIMD3<Float>? {
        encounter.flatMap { $0.passed ? nil : SIMD3<Float>($0.aimPoint - position) }
    }

    private func asteroidFrames() -> [AsteroidFrame] {
        guard let encounter, case .asteroids(let field) = encounter.body else { return [] }
        let visibility = encounter.visibility(from: position)
        guard visibility > 0.001 else { return [] }
        return [AsteroidFrame(relativeStart: SIMD3<Float>(field.start - position),
                              axis: SIMD3<Float>(field.axis),
                              side: SIMD3<Float>(field.side),
                              length: Float(field.length),
                              radius: Float(field.radius),
                              toLight: SIMD3<Float>(field.toLight),
                              lightColor: field.lightColor,
                              seed: field.seed,
                              count: field.count,
                              visibility: Float(visibility))]
    }

    private func blackHoleFrames() -> [BlackHoleFrame] {
        guard let encounter, case .blackHole(let hole) = encounter.body else { return [] }
        let visibility = encounter.visibility(from: position)
        guard visibility > 0.001 else { return [] }
        return [BlackHoleFrame(relativeCenter: SIMD3<Float>(hole.center - position),
                               schwarzschildRadius: Float(hole.schwarzschildRadius),
                               rotation: simd_quatf(vector: SIMD4<Float>(hole.rotation.vector)),
                               diskInner: hole.diskInner, diskOuter: hole.diskOuter,
                               diskBrightness: hole.diskBrightness, seed: hole.seed,
                               visibility: Float(visibility))]
    }

    private func cometFrames() -> [CometFrame] {
        guard let encounter, case .comet(let comet) = encounter.body else { return [] }
        let visibility = encounter.visibility(from: position)
        guard visibility > 0.001 else { return [] }
        return [CometFrame(relativeHead: SIMD3<Float>(comet.head - position),
                           tailLength: Float(comet.tailLength),
                           antisun: SIMD3<Float>(comet.antisun),
                           lag: SIMD3<Float>(comet.lag),
                           seed: comet.seed,
                           brightness: comet.brightness * Float(visibility))]
    }

    // MARK: Warps

    private func startWarp(to target: WarpTarget) {
        steeringToEncounter = false
        handoff = nil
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
                deepSpaceRemaining = .random(in: 120...240, using: &rng) * Self.tuning.deepSpace.pick(0.5, 1, 1.8)
            }
            phase = .deepSpace
            region = Region.random(differentFrom: region, using: &rng)
            trip = nil
            previousStar = nil
            planets.removeAll()
            post(Describe.region(region))
            // Often there's something to see the moment the ship arrives.
            encounter = nil
            pendingRegionHop = false
            let arrivalChance = Self.tuning.sights.pick(0.4, 0.7, 0.9)
            if let kind = pendingEncounter ?? (scheduler.chance(arrivalChance) ? scheduler.nextKind() : nil) {
                placeEncounter(kind, close: true, runOut: WarpSequence.arrivalRunOut)
            } else {
                nextEncounterIn = scheduler.gap(Self.tuning.sights)
            }
            pendingEncounter = nil
        case .home:
            var chosen: NamedStar?
            if var navigator {
                if let index = resumeStar, let catalog = StarCatalog.shared {
                    chosen = navigator.chooseDestination(from: catalog.stars[index].position)
                } else {
                    chosen = navigator.randomDestination()
                }
                self.navigator = navigator
            }
            resumeStar = nil
            guard var navigator, let destination = chosen else { return }
            let star = navigator.catalog.star(destination)
            let jumpedFrom = position
            // Arrive a few light-years short of the star, allowing for the
            // distance covered while slowing from warp speed.
            let distance = Double.random(in: 6...14, using: &rng) * StarCatalog.unitsPerLightYear
            position = star.position - forward * (distance + WarpSequence.arrivalRunOut)
            // From the deep-space excursion this measures from wherever the ship
            // drifted; on a resumed session, from the last star visited.
            journey?.traveled(units: simd_distance(jumpedFrom, position))
            planets.removeAll()
            trip = plannedTrip(to: destination, navigator: &navigator, departureEase: .greatestFiniteMagnitude / 4)
            self.navigator = navigator
            if let trip { announce(trip) }
            previousStar = nil
            encounter = nil
            tripsLeft = Int.random(in: Self.tuning.deepSpace.pick(3...6, 2...4, 1...3), using: &rng)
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
