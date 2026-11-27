import AppKit
import simd

/// Which way a display looks out of the ship. The main display looks forward;
/// displays beside or above it look out the side, as if each were a window.
struct WindowOffset: Equatable, Sendable {
    /// Radians; positive turns the view to the left.
    var yaw: Float = 0
    /// Radians; positive tilts the view up.
    var pitch: Float = 0

    static let forward = WindowOffset()

    /// Vertical field of view shared by every display.
    static let verticalFOV: Float = 50 * .pi / 180

    static func horizontalFOV(aspect: Float) -> Float {
        2 * atan(tan(verticalFOV / 2) * aspect)
    }

    /// Rotation from ship space to this window's camera space.
    var rotation: simd_quatf {
        simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: pitch, axis: SIMD3(1, 0, 0))
    }

    /// Angles for `screen`, placed relative to the main display so that the
    /// edges of neighboring displays line up into one continuous view.
    @MainActor
    static func forScreen(_ screen: NSScreen?) -> WindowOffset {
        guard let screen, let main = NSScreen.screens.first, screen != main else { return .forward }
        let m = main.frame, s = screen.frame
        let mainHFOV = horizontalFOV(aspect: Float(m.width / m.height))
        let screenHFOV = horizontalFOV(aspect: Float(s.width / s.height))
        var offset = WindowOffset()

        if s.minX >= m.maxX {
            let gap = Float((s.minX - m.maxX) / s.width) * screenHFOV
            offset.yaw = -(mainHFOV / 2 + screenHFOV / 2 + gap)
        } else if s.maxX <= m.minX {
            let gap = Float((m.minX - s.maxX) / s.width) * screenHFOV
            offset.yaw = mainHFOV / 2 + screenHFOV / 2 + gap
        }
        if s.minY >= m.maxY {
            offset.pitch = verticalFOV
        } else if s.maxY <= m.minY {
            offset.pitch = -verticalFOV
        }
        return offset
    }
}
