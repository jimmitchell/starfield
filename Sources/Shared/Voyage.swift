import Foundation
import QuartzCore
import simd

/// Everything the renderer needs about the ship for one frame.
struct ShipFrame {
    /// Camera position inside the repeating star box.
    var position: SIMD3<Float>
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
}

/// The ship's flight. One instance is shared by every display in the process,
/// so each screen is a window onto the same journey.
@MainActor
final class Voyage {
    static let shared = Voyage(seed: MetalContext.skySeed)

    /// Longest shutter displacement used for streaks; keeps hyperspace streaks
    /// inside the repeating star box.
    private static let maxShutterDisplacement: Double = 450

    private(set) var elapsed: Double = 0
    private(set) var position = SIMD3<Double>(repeating: StarField.boxSize / 2)
    private(set) var speed: Double = FlightDirector.cruiseSpeed
    private(set) var region: Region = .home
    private(set) var maneuver: Maneuver

    private var director: FlightDirector
    private var rng: SplitMix64
    private var maneuverElapsed: Double = 0
    private var warpSequence: WarpSequence?

    /// Heading the ship is flying; bank is applied on top for the view.
    private var heading = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
    private var turnRate = SIMD3<Double>.zero
    private var strafe = SIMD2<Double>.zero
    private var bank: Double = 0
    private var bankRate: Double = 0
    private var flash: Double = 0
    private var velocity = SIMD3<Double>.zero
    private var angularVelocity = SIMD3<Double>.zero

    private var lastHostTime: CFTimeInterval?

    init(seed: UInt64) {
        director = FlightDirector(seed: seed)
        rng = SplitMix64(seed: seed ^ 0x5E61_0700_0000_0002)
        maneuver = director.next()
    }

    var isWarping: Bool { warpSequence != nil }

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

    /// Start a warp jump now (preview app shortcut).
    func beginWarp() {
        guard warpSequence == nil else { return }
        startWarp()
    }

    /// Move on to the next maneuver now (preview app shortcut).
    func skipManeuver() {
        guard warpSequence == nil else { return }
        maneuverElapsed = maneuver.duration
    }

    /// Advance by a fixed amount of time (also used for deterministic snapshots).
    func step(by dt: Double) {
        elapsed += dt
        updateManeuver(dt)
        let targets = warpSequence.map { _ in FlightTargets(speed: speed) } ?? maneuver.targets

        // Momentum: ease toward the targets rather than jumping to them.
        if let warpSequence {
            speed = warpSequence.speed
        } else {
            speed += (targets.speed - speed) * ease(dt, seconds: 2.0)
        }
        turnRate += (targets.turnRate - turnRate) * ease(dt, seconds: warpSequence == nil ? 2.5 : 0.8)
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
        angularVelocity = heading.act(turnRate) + heading.act(SIMD3(0, 0, 1)) * bankRate
        position += velocity * dt
        let box = StarField.boxSize
        position -= box * floor(position / box)

        flash *= exp(-dt / 0.35)
    }

    func frame(shutter: Double) -> ShipFrame {
        let orientation = heading * simd_quatd(angle: bank, axis: SIMD3(0, 0, 1))
        let spin = simd_length(angularVelocity) * shutter
        let earlier = spin > 1e-9
            ? simd_quatd(angle: -spin, axis: simd_normalize(angularVelocity)) * orientation
            : orientation
        var displacement = velocity * shutter
        let length = simd_length(displacement)
        if length > Self.maxShutterDisplacement {
            displacement *= Self.maxShutterDisplacement / length
        }
        let warp = warpSequence?.intensity ?? 0
        return ShipFrame(
            position: SIMD3<Float>(position),
            shutterDisplacement: SIMD3<Float>(displacement),
            orientation: simd_quatf(vector: SIMD4<Float>(orientation.vector)),
            shutterOrientation: simd_quatf(vector: SIMD4<Float>(earlier.vector)),
            time: Float(elapsed.truncatingRemainder(dividingBy: 3600)),
            warp: Float(warp),
            flash: Float(flash),
            glow: Float(warpSequence?.glow ?? 0),
            fovScale: Float(1 + 0.28 * warp),
            region: region
        )
    }

    // MARK: Private

    private func updateManeuver(_ dt: Double) {
        if var sequence = warpSequence {
            if sequence.advance(by: dt) {
                // Drop out of hyperspace somewhere new; the flash hides the switch.
                region = Region.random(differentFrom: region, using: &rng)
                flash = 1
            }
            warpSequence = sequence.isFinished ? nil : sequence
            if warpSequence == nil {
                maneuver = director.next()
                maneuverElapsed = 0
            }
            return
        }
        maneuverElapsed += dt
        guard maneuverElapsed >= maneuver.duration else { return }
        maneuver = director.next()
        maneuverElapsed = 0
        if maneuver.kind == .warp { startWarp() }
    }

    private func startWarp() {
        warpSequence = WarpSequence(hyperspaceDuration: .random(in: 3...5, using: &rng))
        maneuver = Maneuver(kind: .warp, duration: 0, targets: FlightTargets(speed: speed))
    }

    /// Fraction of the remaining distance to cover this step for an
    /// exponential approach with the given time constant.
    private func ease(_ dt: Double, seconds: Double) -> Double {
        1 - exp(-dt / seconds)
    }
}
