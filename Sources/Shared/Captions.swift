import AppKit
import QuartzCore
import simd

/// A line of text naming what the ship is passing.
struct Caption: Equatable, Sendable {
    /// Changes whenever a new caption is posted.
    var id: Int
    var title: String
    var detail: String
    /// Seconds on screen, not counting the fades.
    var hold: Double = 6
}

/// Words for the things the ship passes.
enum Describe {
    static func star(_ named: NamedStar, catalog: StarCatalog) -> Caption {
        let star = catalog.star(named)
        let lightYears = simd_length(star.position) / StarCatalog.unitsPerLightYear
        var parts: [String] = []
        if let constellation = constellations[named.constellation] { parts.append("in \(constellation)") }
        parts.append(lightYears < 0.01 ? "" : "\(number(lightYears)) light-years from the Sun")
        parts.append(kind(spectrum: named.spectrum))
        return Caption(id: 0, title: named.name, detail: parts.filter { !$0.isEmpty }.joined(separator: " · "))
    }

    static func sun() -> Caption {
        Caption(id: 0, title: "The Sun", detail: "Our own star · a yellow dwarf")
    }

    static func planet(_ planet: Planet, star: String) -> Caption {
        Caption(id: 0, title: planet.name,
                detail: planet.ringOpacity > 0 ? "A ringed giant planet of \(star)" : "A giant planet of \(star)")
    }

    static func region(_ region: Region) -> Caption {
        Caption(id: 0, title: region.name, detail: "Deep space", hold: 5)
    }

    static func setPiece(_ kind: EncounterKind) -> Caption {
        switch kind {
        case .nebula: Caption(id: 0, title: "A nebula", detail: "Glowing clouds of gas and dust")
        case .comet: Caption(id: 0, title: "A comet", detail: "Its tails stream away from a distant sun")
        case .asteroids: Caption(id: 0, title: "An asteroid field", detail: "Tumbling rocks lit by a distant sun")
        case .blackHole: Caption(id: 0, title: "A black hole", detail: "Its gravity bends the light of the stars behind it")
        }
    }

    static func journey(_ record: Journey.Record) -> Caption {
        let stars = record.starsVisited.count
        let detail = "\(number(record.lightYears)) light-years traveled · \(stars) \(stars == 1 ? "star" : "stars") visited"
        return Caption(id: 0, title: "Night \(record.nights) of the journey", detail: detail, hold: 5)
    }

    /// "A7V" → "A white dwarf star", "K1.5III" → "An orange giant".
    static func kind(spectrum: String) -> String {
        guard let letter = spectrum.uppercased().first(where: { "OBAFGKM".contains($0) }) else { return "" }
        let color: String
        switch letter {
        case "O", "B": color = "blue-white"
        case "A": color = "white"
        case "F": color = "yellow-white"
        case "G": color = "yellow"
        case "K": color = "orange"
        default: color = "red"
        }
        let roman = spectrum.drop { !"IV".contains($0) }.prefix { "IVab".contains($0) }
        let size: String
        switch roman {
        case let r where r.hasPrefix("IV"): size = "subgiant"
        // "White dwarf" means a dead star, so hotter main-sequence stars aren't called dwarfs.
        case let r where r.hasPrefix("V"): size = "KM".contains(letter) || letter == "G" ? "dwarf" : "main-sequence star"
        case let r where r.hasPrefix("III"): size = "giant"
        case let r where r.hasPrefix("II"): size = "bright giant"
        case let r where r.hasPrefix("I"): size = "supergiant"
        default: size = "star"
        }
        let article = color.first.map { "aeiou".contains($0) } == true ? "An" : "A"
        return "\(article) \(color) \(size)"
    }

    static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = value < 10 ? 1 : 0
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.0f", value)
    }

    static let constellations: [String: String] = [
        "And": "Andromeda", "Ant": "Antlia", "Aps": "Apus", "Aql": "Aquila", "Aqr": "Aquarius",
        "Ara": "Ara", "Ari": "Aries", "Aur": "Auriga", "Boo": "Boötes", "CMa": "Canis Major",
        "CMi": "Canis Minor", "CVn": "Canes Venatici", "Cae": "Caelum", "Cam": "Camelopardalis",
        "Cap": "Capricornus", "Car": "Carina", "Cas": "Cassiopeia", "Cen": "Centaurus", "Cep": "Cepheus",
        "Cet": "Cetus", "Cha": "Chamaeleon", "Cir": "Circinus", "Cnc": "Cancer", "Col": "Columba",
        "Com": "Coma Berenices", "CrA": "Corona Australis", "CrB": "Corona Borealis", "Crt": "Crater",
        "Cru": "Crux", "Crv": "Corvus", "Cyg": "Cygnus", "Del": "Delphinus", "Dor": "Dorado",
        "Dra": "Draco", "Equ": "Equuleus", "Eri": "Eridanus", "For": "Fornax", "Gem": "Gemini",
        "Gru": "Grus", "Her": "Hercules", "Hor": "Horologium", "Hya": "Hydra", "Hyi": "Hydrus",
        "Ind": "Indus", "LMi": "Leo Minor", "Lac": "Lacerta", "Leo": "Leo", "Lep": "Lepus",
        "Lib": "Libra", "Lup": "Lupus", "Lyn": "Lynx", "Lyr": "Lyra", "Men": "Mensa",
        "Mic": "Microscopium", "Mon": "Monoceros", "Mus": "Musca", "Nor": "Norma", "Oct": "Octans",
        "Oph": "Ophiuchus", "Ori": "Orion", "Pav": "Pavo", "Peg": "Pegasus", "Per": "Perseus",
        "Phe": "Phoenix", "Pic": "Pictor", "PsA": "Piscis Austrinus", "Psc": "Pisces", "Pup": "Puppis",
        "Pyx": "Pyxis", "Ret": "Reticulum", "Scl": "Sculptor", "Sco": "Scorpius", "Sct": "Scutum",
        "Ser": "Serpens", "Sex": "Sextans", "Sge": "Sagitta", "Sgr": "Sagittarius", "Tau": "Taurus",
        "Tel": "Telescopium", "TrA": "Triangulum Australe", "Tri": "Triangulum", "Tuc": "Tucana",
        "UMa": "Ursa Major", "UMi": "Ursa Minor", "Vel": "Vela", "Vir": "Virgo", "Vol": "Volans",
        "Vul": "Vulpecula",
    ]
}

/// Draws the caption in the lower left of a view: a title and a line of
/// detail that fade in, stay a few seconds, and fade out.
@MainActor
final class CaptionOverlay {
    let layer = CALayer()
    private let title = CATextLayer()
    private let detail = CATextLayer()
    private var size = CGSize.zero
    private var scale: CGFloat = 2

    static let fadeIn = 1.2
    static let fadeOut = 1.8

    init() {
        layer.opacity = 0
        for text in [title, detail] {
            text.isWrapped = false
            text.truncationMode = .end
            text.alignmentMode = .left
            text.shadowColor = NSColor.black.cgColor
            text.shadowOpacity = 0.6
            text.shadowRadius = 3
            text.shadowOffset = .zero
            layer.addSublayer(text)
        }
    }

    /// Fit to a view of `size` points at `scale` pixels per point.
    func layout(size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = scale
        layer.frame = CGRect(origin: .zero, size: size)
        title.contentsScale = scale
        detail.contentsScale = scale
    }

    /// Fade `caption` in and out (or show it fully, for still frames).
    func show(_ caption: Caption, animated: Bool = true) {
        let height = max(size.height, 1)
        let titleSize = max(height * 0.034, 11)
        let detailSize = max(height * 0.018, 8)
        let margin = max(size.width, size.height) * 0.035

        title.string = NSAttributedString(string: caption.title, attributes: [
            .font: NSFont.systemFont(ofSize: titleSize, weight: .light),
            .foregroundColor: NSColor(white: 1, alpha: 0.88),
            .kern: titleSize * 0.04,
        ])
        detail.string = NSAttributedString(string: caption.detail.uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: detailSize, weight: .regular),
            .foregroundColor: NSColor(white: 1, alpha: 0.55),
            .kern: detailSize * 0.12,
        ])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = size.width - 2 * margin
        detail.frame = CGRect(x: margin, y: margin, width: width, height: detailSize * 1.4)
        title.frame = CGRect(x: margin, y: margin + detailSize * 1.6, width: width, height: titleSize * 1.3)
        layer.removeAllAnimations()
        layer.opacity = animated ? 0 : 1
        CATransaction.commit()

        guard animated else { return }
        let total = Self.fadeIn + caption.hold + Self.fadeOut
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, NSNumber(value: Self.fadeIn / total),
                         NSNumber(value: (Self.fadeIn + caption.hold) / total), 1]
        fade.duration = total
        layer.add(fade, forKey: "caption")
    }

    func hide() {
        layer.removeAllAnimations()
        layer.opacity = 0
    }
}
