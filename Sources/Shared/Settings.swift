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
    /// Name the stars, planets and sights as the ship passes them.
    var captions = false

    private enum Key {
        static let style = "style"
        static let captions = "captions"
    }

    init() {}

    init(defaults: UserDefaults) {
        if let raw = defaults.object(forKey: Key.style) as? Int,
           let style = StarfieldStyle(rawValue: raw) {
            self.style = style
        }
        captions = defaults.bool(forKey: Key.captions)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(style.rawValue, forKey: Key.style)
        defaults.set(captions, forKey: Key.captions)
        defaults.synchronize()
    }
}
