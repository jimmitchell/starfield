import Foundation

/// The long-running journey: how far the ship has come and what it has seen,
/// saved between sessions, plus the seed for each session's route.
///
/// The screen saver keeps its journey in its own `ScreenSaverDefaults`; the
/// preview app keeps a separate one in its standard defaults.
@MainActor
final class Journey {
    /// Where the journey is stored. The host sets this before the first
    /// session starts; without it the voyage isn't recorded.
    static var defaults: UserDefaults?
    static var shared: Journey? {
        if cached == nil, let defaults { cached = Journey(defaults: defaults) }
        return cached
    }
    private static var cached: Journey?

    struct Record: Codable, Equatable {
        var lightYears: Double = 0
        /// Catalog indices of named stars flown past, in order, each once.
        var starsVisited: [Int] = []
        var planets = 0
        /// Set pieces seen, by `EncounterKind` raw value.
        var setPieces: [String: Int] = [:]
        var nights = 0
        var sessions = 0
        /// The night of the last session (see `nightKey`), and sessions so far that night.
        var lastNight: String?
        var sessionsTonight = 0
        /// The last star flown past, where the next session picks up.
        var lastStar: Int?
        var started: Date?
    }

    private let defaults: UserDefaults
    private(set) var record: Record
    private static let key = "journey"

    init(defaults: UserDefaults) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Record.self, from: data) {
            record = saved
        } else {
            record = Record()
        }
    }

    /// True until the first star has been flown past.
    var isNew: Bool { record.lastStar == nil }

    /// Count a new session and return the seed for its route: a new route
    /// each night, and a different one for each session within the night.
    func beginSession(now: Date = Date()) -> UInt64 {
        // Pick up any change made elsewhere (starting over from the Options).
        reload()
        let night = Self.nightKey(for: now)
        if record.lastNight != night {
            record.nights += 1
            record.lastNight = night
            record.sessionsTonight = 0
        }
        record.sessions += 1
        record.sessionsTonight += 1
        if record.started == nil { record.started = now }
        save()
        return Self.seed(night: night, session: record.sessionsTonight)
    }

    func traveled(units: Double) {
        record.lightYears += units / StarCatalog.unitsPerLightYear
    }

    func visited(star index: Int) {
        if !record.starsVisited.contains(index) { record.starsVisited.append(index) }
        record.lastStar = index
    }

    func passedPlanet() {
        record.planets += 1
    }

    func saw(_ kind: EncounterKind) {
        record.setPieces[kind.rawValue, default: 0] += 1
    }

    func reload() {
        defaults.synchronize()
        if let data = defaults.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode(Record.self, from: data) {
            record = saved
        } else {
            record = Record()
        }
    }

    func save() {
        guard let data = try? JSONEncoder().encode(record) else { return }
        defaults.set(data, forKey: Self.key)
        defaults.synchronize()
    }

    /// Start over from the Sun.
    func reset() {
        record = Record()
        save()
    }

    /// A night runs from noon to noon, so a session after midnight belongs to
    /// the evening before.
    static func nightKey(for date: Date) -> String {
        let shifted = date.addingTimeInterval(-12 * 3600)
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: shifted)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// FNV-1a over the night and session number.
    static func seed(night: String, session: Int) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in "\(night)#\(session)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return hash
    }
}
