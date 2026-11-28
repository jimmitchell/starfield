import AppKit
import ScreenSaver

/// The screen saver's principal class. It hosts a `StarfieldMetalView` and
/// works around known problems in macOS's `legacyScreenSaver` host:
///
/// - `stopAnimation()` is often not called when the screen saver is dismissed,
///   so we also listen for the system's "will stop" notification.
/// - Old view instances are never torn down; each new session creates more.
///   When a new instance starts on a display, older ones on that display stop.
@objc(StarfieldSaverView)
final class StarfieldSaverView: ScreenSaverView {
    private let metalView: StarfieldMetalView
    private let defaults: UserDefaults
    private var configureController: ConfigureSheetController?

    private static var liveViews: [WeakSaverView] = []

    override init?(frame: NSRect, isPreview: Bool) {
        let moduleName = Bundle(for: StarfieldSaverView.self).bundleIdentifier ?? "org.jimmitchell.Starfield"
        defaults = ScreenSaverDefaults(forModuleWithName: moduleName) ?? .standard
        // The journey lives in the saver's own defaults. The small preview in
        // System Settings doesn't record one.
        if !isPreview, Journey.defaults == nil { Journey.defaults = defaults }
        metalView = StarfieldMetalView(frame: NSRect(origin: .zero, size: frame.size))
        super.init(frame: frame, isPreview: isPreview)

        animationTimeInterval = 1.0 / 30 // unused: the Metal view has its own display link
        metalView.autoresizingMask = [.width, .height]
        addSubview(metalView)
        applySettings()

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(systemScreenSaverWillStop(_:)),
            name: NSNotification.Name("com.apple.screensaver.willstop"),
            object: nil
        )
        Self.liveViews.removeAll { $0.view == nil }
        Self.liveViews.append(WeakSaverView(self))
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    // MARK: Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateWindowOffset()
    }

    override func startAnimation() {
        super.startAnimation()
        applySettings()
        updateWindowOffset()
        retireOlderInstances()
        metalView.startAnimating()
    }

    override func stopAnimation() {
        super.stopAnimation()
        metalView.stopAnimating()
    }

    override func animateOneFrame() {
        // Rendering is driven by the Metal view's display link.
    }

    override func draw(_ rect: NSRect) {
        NSColor.black.setFill()
        rect.fill()
    }

    @objc private func systemScreenSaverWillStop(_ notification: Notification) {
        guard !isPreview else { return }
        metalView.stopAnimating()
        Voyage.shared.saveJourney()
    }

    private func retireOlderInstances() {
        guard !isPreview else { return }
        let screen = window?.screen
        for box in Self.liveViews {
            guard let other = box.view, other !== self, !other.isPreview else { continue }
            if other.window == nil || other.window?.screen == screen {
                other.metalView.stopAnimating()
            }
        }
    }

    private func updateWindowOffset() {
        metalView.windowOffset = isPreview ? .forward : WindowOffset.forScreen(window?.screen)
    }

    private func applySettings() {
        let settings = StarfieldSettings(defaults: defaults)
        metalView.style = settings.style
        metalView.showsCaptions = settings.captions
        Voyage.tuning = settings.flight
    }

    // MARK: Options

    override var hasConfigureSheet: Bool { true }

    override var configureSheet: NSWindow? {
        let controller = ConfigureSheetController(settings: StarfieldSettings(defaults: defaults),
                                                  journey: Journey(defaults: defaults)) { [weak self] settings in
            guard let self else { return }
            settings.save(to: self.defaults)
            self.applySettings()
        }
        configureController = controller
        return controller.window
    }
}

private struct WeakSaverView {
    weak var view: StarfieldSaverView?
    init(_ view: StarfieldSaverView) { self.view = view }
}
