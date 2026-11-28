import AppKit

/// Starfield Preview: runs the screen saver's renderer in an ordinary window.
///
/// Window mode keys: ⌘1 Cinematic, ⌘2 Classic, ⌘[ / ⌘] look left / right,
/// ⌘0 look forward, ⌘J warp now, ⌘N next maneuver, ⌘E show a set piece,
/// ⌘P planet at every star, ⌘R new session, ⌘T captions, ⌃⌘F full screen.
///
/// Snapshot mode (no window), for checking frames from the command line:
///
///     "Starfield Preview" --snapshot out.png [--time 8] [--style classic]
///                         [--size 1920x1080] [--scale 2] [--look left|forward|right]
///                         [--warp seconds-into-jump]
///                         [--encounter nebula|comet [--after seconds]]
///     "Starfield Preview" --schedule
@main
@MainActor
enum PreviewMain {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--snapshot") || arguments.contains("--schedule") || arguments.contains("--trace") {
            exit(Snapshot.run(arguments: arguments))
        }
        let app = NSApplication.shared
        let delegate = PreviewAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class PreviewAppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var window: NSWindow!
    private var starView: StarfieldMetalView!
    private var settings = StarfieldSettings(defaults: .standard)

    func applicationDidFinishLaunching(_ notification: Notification) {
        Journey.defaults = .standard
        buildMenu()
        starView = StarfieldMetalView(frame: NSRect(x: 0, y: 0, width: 1280, height: 720))
        starView.style = settings.style
        starView.showsCaptions = settings.captions
        Voyage.tuning = settings.flight
        window = NSWindow(
            contentRect: starView.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Starfield Preview"
        window.contentView = starView
        window.collectionBehavior = [.fullScreenPrimary]
        window.center()
        window.makeKeyAndOrderFront(nil)
        starView.startAnimating()
        NSApp.activate()

        titleTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTitle() }
        }
    }

    private var titleTimer: Timer?

    /// Show what the ship is doing, which helps when tuning the flight.
    private func updateTitle() {
        let voyage = Voyage.shared
        window.title = "Starfield Preview — \(voyage.status)"
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: Menu

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Starfield Preview", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        for style in StarfieldStyle.allCases {
            let item = viewMenu.addItem(withTitle: style.title, action: #selector(chooseStyle(_:)), keyEquivalent: "\(style.rawValue + 1)")
            item.tag = style.rawValue
            item.target = self
        }
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Captions", action: #selector(toggleCaptions(_:)), keyEquivalent: "t").target = self
        viewMenu.addItem(.separator())
        let looks: [(String, String, Int)] = [("Look Left", "[", -1), ("Look Forward", "0", 0), ("Look Right", "]", 1)]
        for (title, key, tag) in looks {
            let item = viewMenu.addItem(withTitle: title, action: #selector(chooseLook(_:)), keyEquivalent: key)
            item.tag = tag
            item.target = self
        }
        viewMenu.addItem(.separator())
        let fullScreen = viewMenu.addItem(withTitle: "Toggle Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        let flightItem = NSMenuItem()
        let flightMenu = NSMenu(title: "Flight")
        flightMenu.addItem(withTitle: "Warp Now", action: #selector(warpNow(_:)), keyEquivalent: "j").target = self
        flightMenu.addItem(withTitle: "Next Maneuver", action: #selector(nextManeuver(_:)), keyEquivalent: "n").target = self
        flightMenu.addItem(withTitle: "Show a Set Piece", action: #selector(showSetPiece(_:)), keyEquivalent: "e").target = self
        flightMenu.addItem(withTitle: "Planet at Every Star", action: #selector(togglePlanets(_:)), keyEquivalent: "p").target = self
        flightMenu.addItem(.separator())
        for (title, key, titles) in [("Sights", 0, ["Fewer Sights", "Normal Sights", "More Sights"]),
                                     ("Deep Space", 1, ["Less Deep Space", "Balanced", "More Deep Space"])] {
            let submenu = NSMenu(title: title)
            for amount in Amount.allCases {
                let item = submenu.addItem(withTitle: titles[amount.rawValue], action: #selector(chooseAmount(_:)), keyEquivalent: "")
                item.tag = key * 10 + amount.rawValue
                item.target = self
            }
            flightMenu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = submenu
        }
        flightMenu.addItem(.separator())
        flightMenu.addItem(withTitle: "New Session", action: #selector(newSession(_:)), keyEquivalent: "r").target = self
        flightItem.submenu = flightMenu
        main.addItem(flightItem)

        NSApp.mainMenu = main
    }

    @objc private func chooseStyle(_ sender: NSMenuItem) {
        settings.style = StarfieldStyle(rawValue: sender.tag) ?? .cinematic
        settings.save(to: .standard)
        starView.style = settings.style
    }

    @objc private func warpNow(_ sender: Any?) {
        Voyage.shared.beginWarp()
    }

    @objc private func nextManeuver(_ sender: Any?) {
        Voyage.shared.skipManeuver()
    }

    @objc private func showSetPiece(_ sender: Any?) {
        Voyage.shared.startEncounter()
    }

    @objc private func togglePlanets(_ sender: Any?) {
        Voyage.shared.alwaysPlanets.toggle()
    }

    @objc private func chooseAmount(_ sender: NSMenuItem) {
        let amount = Amount(rawValue: sender.tag % 10) ?? .normal
        if sender.tag / 10 == 0 { settings.flight.sights = amount } else { settings.flight.deepSpace = amount }
        settings.save(to: .standard)
        Voyage.tuning = settings.flight
    }

    @objc private func toggleCaptions(_ sender: Any?) {
        settings.captions.toggle()
        settings.save(to: .standard)
        starView.showsCaptions = settings.captions
    }

    /// Start the next session now, as if the screen saver had stopped and started.
    @objc private func newSession(_ sender: Any?) {
        let planets = Voyage.shared.alwaysPlanets
        Voyage.startNewSession()
        Voyage.shared.alwaysPlanets = planets
    }

    func applicationWillTerminate(_ notification: Notification) {
        Voyage.shared.saveJourney()
    }

    @objc private func chooseLook(_ sender: NSMenuItem) {
        let aspect = Float(starView.bounds.width / max(starView.bounds.height, 1))
        let hfov = WindowOffset.horizontalFOV(aspect: aspect)
        starView.windowOffset = WindowOffset(yaw: -Float(sender.tag) * hfov, pitch: 0)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(chooseStyle(_:)) {
            item.state = item.tag == settings.style.rawValue ? .on : .off
        }
        if item.action == #selector(chooseAmount(_:)) {
            let current = item.tag / 10 == 0 ? settings.flight.sights : settings.flight.deepSpace
            item.state = current.rawValue == item.tag % 10 ? .on : .off
        }
        if item.action == #selector(toggleCaptions(_:)) {
            item.state = settings.captions ? .on : .off
        }
        if item.action == #selector(togglePlanets(_:)) {
            item.state = Voyage.shared.alwaysPlanets ? .on : .off
        }
        return true
    }
}
