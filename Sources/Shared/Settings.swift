import Foundation

/// How the star field is drawn.
enum StarfieldStyle: Int, CaseIterable, Sendable {
    /// Colored stars with glow, twinkle, and motion streaks.
    case cinematic = 0
    /// White dots on black that grow as they approach, like the classic Mac screen savers.
    case classic = 1

    var title: String {
        switch self {
        case .cinematic: "Cinematic"
        case .classic: "Classic"
        }
    }
}

/// User-facing settings, stored in whatever `UserDefaults` the host provides
/// (`ScreenSaverDefaults` in the saver, standard defaults in the preview app).
struct StarfieldSettings: Equatable, Sendable {
    var style: StarfieldStyle = .cinematic

    private enum Key {
        static let style = "style"
    }

    init() {}

    init(defaults: UserDefaults) {
        if let raw = defaults.object(forKey: Key.style) as? Int,
           let style = StarfieldStyle(rawValue: raw) {
            self.style = style
        }
    }

    func save(to defaults: UserDefaults) {
        defaults.set(style.rawValue, forKey: Key.style)
        defaults.synchronize()
    }
}
