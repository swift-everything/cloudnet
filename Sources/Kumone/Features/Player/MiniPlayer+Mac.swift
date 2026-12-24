#if os(macOS)
import AppKit
import Combine

/// The upper section stays square. When a page is open it owns all vertical slack.
struct MiniPlayerLayout {
    static let defaultWidth: CGFloat = 320
    static let minimumWidth: CGFloat = 300
    static let maximumWidth: CGFloat = 500
    static let minimumDetail: CGFloat = 200
    static let compactHeight: CGFloat = 220
    let showsArtwork: Bool
    let showsDetail: Bool

    func playerHeight(_ width: CGFloat) -> CGFloat { showsArtwork ? width : Self.compactHeight }

    func size(for proposed: NSSize, availableHeight: CGFloat, scale: CGFloat = 1) -> NSSize {
        let extra = showsDetail ? Self.minimumDetail * scale : 0
        let maximum = Self.maximumWidth * scale
        let limit = showsArtwork ? min(maximum, availableHeight - extra) : maximum
        let width = max(Self.minimumWidth * scale, min(proposed.width, limit))
        let top = playerHeight(width / scale) * scale
        let height = showsDetail ? max(top + extra, min(proposed.height, availableHeight)) : top
        return NSSize(width: width, height: height)
    }

    func frame(from old: NSRect, detailHeight: CGFloat, in screen: NSRect, scale: CGFloat = 1) -> NSRect {
        let height = (playerHeight(old.width / scale) + detailHeight) * scale
        let target = size(for: NSSize(width: old.width, height: height), availableHeight: screen.height, scale: scale)
        let x = max(screen.minX, min(old.minX, screen.maxX - target.width))
        let top = min(screen.maxY, max(old.maxY, screen.minY + target.height))
        return NSRect(x: x, y: top - target.height, width: target.width, height: target.height)
    }
}

@MainActor
final class MiniPlayerWindow: NSWindowController, NSWindowDelegate {
    private static var live: MiniPlayerWindow?
    private let page = MiniPlayerController()
    private weak var replacedWindow: NSWindow?

    static func toggle() {
        if let live, live.window?.isMiniaturized == true { live.window?.deminiaturize(nil); return }
        if let live, live.window?.isVisible == true { live.window?.performClose(nil); return }
        present()
    }

    static func present(replacing main: NSWindow? = nil) {
        let controller = live ?? MiniPlayerWindow()
        live = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        if let main, controller.window?.isVisible == true {
            controller.replacedWindow = main
            main.orderOut(nil)
        }
    }

    private init() {
        let side = MiniPlayerLayout.defaultWidth
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: side, height: side),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        panel.title = String(localized: "迷你播放器")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.toolbarStyle = .unified
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.acceptsMouseMovedEvents = true
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.tabbingMode = .disallowed
        panel.level = UserDefaults.standard.object(forKey: "mini.pinned") as? Bool == false ? .normal : .floating
        panel.center()
        super.init(window: panel)
        let minimum = MiniPlayerLayout.minimumWidth
        let scaled = InterfaceScaleController(page, minimum: NSSize(width: minimum,
                                                                   height: minimum + MiniPlayerLayout.minimumDetail))
        panel.contentViewController = scaled
        let toolbar = NSToolbar(identifier: "kumone.mini")
        toolbar.delegate = page
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        panel.toolbar = toolbar
        // Restore the position before installing the resize delegate. The
        // autosaved frame may include a drawer that's currently collapsed.
        panel.setFrameAutosaveName("KumoneMiniArtwork")
        let width = UserDefaults.standard.double(forKey: "mini.width")
        var initialWidth: CGFloat? = width > 0 ? width : MiniPlayerLayout.defaultWidth
        scaled.resizePlayer = { [weak page, weak panel] old in
            guard let panel else { return }
            page?.resize(animated: false, width: initialWidth ?? panel.frame.width / old)
            initialWidth = nil
        }
        scaled.observe(panel)
        panel.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        if let main = replacedWindow, !main.isVisible {
            AppDelegate.shared?.reopenMainWindow()
        }
        replacedWindow = nil
        Self.live = nil
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let layout = page.layout
        var proposed = frameSize
        if sender.inLiveResize && layout.showsArtwork && !layout.showsDetail && frameSize.width == sender.frame.width {
            proposed.width = frameSize.height
        }
        return layout.size(for: proposed, availableHeight: sender.screen?.visibleFrame.height ?? 1000,
                           scale: sender.interfaceScale)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        page.saveSize()
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame: NSRect) -> NSRect {
        let size = page.layout.size(for: defaultFrame.size, availableHeight: defaultFrame.height, scale: window.interfaceScale)
        return NSRect(x: min(window.frame.minX, defaultFrame.maxX - size.width), y: defaultFrame.maxY - size.height,
                      width: size.width, height: size.height)
    }
}

/// The drawer samples the desktop and shares a low-resolution blur of the
/// current cover with the transport. No per-frame blur or extra image fetch.
private final class MiniWindowMaterial: NSVisualEffectView {
    private let tint = CALayer()
    let frost = CALayer()
    private let fade = CAGradientLayer()
    private var url: URL?
    private var task: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .sidebar
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        tint.contentsGravity = .resizeAspectFill
        tint.masksToBounds = true
        tint.opacity = 0.11
        layer?.addSublayer(tint)
        frost.contentsGravity = .resizeAspectFill
        frost.masksToBounds = true
        fade.colors = [0, 0.15, 0.76, 1].map { NSColor.black.withAlphaComponent($0).cgColor }
        fade.locations = [0, 0.21, 0.45, 0.65]
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        frost.mask = fade
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func layoutBlur(cover: NSRect) {
        tint.frame = bounds
        frost.frame = cover
        fade.frame = NSRect(x: 0, y: cover.height - 220, width: cover.width, height: 220)
    }

    func setCover(_ url: URL?) {
        guard self.url != url else { return }
        self.url = url
        task?.cancel()
        let cached = url.flatMap { ArtworkBlur.cached(for: $0) }
        apply(cached)
        guard let url, cached == nil else { return }
        task = Task { @MainActor [weak self] in
            let image = await ArtworkBlur.image(for: url)
            guard !Task.isCancelled, let self, self.url == url else { return }
            self.apply(image)
        }
    }

    private func apply(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.contents = image
        frost.contents = image
        CATransaction.commit()
    }
}

/// Paired notes scale with the empty cover and leave the lower controls clear.
private final class MiniPlaceholder: PassthroughView {
    var showNotes = true { didSet { needsDisplay = true } }
    var hasTrack = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.76, green: 0.75, blue: 0.75, alpha: 0.72).setFill()
        bounds.fill()
        guard showNotes else { return }
        let size = min(bounds.width, 316)
        let scale = size / 320 * (hasTrack ? 0.56 : 1)
        var transform = AffineTransform()
        transform.translate(x: bounds.midX - 160 * scale, y: (hasTrack ? (bounds.height - 104) / 2 : bounds.midY) - 160 * scale)
        transform.scale(scale)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 127, y: 114))
        path.curve(to: NSPoint(x: 134, y: 107), controlPoint1: .init(x: 127, y: 110), controlPoint2: .init(x: 129, y: 108))
        path.line(to: .init(x: 194, y: 95))
        path.curve(to: .init(x: 202, y: 101), controlPoint1: .init(x: 200, y: 94), controlPoint2: .init(x: 202, y: 95))
        func stem(_ x: CGFloat, _ y: CGFloat) {
            path.line(to: .init(x: x, y: y))
            path.curve(to: .init(x: x-40, y: y+5), controlPoint1: .init(x: x, y: y+28), controlPoint2: .init(x: x-40, y: y+32))
            path.curve(to: .init(x: x-13, y: y-14), controlPoint1: .init(x: x-40, y: y-10), controlPoint2: .init(x: x-27, y: y-11))
            path.curve(to: .init(x: x-8, y: y-20), controlPoint1: .init(x: x-8, y: y-15), controlPoint2: .init(x: x-8, y: y-16))
        }
        stem(202, 190)
        path.line(to: .init(x: 194, y: 131))
        path.curve(to: .init(x: 190, y: 128), controlPoint1: .init(x: 194, y: 128), controlPoint2: .init(x: 193, y: 127))
        path.line(to: .init(x: 139, y: 139))
        path.curve(to: .init(x: 135, y: 143), controlPoint1: .init(x: 135, y: 140), controlPoint2: .init(x: 135, y: 140))
        stem(135, 204)
        path.close()
        path.transform(using: transform)
        NSColor.black.withAlphaComponent(0.26).setFill()
        path.fill()
    }
}

private final class MiniRootView: FlippedView {
    var hover: ((Bool) -> Void)?
    var restore: (() -> Void)?
    private var tracking: NSTrackingArea?
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { restore?() } else { super.mouseDown(with: event) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hover?(true) }
    override func mouseExited(with event: NSEvent) { hover?(false) }
}

@MainActor
private final class MiniPlayerController: NSViewController, NSToolbarDelegate {
    private let root = MiniRootView()
    private let cover = ArtworkImageView(cornerRadius: 0, glyph: false)
    private let material = MiniWindowMaterial()
    private let placeholder = MiniPlaceholder()
    private let moreGlass = GlassBackgroundView(shape: .capsule, glassStyle: .clear, interactive: true)
    private let controls = PassthroughView()
    private let shade = CAGradientLayer()
    private let titleField = NSTextField.label(font: .systemFont(ofSize: 16, weight: .semibold))
    private let artist = NSTextField.label(font: .systemFont(ofSize: 14))
    private let more = NowPlayingCircleButton(symbol: "ellipsis", size: 15, diameter: 26, weight: .bold)
    private let scrubber = NowPlayingScrubberView()
    private let transport = TransportRowView()
    private let lyrics = IconButton(symbol: "quote.bubble", size: 16, side: 39, height: 32, help: String(localized: "歌词"))
    private let queue = IconButton(symbol: "list.bullet", size: 16, side: 39, height: 32, help: String(localized: "播放队列"))
    private let route = IconButton(symbol: "airplayaudio", size: 16, side: 39, height: 32, help: String(localized: "输出设备"))
    private let speaker = IconButton(symbol: "speaker.wave.3.fill", size: 16, side: 39, height: 32, help: String(localized: "音量"))
    private lazy var toolbarButtons: [(NSToolbarItem.Identifier, IconButton)] = [
        (.init("kumone.mini.lyrics"), lyrics), (.init("kumone.mini.queue"), queue),
        (.init("kumone.mini.route"), route), (.init("kumone.mini.volume"), speaker)
    ]
    private var popover: NSPopover?
    private var expanded = !UserDefaults.standard.bool(forKey: "mini.compact")
    private var selection: RegularColumnPage?
    private var detail: NSViewController?
    private let player = PlayerService.shared
    private var bag = CancellableBag()
    private var hasTrack = false
    private var playing = false
    private var audibleVolume: Float = 0.6
    private var hasArtwork: Bool { expanded && cover.image != nil }
    var layout: MiniPlayerLayout { MiniPlayerLayout(showsArtwork: expanded, showsDetail: detail != nil) }

    // Native unified toolbar keeps the window buttons and the glass group aligned.
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace] + toolbarButtons.map { $0.0 }
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let (_, button) = toolbarButtons.first(where: { $0.0 == id }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = button
        item.isBordered = true
        item.label = button.toolTip ?? ""
        item.autovalidates = false
        return item
    }

    override func loadView() {
        root.frame = NSRect(x: 0, y: 0, width: MiniPlayerLayout.defaultWidth, height: MiniPlayerLayout.defaultWidth)
        view = root
        for item in [material, placeholder, cover, controls] as [NSView] { root.addSubview(item) }
        controls.wantsLayer = true
        controls.layer?.addSublayer(material.frost)
        shade.colors = [0, 0.12, 0.52, 0.57].map { NSColor.black.withAlphaComponent($0).cgColor }
        shade.locations = [0, 0.15, 0.41, 1]
        shade.startPoint = CGPoint(x: 0.5, y: 0)
        shade.endPoint = CGPoint(x: 0.5, y: 1)
        controls.layer?.addSublayer(shade)
        moreGlass.contentView.addSubview(more)
        for item in [titleField, artist, moreGlass, scrubber, transport] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = true
            controls.addSubview(item)
        }
        titleField.lineBreakMode = .byTruncatingTail
        artist.lineBreakMode = .byTruncatingTail
        transport.configure()
        more.hoverHighlight = 1
        more.toolTip = String(localized: "更多")
        more.setAccessibilityLabel(more.toolTip)
        more.onPress = { [weak self] in self?.openMenu() }
        root.hover = { [weak self] inside in self?.updateHover(inside) }
        root.restore = { [weak self] in self?.restore() }
        cover.onImageChange = { [weak self] _ in self?.updateArtwork() }
        for (_, button) in toolbarButtons { button.backgroundRadius = 16 }
        lyrics.onPress = { [weak self] in self?.toggle(.lyrics) }
        queue.onPress = { [weak self] in self?.toggle(.queue) }
        route.onPress = { [weak self] in self?.showOutputDevices() }
        speaker.onPress = { [weak self] in self?.showVolume() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        player.$currentTrack.sinkOnMain { [weak self] track in
            guard let self else { return }
            self.hasTrack = track != nil
            self.titleField.stringValue = track?.name ?? ""
            self.artist.stringValue = track?.artistNames ?? ""
            self.cover.url = track?.album.picUrl?.resizedImageURL(768)
            self.material.setCover(self.cover.url)
            self.updateArtwork()
            if self.selection == .comments {
                self.show(track.map { !$0.isCloud && !$0.isProgram } == true ? .comments : nil, track: track)
            }
        }.store(in: &bag)
        player.$isFMMode.sinkDistinctOnMain { [weak self] fm in
            self?.transport.isFM = fm
            self?.queue.isEnabled = !fm
            if fm, self?.selection == .queue { self?.show(nil) }
        }.store(in: &bag)
        player.$queueOrder.sinkDistinctOnMain { [weak self] in self?.transport.apply(order: $0) }.store(in: &bag)
        player.$repeatMode.sinkDistinctOnMain { [weak self] in self?.transport.apply(repeat: $0) }.store(in: &bag)
        player.$isPlaying.sinkDistinctOnMain { [weak self] on in
            self?.playing = on
            self?.transport.isPlaying = on
            self?.syncHover()
        }.store(in: &bag)
        player.$volume.sinkOnMain { [weak self] value in
            if value > 0 { self?.audibleVolume = value }
            let symbol = value == 0 ? "speaker.slash.fill" : "speaker.wave.\(Int(ceil(value * 3))).fill"
            if self?.speaker.symbolName != symbol { self?.speaker.symbolName = symbol }
        }.store(in: &bag)
        coalescedChanges(of: AudioOutputController.shared) { [weak self] in self?.updateRoute() }.store(in: &bag)
        updateRoute()
        player.clock.$progress.sinkOnMain { [weak self] in self?.scrubber.progress = $0 }.store(in: &bag)
        player.$duration.sinkDistinctOnMain { [weak self] in self?.scrubber.duration = $0 }.store(in: &bag)
    }

    private func updateRoute() {
        let output = AudioOutputController.shared
        route.isActive = output.isRoutedAway
        route.tint = .secondaryLabelColor
        route.toolTip = String(localized: "输出设备：\(output.currentDisplayName)")
    }

    private func showOutputDevices() {
        let alreadyOpen = popover?.isShown == true && popover?.contentViewController is OutputDevicePanelController
        popover?.performClose(nil)
        if !alreadyOpen { popover = OutputDevicePanelController.present(relativeTo: route, preferredEdge: .maxY) }
    }

    private func showVolume() {
        let alreadyOpen = popover?.isShown == true && popover?.contentViewController is VolumePopoverController
        popover?.performClose(nil)
        if NSEvent.modifierFlags.contains(.option) {
            player.volume = player.volume > 0 ? 0 : audibleVolume
            return
        }
        guard !alreadyOpen else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = VolumePopoverController()
        popover.show(relativeTo: speaker.bounds, of: speaker, preferredEdge: .maxY)
        self.popover = popover
    }

    private func openMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: Selector, checked: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage.symbol(symbol, pointSize: 14)
            item.state = checked ? .on : .off
        }
        add(String(localized: "打开 \(AppVersionInfo.name)"), "pip.exit", #selector(restore))
        add(String(localized: "切换封面"), "rectangle.compress.vertical", #selector(toggleArtwork), checked: expanded)
        add(String(localized: "置顶"), "pin", #selector(togglePin), checked: view.window?.level == .floating)
        if let song = player.currentTrack, !song.isCloud, !song.isProgram {
            menu.addItem(.separator())
            add(String(localized: "评论"), "bubble.left.and.bubble.right", #selector(toggleComments),
                checked: selection == .comments)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY + 4), in: more)
    }

    @objc private func restore() {
        AppDelegate.shared?.reopenMainWindow()
        view.window?.performClose(nil)
    }

    @objc private func togglePin() {
        guard let window = view.window else { return }
        window.level = window.level == .floating ? .normal : .floating
        UserDefaults.standard.set(window.level == .floating, forKey: "mini.pinned")
    }

    @objc private func toggleArtwork() {
        expanded.toggle()
        UserDefaults.standard.set(!expanded, forKey: "mini.compact")
        updateArtwork()
        resize()
    }

    @objc private func toggleComments() { toggle(.comments) }
    private func toggle(_ page: RegularColumnPage) { show(selection == page ? nil : page) }

    private func show(_ page: RegularColumnPage?, track: Track? = nil) {
        detail?.view.removeFromSuperview()
        detail?.removeFromParent()
        selection = page
        switch page {
        case .lyrics:
            let list = LyricsPanelViewController()
            list.usesWindowMaterial = true
            list.onClose = { [weak self] in self?.show(nil) }
            detail = list
        case .comments:
            if let song = track ?? player.currentTrack {
                let host = SongCommentsViewController(track: song, style: .embedded)
                host.view.appearance = nil
                host.isActive = true
                detail = host
            } else { detail = nil }
        case .queue: detail = QueuePanelViewController(style: .miniPlayer)
        case nil: detail = nil
        }
        if let detail {
            addChild(detail)
            detail.view.frame = NSRect(x: 0, y: layout.playerHeight(view.bounds.width),
                                       width: view.bounds.width, height: detailHeight)
            root.addSubview(detail.view)
        }
        lyrics.isActive = page == .lyrics
        queue.isActive = page == .queue
        resize()
    }

    private var detailHeight: CGFloat {
        let preference = UserDefaults.standard.double(forKey: "mini.detailHeight")
        return preference > 0 ? preference : 280
    }

    func saveSize() {
        let size = view.bounds.size
        UserDefaults.standard.set(size.width, forKey: "mini.width")
        guard detail != nil else { return }
        UserDefaults.standard.set(max(MiniPlayerLayout.minimumDetail, size.height - layout.playerHeight(size.width)),
                                  forKey: "mini.detailHeight")
    }

    func resize(animated: Bool = true, width: CGFloat? = nil) {
        guard let window = view.window, let screen = window.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        var frame = window.frame
        let scale = window.interfaceScale
        if let width { frame.size.width = width * scale }
        let target = layout.frame(from: frame, detailHeight: detailHeight, in: area, scale: scale)
        let minimum = MiniPlayerLayout.minimumWidth
        let maximum = MiniPlayerLayout.maximumWidth
        let minHeight = layout.playerHeight(minimum) + (detail == nil ? 0 : MiniPlayerLayout.minimumDetail)
        window.minSize = NSSize(width: minimum * scale, height: minHeight * scale)
        window.maxSize = NSSize(width: maximum * scale, height: detail == nil
                                ? layout.playerHeight(maximum) * scale : area.height)
        window.setFrame(target, display: true, animate: animated && !MacMotion.reduceMotion)
        view.needsLayout = true
        syncHover()
    }

    private func updateArtwork() {
        let art = hasArtwork
        let ink: NSColor = art ? .white : .black
        cover.isHidden = !art
        placeholder.isHidden = art
        placeholder.showNotes = expanded
        placeholder.hasTrack = hasTrack
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        material.frost.isHidden = !art
        shade.isHidden = !art
        CATransaction.commit()
        titleField.textColor = ink
        artist.textColor = ink.withAlphaComponent(0.73)
        moreGlass.appearance = NSAppearance(named: art ? .darkAqua : .aqua)
        more.tint = ink
        more.fill = .clear
        more.needsLayout = true
        transport.styleForMiniPlayer(hasTrack: hasTrack, overArtwork: art)
        scrubber.styleForMiniPlayer(overArtwork: art)
        syncHover()
    }

    private func syncHover() {
        guard let window = view.window else { return }
        updateHover(root.bounds.contains(root.convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    private func updateHover(_ inside: Bool) {
        let show = inside || !hasArtwork || !playing || detail != nil || NSWorkspace.shared.isVoiceOverEnabled
        NSAnimationContext.runAnimationGroup { context in
            context.duration = MacMotion.reduceMotion ? 0 : 0.18
            controls.animator().alphaValue = show ? 1 : 0
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = root.bounds.width
        let height = layout.playerHeight(width)
        cover.frame = NSRect(x: 0, y: 0, width: width, height: height)
        placeholder.frame = cover.frame
        material.frame = root.bounds
        controls.frame = cover.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        material.layoutBlur(cover: controls.bounds)
        shade.frame = NSRect(x: 0, y: height - 232, width: width, height: 232)
        CATransaction.commit()
        titleField.frame = NSRect(x: 15, y: height - 159, width: width - 70, height: 22)
        artist.frame = NSRect(x: 15, y: height - 137, width: width - 70, height: 19)
        moreGlass.frame = NSRect(x: width - 42, y: height - 152, width: 26, height: 26)
        more.frame = moreGlass.bounds
        scrubber.frame = NSRect(x: 16, y: height - 99, width: width - 32, height: NowPlayingScrubberView.height + 3)
        transport.frame = NSRect(x: 18, y: height - 56, width: width - 36, height: 44)
        if let detail {
            let frame = NSRect(x: 0, y: height, width: width, height: max(0, root.bounds.height - height))
            if detail.view.frame != frame { detail.view.frame = frame }
        }
    }
}
#endif
