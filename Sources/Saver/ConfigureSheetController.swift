import AppKit

/// The Options sheet shown from System Settings › Screen Saver.
@MainActor
final class ConfigureSheetController: NSObject {
    let window: NSWindow
    private var settings: StarfieldSettings
    private let journey: Journey
    private let onSave: (StarfieldSettings) -> Void

    private let stylePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let sightsPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let deepSpacePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let captionsCheckbox = NSButton(checkboxWithTitle: "Name stars and sights as you pass them",
                                            target: nil, action: nil)
    private let journeySummary = NSTextField(wrappingLabelWithString: "")
    private let startOver = NSButton(title: "Start a New Journey…", target: nil, action: nil)

    init(settings: StarfieldSettings, journey: Journey, onSave: @escaping (StarfieldSettings) -> Void) {
        self.settings = settings
        self.journey = journey
        self.onSave = onSave
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        super.init()
        buildContent()
    }

    private func buildContent() {
        for style in StarfieldStyle.allCases {
            stylePopUp.addItem(withTitle: style.title)
            stylePopUp.lastItem?.tag = style.rawValue
        }
        stylePopUp.selectItem(withTag: settings.style.rawValue)
        fill(sightsPopUp, with: ["Fewer", "Normal", "More"], selected: settings.flight.sights)
        fill(deepSpacePopUp, with: ["Less", "Balanced", "More"], selected: settings.flight.deepSpace)
        sightsPopUp.toolTip = "How often nebulae, comets, asteroid fields, black holes and planets appear"
        deepSpacePopUp.toolTip = "How much time the ship spends in generated deep space rather than among real stars"
        captionsCheckbox.state = settings.captions ? .on : .off
        captionsCheckbox.toolTip = "Shows a line of text in the lower left of the main display"

        journeySummary.textColor = .secondaryLabelColor
        journeySummary.preferredMaxLayoutWidth = 300
        updateJourneySummary()
        startOver.target = self
        startOver.action = #selector(confirmStartOver(_:))
        startOver.isEnabled = !journey.isNew
        let journeyColumn = NSStackView(views: [journeySummary, startOver])
        journeyColumn.orientation = .vertical
        journeyColumn.alignment = .leading
        journeyColumn.spacing = 8

        let grid = NSGridView(views: [
            [label("Style:"), stylePopUp],
            [label("Sights:"), sightsPopUp],
            [label("Deep space:"), deepSpacePopUp],
            [label("Captions:"), captionsCheckbox],
            [label("Journey:"), journeyColumn],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.columnSpacing = 8
        grid.rowSpacing = 12
        grid.row(at: 4).topPadding = 8

        let version = Bundle(for: Self.self).infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let credit = NSTextField(labelWithString: "Starfield \(version) · Star data: HYG Database, CC BY-SA 4.0")
        credit.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        credit.textColor = .tertiaryLabelColor

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let done = NSButton(title: "OK", target: self, action: #selector(save(_:)))
        done.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [credit, spacer, cancel, done])
        footer.spacing = 12

        let stack = NSStackView(views: [grid, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 24
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            stylePopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            sightsPopUp.widthAnchor.constraint(equalTo: stylePopUp.widthAnchor),
            deepSpacePopUp.widthAnchor.constraint(equalTo: stylePopUp.widthAnchor),
        ])
        window.contentView = content
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.alignment = .right
        return field
    }

    private func fill(_ popUp: NSPopUpButton, with titles: [String], selected: Amount) {
        for (amount, title) in zip(Amount.allCases, titles) {
            popUp.addItem(withTitle: title)
            popUp.lastItem?.tag = amount.rawValue
        }
        popUp.selectItem(withTag: selected.rawValue)
    }

    private func updateJourneySummary() {
        let record = journey.record
        if record.lastStar == nil {
            journeySummary.stringValue = "Not begun yet. The first session starts at the Sun."
            return
        }
        let stars = record.starsVisited.count
        let sights = record.setPieces.values.reduce(0, +)
        var parts = [
            "\(record.nights) \(record.nights == 1 ? "night" : "nights")",
            "\(Describe.number(record.lightYears)) light-years",
            "\(stars) \(stars == 1 ? "star" : "stars") visited",
        ]
        if record.planets > 0 { parts.append("\(record.planets) \(record.planets == 1 ? "planet" : "planets")") }
        if sights > 0 { parts.append("\(sights) \(sights == 1 ? "sight" : "sights")") }
        journeySummary.stringValue = parts.joined(separator: " · ")
    }

    @objc private func confirmStartOver(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Start a new journey?"
        alert.informativeText = "The ship will set out from the Sun again, and the record of the distance traveled and the stars visited will be cleared."
        let startOver = alert.addButton(withTitle: "Start Over")
        startOver.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.journey.reset()
            self.updateJourneySummary()
            self.startOver.isEnabled = false
        }
    }

    @objc private func save(_ sender: Any?) {
        settings.style = StarfieldStyle(rawValue: stylePopUp.selectedTag()) ?? .cinematic
        settings.flight.sights = Amount(rawValue: sightsPopUp.selectedTag()) ?? .normal
        settings.flight.deepSpace = Amount(rawValue: deepSpacePopUp.selectedTag()) ?? .normal
        settings.captions = captionsCheckbox.state == .on
        onSave(settings)
        close()
    }

    @objc private func cancel(_ sender: Any?) {
        close()
    }

    private func close() {
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.close()
        }
    }
}
