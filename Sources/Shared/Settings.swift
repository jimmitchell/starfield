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

/// A three-step setting: fewer, normal, more.
enum Amount: Int, CaseIterable, Sendable {
    case less = 0, normal = 1, more = 2

    /// Pick one of three values.
    func pick<T>(_ less: T, _ normal: T, _ more: T) -> T {
        switch self {
        case .less: less
        case .normal: normal
        case .more: more
        }
    }
}

/// The settings that shape the flight itself.
struct FlightTuning: Equatable, Sendable {
    /// How often nebulae, comets, asteroid fields, black holes and planets appear.
    var sights: Amount = .normal
    /// How much of the time is spent in generated deep space rather than the real sky.
    var deepSpace: Amount = .normal
}

/// User-facing settings, stored in whatever `UserDefaults` the host provides
/// (`ScreenSaverDefaults` in the saver, standard defaults in the preview app).
struct StarfieldSettings: Equatable, Sendable {
    var style: StarfieldStyle = .cinematic
    /// Name the stars, planets and sights as the ship passes them.
    var captions = false
    var flight = FlightTuning()

    private enum Key {
        static let style = "style"
        static let captions = "captions"
        static let sights = "sights"
        static let deepSpace = "deepSpace"
    }

    init() {}

    init(defaults: UserDefaults) {
        if let raw = defaults.object(forKey: Key.style) as? Int,
           let style = StarfieldStyle(rawValue: raw) {
            self.style = style
        }
        captions = defaults.bool(forKey: Key.captions)
        if let raw = defaults.object(forKey: Key.sights) as? Int, let amount = Amount(rawValue: raw) {
            flight.sights = amount
        }
        if let raw = defaults.object(forKey: Key.deepSpace) as? Int, let amount = Amount(rawValue: raw) {
            flight.deepSpace = amount
        }
    }

    func save(to defaults: UserDefaults) {
        defaults.set(style.rawValue, forKey: Key.style)
        defaults.set(captions, forKey: Key.captions)
        defaults.set(flight.sights.rawValue, forKey: Key.sights)
        defaults.set(flight.deepSpace.rawValue, forKey: Key.deepSpace)
        defaults.synchronize()
    }
}
