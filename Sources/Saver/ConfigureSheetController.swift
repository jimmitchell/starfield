import AppKit

/// The Options sheet shown from System Settings › Screen Saver.
/// It has the style and captions for now; step 6 adds the rest.
@MainActor
final class ConfigureSheetController: NSObject {
    let window: NSWindow
    private let stylePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let captionsCheckbox = NSButton(checkboxWithTitle: "Name stars and sights as you pass them",
                                            target: nil, action: nil)
    private var settings: StarfieldSettings
    private let onSave: (StarfieldSettings) -> Void

    init(settings: StarfieldSettings, onSave: @escaping (StarfieldSettings) -> Void) {
        self.settings = settings
        self.onSave = onSave
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 150),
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

        let styleLabel = NSTextField(labelWithString: "Style:")
        styleLabel.alignment = .right
        let captionsLabel = NSTextField(labelWithString: "Captions:")
        captionsLabel.alignment = .right
        captionsCheckbox.state = settings.captions ? .on : .off
        let grid = NSGridView(views: [[styleLabel, stylePopUp], [captionsLabel, captionsCheckbox]])
        grid.rowSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.columnSpacing = 8

        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let done = NSButton(title: "OK", target: self, action: #selector(save(_:)))
        done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, done])
        buttons.spacing = 12

        let stack = NSStackView(views: [grid, buttons])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 20
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stylePopUp.widthAnchor.constraint(greaterThanOrEqualToConstant: 180),
        ])
        window.contentView = content
    }

    @objc private func save(_ sender: Any?) {
        settings.style = StarfieldStyle(rawValue: stylePopUp.selectedTag()) ?? .cinematic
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
