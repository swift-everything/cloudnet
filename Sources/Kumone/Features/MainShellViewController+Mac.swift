#if os(macOS)
import AppKit
import Combine

/// Sidebar geometry and motion shared with the page column.
enum SidebarMetrics {
    // Keep the navigation column fixed as the glass moves closer to the window.
    static var glassInset: CGFloat {
        if #available(macOS 26.0, *) { return 3 }
        return 0
    }
    static var contentInset: CGFloat {
        if #available(macOS 26.0, *) { return 8 }
        return 0
    }
    static let widthKey = "settings.macSidebarWidth"
    static let minimumWidth: CGFloat = 184
    static let maximumWidth: CGFloat = 380
    static let minimumPageWidth: CGFloat = 700

    static func contentWidth(_ preferred: CGFloat, in windowWidth: CGFloat, style: MacSidebarStyle) -> CGFloat {
        let padding = style == .floatingGlass ? 2 * contentInset : 0
        let limit = min(maximumWidth, windowWidth - minimumPageWidth - padding)
        return max(minimumWidth, min(preferred.rounded(), limit))
    }
    static let panelRadius: CGFloat = 13
    /// From the page's leading edge to its title (matches page content grid).
    static let titleInset: CGFloat = Theme.Layout.contentInset
    /// Optical leading inset for the rounded 36pt search capsule relative to `titleInset`.
    static let searchInset: CGFloat = Theme.Layout.contentInset - 5
    /// Align the back chevron tip with the title and page content line.
    static let navigationInset: CGFloat = 16
    /// From the toggle to the title, when the page runs under the toggle.
    static let titleGapAfterToggle: CGFloat = 14
    /// Quick, settling without overshoot.
    static let slideTiming = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
    static let slideDuration: TimeInterval = 0.28
}

/// One stationary backdrop spans the window. Both columns slide over it,
/// with the now-playing page and toasts above them.
@MainActor
final class MainShellViewController: NSViewController {
    weak var windowChrome: MainWindowController? {
        didSet { applyNowPlayingChrome(initial: true) }
    }

    private let sidebar = SidebarViewController()
    private let sidebarPanel: SidebarPanelView
    private let divider = SidebarResizeHandle()
    private var preferredSidebarWidth: CGFloat = {
        let width = UserDefaults.standard.double(forKey: SidebarMetrics.widthKey)
        return width > 0 ? width : Theme.Layout.sidebarWidth
    }()
    private let pageColumn = PageColumnView()
    private let stack = PageStackController()
    private let band = PageTitleBand()
    private let shellAmbient = AmbientTintView()
    private let playerBar = PlayerBarView()
    private let panels = PlayerPanelHost()
    private let nowPlaying = NowPlayingOverlay()
    private let toasts = ToastOverlayView()
    private let alerts = MainWindowAlerts()

    private(set) var isSidebarOpen = true
    private var isSliding = false
    /// While the sidebar slides, the page's content keeps the wider of its
    /// start and end widths (the column clips it), so it is laid out once
    /// instead of reflowing every frame — that reflow cost 9–18 ms a frame.
    private var slideContentWidth: CGFloat?
    private var slideEnd: DispatchWorkItem?
    private var toggleTrailingEdge: CGFloat = 0
    private var selection: SidebarItem = .home
    private var recentPages: [(SidebarItem, NSViewController, Int?)] = []
    private var memoryPressure: DispatchSourceMemoryPressure?

    private func switchRoot(to item: SidebarItem) {
        let cached = recentPages.first { $0.0 == item && (item != .likedSongs || $0.2 == account.likedSongsPlaylist?.id) }
        recentPages.removeAll { $0.0 == item || $0.0 == selection }
        if let root = stack.rootController, selection != .fm {
            recentPages.insert((selection, root, likedSongsRootID), at: 0)
            if recentPages.count > 3 { recentPages.removeLast() }
        }
        selection = item
        sidebar.setSelection(item)
        if let cached {
            likedSongsRootID = cached.2
            stack.setRoot(cached.1)
        } else {
            stack.setRoot(rootController(for: item))
        }
    }
    private var gradientBinding: AnyCancellable?
    private var appliedSidebarStyle: MacSidebarStyle = SettingsManager.shared.macSidebarStyle
    private var likedSongsRootID: Int?
    private var nowPlayingChromeTask: Task<Void, Never>?
    private let appliedTopInsets = NSMapTable<NSScrollView, NSNumber>.weakToStrongObjects()
    private var bag = CancellableBag()

    private var player: PlayerService { .shared }
    private var settings: SettingsManager { .shared }
    private var account: AccountStore { .shared }
    private var artworkStore: NowPlayingArtworkStore { .shared }

    override init(nibName: NSNib.Name?, bundle: Bundle?) {
        sidebarPanel = SidebarPanelView(content: sidebar.view)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let view = ShellView()
        view.onLayout = { [weak self] in self?.layoutShell() }
        self.view = view
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(sidebar)
        addChild(stack)
        view.addSubview(shellAmbient)
        view.addSubview(sidebarPanel)
        view.addSubview(pageColumn)
        view.addSubview(divider)
        divider.onResize = { [weak self] width, finished in
            guard let self, self.isSidebarOpen, !self.isSliding, !self.player.showNowPlaying else { return }
            let target = SidebarMetrics.contentWidth(width, in: self.view.bounds.width, style: self.appliedSidebarStyle)
            if self.preferredSidebarWidth != target {
                self.preferredSidebarWidth = target
                self.view.needsLayout = true
            }
            if finished { UserDefaults.standard.set(target, forKey: SidebarMetrics.widthKey) }
        }
        pageColumn.addSubview(stack.view)
        pageColumn.addSubview(band)
        pageColumn.addSubview(playerBar)
        pageColumn.addSubview(panels)
        pageColumn.onLayout = { [weak self] in self?.layoutPageColumn() }
        nowPlaying.source = playerBar.transitionSource
        nowPlaying.thumbnail = { [weak playerBar] in playerBar?.transitionArtwork }
        nowPlaying.install(in: view)
        view.addSubview(toasts)

        sidebar.onSelect = { [weak self] item in self?.select(item) }
        stack.onTopChange = { [weak self] in self?.stackDidChange() }
        band.onBack = { [weak self] in self?.goBack() }
        nowPlaying.onOpenDestination = { [weak self] destination in self?.openDestination(destination) }
        nowPlaying.chromeWindow = { [weak self] in self?.view.window }

        stack.setRoot(rootController(for: selection))
        sidebar.setSelection(selection)
        applySidebarStyle(settings.macSidebarStyle)
        observe()
        start()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        alerts.window = view.window
        stackDidChange()
    }

    // MARK: Layout

    private var bandHeight: CGFloat {
        guard let window = view.window else { return 52 }
        return window.pageTitleBarHeight
    }

    private var sidebarWidth: CGFloat {
        SidebarMetrics.contentWidth(preferredSidebarWidth, in: view.bounds.width, style: appliedSidebarStyle)
    }

    private var activeSidebarSpan: CGFloat {
        sidebarWidth + (appliedSidebarStyle == .floatingGlass ? 2 * SidebarMetrics.contentInset : 0)
    }

    private func sidebarFrame(in bounds: NSRect) -> NSRect {
        let inset = appliedSidebarStyle == .floatingGlass ? SidebarMetrics.glassInset : 0
        // Keep the trailing edge aligned with the page throughout the slide.
        return NSRect(x: pageLeading - activeSidebarSpan + inset, y: inset,
                      width: activeSidebarSpan - 2 * inset, height: max(0, bounds.height - 2 * inset))
    }

    private var pageLeading: CGFloat { isSidebarOpen ? activeSidebarSpan : 0 }

    private func layoutShell() {
        let bounds = view.bounds
        shellAmbient.frame = bounds
        let panel = sidebarFrame(in: bounds)
        if !isSliding { sidebarPanel.frame = panel }
        sidebarPanel.contentTop = bandHeight - panel.minY
        divider.isHidden = isSliding || !isSidebarOpen || player.showNowPlaying
        divider.currentWidth = sidebarWidth
        divider.frame = NSRect(x: panel.maxX - 4, y: bandHeight,
                                width: 10, height: max(0, bounds.height - bandHeight - 5))
        if !isSliding {
            pageColumn.frame = NSRect(x: pageLeading, y: 0,
                                      width: max(0, bounds.width - pageLeading), height: bounds.height)
        } else {
            var frame = pageColumn.frame
            frame.size.height = bounds.height
            pageColumn.frame = frame
        }
        nowPlaying.layout(in: bounds)
        toasts.layout(in: bounds, top: bandHeight + 12)
    }

    private func applySidebarStyle(_ style: MacSidebarStyle) {
        appliedSidebarStyle = style
        sidebarPanel.style = style
        layoutShell()
        updateBandTitleInset()
    }

    private var currentTopClearance: CGFloat {
        bandHeight + ((stack.topController as? SearchViewController)?.searchClearance ?? 0)
    }

    private func syncCurrentTopPageScrollChrome() {
        syncTopPageScrollChrome(topClearance: currentTopClearance)
    }

    private func layoutPageColumn() {
        let bounds = pageColumn.bounds
        let topBar = bandHeight
        let contentTop = currentTopClearance
        let contentWidth = slideContentWidth.map { max($0, bounds.width) } ?? bounds.width
        stack.view.frame = NSRect(x: 0, y: 0, width: contentWidth, height: bounds.height)
        band.topBandHeight = topBar
        band.frame = NSRect(x: 0, y: 0, width: bounds.width, height: topBar + 24)
        updateBandTitleInset()
        syncTopPageScrollChrome(topClearance: contentTop)
        let barHeight = Theme.Layout.playerBarHeight + Theme.Layout.playerBarBottomMargin
        playerBar.frame = NSRect(x: 0, y: bounds.height - barHeight - 0, width: bounds.width, height: barHeight)
        let panelTop = contentTop + 8
        panels.frame = NSRect(x: 0, y: panelTop, width: bounds.width,
                              height: max(0, bounds.height - panelTop - (Theme.Layout.playerChromeClearance + 10)))
    }

    private func primaryVerticalScrollView(in root: NSView) -> NSScrollView? {
        guard !root.isHidden else { return nil }
        if let scroll = root as? NSScrollView, scroll.hasVerticalScroller, !(scroll is HorizontalScrollView) {
            return scroll
        }
        for subview in root.subviews {
            if let found = primaryVerticalScrollView(in: subview) { return found }
        }
        return nil
    }

    private func syncTopPageScrollChrome(topClearance: CGFloat) {
        guard let topVC = stack.topController,
              !(topVC is FMViewController),
              !(topVC is DownloadTasksViewController),
              let scrollView = primaryVerticalScrollView(in: topVC.view) else {
            return
        }
        let previous = CGFloat(appliedTopInsets.object(forKey: scrollView)?.doubleValue ?? 0)
        let delta = topClearance - previous
        if abs(delta) > 0.5 {
            let wasAtTop = scrollView.contentView.bounds.origin.y <= -scrollView.contentInsets.top + 1
            var insets = scrollView.contentInsets
            insets.top += delta
            scrollView.contentInsets = insets
            appliedTopInsets.setObject(NSNumber(value: Double(topClearance)), forKey: scrollView)
            if wasAtTop {
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: -insets.top))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }

    private func updateBandTitleInset() {
        let columnX = pageColumn.frame.minX
        let toggleEdge = toggleTrailingEdge / (view.window?.interfaceScale ?? 1)
        let wanted = max(columnX + SidebarMetrics.navigationInset, toggleEdge + SidebarMetrics.titleGapAfterToggle)
        band.leadingInset = wanted - columnX
    }

    func setToggleTrailingEdge(_ x: CGFloat) {
        guard abs(toggleTrailingEdge - x) > 0.5 else { return }
        toggleTrailingEdge = x
        updateBandTitleInset()
    }

    func windowKeyStateChanged() {}

    // MARK: Sidebar

    func toggleSidebar() {
        NotificationCenter.default.post(name: .sidebarWillToggle, object: view.window)
        isSidebarOpen.toggle()
        beginSlide()
        let target = NSRect(x: pageLeading, y: 0, width: max(0, view.bounds.width - pageLeading),
                            height: view.bounds.height)
        let sidebarTarget = sidebarFrame(in: view.bounds)
        slideContentWidth = max(pageColumn.frame.width, target.width)
        layoutPageColumn()
        stack.view.layoutSubtreeIfNeeded()
        #if DEBUG
        FramePacingProbe.shared.measure("sidebar", in: view, duration: SidebarMetrics.slideDuration - 0.02)
        #endif
        MacMotion.animate(duration: SidebarMetrics.slideDuration, timing: SidebarMetrics.slideTiming, {
            pageColumn.animator().frame = target
            sidebarPanel.animator().frame = sidebarTarget
            sidebarPanel.animator().alphaValue = isSidebarOpen ? 1 : 0
        })
    }

    private func beginSlide() {
        isSliding = true
        divider.isHidden = true
        pageColumn.isSliding = true
        sidebarPanel.allowsInteraction = false
        slideEnd?.cancel()
        let finish = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.isSliding = false
            self.pageColumn.isSliding = false
            self.slideContentWidth = nil
            self.layoutPageColumn()
            self.sidebarPanel.alphaValue = self.isSidebarOpen ? 1 : 0
            self.sidebarPanel.allowsInteraction = self.isSidebarOpen
            self.sidebarPanel.setAccessibilityElement(self.isSidebarOpen)
            self.view.needsLayout = true
            self.updateBandTitleInset()
        }
        slideEnd = finish
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34, execute: finish)
    }

    // MARK: Navigation

    private func select(_ item: SidebarItem) {
        guard item != selection else {
            // Re-selecting the current item returns to its root.
            if stack.canGoBack { stack.setRoot(rootController(for: item)) }
            if item == .search { (stack.topController as? SearchViewController)?.focusSearchField() }
            return
        }
        switchRoot(to: item)
    }

    /// Switches to the dedicated Search page (closing Now Playing if needed) and focuses its search field.
    func focusSearch() {
        let activate = { [weak self] in
            guard let self else { return }
            if let searchVC = self.stack.topController as? SearchViewController {
                searchVC.focusSearchField()
            } else {
                self.select(.search)
                DispatchQueue.main.async {
                    (self.stack.topController as? SearchViewController)?.focusSearchField()
                }
            }
        }
        if player.showNowPlaying {
            nowPlaying.whenDismissed(activate)
            player.showNowPlaying = false
        } else {
            activate()
        }
    }

    var canGoBack: Bool { stack.canGoBack }

    var isShowingLyrics: Bool {
        if player.showNowPlaying { return nowPlaying.isShowingLyrics }
        return player.activePanel == .lyrics && LyricsFeed.shared.lyrics?.isEmpty == false
    }

    #if DEBUG
    func debugSelect(_ item: SidebarItem) { select(item) }

    /// Scrolls the top page's largest vertical scroll view to `y`.
    func debugScrollTopPage(to y: CGFloat) {
        guard let page = stack.topController?.view else { return }
        var best: NSScrollView?
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.hasVerticalScroller,
               scroll.frame.height > (best?.frame.height ?? 0) { best = scroll }
            view.subviews.forEach(visit)
        }
        visit(page)
        guard let scroll = best else { return }
        let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    var debugTopPage: NSViewController? { stack.topController }
    #endif

    func goBack() {
        stack.pop()
    }

    /// Push a destination, closing the now-playing page first if it is up.
    func openDestination(_ destination: Destination) {
        guard player.showNowPlaying else {
            stack.push(destination)
            return
        }
        nowPlaying.whenDismissed { [weak self] in self?.stack.push(destination) }
        player.showNowPlaying = false
    }

    func presentLogin() {
        guard presentedViewControllers?.isEmpty ?? true else { return }
        presentAsSheet(LoginViewController())
    }

    private func setGradient(_ colors: ArtworkColors?, intensity: Double = 1) {
        sidebarPanel.hasGradient = colors != nil
        sidebar.hasGradient = colors != nil
        shellAmbient.setGradient(colors, intensity: intensity)
    }

    private func stackDidChange() {
        // Only the visible detail owns the window palette. Popping or changing
        // tabs detaches the previous publisher even if its image loads later.
        gradientBinding = nil
        if let page = stack.topController as? AlbumDetailViewController {
            gradientBinding = page.$coverImage.combineLatest(settings.$albumCoverGradient)
                .sink { [weak self, weak page] image, enabled in
                    guard let self, let page, self.stack.topController === page else { return }
                    // Sample the final cover even if its preview arrived first.
                    let colors = enabled ? image.flatMap { ArtworkPalette.album(from: $0) } : nil
                    page.setGradientActive(colors != nil)
                    self.setGradient(colors)
                }
        } else {
            // Returning from an album picks up the latest song.
            gradientBinding = artworkStore.$gradientColors
                .combineLatest(settings.$showMainWindowAmbientBackground,
                               settings.$mainWindowAmbientBackgroundIntensity)
                .sink { [weak self] colors, enabled, intensity in
                    self?.setGradient(enabled ? colors : nil, intensity: intensity)
                }
        }
        band.canGoBack = stack.canGoBack
        updateBandTitleInset()
        pageColumn.needsLayout = true
    }

    private func rootController(for item: SidebarItem) -> NSViewController {
        likedSongsRootID = nil
        switch item {
        case .downloaded: return DownloadedMusicViewController()
        case .home:
            let home = HomeViewController()
            home.onExplore = { [weak self] in self?.select(.explore) }
            return home
        case .explore: return ExploreViewController()
        case .fm: return FMViewController()
        case .search: return SearchViewController(query: "")
        case .likedSongs:
            if let playlist = account.likedSongsPlaylist {
                likedSongsRootID = playlist.id
                return PlaylistDetailViewController(playlistID: playlist.id, isLikedList: true)
            }
            let prompt = LoginPromptViewController()
            prompt.title = String(localized: "我喜欢的音乐")
            return prompt
        case .daily: return DailySongsViewController()
        case .recents: return RecentsViewController()
        case .collections: return CollectionsViewController()
        case .podcasts: return PodcastsViewController()
        case .cloud: return CloudViewController()
        case .playlist(let id): return PlaylistDetailViewController(playlistID: id)
        }
    }

    // MARK: Observation

    private func observe() {
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            self?.recentPages.removeAll()
            self?.artworkStore.clearUpcoming()
        }
        memoryPressure = pressure
        pressure.resume()
        account.$profile.map { $0?.userId }.removeDuplicates().dropFirst()
            .sinkOnMain { [weak self] _ in
                self?.recentPages.removeAll()
                self?.artworkStore.clearUpcoming()
            }.store(in: &bag)
        player.$showNowPlaying
            .sinkDistinctOnMain { [weak self] show in self?.nowPlayingChanged(show) }
            .store(in: &bag)
        player.$currentTrack
            .map { $0 != nil }
            .sinkDistinctOnMain { [weak self] hasTrack in self?.updateArtworkNeeded(hasTrack: hasTrack) }
            .store(in: &bag)
        settings.$showMainWindowAmbientBackground
            .sinkDistinctOnMain { [weak self] show in self?.updateArtworkNeeded(ambient: show) }
            .store(in: &bag)
        settings.$macSidebarStyle
            .sinkDistinctOnMain { [weak self] style in self?.applySidebarStyle(style) }
            .store(in: &bag)
        settings.$showDesktopLyrics
            .sinkDistinctOnMain { DesktopLyricsController.shared.sync(with: $0) }
            .store(in: &bag)
        // The liked-songs page follows the account's liked list (`.id`).
        account.$userPlaylists
            .sinkOnMain { [weak self] _ in
                DispatchQueue.main.async { self?.refreshLikedSongsRoot() }
            }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: .showDownloadedMusic)
            .sinkOnMain { [weak self] _ in self?.showDownloadedMusic() }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: .pageScrollVisibilityDidChange)
            .sinkOnMain { [weak self] _ in
                self?.syncCurrentTopPageScrollChrome()
                self?.pageColumn.needsLayout = true
            }
            .store(in: &bag)
    }

    #if DEBUG
    func debugEnsureSearchRoot() -> SearchViewController? {
        if !(stack.topController is SearchViewController) {
            select(.search)
        }
        view.layoutSubtreeIfNeeded()
        return stack.topController as? SearchViewController
    }
    #endif

    private func refreshLikedSongsRoot() {
        guard selection == .likedSongs,
              account.likedSongsPlaylist?.id != likedSongsRootID else { return }
        stack.setRoot(rootController(for: .likedSongs))
    }

    private func showDownloadedMusic() {
        player.showNowPlaying = false
        if selection != .downloaded { switchRoot(to: .downloaded) }
        else if stack.canGoBack { stack.setRoot(rootController(for: .downloaded)) }
    }

    private func updateArtworkNeeded(hasTrack: Bool? = nil, ambient: Bool? = nil) {
        let hasTrack = hasTrack ?? player.hasCurrentTrack
        let ambient = ambient ?? settings.showMainWindowAmbientBackground
        // Warm the cover as soon as a track loads: the now-playing page only
        // slides in smoothly when the artwork is already in memory.
        artworkStore.setArtworkNeeded(ambient || hasTrack)
    }

    private func start() {
        // The page can be up from the start (restored with the player state);
        // its toolbar items must step aside all the same, or the sidebar
        // toggle sits over the page's collapse chevron and takes its clicks.
        updateArtworkNeeded()
        DesktopLyricsController.shared.sync(with: settings.showDesktopLyrics)
        if !KumonePaths.isOfflineUITest, settings.showHotSearch {
            Task { @MainActor in await HotSearchStore.shared.loadIfNeeded() }
        }
        Task { @MainActor [weak self] in
            await DownloadManager.shared.start()
            if KumonePaths.isOfflineUITest { self?.select(.downloaded) }
            await AccountStore.shared.bootstrap()
        }
    }

    // MARK: Now playing chrome (#128)

    private func nowPlayingChanged(_ show: Bool) {
        divider.isHidden = show || isSliding || !isSidebarOpen
        nowPlaying.setPresented(show, animated: true)
        applyNowPlayingChrome(initial: false, show: show)
    }

    private func applyNowPlayingChrome(initial: Bool, show: Bool? = nil) {
        let show = show ?? player.showNowPlaying
        guard let chrome = windowChrome else { return }
        nowPlayingChromeTask?.cancel()
        chrome.setToolbarItemsFaded(show)
        if show {
            if initial {
                chrome.setToolbarItemsHidden(true)
                return
            }
            // Swap the toolbar's items away once the rising page covers them —
            // snapping them away at once reads as a glitch above the page. The
            // window buttons stay: this page is the whole window, so they are
            // its only way to close, dock or zoom it (#128).
            nowPlayingChromeTask = Task { @MainActor [weak chrome] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                chrome?.setToolbarItemsHidden(true)
            }
        } else {
            chrome.setToolbarItemsHidden(false)
        }
    }
}

// MARK: - Views

/// Calls back on every layout pass.
private final class ShellView: FlippedView {
    var onLayout: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Clip the page during the slide without obscuring the window gradient.
/// Skip hover hit tests while the column moves.
final class PageColumnView: FlippedView {
    var onLayout: (() -> Void)?
    var isSliding = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isSliding ? nil : super.hitTest(point)
    }
}

/// A transparent target at the actual glass edge. Use window coordinates so
/// moving the divider under the pointer never changes the drag origin.
final class SidebarResizeHandle: FlippedView {
    var currentWidth: CGFloat = Theme.Layout.sidebarWidth
    var onResize: ((CGFloat, Bool) -> Void)?
    private var start: (x: CGFloat, width: CGFloat)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel(String(localized: "边栏"))
        setAccessibilityOrientation(.vertical)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .columnResize)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            start = nil
            onResize?(Theme.Layout.sidebarWidth, true)
            return
        }
        start = (event.locationInWindow.x, currentWidth)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        NSCursor.columnResize.set()
        let delta = (event.locationInWindow.x - start.x) / (window?.interfaceScale ?? 1)
        onResize?(start.width + delta, false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start else { return }
        self.start = nil
        let delta = (event.locationInWindow.x - start.x) / (window?.interfaceScale ?? 1)
        if delta != 0 || currentWidth != start.width { onResize?(start.width + delta, true) }
        window?.invalidateCursorRects(for: self)
        HoverSync.schedule(window)
    }

    override func accessibilityValue() -> Any? { Int(currentWidth) }
    override func accessibilityPerformIncrement() -> Bool { onResize?(currentWidth + 10, true); return true }
    override func accessibilityPerformDecrement() -> Bool { onResize?(currentWidth - 10, true); return true }
}

/// The panel extends under the toolbar. Its list starts below the toolbar band.
final class SidebarPanelView: FlippedView {
    var contentTop: CGFloat = 44 { didSet { if contentTop != oldValue { needsLayout = true } } }
    var allowsInteraction = true
    var style: MacSidebarStyle = .integrated { didSet { if style != oldValue { applyStyle() } } }
    var hasGradient = false { didSet { if hasGradient != oldValue { updateBackdrop() } } }
    private let glassBackground: NSView?
    private let materialBackground = NSVisualEffectView()
    private let sidebarLight = PassthroughView()
    private let content: NSView
    private let clip = FlippedView()
    private let separator = NSBox()

    init(content: NSView) {
        self.content = content
        if #available(macOS 26.0, *), !GlassBackgroundView.forcesMaterialFallback {
            let glass = NSGlassEffectView()
            glass.cornerRadius = SidebarMetrics.panelRadius
            glassBackground = glass
        } else {
            glassBackground = nil
        }
        super.init(frame: .zero)
        materialBackground.material = .sidebar
        materialBackground.blendingMode = .behindWindow
        materialBackground.state = .followsWindowActiveState
        addSubview(materialBackground)
        if let glassBackground { addSubview(glassBackground) }
        // Lift only the backdrop. Selection, labels and icons draw above it.
        sidebarLight.wantsLayer = true
        sidebarLight.layer?.cornerCurve = .continuous
        sidebarLight.layer?.backgroundColor = NSColor.white.cgColor
        sidebarLight.isHidden = !hasGradient
        addSubview(sidebarLight)
        updateSidebarLight()
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.cornerCurve = .continuous
        clip.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        addSubview(clip)
        clip.addSubview(content)
        separator.boxType = .separator
        addSubview(separator)
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSidebarLight()
    }

    private func updateSidebarLight() {
        sidebarLight.alphaValue = effectiveAppearance.isDark ? 0.04 : 0.32
    }

    private func updateBackdrop() {
        sidebarLight.isHidden = !hasGradient
        // A behind-window material samples the desktop instead of the cover.
        // Leave the actual content at full contrast, including the footer.
        materialBackground.blendingMode = hasGradient ? .withinWindow : .behindWindow
        materialBackground.alphaValue = hasGradient ? 0.22 : 1
        if #available(macOS 26.0, *), let glass = glassBackground as? NSGlassEffectView {
            glass.style = hasGradient ? .clear : .regular
        }
    }

    private func applyStyle() {
        let useGlass = style == .floatingGlass && glassBackground != nil
        let useIntegrated = style == .integrated
        glassBackground?.isHidden = !useGlass
        materialBackground.isHidden = useGlass || useIntegrated
        sidebarLight.layer?.cornerRadius = useGlass ? SidebarMetrics.panelRadius : 0
        clip.layer?.cornerRadius = useGlass ? SidebarMetrics.panelRadius : 0
        separator.isHidden = useGlass || useIntegrated
        separator.alphaValue = useIntegrated ? 0.35 : 0.6
        needsLayout = true
    }

    override func layout() {
        super.layout()
        glassBackground?.frame = bounds
        materialBackground.frame = bounds
        sidebarLight.frame = bounds
        clip.frame = NSRect(x: 0, y: contentTop, width: bounds.width, height: max(0, bounds.height - contentTop))
        content.frame = clip.bounds
        separator.frame = NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        allowsInteraction ? super.hitTest(point) : nil
    }
}

/// `LoginPrompt` for 我喜欢的音乐 while signed out.
private final class LoginPromptViewController: NSViewController {
    override func loadView() {
        let view = NSView()
        let icon = NSImageView(image: NSImage.symbol("heart.circle", pointSize: 48) ?? NSImage())
        icon.contentTintColor = .tertiaryLabelColor
        let label = NSTextField.label(String(localized: "登录后查看你喜欢的音乐"),
                                      font: .systemFont(ofSize: 13, weight: .bold))
        let button = NSButton(title: String(localized: "登录"), target: self, action: #selector(login))
        button.bezelStyle = .push
        button.bezelColor = NativeTheme.accent
        button.keyEquivalent = ""
        let stack = NSStackView(views: [icon, label, button])
        stack.orientation = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        self.view = view
    }

    @objc private func login() { AppRouter.shared.openLogin() }
}
extension Notification.Name {
    static let sidebarWillToggle = Notification.Name("KumoneSidebarWillToggle")
}
#endif
