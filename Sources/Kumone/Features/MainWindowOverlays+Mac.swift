#if os(macOS)
import AppKit
import Combine

// MARK: - Now Playing

/// Presents the immersive `NowPlayingViewController` over the whole window —
/// the toolbar's band included, so it rises with nothing of the page showing
/// above it — sliding up from the bottom while fading in (0.35s ease in/out)
/// and back down to close. A closed page is kept (detached) for the next
/// opening, so reopening costs no measuring or drawing; it is let go while
/// the window is off screen (miniaturised or ordered out): its vinyl, lyrics
/// and cover add up to megabytes, and rebuilding it when the window comes
/// back is a single frame. The player state is untouched.
@MainActor
final class NowPlayingOverlay {
    var onOpenDestination: ((Destination) -> Void)?
    var chromeWindow: (() -> NSWindow?)?

    private let container = NowPlayingContainerView()
    weak var source: NSView?
    var thumbnail: (() -> NSImage?)?
    // AppKit can reorder a layer-backed view's unmanaged sublayers underneath
    // its child views. Keep the travelling cover above the entire fading page.
    private let coverPlane = PassthroughView()
    private var flight: CALayer?
    private var host: NowPlayingViewController?
    var isShowingLyrics: Bool { host?.isShowingLyrics == true }
    /// The last page, detached while closed, for the next opening.
    private var parked: NowPlayingViewController?
    private var isDismissing = false
    private var wantsPresented = false
    private var dismissalHandlers: [() -> Void] = []
    private var bag = CancellableBag()

    init() {
        MainWindowVisibility.shared.$isOnScreen
            .sinkDistinctOnMain { [weak self] onScreen in self?.windowOnScreenChanged(onScreen) }
            .store(in: &bag)
        PlayerService.shared.$currentTrack
            .map { $0 != nil }
            .sinkDistinctOnMain { [weak self] hasTrack in if hasTrack { self?.schedulePrebuild() } }
            .store(in: &bag)
    }

    /// Builds the page ahead of its first opening, once the app has settled:
    /// loading and laying it out takes a few dozen milliseconds the opening
    /// slide would otherwise wait on.
    private func schedulePrebuild() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.host == nil, self.parked == nil, PlayerService.shared.hasCurrentTrack,
                  MainWindowVisibility.shared.isOnScreen, self.container.bounds.width > 0 else { return }
            let controller = NowPlayingViewController()
            controller.view.frame = self.container.bounds
            controller.view.wantsLayer = true
            // Attach it and let it render for real, at an opacity no one can
            // see: a hidden (or fully transparent) page is never drawn, so
            // its first visible frame would still pay for the backdrop blur
            // and the lyric layers' first render — two dropped frames at the
            // start of the first opening slide.
            controller.view.alphaValue = 0.01
            self.container.addSubview(controller.view)
            controller.view.layoutSubtreeIfNeeded()
            controller.view.displayIfNeeded()
            self.parked = controller
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak controller] in
                guard let self, let controller, self.parked === controller else { return }
                controller.view.removeFromSuperview()
                controller.view.alphaValue = 1
            }
        }
    }

    func install(in view: NSView) {
        view.addSubview(container)
        coverPlane.wantsLayer = true
        coverPlane.layer?.zPosition = 1
        coverPlane.isHidden = true
        view.addSubview(coverPlane, positioned: .above, relativeTo: container)
        wantsPresented = PlayerService.shared.showNowPlaying
        if wantsPresented, MainWindowVisibility.shared.isOnScreen { present(animated: false) }
    }

    func layout(in bounds: NSRect) {
        let firstLayout = container.bounds.width == 0 && bounds.width > 0
        container.frame = bounds
        coverPlane.frame = bounds
        if firstLayout { schedulePrebuild() }
        host?.view.frame = container.bounds
    }

    func setPresented(_ presented: Bool, animated: Bool) {
        wantsPresented = presented
        if presented {
            guard MainWindowVisibility.shared.isOnScreen else { return }
            present(animated: animated)
        } else {
            dismiss(animated: animated)
        }
    }

    /// Runs `handler` once the page has left (right away if it is not up).
    func whenDismissed(_ handler: @escaping () -> Void) {
        if host == nil {
            handler()
        } else {
            dismissalHandlers.append(handler)
        }
    }

    private func windowOnScreenChanged(_ onScreen: Bool) {
        if onScreen {
            if wantsPresented { present(animated: false) } else { schedulePrebuild() }
        } else {
            if host != nil { dismiss(animated: false) }
            parked = nil
        }
    }

    private func present(animated: Bool) {
        if let host, isDismissing {
            // Reversed mid-way: bring it back up.
            isDismissing = false
            container.controller = host
            animate(host.view, up: true, animated: animated)
            return
        }
        guard host == nil else { return }
        let buildStart = CACurrentMediaTime()
        let reused = parked != nil
        let controller = parked ?? NowPlayingViewController()
        parked = nil
        controller.onOpenDestination = { [weak self] in self?.onOpenDestination?($0) }
        controller.view.frame = container.bounds
        controller.view.autoresizingMask = [.width, .height]
        controller.view.wantsLayer = true
        controller.view.alphaValue = 1
        if controller.view.superview !== container { container.addSubview(controller.view) }
        // Lay the page out now, before the slide starts: the animation then
        // begins from a finished first frame instead of waiting on it.
        controller.view.layoutSubtreeIfNeeded()
        host = controller
        container.isActive = true
        container.window?.acceptsMouseMovedEvents = true
        container.controller = controller
        container.window?.invalidateCursorRects(for: container)
        animate(controller.view, up: true, animated: animated)
        controller.view.window?.makeFirstResponder(controller.view)
        #if DEBUG
        FramePacingProbe.shared.report(build: CACurrentMediaTime() - buildStart, reused: reused)
        FramePacingProbe.shared.measure("present", in: container)
        #endif
    }

    private func dismiss(animated: Bool) {
        guard let host, !isDismissing else { return }
        isDismissing = true
        container.controller = nil
        #if DEBUG
        if animated { FramePacingProbe.shared.measure("dismiss", in: container) }
        #endif
        animate(host.view, up: false, animated: animated) { [weak self] in
            guard let self, self.isDismissing, self.host === host else { return }
            host.view.removeFromSuperview()
            host.view.layer?.removeAnimation(forKey: "nowPlaying")
            host.view.layer?.opacity = 1
            host.view.layer?.transform = CATransform3DIdentity
            self.host = nil
            if MainWindowVisibility.shared.isOnScreen { self.parked = host }
            self.isDismissing = false
            self.container.isActive = false
            self.container.window?.invalidateCursorRects(for: self.container)
            let handlers = self.dismissalHandlers
            self.dismissalHandlers.removeAll()
            handlers.forEach { $0() }
        }
    }

    private func animate(_ view: NSView, up: Bool, animated: Bool, completion: (() -> Void)? = nil) {
        let interrupted = flight?.presentation()?.frame
        let radius = flight?.presentation()?.cornerRadius
        let oldFlight = flight
        flight = nil
        oldFlight?.removeFromSuperlayer()
        func restoreEndpoints() {
            coverPlane.isHidden = true
            source?.alphaValue = 1
            host?.coverView?.alphaValue = 1
        }
        guard let layer = view.layer, animated, !MacMotion.reduceMotion else {
            restoreEndpoints()
            view.layer?.removeAnimation(forKey: "nowPlaying")
            view.layer?.transform = CATransform3DIdentity
            view.layer?.opacity = 1
            completion?()
            return
        }
        if let host, let cover = host.coverView, let source,
           let image = NowPlayingArtworkStore.shared.artwork ?? thumbnail?(),
           let bitmap = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let surface = coverPlane.layer, !cover.bounds.isEmpty, !source.bounds.isEmpty {
            let small = source.convert(source.bounds, to: coverPlane)
            host.prepareCover(image)
            let large = host.coverFrame(in: coverPlane)
            let start = interrupted ?? (up ? small : large)
            let end = up ? large : small
            let floating = CALayer()
            floating.name = "KumoneCoverTransition"
            floating.contents = bitmap
            floating.opacity = 1
            floating.contentsGravity = .resizeAspectFill
            floating.cornerCurve = .continuous
            floating.masksToBounds = true
            floating.frame = end
            floating.cornerRadius = up ? 10 : 6
            let opacity = layer.presentation()?.opacity
            let wasMoving = layer.animation(forKey: "nowPlaying") != nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            surface.addSublayer(floating)
            coverPlane.isHidden = false
            source.alphaValue = 0
            cover.alphaValue = 0
            flight = floating
            let duration = 0.44
            let ease = CAMediaTimingFunction(controlPoints: 0.22, 0.78, 0.18, 1)
            CATransaction.setCompletionBlock { [weak self, weak floating] in
                guard let self, let floating, self.flight === floating else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                source.alphaValue = 1
                cover.alphaValue = 1
                floating.removeFromSuperlayer()
                self.flight = nil
                self.coverPlane.isHidden = true
                CATransaction.commit()
                completion?()
            }
            func animate(_ key: String, _ from: Any, _ to: Any, on target: CALayer) {
                let anim = CABasicAnimation(keyPath: key)
                anim.fromValue = from
                anim.toValue = to
                anim.duration = duration
                anim.timingFunction = ease
                target.add(anim, forKey: key == "opacity" ? "nowPlaying" : key)
            }
            layer.transform = CATransform3DIdentity
            layer.opacity = up ? 1 : 0
            animate("opacity", wasMoving ? (opacity ?? 1) : (up ? Float(0) : 1), layer.opacity, on: layer)
            animate("position", CGPoint(x: start.midX, y: start.midY), floating.position, on: floating)
            if let bleed = host.coverBleed {
                // Keep both gradient masks in photo coordinates while the
                // entire photo scales between the thumbnail and the page.
                let mask = bleed.mask(flipped: coverPlane.isFlipped)
                floating.mask = mask
                for gradient in [mask, mask.mask as? CAGradientLayer].compactMap({ $0 }) {
                    guard let colors = gradient.colors else { continue }
                    let solid: [Any] = Array(repeating: NSColor.black.cgColor, count: colors.count)
                    let target = up ? colors : solid
                    gradient.colors = target
                    animate("colors", up ? solid : colors, target, on: gradient)
                }
                let from = start.width / large.width
                let to = end.width / large.width
                floating.bounds = CGRect(origin: .zero, size: large.size)
                floating.transform = CATransform3DMakeScale(to, to, 1)
                floating.cornerRadius = up ? 0 : 6 / to
                animate("transform.scale", from, to, on: floating)
                animate("cornerRadius", radius ?? (up ? 6 / from : 0), floating.cornerRadius, on: floating)
            } else {
                animate("bounds", CGRect(origin: .zero, size: start.size), floating.bounds, on: floating)
                animate("cornerRadius", radius ?? (up ? 6 : 10), floating.cornerRadius, on: floating)
            }
            let reveal = CABasicAnimation(keyPath: "transform.scale")
            reveal.fromValue = up ? 1.09 : 1
            reveal.toValue = up ? 1 : 1.09
            reveal.duration = duration
            reveal.timingFunction = ease
            host.animateBackdrop(reveal)
            CATransaction.commit()
            return
        }
        restoreEndpoints()
        let height = container.bounds.height
        let presentation = layer.presentation()
        let currentY = (presentation?.value(forKeyPath: "transform.translation.y") as? CGFloat) ?? (up ? height : 0)
        let currentOpacity = presentation?.opacity ?? (up ? 0 : 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = layer.animation(forKey: "nowPlaying") == nil ? (up ? height : 0) : currentY
        slide.toValue = up ? 0 : height
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.animation(forKey: "nowPlaying") == nil ? (up ? 0 : 1) : currentOpacity
        fade.toValue = up ? 1 : 0
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = MacMotion.smooth.duration
        group.timingFunction = MacMotion.smooth.timing
        // The model already has the destination values. Remove the animation
        // on completion so hit testing can resume once the page settles.
        layer.removeAnimation(forKey: "nowPlaying")
        layer.transform = up ? CATransform3DIdentity : CATransform3DMakeTranslation(0, height, 0)
        layer.opacity = up ? 1 : 0
        layer.add(group, forKey: "nowPlaying")
        CATransaction.commit()
    }
}

/// Holds the now-playing page; transparent to clicks while empty. Claims the
/// arrow cursor over the whole page: AppKit cursor rects ignore hit-testing,
/// so the page's cursor would otherwise leak from views beneath (#6).
final class NowPlayingContainerView: FlippedView {
    weak var controller: NowPlayingViewController? {
        didSet {
            oldValue?.endIdle()
            controller?.beginIdle()
        }
    }
    var isActive = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isActive, bounds.contains(convert(point, from: superview)) else { return nil }
        // Keep ownership through the last frame of dismissal, even after
        // detaching the controller. Returning nil would expose the library.
        guard let controller, controller.view.layer?.animation(forKey: "nowPlaying") == nil,
              let hit = super.hitTest(point), !controller.blocksInteraction(with: hit) else { return self }
        return hit
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        (window as? MainAppWindow)?.nowPlayingContainer = self
    }

    func handleMouseDown(_ event: NSEvent) -> Bool {
        guard isActive, event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown,
              let window, window === event.window, let superview,
              let hit = hitTest(superview.convert(event.locationInWindow, from: nil)) else { return false }
        if hit === self { return true }

        // AppKit can look behind transparent views for a contextual menu.
        // Only search the player's hit path, including comment cells and audio output.
        guard event.type == .rightMouseDown ||
              (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return false }
        var target: NSView? = hit
        while let view = target, view !== self {
            if let menu = view.menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: view)
                break
            }
            target = view.superview
        }
        return true
    }

    override func resetCursorRects() {
        if isActive { addCursorRect(bounds, cursor: .arrow) }
    }
}

// MARK: - Right panels

/// The lyrics / queue panel at the trailing edge of the page column, 12pt
/// below the band and clear of the player bar. It slides in from the
/// trailing edge while fading (0.25s ease in/out) and back out to close;
/// switching between the two swaps the content in place.
@MainActor
final class PlayerPanelHost: FlippedView {
    private var panel: RightPanel?
    private var host: NSViewController?
    private var leaving: [NSView] = []
    private var bag = CancellableBag()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        PlayerService.shared.$activePanel
            .sinkDistinctOnMain { [weak self] panel in self?.show(panel) }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }

    private func width(for panel: RightPanel) -> CGFloat {
        switch panel {
        case .lyrics: return 320
        case .queue: return 340
        }
    }

    private func panelFrame(_ panel: RightPanel) -> NSRect {
        let width = width(for: panel)
        return NSRect(x: bounds.width - 16 - width, y: 0, width: width, height: bounds.height)
    }

    override func layout() {
        super.layout()
        if let panel, let host { host.view.frame = panelFrame(panel) }
    }

    private func makeController(_ panel: RightPanel) -> NSViewController {
        switch panel {
        case .lyrics: return LyricsPanelViewController()
        case .queue: return QueuePanelViewController(style: .panel)
        }
    }

    private func show(_ next: RightPanel?) {
        let previous = panel
        panel = next
        let oldView = host?.view
        host = next.map(makeController)
        if let host, let next {
            host.view.frame = panelFrame(next)
            host.view.wantsLayer = true
            addSubview(host.view)
            // Laid out before the slide's transaction commits.
            host.view.layoutSubtreeIfNeeded()
            if previous == nil {
                slide(host.view, inward: true, distance: width(for: next) + 16)
            }
        }
        guard let oldView, let previous else { return }
        if next == nil {
            slide(oldView, inward: false, distance: width(for: previous) + 16) {
                oldView.removeFromSuperview()
            }
        } else {
            oldView.removeFromSuperview()
        }
    }

    private func slide(_ view: NSView, inward: Bool, distance: CGFloat, completion: (() -> Void)? = nil) {
        guard let layer = view.layer, !MacMotion.reduceMotion else {
            completion?()
            return
        }
        #if DEBUG
        FramePacingProbe.shared.measure(inward ? "panel-in" : "panel-out", in: view,
                                        duration: MacMotion.standard.duration - 0.02)
        #endif
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.fromValue = inward ? distance : 0
        move.toValue = inward ? 0 : distance
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = inward ? 0 : 1
        fade.toValue = inward ? 1 : 0
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = MacMotion.standard.duration
        group.timingFunction = MacMotion.standard.timing
        group.fillMode = .forwards
        group.isRemovedOnCompletion = inward
        layer.add(group, forKey: "panel")
        CATransaction.commit()
    }
}

// MARK: - Ambient tint

/// A single cover gradient for album pages and playback. The shell supplies
/// the visible page's palette, shared across both sidebar layouts.
@MainActor
final class AmbientTintView: NSView {
    private let wash = CAGradientLayer()
    private let fade = CAGradientLayer()
    private var colors: ArtworkColors?
    private var intensity: Double = 1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        wash.startPoint = CGPoint(x: 0.08, y: 0.86)
        wash.endPoint = CGPoint(x: 0.96, y: 0.54)
        wash.locations = [0, 0.40, 1]
        wash.opacity = 0
        // Non-flipped coordinates. Fade both hues independently of their
        // horizontal mix so the rows below the header stay readable.
        fade.startPoint = CGPoint(x: 0.5, y: 1)
        fade.endPoint = CGPoint(x: 0.5, y: 0)
        fade.locations = [0, 0.30, 0.66, 1]
        fade.colors = [1.0, 0.83, 0.27, 0.0].map { NSColor(white: 0, alpha: $0).cgColor }
        wash.mask = fade
        layer?.addSublayer(wash)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setGradient(_ colors: ArtworkColors?, intensity: Double) {
        guard self.colors != colors || self.intensity != intensity else { return }
        let changedCover = colors != self.colors
        self.colors = colors
        self.intensity = intensity
        apply(animated: changedCover)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let depth = min(bounds.height, max(500, min(680, bounds.height * 0.78)))
        wash.frame = NSRect(x: 0, y: bounds.maxY - depth, width: bounds.width, height: depth)
        fade.frame = wash.bounds
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply(animated: false)
    }

    private func apply(animated: Bool) {
        let isDark = effectiveAppearance.isDark
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || MacMotion.reduceMotion)
        CATransaction.setAnimationDuration(0.5)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
        if let colors {
            let leading = albumTint(colors.primaryColor, isDark: isDark)
            let trailing = albumTint(colors.secondaryColor, isDark: isDark)
            wash.colors = [leading.cgColor, leading.withAlphaComponent(0.74).cgColor,
                           trailing.withAlphaComponent(0.90).cgColor]
            // At 100% match the album page. Above it use the remaining
            // opacity range to keep even the 150% setting translucent.
            let base = isDark ? 0.78 : 0.64
            wash.opacity = Float(intensity <= 1 ? base * intensity : base + (1 - base) * (intensity - 1))
        } else {
            wash.opacity = 0
        }
        CATransaction.commit()
    }

    private func albumTint(_ color: NSColor, isDark: Bool) -> NSColor {
        let saturation = color.saturationComponent
        let brightness = color.brightnessComponent
        if saturation < 0.08 {
            return NSColor(white: (isDark ? 0.33 : 0.43) + 0.24 * brightness, alpha: 1)
        }
        // Lift shadow detail in dark covers and limit the luminance under text.
        return .sRGB(hue: color.hueComponent, saturation: min(0.82, 0.15 + saturation * 1.05),
                     brightness: (isDark ? 0.42 : 0.76) + 0.18 * brightness)
    }
}

// MARK: - Toasts

/// `ToastCenter`'s current message, centred 12pt below the band: a glass
/// rounded rect with a soft shadow, dropping in from the top and fading.
@MainActor
final class ToastOverlayView: PassthroughView {
    private var bubble: ToastBubble?
    private var top: CGFloat = 64
    private var bag = CancellableBag()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        ToastCenter.shared.$current
            .sinkOnMain { [weak self] toast in self?.show(toast) }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func layout(in bounds: NSRect, top: CGFloat) {
        frame = bounds
        self.top = top
        if let bubble { bubble.frame = bubbleFrame(bubble) }
    }

    private func bubbleFrame(_ bubble: ToastBubble) -> NSRect {
        let size = bubble.fittingSize
        let width = min(size.width, bounds.width - 40)
        return NSRect(x: ((bounds.width - width) / 2).rounded(), y: top, width: width, height: size.height)
    }

    private func show(_ toast: Toast?) {
        if let old = bubble {
            bubble = nil
            animate(old, appearing: false) { old.removeFromSuperview() }
        }
        guard let toast else { return }
        let bubble = ToastBubble(message: toast.message)
        bubble.frame = bubbleFrame(bubble)
        addSubview(bubble)
        self.bubble = bubble
        animate(bubble, appearing: true)
    }

    private func animate(_ view: NSView, appearing: Bool, completion: (() -> Void)? = nil) {
        guard let layer = view.layer, !MacMotion.reduceMotion else {
            completion?()
            return
        }
        let distance = view.frame.maxY
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let move = CABasicAnimation(keyPath: "transform.translation.y")
        move.fromValue = appearing ? -distance : 0
        move.toValue = appearing ? 0 : -distance
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = appearing ? 0 : 1
        fade.toValue = appearing ? 1 : 0
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = 0.3
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = appearing
        layer.add(group, forKey: "toast")
        CATransaction.commit()
    }
}

private final class ToastBubble: NSView {
    private let glass = GlassBackgroundView(shape: .rounded(10))
    private let label: NSTextField

    init(message: String) {
        label = NSTextField.label(message, font: .systemFont(ofSize: 12.5, weight: .medium), lines: 3)
        label.alignment = .center
        super.init(frame: .zero)
        setDropShadow(opacity: 0.15, radius: 8, y: 4)
        addSubview(glass)
        glass.contentView.addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(message)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize {
        label.preferredMaxLayoutWidth = 560
        let size = label.intrinsicContentSize
        return NSSize(width: ceil(size.width) - 4 + 32, height: ceil(size.height) + 18)
    }

    override func layout() {
        super.layout()
        glass.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)
        let size = label.intrinsicContentSize
        label.frame = NSRect(x: 14, y: (bounds.height - size.height) / 2, width: bounds.width - 28, height: size.height)
    }
}

// MARK: - Alerts

/// The window-level alerts: offline playback problems and downloads that
/// would run on a metered connection. They are published by the services and
/// presented here as sheets on the main window.
@MainActor
final class MainWindowAlerts {
    weak var window: NSWindow?
    private var offlineAlert: NSAlert?
    private var meteredAlert: NSAlert?
    private var bag = CancellableBag()

    init() {
        PlayerService.shared.$offlineIssue
            .sinkOnMain { [weak self] issue in
                DispatchQueue.main.async { self?.showOffline(issue) }
            }
            .store(in: &bag)
        MeteredDownloadCenter.shared.$prompt
            .sinkOnMain { [weak self] prompt in
                DispatchQueue.main.async { self?.showMetered(prompt) }
            }
            .store(in: &bag)
    }

    private func showOffline(_ issue: OfflinePlaybackIssue?) {
        let player = PlayerService.shared
        if let alert = offlineAlert, issue == nil || player.offlineIssue == nil {
            offlineAlert = nil
            window?.endSheet(alert.window)
            return
        }
        guard let issue, offlineAlert == nil, let window else { return }
        let alert = NSAlert()
        alert.messageText = issue.kind == .emptyQueue
            ? String(localized: "暂无离线歌曲") : String(localized: "歌曲暂不可离线播放")
        if let name = issue.trackName {
            alert.informativeText = String(localized: "《\(name)》尚未下载。连接网络后可重试，或播放队列里已下载的歌曲。")
        } else {
            alert.informativeText = String(localized: "当前队列没有可离线播放的歌曲。连接网络后可继续，或前往已下载查看其他歌曲。")
        }
        var actions: [() -> Void] = []
        if issue.kind == .missingTrack {
            alert.addButton(withTitle: String(localized: "播放下一首离线歌曲"))
            actions.append { player.playNextAvailableOffline() }
        }
        alert.addButton(withTitle: String(localized: "查看已下载"))
        actions.append { AppRouter.shared.open(.downloaded) }
        alert.addButton(withTitle: String(localized: "取消"))
        actions.append {}
        offlineAlert = alert
        present(alert, in: window) { [weak self] index in
            self?.offlineAlert = nil
            guard index >= 0 else { return }
            player.offlineIssue = nil
            if actions.indices.contains(index) { actions[index]() }
        }
    }

    private func showMetered(_ prompt: MeteredDownloadPrompt?) {
        let center = MeteredDownloadCenter.shared
        if let alert = meteredAlert, prompt == nil || center.prompt == nil {
            meteredAlert = nil
            window?.endSheet(alert.window)
            return
        }
        guard let prompt, meteredAlert == nil, let window else { return }
        let alert = NSAlert()
        alert.messageText = prompt.constrained
            ? String(localized: "当前已开启低数据模式")
            : String(localized: "当前正在使用蜂窝网络或个人热点")
        alert.informativeText = String(localized: "下载 \(prompt.count) 首歌曲可能消耗较多流量")
        alert.addButton(withTitle: String(localized: "继续下载"))
        alert.addButton(withTitle: String(localized: "等待 Wi-Fi"))
        alert.addButton(withTitle: String(localized: "取消"))
        meteredAlert = alert
        present(alert, in: window) { [weak self] index in
            self?.meteredAlert = nil
            guard index >= 0 else { return }
            center.prompt = nil
            switch index {
            case 0: prompt.run(true)
            case 1: prompt.run(false)
            default: break
            }
        }
    }

    /// Index of the button pressed, or -1 when the sheet was ended for us.
    private func present(_ alert: NSAlert, in window: NSWindow, completion: @escaping (Int) -> Void) {
        let show = {
            alert.beginSheetModal(for: window) { response in
                let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
                completion(response == .abort || response == .stop ? -1 : index)
            }
        }
        if window.attachedSheet == nil {
            show()
        } else {
            // Wait for whatever sheet is up (login, add to playlist) to go.
            var observer: NSObjectProtocol?
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didEndSheetNotification,
                                                              object: window, queue: .main) { _ in
                if let observer { NotificationCenter.default.removeObserver(observer) }
                MainActor.assumeIsolated { show() }
            }
        }
    }
}

// MARK: - Upstream setup

/// First launch: two random arithmetic questions, both required, before the
/// app can be used (`UpstreamSetupView`).
@MainActor
final class UpstreamSetupViewController: NSViewController, NSTextFieldDelegate {
    private let questions = Upstream.drawQuestions()
    private let apiField = NSTextField()
    private let cdnField = NSTextField()
    private let apiMark = NSImageView()
    private let cdnMark = NSImageView()
    private let startButton = NSButton()

    override func loadView() {
        let title = NSTextField.label(String(localized: "开始之前"),
                                      font: .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .largeTitle).pointSize, weight: .bold))
        let subtitle = NSTextField.label(String(localized: "先做两道算术题，答对才能开始使用。"),
                                         font: .preferredFont(forTextStyle: .callout), color: .secondaryLabelColor, lines: 0)
        subtitle.alignment = .center
        let header = NSStackView(views: [title, subtitle])
        header.orientation = .vertical
        header.spacing = 8

        let rows = NSStackView(views: [row(questions.api, apiField, apiMark), row(questions.cdn, cdnField, cdnMark)])
        rows.orientation = .vertical
        rows.spacing = 16

        startButton.title = String(localized: "开始使用")
        startButton.bezelStyle = .push
        startButton.controlSize = .large
        startButton.font = .systemFont(ofSize: NSFont.systemFontSize + 1, weight: .semibold)
        startButton.bezelColor = NativeTheme.accent
        startButton.keyEquivalent = "\r"
        startButton.target = self
        startButton.action = #selector(finish)
        startButton.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [header, rows, startButton])
        stack.orientation = .vertical
        stack.spacing = 28
        stack.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.widthAnchor.constraint(equalToConstant: 420 - 64),
            rows.widthAnchor.constraint(equalTo: stack.widthAnchor),
            startButton.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        self.view = view
        update()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(apiField)
    }

    private func row(_ question: Upstream.Question, _ field: NSTextField, _ mark: NSImageView) -> NSView {
        let prompt = NSTextField.label(question.prompt,
                                       font: .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize,
                                                                         weight: .semibold))
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .regular)
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel(question.prompt)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 96).isActive = true
        mark.setAccessibilityElement(false)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [prompt, spacer, field, mark])
        row.spacing = 12
        return row
    }

    private var apiCorrect: Bool { questions.api.accepts(apiField.stringValue) }
    private var cdnCorrect: Bool { questions.cdn.accepts(cdnField.stringValue) }

    private func update() {
        for (mark, correct) in [(apiMark, apiCorrect), (cdnMark, cdnCorrect)] {
            mark.image = NSImage.symbol(correct ? "checkmark.circle.fill" : "circle",
                                        pointSize: NSFont.preferredFont(forTextStyle: .title3).pointSize)
            mark.contentTintColor = correct ? .systemGreen : .secondaryLabelColor
        }
        startButton.isEnabled = apiCorrect && cdnCorrect
    }

    func controlTextDidChange(_ obj: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if control === apiField {
            view.window?.makeFirstResponder(cdnField)
        } else if apiCorrect, cdnCorrect {
            finish()
        } else {
            view.window?.makeFirstResponder(nil)
        }
        return true
    }

    #if DEBUG
    func debugAnswer() {
        apiField.stringValue = "\(questions.api.answer)"
        cdnField.stringValue = "\(questions.cdn.answer)"
        update()
        finish()
    }
    #endif

    @objc private func finish() {
        guard apiCorrect, cdnCorrect,
              let api = Int(apiField.stringValue.trimmingCharacters(in: .whitespaces)),
              let cdn = Int(cdnField.stringValue.trimmingCharacters(in: .whitespaces)) else { return }
        Upstream.configure(.init(api: api, cdn: cdn))
    }
}
#endif
