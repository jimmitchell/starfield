import AppKit
import Metal
import QuartzCore

/// A layer-backed view that renders the voyage with Metal, driven by the
/// display's own refresh (ProMotion-aware) rather than a fixed timer.
@MainActor
final class StarfieldMetalView: NSView {
    let renderer: StarfieldRenderer?
    var voyage: Voyage { Voyage.shared }
    /// Show captions (only on the forward-facing display).
    var showsCaptions = false
    private let captions = CaptionOverlay()
    private var shownCaption: (voyage: ObjectIdentifier, id: Int)?

    var style: StarfieldStyle {
        get { renderer?.style ?? .cinematic }
        set { renderer?.style = newValue }
    }

    var windowOffset: WindowOffset {
        get { renderer?.windowOffset ?? .forward }
        set { renderer?.windowOffset = newValue }
    }

    private var displayLink: CADisplayLink?
    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    var isAnimating: Bool { displayLink != nil }

    override init(frame: NSRect) {
        renderer = MetalContext.shared.map(StarfieldRenderer.init(context:))
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.addSublayer(captions.layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func makeBackingLayer() -> CALayer {
        guard let context = MetalContext.shared else {
            let fallback = CALayer()
            fallback.backgroundColor = NSColor.black.cgColor
            return fallback
        }
        let metal = CAMetalLayer()
        metal.device = context.device
        metal.pixelFormat = MetalContext.pixelFormat
        metal.framebufferOnly = true
        metal.isOpaque = true
        metal.backgroundColor = NSColor.black.cgColor
        return metal
    }

    override var isOpaque: Bool { true }

    // MARK: Sizing

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateDrawableSize()
    }

    private var pointScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = pointScale
        metalLayer.contentsScale = scale
        let size = CGSize(width: max(bounds.width * scale, 1), height: max(bounds.height * scale, 1))
        if metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
        }
        captions.layout(size: bounds.size, scale: scale)
    }

    // MARK: Animation

    func startAnimating() {
        guard displayLink == nil, renderer != nil else { return }
        Voyage.beginSessionIfIdle()
        let link = displayLink(target: self, selector: #selector(displayLinkFired(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stopAnimating() {
        displayLink?.invalidate()
        displayLink = nil
        voyage.saveJourney()
        captions.hide()
        shownCaption = nil
    }

    private func updateCaption() {
        let forward = windowOffset.yaw == 0 && windowOffset.pitch == 0
        guard showsCaptions, forward, let caption = voyage.caption else {
            if shownCaption != nil { captions.hide(); shownCaption = nil }
            return
        }
        let key = (ObjectIdentifier(voyage), caption.id)
        guard shownCaption.map({ $0.voyage != key.0 || $0.id != key.1 }) ?? true else { return }
        shownCaption = key
        captions.show(caption)
    }

    /// Set STARFIELD_FRAME_LOG to a file path to record each frame's timing
    /// and where the nearby stars appear (for diagnosing judder).
    private static let frameLog: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["STARFIELD_FRAME_LOG"] else { return nil }
        FileManager.default.createFile(atPath: path, contents: nil)
        return FileHandle(forWritingAtPath: path)
    }()

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        Voyage.markActive()
        voyage.advance(toHostTime: link.targetTimestamp)
        updateCaption()
        let shutter = max(link.targetTimestamp - link.timestamp, 1.0 / 120)
        let ship = voyage.frame(shutter: shutter)
        if let log = Self.frameLog {
            let q = ship.orientation.vector
            var line = String(format: "%.6f %.6f %.6f %.4f q %.9f %.9f %.9f %.9f",
                              CACurrentMediaTime(), link.timestamp, link.targetTimestamp, voyage.elapsed,
                              q.x, q.y, q.z, q.w)
            for star in ship.closeStars {
                let v = ship.orientation.inverse.act(star.relative)
                line += String(format: " #%d %.6e %.6e %.6e", star.catalogIndex, v.x, v.y, v.z)
            }
            log.write(Data((line + "\n").utf8))
        }
        render(ship: ship)
    }

    private func render(ship: ShipFrame) {
        guard let renderer, let metalLayer,
              metalLayer.drawableSize.width > 1,
              let drawable = metalLayer.nextDrawable(),
              let commandBuffer = renderer.context.queue.makeCommandBuffer() else { return }
        renderer.encode(ship: ship,
                        into: drawable.texture,
                        commandBuffer: commandBuffer,
                        pointScale: Float(metalLayer.contentsScale))
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
