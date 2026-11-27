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
}

/// The ship's flight. One instance is shared by every display in the process,
/// so each screen is a window onto the same journey.
@MainActor
final class Voyage {
    static let shared = Voyage()

    /// Forward speed in world units per second.
    var cruiseSpeed: Double = 70

    private(set) var elapsed: Double = 0
    private(set) var position = SIMD3<Double>(repeating: StarField.boxSize / 2)
    private(set) var orientation = simd_quatd(angle: 0, axis: SIMD3(0, 1, 0))
    private(set) var velocity = SIMD3<Double>.zero
    /// World-space angular velocity, radians per second.
    private(set) var angularVelocity = SIMD3<Double>.zero

    private var lastHostTime: CFTimeInterval?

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

    /// Advance by a fixed amount of time (used for deterministic snapshots).
    func step(by dt: Double) {
        elapsed += dt
        let forward = orientation.act(SIMD3(0, 0, -1))
        velocity = forward * cruiseSpeed
        position += velocity * dt
        let box = StarField.boxSize
        position = SIMD3(
            position.x - box * floor(position.x / box),
            position.y - box * floor(position.y / box),
            position.z - box * floor(position.z / box)
        )
    }

    func frame(shutter: Double) -> ShipFrame {
        let spin = simd_length(angularVelocity) * shutter
        let earlier = spin > 1e-9
            ? simd_quatd(angle: -spin, axis: simd_normalize(angularVelocity)) * orientation
            : orientation
        return ShipFrame(
            position: SIMD3<Float>(position),
            shutterDisplacement: SIMD3<Float>(velocity * shutter),
            orientation: simd_quatf(vector: SIMD4<Float>(orientation.vector)),
            shutterOrientation: simd_quatf(vector: SIMD4<Float>(earlier.vector)),
            time: Float(elapsed.truncatingRemainder(dividingBy: 3600))
        )
    }
}
