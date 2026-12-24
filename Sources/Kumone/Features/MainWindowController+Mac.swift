#if os(macOS)
import AppKit
import Combine

/// The single main window: full-size content under a transparent unified
/// titlebar with the title hidden (the page draws its own, see
/// `PageTitleBand`). The toolbar carries only the sidebar toggle (fixed
/// beside the window buttons) and the capsule search field at the trailing
/// end; the sidebar panel and the page paint the band themselves.
///
/// Close / ⌘W order the window out instead of closing it, so the Dock icon
/// can always bring it back (#60/#63/#66/#70). While the immersive
/// now-playing page is up the toolbar *items* step aside but the toolbar
/// stays — it gives the titlebar the height that parks the window buttons at
/// their home position (#128) — except in full screen, where the toolbar
/// itself goes, or the system would pin it over the page.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    private let root = MainRootViewController()
    var shell: MainShellViewController? { root.shell }
    #if DEBUG
    var debugRoot: MainRootViewController { root }
    private lazy var fallbackDebugField = CapsuleSearchField()
    private lazy var fallbackDebugSuggestions = SearchSuggestionsController(field: fallbackDebugField)
    var debugSuggestions: SearchSuggestionsController {
        if let current = SearchViewController.debugCurrent, current.view.window != nil {
            return current.debugSuggestions
        }
        return shell?.debugEnsureSearchRoot()?.debugSuggestions ?? fallbackDebugSuggestions
    }
    #endif

    private let toggleButton = IconButton(symbol: "sidebar.leading", size: 15, side: 32, height: 28,
                                          help: String(localized: "显示或隐藏边栏 (⌃⌘S)"))
    private let settingsButton = IconButton(symbol: "gearshape", size: 14, side: 28, height: 28,
                                            help: String(localized: "设置"))
    private var toolbarItemsFaded = false
    private var toolbarItemsHidden = false
    private var bag = CancellableBag()

    private enum ItemID {
        static let settings = NSToolbarItem.Identifier("kumone.settings")
        static let sidebar = NSToolbarItem.Identifier("kumone.sidebarToggle")
    }

    init() {
        let window = MainAppWindow(
            contentRect: NSRect(x: 0, y: 0, width: Theme.Layout.defaultWindowWidth,
                                height: Theme.Layout.defaultWindowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = AppVersionInfo.name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unifiedCompact
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        // Listed by the Window menu's own app entry instead.
        window.isExcludedFromWindowsMenu = true
        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: "kumone.main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar

        toggleButton.onPress = { [weak self] in self?.shell?.toggleSidebar() }
        settingsButton.onPress = { AppRouter.shared.presentSettings() }
        settingsButton.tint = .secondaryLabelColor
        settingsButton.symbolWeight = .regular
        settingsButton.setAccessibilityIdentifier("appearanceSettings")
        settingsButton.postsFrameChangedNotifications = true
        toggleButton.tint = .secondaryLabelColor
        toggleButton.symbolWeight = .regular
        toggleButton.hoverFill = .primary(0.06)
        toggleButton.pressScale = 1
        toggleButton.postsFrameChangedNotifications = true

        let scaled = InterfaceScaleController(root, minimum: NSSize(width: Theme.Layout.minWindowWidth,
                                                                   height: Theme.Layout.minWindowHeight))
        window.contentViewController = scaled
        window.setContentSize(NSSize(width: Theme.Layout.defaultWindowWidth,
                                     height: Theme.Layout.defaultWindowHeight))
        if !window.setFrameUsingName("KumoneMainWindow") {
            window.center()
        }
        window.setFrameAutosaveName("KumoneMainWindow")

        scaled.observe(window)
        observeWindow(window)
        toggleButton.isHidden = true
        settingsButton.isHidden = true
        root.onShellReady = { [weak self] shell in self?.shellDidLoad(shell) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func shellDidLoad(_ shell: MainShellViewController) {
        // The setup gate shows no toolbar items; the shell brings them.
        toggleButton.isHidden = false
        settingsButton.isHidden = false
        shell.windowChrome = self
        reportToggleEdge()
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [ItemID.sidebar, ItemID.settings]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        // Plain views over the page, as the split view drew them: no Liquid
        // Glass platter behind either item.
        item.isBordered = false
        switch identifier {
        case ItemID.settings:
            item.view = settingsButton
            item.label = String(localized: "设置")
            item.isNavigational = true
        case ItemID.sidebar:
            item.view = toggleButton
            item.label = String(localized: "显示或隐藏边栏")
            item.isNavigational = true
        default:
            return nil
        }
        return item
    }

    // MARK: Immersive chrome (#128)

    /// Fades the toolbar's items out as the immersive page starts to rise
    /// over them, and back in as it leaves.
    func setToolbarItemsFaded(_ faded: Bool) {
        guard faded != toolbarItemsFaded else { return }
        toolbarItemsFaded = faded
        NSAnimationContext.runAnimationGroup { context in
            context.duration = MacMotion.reduceMotion ? 0 : (faded ? 0.15 : 0.3)
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            toggleButton.animator().alphaValue = faded ? 0 : 1
            settingsButton.animator().alphaValue = faded ? 0 : 1
        }
    }

    /// Takes the toolbar's items out of the layout while the immersive page
    /// is up: a merely invisible item keeps its slot, and the sidebar
    /// toggle's slot sits right where the page parks its collapse chevron —
    /// it swallowed every click. The toolbar itself stays (window buttons at
    /// their home position) except in full screen.
    func setToolbarItemsHidden(_ hidden: Bool) {
        toolbarItemsHidden = hidden
        applyToolbarVisibility()
    }

    private func applyToolbarVisibility() {
        guard let window, let toolbar = window.toolbar else { return }
        for item in toolbar.items where item.isHidden != toolbarItemsHidden {
            item.isHidden = toolbarItemsHidden
        }
        let shouldBeVisible = !(toolbarItemsHidden && window.styleMask.contains(.fullScreen))
        if toolbar.isVisible != shouldBeVisible { toolbar.isVisible = shouldBeVisible }
        if !toolbarItemsHidden, !toolbarItemsFaded, toggleButton.alphaValue < 1 {
            toggleButton.animator().alphaValue = 1
            settingsButton.animator().alphaValue = 1
        }
    }

    // MARK: Window state

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions)
        -> NSApplication.PresentationOptions {
        // Let AppKit reveal the detached toolbar with the menu bar, even in the library.
        proposedOptions.union([.fullScreen, .autoHideToolbar])
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        (window as? MainAppWindow)?.fullScreenTarget = true
    }

    func windowWillExitFullScreen(_ notification: Notification) {
        (window as? MainAppWindow)?.fullScreenTarget = false
    }

    func windowDidEnterFullScreen(_ notification: Notification) { finishFullScreenChange() }
    func windowDidExitFullScreen(_ notification: Notification) { finishFullScreenChange() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { finishFullScreenChange() }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { finishFullScreenChange() }

    private func finishFullScreenChange() {
        (window as? MainAppWindow)?.fullScreenTarget = nil
        applyToolbarVisibility()
        refreshWindowVisibility()
        reportToggleEdge()
        shell?.view.needsLayout = true
    }

    private func observeWindow(_ window: NSWindow) {
        let center = NotificationCenter.default
        for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.didChangeOcclusionStateNotification] {
            center.publisher(for: name, object: window)
                .sinkOnMain { [weak self] _ in self?.refreshWindowVisibility() }
                .store(in: &bag)
        }
        center.publisher(for: NSView.frameDidChangeNotification, object: settingsButton)
            .sinkOnMain { [weak self] _ in self?.reportToggleEdge() }
            .store(in: &bag)
    }

    /// Miniaturised, ordered out and fully occluded all mean nothing can see
    /// the page: its animations stand their clocks down, and a window in the
    /// Dock (or hidden) also has the now-playing page itself put away.
    func refreshWindowVisibility() {
        guard let window else { return }
        let onScreen = window.isVisible && !window.isMiniaturized
        MainWindowVisibility.shared.update(
            isVisible: onScreen && window.occlusionState.contains(.visible),
            isOnScreen: onScreen)
    }

    /// The toggle's trailing edge in window coordinates, so the page's title
    /// can stay clear of it (it moves in full screen, with no window buttons).
    private func reportToggleEdge() {
        guard toggleButton.window != nil else { return }
        let last = settingsButton.window == nil ? toggleButton : settingsButton
        let frame = last.convert(last.bounds, to: nil)
        shell?.setToggleTrailingEdge(frame.maxX)
    }

    func windowDidResize(_ notification: Notification) {
        reportToggleEdge()
        refreshWindowVisibility()
    }

    func windowDidBecomeKey(_ notification: Notification) { shell?.windowKeyStateChanged() }
    func windowDidResignKey(_ notification: Notification) { shell?.windowKeyStateChanged() }

    // Hide instead of close; the window lives for the whole session.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        refreshWindowVisibility()
        return false
    }
}

/// The main window. Ordering out (close) is the only way it leaves the
/// screen, so `MainWindowVisibility` follows it here too.
final class MainAppWindow: NSWindow {
    weak var nowPlayingContainer: NowPlayingContainerView?

    // The style mask can change after the last resize of a full-screen transition.
    var fullScreenTarget: Bool? {
        didSet { nowPlayingContainer?.controller?.layoutWindowControls() }
    }
    var fullScreenForLayout: Bool { fullScreenTarget ?? styleMask.contains(.fullScreen) }

    private func activeCapsuleSearchField() -> CapsuleSearchField? {
        var node = firstResponder as? NSView
        while let current = node {
            if let capsule = current as? CapsuleSearchField { return capsule }
            node = current.superview
        }
        return nil
    }

    override func sendEvent(_ event: NSEvent) {
        let player = nowPlayingContainer?.controller
        // Waking the player can move the cover and reveal a button under this
        // very click. Resolve the target against the page the user actually saw.
        let consumed = nowPlayingContainer?.handleMouseDown(event) == true
        player?.handleActivity(event)
        // Sliders and buttons can consume mouse-up inside a nested tracking loop.
        defer {
            if event.type == .leftMouseDown { player?.finishControlTrackingIfReleased() }
        }
        if consumed { return }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if event.window === self, let capsule = activeCapsuleSearchField() {
                let point = capsule.convert(event.locationInWindow, from: nil)
                if !capsule.bounds.contains(point) {
                    makeFirstResponder(nil)
                }
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        MainWindowVisibility.shared.update(isVisible: false, isOnScreen: false)
    }
}

/// Shows the first-launch upstream check until it is done, then the shell.
@MainActor
final class MainRootViewController: NSViewController {
    private(set) var shell: MainShellViewController?
    private var setup: UpstreamSetupViewController?
    var onShellReady: ((MainShellViewController) -> Void)? {
        didSet { if let shell { onShellReady?(shell) } }
    }
    private var bag = CancellableBag()

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: Theme.Layout.defaultWindowWidth,
                                    height: Theme.Layout.defaultWindowHeight))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        if Self.isConfigured {
            showShell(animated: false)
        } else {
            let setup = UpstreamSetupViewController()
            self.setup = setup
            embed(setup)
            NotificationCenter.default.publisher(for: Upstream.didChange)
                .receive(on: RunLoop.main)
                .sinkOnMain { [weak self] _ in
                    guard Self.isConfigured else { return }
                    self?.showShell(animated: true)
                }
                .store(in: &bag)
        }
    }

    #if DEBUG
    func debugAnswerGate() { setup?.debugAnswer() }
    #endif

    private static var isConfigured: Bool { Upstream.isConfigured || KumonePaths.isOfflineUITest }

    private func embed(_ child: NSViewController) {
        addChild(child)
        child.view.frame = view.bounds
        child.view.autoresizingMask = [.width, .height]
        view.addSubview(child.view)
    }

    private func showShell(animated: Bool) {
        guard shell == nil else { return }
        let shell = MainShellViewController()
        self.shell = shell
        embed(shell)
        if let setup {
            if animated, !MacMotion.reduceMotion {
                shell.view.alphaValue = 0
                MacMotion.animate(duration: 0.3, timing: CAMediaTimingFunction(name: .easeInEaseOut), {
                    shell.view.animator().alphaValue = 1
                    setup.view.animator().alphaValue = 0
                }, completion: {
                    setup.view.removeFromSuperview()
                    setup.removeFromParent()
                })
            } else {
                setup.view.removeFromSuperview()
                setup.removeFromParent()
            }
            self.setup = nil
        }
        onShellReady?(shell)
    }
}
#endif
