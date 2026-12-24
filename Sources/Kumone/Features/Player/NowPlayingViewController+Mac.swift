#if os(macOS)
import AppKit
import Combine

/// The player pairs the cover and playback controls with lyrics, song comments or
/// the live queue. The three-way selector stays in the lower trailing corner.
///
/// Everything that moves per frame (lyrics wipe, scrubber, vinyl) lives on
/// layers; observers touch only the view their value drives.
@MainActor
final class NowPlayingViewController: NSViewController {
    var onOpenDestination: ((Destination) -> Void)?

    private let root = NowPlayingRootView()
    private let backdrop = NowPlayingBackdropView()

    // Left column
    private let artwork = NowPlayingArtworkView()
    private var immersiveCover = false
    private var turntable: TurntableView?
    private let titleLabel = NSTextField.label(font: .systemFont(ofSize: 17, weight: .semibold), color: .white)
    private let vipBadge = BadgeLabel(.vip)
    private let links = TrackLinksView(font: .systemFont(ofSize: 13.5), color: NSColor.white.withAlphaComponent(0.65))
    private let scrubber = NowPlayingScrubberView()
    private let transport = TransportRowView()
    private let likeButton = NowPlayingCircleButton(symbol: "star", size: 13.5, diameter: 26)
    private let moreButton = NowPlayingCircleButton(symbol: "ellipsis", size: 14.5, diameter: 26, weight: .bold)
    private let volume = NowPlayingVolumeView()
    private let windowControls = GlassBackgroundView(shape: .capsule, glassStyle: .clear)
    private let miniButton = NowPlayingCircleButton(
        symbol: "pip.enter", size: 16, diameter: 32)

    // Right column
    private let rightColumn = FlippedView()
    private let lyrics = LyricsListView(metrics: .nowPlaying)
    private let columnSwitch = RegularColumnSwitchView()
    private let lyricsOptionsGlass = GlassBackgroundView(shape: .capsule, glassStyle: .clear)
    private let lyricsOptions = LyricsOptionsButton(placement: .player)
    private var queueHost: QueuePanelViewController?
    private let sortButton = NowPlayingCircleButton(symbol: SongCommentsContent.Sort.menuSymbol, size: 13, diameter: 32)
    private let loadingIndicator = NSProgressIndicator()
    private let instrumentalView = InstrumentalView()
    private let noLyricsLabel = NSTextField.label(String(localized: "暂无歌词"), font: .systemFont(ofSize: 15),
                                                  color: NSColor.white.withAlphaComponent(0.5))
    private var commentsHost: SongCommentsViewController?
    private var commentsTrackID: Int?

    private let collapseButton = NowPlayingCircleButton(symbol: "xmark", size: 15, diameter: 32, weight: .semibold)

    private var columnPage: RegularColumnPage = .lyrics
    private var track: Track?
    private var feedLyrics: ParsedLyrics?
    private var bag = CancellableBag()

    private var player: PlayerService { .shared }
    private var settings: SettingsManager { .shared }

    override func loadView() {
        root.appearance = NSAppearance(named: .darkAqua)
        root.onCancel = { [weak self] in self?.close() }
        root.onLayout = { [weak self] in self?.layoutPage() }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        root.addSubview(backdrop)
        for subview in [artwork, titleLabel, vipBadge, links, likeButton, moreButton, scrubber, transport,
                        rightColumn, lyricsOptionsGlass, columnSwitch, windowControls, volume] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = true
            root.addSubview(subview)
        }
        titleLabel.alignment = .left
        for subview in [lyrics, instrumentalView, noLyricsLabel, loadingIndicator, sortButton]
            as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = true
            rightColumn.addSubview(subview)
        }
        noLyricsLabel.alignment = .center
        loadingIndicator.style = .spinning
        loadingIndicator.controlSize = .small
        loadingIndicator.isDisplayedWhenStopped = false
        rightColumn.wantsLayer = true

        for button in [collapseButton, miniButton] {
            button.fill = .clear
            button.hoverHighlight = 1
            windowControls.contentView.addSubview(button)
        }
        collapseButton.toolTip = String(localized: "关闭")
        miniButton.toolTip = String(localized: "迷你播放器")
        miniButton.setAccessibilityLabel(miniButton.toolTip)
        miniButton.setAccessibilityIdentifier("nowPlayingMiniPlayer")
        miniButton.onPress = { [weak self] in
            guard let window = self?.root.window else { return }
            MiniPlayerWindow.present(replacing: window)
        }
        for button in [likeButton, moreButton] {
            button.fill = .white.withAlphaComponent(0.16)
            button.hoverHighlight = 1
        }
        likeButton.activeTint = .white
        likeButton.onPress = { [weak self] in
            guard let id = self?.track?.id else { return }
            Task { await AccountStore.shared.toggleLike(trackID: id) }
        }
        moreButton.setAccessibilityLabel(String(localized: "更多"))
        moreButton.toolTip = String(localized: "更多")
        moreButton.onPress = { [weak self] in self?.showTrackMenu() }
        collapseButton.setAccessibilityLabel(String(localized: "关闭"))
        collapseButton.setAccessibilityIdentifier("chevron.down")
        collapseButton.onPress = { [weak self] in self?.close() }

        artwork.onPress = { [weak self] in self?.artworkPressed() }
        links.onOpenDestination = { [weak self] destination in self?.onOpenDestination?(destination) }
        lyricsOptionsGlass.contentView.addPinned(lyricsOptions)
        lyricsOptions.onCardClose = { [weak self] in self?.activity() }
        columnSwitch.onChange = { [weak self] page in self?.setColumnPage(page) }
        sortButton.toolTip = String(localized: "评论排序")
        sortButton.setAccessibilityLabel(String(localized: "评论排序"))
        sortButton.setAccessibilityIdentifier("songCommentsSort")
        sortButton.hoverHighlight = 1
        sortButton.isHidden = true
        sortButton.onPress = { [weak self] in
            guard let self, let host = self.commentsHost else { return }
            host.showSortMenu(from: self.sortButton)
        }


        transport.configure()
        observe()
        #if DEBUG
        NowPlayingDebugHooks.page = self
        #endif
    }


    private func close() {
        player.showNowPlaying = false
    }

    private func showTrackMenu() {
        guard let track else { return }
        let context = TrackMenuContext(
            presentAddToPlaylist: { [weak self] tracks in
                guard let self else { return }
                AddToPlaylistController.present(tracks: tracks, from: self.root.window?.contentViewController ?? self)
            },
            presentComments: { [weak self] _ in self?.setColumnPage(.comments) },
            share: { [weak self] track in self?.moreButton.presentShare(ShareLinks.url(for: track)) })
        let menu = NSMenu(trackEntries: TrackMenuBuilder.entries(for: [track], context: context))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.maxY + 4), in: moreButton)
    }

    // MARK: Observation

    private func observe() {
        // The initial presentation chooses its own visibility before the cover transition.
        settings.$idleControls.combineLatest(settings.$idleDelay).dropFirst()
            .receive(on: RunLoop.main).sinkOnMain { [weak self] _ in self?.activity() }.store(in: &bag)
        player.$currentTrack
            .sinkOnMain { [weak self] track in
                DispatchQueue.main.async { self?.apply(track: self?.player.currentTrack ?? track) }
            }
            .store(in: &bag)
        LyricsFeed.shared.$lyrics
            .sinkOnMain { [weak self] lyrics in
                self?.feedLyrics = lyrics
                self?.updateRightColumn(animated: true)
            }
            .store(in: &bag)
        player.$isPlaying
            .sinkDistinctOnMain { [weak self] playing in self?.apply(playing: playing) }
            .store(in: &bag)
        MainWindowVisibility.shared.$isVisible
            .sinkDistinctOnMain { [weak self] visible in
                self?.turntable?.isWindowVisible = visible
                self?.backdrop.isWindowVisible = visible
            }
            .store(in: &bag)
        player.clock.$progress
            .sinkOnMain { [weak self] progress in self?.scrubber.progress = progress }
            .store(in: &bag)
        player.$duration
            .sinkDistinctOnMain { [weak self] duration in self?.scrubber.duration = duration }
            .store(in: &bag)
        player.$servedQuality
            .sinkDistinctOnMain { [weak self] level in self?.scrubber.showQuality(level) }
            .store(in: &bag)
        AccountStore.shared.$likedTrackIDs
            .sinkOnMain { [weak self] ids in self?.applyLiked(ids) }
            .store(in: &bag)
        player.$isFMMode
            .sinkDistinctOnMain { [weak self] fm in
                self?.transport.isFM = fm
                self?.updateRightColumn(animated: false)
            }
            .store(in: &bag)
        player.$queueOrder
            .sinkDistinctOnMain { [weak self] order in self?.transport.apply(order: order) }
            .store(in: &bag)
        player.$repeatMode
            .sinkDistinctOnMain { [weak self] mode in self?.transport.apply(repeat: mode) }
            .store(in: &bag)
        settings.$nowPlayingMode
            .sinkDistinctOnMain { [weak self] mode in self?.apply(vinyl: mode == .vinyl) }
            .store(in: &bag)
        settings.$openAlbumOnArtworkClick
            .sinkDistinctOnMain { [weak self] _ in
                DispatchQueue.main.async { self?.updateArtworkAction() }
            }
            .store(in: &bag)
        settings.$immersiveCover
            .sinkDistinctOnMain { [weak self] enabled in
                self?.immersiveCover = enabled
                self?.root.needsLayout = true
            }.store(in: &bag)
        let artworkStore = NowPlayingArtworkStore.shared
        artworkStore.$artwork
            .sinkOnMain { [weak self] image in
                self?.artwork.setImage(image, animated: true)
                self?.root.needsLayout = true
                self?.turntable?.artwork = image
            }
            .store(in: &bag)
        settings.$immersiveBackground
            .sinkDistinctOnMain { [weak self] mix in self?.backdrop.mix = mix }
            .store(in: &bag)
        artworkStore.$gradientColors
            .sinkDistinctOnMain { [weak self] colors in self?.backdrop.apply(colors ?? .fallback, animated: true) }
            .store(in: &bag)
    }

    private func apply(track: Track?) {
        let changed = track?.id != self.track?.id
        self.track = track
        likeButton.isHidden = track == nil
        moreButton.isHidden = track == nil
        applyLiked(AccountStore.shared.likedTrackIDs)
        titleLabel.stringValue = track?.name ?? ""
        titleLabel.setAccessibilityLabel(track?.name)
        titleLabel.toolTip = track?.name
        vipBadge.isHidden = track?.fee != 1
        links.update(track: track)
        turntable?.trackID = track?.id
        updateArtworkAction()
        updateRightColumn(animated: changed)
        root.needsLayout = true
    }

    private func applyLiked(_ ids: Set<Int>) {
        let liked = track.map { ids.contains($0.id) } ?? false
        likeButton.crossfadeSymbol(to: liked ? "star.fill" : "star")
        likeButton.isActive = liked
        let label = liked ? String(localized: "取消喜欢") : String(localized: "喜欢")
        likeButton.setAccessibilityLabel(label)
        likeButton.toolTip = label
    }

    private var idleTimer: Timer?
    private var coverHoverTimer: Timer?
    private var playbackArea = CGRect.zero
    private var controlsHidden = false
    private var idleActive = false
    private var lastPointer: NSPoint?
    private var trackingControl = false
    private lazy var controls: [NSView] = [
        windowControls, volume, columnSwitch, lyricsOptionsGlass, likeButton, moreButton,
        titleLabel, vipBadge, links, scrubber, transport
    ]

    func animateBackdrop(_ animation: CAAnimation) { backdrop.layer?.add(animation, forKey: "expand") }
    var coverView: NSView? { turntable == nil ? artwork : nil }

    func coverFrame(in plane: NSView) -> CGRect {
        // A return flight can start while the cover is still sliding. Its
        // model frame already points to the destination at that point.
        let layer = artwork.layer
        let moving = layer?.animation(forKey: "coverSlide") != nil
        let frame = moving ? (layer?.presentation()?.frame ?? artwork.frame) : artwork.frame
        let inset = frame.width * (1 - artwork.currentScale) / 2
        return root.convert(frame.insetBy(dx: inset, dy: inset), to: plane)
    }

    var coverBleed: ImmersiveCover? { turntable == nil ? artwork.bleed : nil }

    func prepareCover(_ image: NSImage) {
        artwork.setImage(image, animated: false)
        artwork.finishReveal()
        placeArtwork(in: playerLayout, animated: false)
        artwork.layoutSubtreeIfNeeded()
    }

    func beginIdle() {
        idleActive = true
        lastPointer = root.window?.mouseLocationOutsideOfEventStream
        // A parked page can be reattached at the same size in a different window mode.
        layoutWindowControls()
        artworkView.layer?.removeAnimation(forKey: "coverSlide")
        // Both timed modes have the same resting state. Only their first frame differs.
        setControlsHidden(settings.idleControls == 2, animated: false)
        if !controlsHidden { activity() }
    }

    func endIdle() {
        idleActive = false
        lastPointer = nil
        trackingControl = false
        idleTimer?.invalidate()
        idleTimer = nil
        cancelCoverHover()
        // Only the traffic lights belong to the underlying window. Don't flash
        // the song info or playback buttons back on during the return flight.
        for button in windowButtons { button.alphaValue = 1 }
    }

    /// AppKit can still hit a button (or one of its children) at zero alpha.
    /// Keep visible lyrics, comments, queue rows and artwork interactive.
    func blocksInteraction(with hit: NSView) -> Bool {
        if hit === root { return controlsHidden }
        var group = hit
        while let parent = group.superview, parent !== root { group = parent }
        if group === artworkView {
            return group.alphaValue == 0 || group.layer?.animation(forKey: "coverSlide") != nil
        }
        guard controls.contains(where: { $0 === group }) else { return false }
        return controlsHidden || (group.layer?.presentation()?.opacity ?? Float(group.alphaValue)) < 0.1
    }

    func handleActivity(_ event: NSEvent) {
        guard idleActive, settings.idleControls != 0 else { return }
        switch event.type {
        case .keyDown:
            activity()
        case .leftMouseUp, .leftMouseDragged:
            guard trackingControl else { return }
            if event.type == .leftMouseUp { trackingControl = false }
            activity()
        case .mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel:
            let point = event.locationInWindow
            // AppKit may resend mouseMoved as layers or tracking areas change under a still pointer.
            if event.type == .mouseMoved, point == lastPointer { return }
            lastPointer = point
            let local = root.convert(point, from: nil)
            let overArtwork = turntable?.frame.contains(local) ?? artwork.interactionFrame.contains(local)
            if event.type == .mouseMoved, overArtwork, controlsHidden {
                // A quick pass across the cover on the way to the lyrics stays quiet.
                if coverHoverTimer == nil {
                    coverHoverTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated { self?.activity() }
                    }
                }
                return
            }
            let overControl = overArtwork || isNearControl(local)
            if event.type == .leftMouseDown { trackingControl = overControl }
            if overControl || (controlsHidden && event.type == .leftMouseDown) {
                activity()
            } else {
                cancelCoverHover()
            }
        default: break
        }
    }

    private func cancelCoverHover() {
        coverHoverTimer?.invalidate()
        coverHoverTimer = nil
    }

    func finishControlTrackingIfReleased() {
        guard trackingControl, NSEvent.pressedMouseButtons & 1 == 0 else { return }
        trackingControl = false
        activity()
    }

    private func isNearControl(_ point: NSPoint) -> Bool {
        guard root.bounds.contains(point) else { return false }
        if playbackArea.contains(point) { return true }
        // Keep the activation zones even when alpha is zero and AppKit skips hit testing.
        if point.x < windowControls.frame.minX, point.y < windowControls.frame.maxY { return true }
        let margin: CGFloat = controlsHidden ? 16 : 0
        return controls.contains {
            !$0.isHidden && $0.frame.insetBy(dx: -margin, dy: -margin).contains(point)
        }
    }

    private func activity() {
        guard idleActive else { return }
        cancelCoverHover()
        if controlsHidden { setControlsHidden(false, animated: true) }
        guard settings.idleControls > 0 else {
            idleTimer?.invalidate()
            idleTimer = nil
            return
        }
        let delay = Double(settings.idleDelay)
        if let idleTimer, idleTimer.isValid {
            idleTimer.fireDate = Date(timeIntervalSinceNow: delay)
            return
        }
        idleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.idleActive else { return }
                self.idleTimer = nil
                // Closing the settings card starts a fresh countdown.
                guard !self.lyricsOptions.isCardOpen else { return }
                if self.root.window?.attachedSheet != nil || (self.trackingControl && NSEvent.pressedMouseButtons & 1 != 0) {
                    self.activity()
                    return
                }
                self.trackingControl = false
                self.setControlsHidden(self.settings.idleControls != 0, animated: true)
            }
        }
    }

    private var windowButtons: [NSButton] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { root.window?.standardWindowButton($0) }
    }

    private func setControlsHidden(_ hidden: Bool, animated: Bool) {
        controlsHidden = hidden
        let animate = animated && !MacMotion.reduceMotion
        placeArtwork(in: playerLayout, animated: animate)
        let alpha: CGFloat = hidden ? 0 : 1
        guard animate else {
            for control in controls + windowButtons { control.alphaValue = alpha }
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            // Clear the text before the descending artwork reaches it.
            context.duration = hidden ? 0.19 : 0.25
            context.timingFunction = CAMediaTimingFunction(name: hidden ? .easeOut : .easeIn)
            for control in controls + windowButtons { control.animator().alphaValue = alpha }
        }
    }

    private func apply(playing: Bool) {
        transport.isPlaying = playing
        backdrop.isPlaying = playing
        artwork.setPlaying(playing, animated: view.window != nil)
        turntable?.isPlaying = playing
    }

    private func apply(vinyl: Bool) {
        if vinyl, turntable == nil {
            let stage = TurntableView()
            stage.onTap = { PlayerService.shared.togglePlayPause() }
            stage.onNextTrack = { PlayerService.shared.next() }
            stage.onPreviousTrack = { PlayerService.shared.previous() }
            stage.artwork = NowPlayingArtworkStore.shared.artwork
            stage.isPlaying = player.isPlaying
            stage.isWindowVisible = MainWindowVisibility.shared.isVisible
            stage.trackID = player.currentTrack?.id
            root.addSubview(stage, positioned: .above, relativeTo: artwork)
            turntable = stage
        } else if !vinyl, let stage = turntable {
            stage.removeFromSuperview()
            turntable = nil
        }
        artwork.isHidden = vinyl
        root.needsLayout = true
    }

    // MARK: Artwork

    private var artworkAlbum: AlbumRef? {
        guard settings.openAlbumOnArtworkClick, let album = track?.album, album.id > 0, !album.name.isEmpty
        else { return nil }
        return album
    }

    /// An episode's cover opens its podcast (#133), as an album cover opens the album.
    private var artworkRadioID: Int? {
        guard settings.openAlbumOnArtworkClick else { return nil }
        return track?.podcastRadioID
    }

    private func updateArtworkAction() {
        let album = artworkAlbum
        let radioID = artworkRadioID
        artwork.isClickable = album != nil || radioID != nil
        if radioID != nil, let name = track?.album.name {
            artwork.setAccessibilityLabel(String(localized: "打开播客：\(name)"))
        } else {
            artwork.setAccessibilityLabel(album.map { String(localized: "打开专辑：\($0.name)") })
        }
    }

    private func artworkPressed() {
        if let radioID = artworkRadioID {
            onOpenDestination?(.radio(radioID))
            return
        }
        guard let album = artworkAlbum else { return }
        onOpenDestination?(.album(album.id))
    }

    // MARK: Right column

    /// Lyrics are loading (keep the column) or there are some.
    private var hasLyricsColumn: Bool {
        guard let feedLyrics else { return true }
        return !feedLyrics.isEmpty || feedLyrics.isInstrumental
    }

    private var commentsTrack: Track? {
        // `SongCommentsMenuButton.isAvailable(for:)`: a catalogue song, not
        // a cloud upload.
        guard let track, track.id > 0, !track.isCloud else { return nil }
        return track
    }

    private var hasRightColumn: Bool { hasLyricsColumn || commentsTrack != nil || columnPage == .queue }

    private enum RightContent: Equatable {
        case lyrics, instrumental, loading, comments, queue, none
    }

    private var rightContent: RightContent {
        if columnPage == .queue { return .queue }
        if columnPage == .comments, commentsTrack != nil { return .comments }
        if hasLyricsColumn {
            if let feedLyrics, !feedLyrics.isEmpty { return .lyrics }
            if feedLyrics?.isInstrumental == true { return .instrumental }
            return .loading
        }
        return .none
    }

    var isShowingLyrics: Bool { rightContent == .lyrics }

    private func setColumnPage(_ page: RegularColumnPage) {
        columnPage = page
        activity()
        updateRightColumn(animated: true)
    }

    private func updateRightColumn(animated: Bool) {
        guard isViewLoaded else { return }
        if (columnPage == .comments && commentsTrack == nil) || (columnPage == .queue && transport.isFM) {
            columnPage = .lyrics
        }
        let content = rightContent
        columnSwitch.update(selection: columnPage, comments: commentsTrack != nil, queue: !transport.isFM)

        if content == .queue, queueHost == nil {
            let host = QueuePanelViewController(style: .embedded)
            addChild(host)
            rightColumn.addSubview(host.view, positioned: .below, relativeTo: sortButton)
            queueHost = host
            fadeIn(host.view, animated: animated)
        } else if content != .queue, let host = queueHost {
            host.view.removeFromSuperview()
            host.removeFromParent()
            queueHost = nil
        }
        if content == .comments, let track = commentsTrack {
            if commentsHost == nil || commentsTrackID != track.id {
                removeComments()
                let host = SongCommentsViewController(track: track, style: .embedded)
                sortButton.isHidden = false
                host.onRepliesVisibilityChange = { [weak self] showing in
                    self?.sortButton.isHidden = showing
                }
                host.view.setAccessibilityIdentifier("regularNowPlayingComments")
                addChild(host)
                rightColumn.addSubview(host.view, positioned: .below, relativeTo: sortButton)
                commentsHost = host
                commentsTrackID = track.id
                fadeIn(host.view, animated: animated)
            }
            commentsHost?.isActive = true
        } else {
            removeComments()
        }
        let views: [(NSView, Bool)] = [
            (lyrics, content == .lyrics),
            (instrumentalView, content == .instrumental),
            (noLyricsLabel, content == .none && hasRightColumn),
        ]
        for (view, visible) in views where view.isHidden == visible {
            view.isHidden = !visible
            if visible {
                if view === lyrics { lyrics.adoptActive() }
                fadeIn(view, animated: animated)
            }
        }
        if content == .loading {
            loadingIndicator.startAnimation(nil)
        } else {
            loadingIndicator.stopAnimation(nil)
        }
        root.needsLayout = true
    }

    private func removeComments() {
        guard let host = commentsHost else { return }
        sortButton.isHidden = true
        host.view.removeFromSuperview()
        host.removeFromParent()
        commentsHost = nil
        commentsTrackID = nil
    }

    private func fadeIn(_ view: NSView, animated: Bool) {
        guard animated, !MacMotion.reduceMotion, view.window != nil else { return }
        view.wantsLayer = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        view.layer?.add(fade, forKey: "fadeIn")
    }

    // MARK: Layout

    private var playerLayout: ImmersivePlayerLayout {
        ImmersivePlayerLayout(size: root.bounds.size, hasColumn: hasRightColumn, vinyl: turntable != nil)
    }

    private var artworkView: NSView {
        if let turntable { return turntable }
        return artwork
    }

    private func placeArtwork(in layout: ImmersivePlayerLayout, animated: Bool) {
        let art = artworkView
        let slot = controlsHidden ? layout.idleArtwork : layout.artwork
        artwork.interactionFrame = slot
        let expanded = immersiveCover && artwork.hasImage && turntable == nil && !root.bounds.isEmpty
        artwork.bleed = expanded ? ImmersiveCover(layout: layout, size: root.bounds.size,
                                                hasColumn: hasRightColumn, controlsHidden: controlsHidden) : nil
        let target = artwork.bleed?.frame ?? slot
        guard art.frame != target else { return }
        let layer = art.layer
        let start = layer?.presentation()?.position.y ?? layer?.position.y
        layer?.removeAnimation(forKey: "coverSlide")
        art.frame = target
        guard animated, let layer, let start else { return }
        let slide = CABasicAnimation(keyPath: "position.y")
        slide.fromValue = start
        slide.toValue = layer.position.y
        slide.duration = controlsHidden ? 0.42 : 0.32
        slide.timingFunction = controlsHidden
            ? CAMediaTimingFunction(controlPoints: 0.56, 0, 0.24, 1)
            : CAMediaTimingFunction(controlPoints: 0.16, 0.84, 0.26, 1)
        layer.add(slide, forKey: "coverSlide")
    }

    func layoutWindowControls() {
        let fullScreen = (root.window as? MainAppWindow)?.fullScreenForLayout
            ?? (root.window?.styleMask.contains(.fullScreen) == true)
        // Leave the window's traffic lights accessible when playing in a window.
        windowControls.frame = NSRect(x: fullScreen ? 8 : 100, y: 8, width: 76, height: 36)
        collapseButton.frame = NSRect(x: 4, y: 2, width: 32, height: 32)
        miniButton.frame = NSRect(x: 39, y: 2, width: 32, height: 32)
    }

    private func layoutPage() {
        let bounds = root.bounds
        backdrop.frame = bounds
        layoutWindowControls()
        let volumeSize = volume.intrinsicContentSize
        volume.frame = NSRect(origin: CGPoint(x: bounds.width - volumeSize.width - 8, y: 8), size: volumeSize)
        let size = columnSwitch.intrinsicContentSize
        let trailing = bounds.width - 10
        let controlsY = bounds.height - 29
        columnSwitch.frame = NSRect(x: trailing - size.width, y: controlsY - size.height / 2,
                                    width: size.width, height: size.height)
        let edge = columnSwitch.isHidden ? trailing : columnSwitch.frame.minX - 8
        let side = lyricsOptions.diameter
        lyricsOptionsGlass.frame = NSRect(x: edge - side, y: controlsY - side / 2, width: side, height: side)

        let layout = playerLayout
        playbackArea = CGRect(x: layout.metadata.minX - 16, y: layout.artwork.maxY,
                              width: layout.metadata.width + 32, height: layout.transport.maxY + 16 - layout.artwork.maxY)
        backdrop.setLayout(layout, hasColumn: hasRightColumn)
        turntable?.discSize = layout.discSize
        placeArtwork(in: layout, animated: false)
        let info = layout.metadata
        let buttonY = info.midY - 13
        moreButton.frame = NSRect(x: info.maxX - 26, y: buttonY, width: 26, height: 26)
        likeButton.frame = NSRect(x: moreButton.frame.minX - 34, y: buttonY, width: 26, height: 26)
        let textWidth = max(0, likeButton.frame.minX - info.minX - 10)
        let badge = vipBadge.isHidden ? .zero : vipBadge.intrinsicContentSize
        let titleWidth = min(titleLabel.textSize.width, max(0, textWidth - (vipBadge.isHidden ? 0 : badge.width + 6)))
        let titleY = links.subviews.isEmpty ? info.midY - 11 : info.minY
        titleLabel.frame = NSRect(x: info.minX, y: titleY, width: titleWidth, height: 22)
        vipBadge.frame = NSRect(x: titleLabel.frame.maxX + 6, y: (titleLabel.frame.midY - badge.height / 2).rounded(),
                                width: badge.width, height: badge.height)
        links.frame = NSRect(x: info.minX, y: info.minY + 21, width: textWidth, height: links.lineHeight)
        scrubber.frame = layout.scrubber
        transport.frame = layout.transport

        rightColumn.isHidden = !hasRightColumn
        rightColumn.frame = layout.column
        let area = rightColumn.bounds
        lyrics.frame = area
        instrumentalView.frame = area
        let labelHeight = noLyricsLabel.textSize.height
        noLyricsLabel.frame = NSRect(x: 0, y: ((area.height - labelHeight) / 2).rounded(),
                                     width: area.width, height: labelHeight)
        loadingIndicator.frame = NSRect(x: (area.width - 16) / 2, y: (area.height - 16) / 2, width: 16, height: 16)
        queueHost?.view.frame = area
        commentsHost?.view.frame = NSRect(x: 0, y: 40, width: area.width, height: max(0, area.height - 40))
        sortButton.frame = NSRect(x: area.width - 44, y: 4, width: 32, height: 32)
    }

    // MARK: Debug

    #if DEBUG
    var debugIdleTimer: Timer? { idleTimer }
    var debugCoverHoverTimer: Timer? { coverHoverTimer }
    var debugWindowControls: NSView { windowControls }

    var debugState: String {
        "content=\(rightContent) lyrics[\(lyrics.debugState)] vinyl=\(turntable != nil) title='\(titleLabel.stringValue)' \(titleLabel.frame) text=\(titleLabel.textSize)"
    }

    func debugSelectColumn(_ page: RegularColumnPage) {
        setColumnPage(page)
    }
    #endif
}

/// Flipped window coordinates. Cap the spread on ultrawide displays.
@MainActor
struct ImmersivePlayerLayout {
    let artwork: CGRect
    let idleArtwork: CGRect
    let metadata: CGRect
    let scrubber: CGRect
    let transport: CGRect
    let column: CGRect
    let discSize: CGFloat

    init(size: CGSize, hasColumn: Bool, vinyl: Bool) {
        let spread = min(size.width, 1760)
        let center = size.width / 2 - (hasColumn ? spread * 0.25 : 0)
        // Size the control strip independently of the cover. Playing and
        // pausing change the art inside this slot without moving the buttons.
        let infoGap: CGFloat = 16, scrubberGap: CGFloat = 14, transportGap: CGFloat = 10
        let infoHeight: CGFloat = 44, transportHeight: CGFloat = 44
        let scrubberHeight = NowPlayingScrubberView.height
        let controlsHeight = infoGap + infoHeight + scrubberGap + scrubberHeight + transportGap + transportHeight
        let available = max(110, size.height - controlsHeight - 108)
        let width = min(spread * (hasColumn ? 0.368 : 0.40), size.height * 0.48, available, 510).rounded(.down)
        let disc = min(width - TurntableView.stageSize(for: 0).width,
                       available / TurntableView.stageSize(for: 1).height)
        discSize = max(0, disc.rounded(.down))
        let cover = (width * (hasColumn ? 0.76 : 0.90)).rounded()
        let art = vinyl ? TurntableView.stageSize(for: discSize) : CGSize(width: cover, height: cover)
        let slotHeight = max(width, art.height)
        // The bottom transport's hit area extends below the visible symbols.
        let midY = (size.height - controlsHeight) / 2 + 2
        let x = (center - width / 2).rounded()
        artwork = CGRect(x: (center - art.width / 2).rounded(), y: (midY - art.height / 2).rounded(),
                         width: art.width, height: art.height)
        idleArtwork = CGRect(x: artwork.minX, y: ((size.height - art.height) / 2).rounded(),
                             width: art.width, height: art.height)
        metadata = CGRect(x: x, y: (midY + slotHeight / 2).rounded() + infoGap, width: width, height: infoHeight)
        scrubber = CGRect(x: x, y: metadata.maxY + scrubberGap, width: width, height: scrubberHeight)
        transport = CGRect(x: x, y: scrubber.maxY + transportGap, width: width, height: transportHeight)
        column = CGRect(x: (size.width * 0.5).rounded(), y: 56, width: (spread * 0.452).rounded(),
                        height: max(0, size.height - 112))
    }
}

// MARK: - Root

/// The page's root: lays out on every pass, owns Esc.
private final class NowPlayingRootView: FlippedView {
    var onLayout: (() -> Void)?
    var onCancel: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityIdentifier("nowPlayingPage")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        onLayout?()
    }

    // End blank-space clicks here instead of forwarding to the window.
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

// MARK: - Backdrop

/// The cover anchors the accent colour. The two wider pools can drift behind
/// the whole page, but the shade under the text stays put.
final class NowPlayingBackdropView: NSView {
    private let wash = CAGradientLayer()
    private let glow = CAGradientLayer()
    private let lowerLight = CAGradientLayer()
    private let upperLight = CAGradientLayer()
    private let shade = CAGradientLayer()
    private var palette = ArtworkColors.fallback
    private var powerObserver: AnyCancellable?
    private var motionObserver: AnyCancellable?
    private var motionRate: Float = 0

    var isPlaying = false { didSet { updateMotion() } }
    var isWindowVisible = true { didSet { updateMotion() } }
    var mix = ImmersiveBackground() {
        didSet {
            if mix[.brightness] != oldValue[.brightness] || mix[.saturation] != oldValue[.saturation] {
                apply(palette, animated: false)
            }
            updateIntensity()
            updateMotion()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        wash.startPoint = CGPoint(x: 0.12, y: 1)
        wash.endPoint = CGPoint(x: 0.65, y: 0)
        layer?.addSublayer(wash)
        for pool in [lowerLight, upperLight, glow, shade] {
            pool.type = .radial
            pool.startPoint = CGPoint(x: 0.5, y: 0.5)
            pool.endPoint = CGPoint(x: 1, y: 1)
            pool.locations = [0, 0.36, 0.72, 1]
            layer?.addSublayer(pool)
        }
        updateIntensity()
        shade.colors = [1, 0.92, 0.41, 0].map { NSColor.black.withAlphaComponent($0).cgColor }
        apply(.fallback, animated: false)
        powerObserver = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main).sinkOnMain { [weak self] _ in self?.updateMotion() }
        motionObserver = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .sinkOnMain { [weak self] _ in self?.updateMotion() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMotion()
    }

    private func updateIntensity() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glow.opacity = Float(mix.factor(.glow)) * 0.66
        shade.opacity = Float(mix.factor(.dimming)) * 0.38
        CATransaction.commit()
    }

    /// Retime only the flow loops. Freezing layer time would also
    /// freeze artwork colour changes when skipping tracks while paused.
    private func updateMotion() {
        let moves = window != nil && isWindowVisible && isPlaying && !MacMotion.reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled
        let rate = moves ? Float(mix.factor(.speed)) : 0
        guard rate != motionRate else { return }
        motionRate = rate
        for pool in [glow, lowerLight, upperLight] {
            guard let drift = pool.animation(forKey: "drift")?.copy() as? CAKeyframeAnimation else { continue }
            install(drift, on: pool)
        }
    }

    /// Preserve phase across pauses, speed changes and window resizes.
    private func install(_ drift: CAKeyframeAnimation, on pool: CALayer) {
        let now = pool.convertTime(CACurrentMediaTime(), from: nil)
        if let old = pool.animation(forKey: "drift") {
            drift.timeOffset = old.timeOffset + (now - old.beginTime) * Double(old.speed)
        }
        drift.beginTime = now
        drift.speed = motionRate
        pool.add(drift, forKey: "drift")
    }

    /// Scale travel with the size of each radial gradient. Vary its shape
    /// and direction without pulsing its opacity or animating the text shade.
    private func flow(_ pool: CALayer, travel: CGSize, period: Double, phase: CGFloat) {
        let drift = CAKeyframeAnimation(keyPath: "transform")
        let steps = 48
        drift.values = (0...steps).map { index -> NSValue in
            let t = 2 * CGFloat.pi * CGFloat(index) / CGFloat(steps) + phase
            let x = travel.width * (0.84 * sin(t) + 0.16 * sin(2 * t))
            let y = travel.height * (0.76 * cos(t) + 0.24 * sin(2 * t))
            let stretch = 0.17 * sin(2 * t + phase)
            var transform = CATransform3DMakeTranslation(x, y, 0)
            transform = CATransform3DRotate(transform, 0.48 * sin(t - phase), 0, 0, 1)
            transform = CATransform3DScale(transform, 1 + stretch, 1 - stretch, 1)
            return NSValue(caTransform3D: transform)
        }
        drift.duration = period
        drift.repeatCount = .infinity
        install(drift, on: pool)
    }

    /// The layout uses a top-left origin and this layer uses a bottom-left origin.
    func setLayout(_ layout: ImmersivePlayerLayout, hasColumn: Bool) {
        let width = bounds.width, height = bounds.height
        guard width > 0, height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        wash.frame = bounds
        func place(_ pool: CALayer, at x: CGFloat, _ y: CGFloat, radiusX: CGFloat, radiusY: CGFloat,
                   travelX: CGFloat, travelY: CGFloat, period: Double, phase: CGFloat) {
            let size = CGSize(width: 2 * radiusX, height: 2 * radiusY)
            pool.position = CGPoint(x: x, y: height - y)
            guard pool.bounds.size != size || pool.animation(forKey: "drift") == nil else { return }
            pool.bounds = CGRect(origin: .zero, size: size)
            flow(pool, travel: CGSize(width: radiusX * travelX, height: radiusY * travelY),
                 period: period, phase: phase)
        }
        let art = layout.artwork
        let radius = max(art.width * 1.43, min(width, height) * 0.52)
        place(glow, at: art.midX, art.midY - art.height * 0.12, radiusX: radius, radiusY: radius * 0.93,
              travelX: 0.38, travelY: 0.28, period: 18, phase: 0.35)
        place(lowerLight, at: width * 0.33, height * 0.81, radiusX: width * 0.51, radiusY: height * 0.54,
              travelX: -0.56, travelY: 0.38, period: 23, phase: 2.6)
        place(upperLight, at: width * 0.65, height * 0.06, radiusX: width * 0.56, radiusY: height * 0.48,
              travelX: 0.52, travelY: 0.32, period: 29, phase: -1.2)
        shade.isHidden = !hasColumn
        shade.bounds = CGRect(x: 0, y: 0, width: layout.column.width * 2.24, height: height * 1.46)
        shade.position = CGPoint(x: layout.column.midX, y: height - layout.column.midY)
    }

    func apply(_ colors: ArtworkColors, animated: Bool) {
        palette = colors
        let main = colors.primaryColor, accent = colors.secondaryColor
        func tone(_ color: NSColor, _ saturation: CGFloat, _ brightness: CGFloat) -> NSColor {
            .sRGB(hue: color.hueComponent,
                  saturation: min(0.92, color.saturationComponent * saturation * mix.factor(.saturation)),
                  brightness: min(1, brightness * (0.75 + 0.25 * color.brightnessComponent) * mix.factor(.brightness)))
        }
        func fade(_ color: NSColor, strength: CGFloat) -> [CGColor] {
            [1, 0.78, 0.24, 0].map { color.withAlphaComponent($0 * strength).cgColor }
        }
        func set(_ pool: CAGradientLayer, _ stops: [CGColor]) {
            if animated, window != nil, !MacMotion.reduceMotion {
                let change = CABasicAnimation(keyPath: "colors")
                change.fromValue = pool.presentation()?.colors ?? pool.colors
                change.toValue = stops
                change.duration = 1.5
                change.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pool.add(change, forKey: "colors")
            } else {
                pool.removeAnimation(forKey: "colors")
            }
            pool.colors = stops
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        set(wash, [tone(main, 0.73, 0.58).cgColor, tone(main, 0.88, 0.50).cgColor, tone(main, 0.85, 0.38).cgColor])
        set(glow, fade(tone(accent, 0.57, 1), strength: 1))
        set(lowerLight, fade(tone(main, 1.08, 0.80), strength: 0.68))
        set(upperLight, fade(tone(main, 0.40, 0.95), strength: 0.58))
        CATransaction.commit()
    }
}

// MARK: - Artwork

/// The artwork recedes on pause and springs back when playback starts.
private final class NowPlayingArtworkView: PressableControl {
    private let pausedScale: CGFloat = 0.96
    var currentScale: CGFloat { isPlaying || bleed != nil ? 1 : pausedScale }
    var hasImage: Bool { image != nil }
    var interactionFrame: CGRect = .zero
    var bleed: ImmersiveCover? {
        didSet {
            guard bleed != oldValue else { return }
            needsLayout = true
            if (bleed == nil) != (oldValue == nil) {
                stage.layer?.removeAnimation(forKey: "breath")
                layer?.removeAnimation(forKey: "coverSlide")
            }
        }
    }
    var isClickable = false { didSet { setAccessibilityElement(isClickable) } }

    private let stage = NSView()
    private let clip = CALayer()
    private var appliedBleed: ImmersiveCover?
    private let imageLayer = CALayer()
    private let glyph = NSImageView()
    private var isPlaying = true
    private var image: NSImage?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pressScale = 1
        pressedOpacity = 0.85
        stage.wantsLayer = true
        addSubview(stage)
        stage.setDropShadow(opacity: 0.24, radius: 20, y: 10)
        guard let stageLayer = stage.layer else { return }
        clip.masksToBounds = true
        clip.cornerRadius = 10
        clip.cornerCurve = .continuous
        clip.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        imageLayer.contentsGravity = .resizeAspectFill
        stageLayer.addSublayer(clip)
        clip.addSublayer(imageLayer)
        glyph.image = NSImage.symbol("music.note", pointSize: 48, weight: .light)
        glyph.contentTintColor = NSColor.white.withAlphaComponent(0.3)
        glyph.imageScaling = .scaleNone
        stage.addSubview(glyph)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        isClickable && interactionFrame.contains(point) ? super.hitTest(point) : nil
    }

    override func layout() {
        super.layout()
        stage.frame = bounds
        glyph.frame = stage.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.frame = stage.bounds
        clip.cornerRadius = bleed == nil ? 10 : 0
        clip.backgroundColor = bleed == nil ? NSColor.white.withAlphaComponent(0.06).cgColor : nil
        if appliedBleed != bleed {
            let mask = bleed?.mask()
            if let previous = clip.mask, let mask, previous.bounds == mask.bounds, !MacMotion.reduceMotion {
                let change = CABasicAnimation(keyPath: "locations")
                change.fromValue = (previous.mask?.presentation() as? CAGradientLayer)?.locations
                    ?? (previous.mask as? CAGradientLayer)?.locations
                change.toValue = (mask.mask as? CAGradientLayer)?.locations
                change.duration = 0.32
                change.timingFunction = MacMotion.standard.timing
                mask.mask?.add(change, forKey: "controlShade")
            }
            clip.mask = mask
            appliedBleed = bleed
        }
        imageLayer.frame = clip.bounds
        stage.layer?.shadowOpacity = bleed == nil ? 0.24 : 0
        stage.layer?.shadowPath = bleed == nil
            ? CGPath(roundedRect: stage.bounds, cornerWidth: 10, cornerHeight: 10, transform: nil) : nil
        imageLayer.contentsScale = window?.backingScaleFactor ?? 2
        stage.layer?.transform = transform(currentScale)
        CATransaction.commit()
    }

    func finishReveal() { imageLayer.removeAnimation(forKey: "reveal") }

    func setImage(_ image: NSImage?, animated: Bool) {
        guard image !== self.image else { return }
        let appearing = self.image == nil && image != nil
        self.image = image
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated, appearing, !MacMotion.reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.25
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            imageLayer.add(fade, forKey: "reveal")
        }
        imageLayer.contents = image
        CATransaction.commit()
        glyph.isHidden = image != nil
    }

    /// Scale about the centre: AppKit anchors the layer at its origin.
    private func transform(_ scale: CGFloat) -> CATransform3D {
        let width = stage.bounds.width, height = stage.bounds.height
        var transform = CATransform3DMakeTranslation(width / 2, height / 2, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -width / 2, -height / 2, 0)
    }

    func setPlaying(_ playing: Bool, animated: Bool) {
        guard playing != isPlaying else { return }
        isPlaying = playing
        guard let layer = stage.layer, !stage.bounds.isEmpty else { return }
        guard bleed == nil else { return }
        let target = transform(currentScale)
        let from = layer.presentation()?.transform ?? layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = target
        CATransaction.commit()
        guard animated, !MacMotion.reduceMotion else { return }
        // `AppAnimation.bouncy`: spring(response 0.4, damping 0.6).
        let spring = CASpringAnimation(keyPath: "transform")
        spring.stiffness = 246.7
        spring.damping = 18.85
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: target)
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "breath")
    }
}

// MARK: - Transport

/// Playback stays centred, with the two mode buttons at the outer edges.
@MainActor
final class TransportRowView: FlippedView {
    var isPlaying = false { didSet { playButton.isPlaying = isPlaying } }
    var isFM = false { didSet { if isFM != oldValue { needsLayout = true; applyFM() } } }

    private let orderButton = NowPlayingCircleButton(symbol: "shuffle", size: 16, diameter: 30, weight: .semibold)
    private let trashButton = NowPlayingCircleButton(symbol: "trash", size: 14)
    private let previousButton = NowPlayingCircleButton(symbol: "backward.fill", size: 21, weight: .semibold)
    private let playButton = NowPlayingPlayButton()
    private let nextButton = NowPlayingCircleButton(symbol: "forward.fill", size: 21, weight: .semibold)
    private let repeatButton = NowPlayingCircleButton(symbol: "repeat", size: 16, diameter: 30, weight: .semibold)
    private let fmMark = NSImageView()

    func configure() {
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier("nowPlayingTransport")
        for button in [orderButton, trashButton, previousButton, playButton, nextButton, repeatButton] as [NowPlayingCircleButton] {
            button.fill = .clear
            button.hoverHighlight = 1
            button.activeTint = .white
            addSubview(button)
        }
        addSubview(fmMark)
        fmMark.image = NSImage.symbol("wave.3.right.circle.fill", pointSize: 15)
        fmMark.contentTintColor = NSColor.white.withAlphaComponent(0.5)
        fmMark.imageScaling = .scaleNone
        let player = PlayerService.shared
        PlaybackModeMenu.order.configure(orderButton, player: player)
        trashButton.onPress = { player.fmTrash() }
        trashButton.setAccessibilityLabel(String(localized: "不喜欢"))
        previousButton.onPress = { player.previous() }
        previousButton.setAccessibilityLabel(String(localized: "上一首"))
        playButton.onPress = { player.togglePlayPause() }
        nextButton.onPress = { player.next() }
        nextButton.setAccessibilityLabel(String(localized: "下一首"))
        PlaybackModeMenu.repeatMode.configure(repeatButton, player: player)
        applyFM()
    }

    private var isMiniPlayer = false

    /// Reuse the immersive controls with dark glyphs on the empty mini player's light surface.
    func styleForMiniPlayer(hasTrack: Bool, overArtwork: Bool) {
        if !isMiniPlayer {
            isMiniPlayer = true
            playButton.symbolSize = 30
            needsLayout = true
        }
        let tint: NSColor = overArtwork ? .white : .black.withAlphaComponent(hasTrack ? 0.85 : 0.49)
        for button in [orderButton, trashButton, previousButton, playButton, nextButton, repeatButton] as [NowPlayingCircleButton] {
            button.tint = tint
            button.activeTint = overArtwork ? .white : .black
        }
        fmMark.contentTintColor = tint.withAlphaComponent(0.55)
    }

    func apply(order: QueueOrder) {
        orderButton.symbolName = order.symbolName
        orderButton.isActive = order != .listed
        orderButton.fill = order == .listed ? .clear : .white.withAlphaComponent(0.18)
        orderButton.showPlaybackMode(order.menuTitle)
    }

    func apply(repeat mode: RepeatMode) {
        repeatButton.symbolName = mode == .one ? "repeat.1" : "repeat"
        repeatButton.isActive = mode != .off
        repeatButton.fill = mode == .off ? .clear : .white.withAlphaComponent(0.18)
        repeatButton.showPlaybackMode(mode.menuTitle)
    }

    private func applyFM() {
        orderButton.isHidden = isFM
        previousButton.isHidden = isFM
        repeatButton.isHidden = isFM
        trashButton.isHidden = !isFM
        fmMark.isHidden = !isFM
    }

    override func layout() {
        super.layout()
        let mid = bounds.midX
        let step = bounds.width * (isMiniPlayer ? 0.204 : 87.0 / 360.0)
        func place(_ button: NSView, at x: CGFloat, side: CGFloat = 40) {
            button.frame = NSRect(x: (x - side / 2).rounded(), y: (bounds.midY - side / 2).rounded(),
                                  width: side, height: side)
        }
        place(orderButton, at: orderButton.diameter / 2, side: orderButton.diameter)
        place(previousButton, at: mid - step)
        place(trashButton, at: mid - step)
        place(playButton, at: mid, side: 44)
        place(nextButton, at: mid + step)
        place(repeatButton, at: bounds.width - repeatButton.diameter / 2, side: repeatButton.diameter)
        place(fmMark, at: bounds.width - 20)
    }
}

// MARK: - Instrumental

/// 纯音乐，请欣赏 under a light three-note glyph.
private final class InstrumentalView: FlippedView {
    private let icon = NSImageView()
    private let label = NSTextField.label(String(localized: "纯音乐，请欣赏"), font: .systemFont(ofSize: 15),
                                          color: NSColor.white.withAlphaComponent(0.6))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.image = NSImage.symbol("music.quarternote.3", pointSize: 36, weight: .light)
        icon.contentTintColor = NSColor.white.withAlphaComponent(0.4)
        icon.imageScaling = .scaleNone
        label.translatesAutoresizingMaskIntoConstraints = true
        label.alignment = .center
        addSubview(icon)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let iconSize = icon.image?.size ?? NSSize(width: 40, height: 40)
        let labelHeight = label.textSize.height
        let total = iconSize.height + 10 + labelHeight
        let top = ((bounds.height - total) / 2).rounded()
        icon.frame = NSRect(x: 0, y: top, width: bounds.width, height: iconSize.height)
        label.frame = NSRect(x: 0, y: top + iconSize.height + 10, width: bounds.width, height: labelHeight)
    }
}
#endif

#if DEBUG && os(macOS)
// MARK: - Debug hooks

/// `np:<command>` for `MacShellDebugHooks` (KUMONE_DEBUG_HOOKS=1):
/// `np:demo:<lines>` shows generated lyrics (verbatim words, translations,
/// romaji, furigana, a wrapping line) following the clock, `np:demo-unsynced`,
/// `np:demo-off`; `np:active:<index>` moves the highlight; `np:mode:vinyl|classic`;
/// `np:column:lyrics|comments|queue` switches the right column;
/// `np:scale:<0.8…1.6>`; `np:play:<song ids>` (muted); `np:toggle`; `np:annotation:off|romaji|furigana`;
/// `np:translation:on|off`; `np:time:<seconds>` (paused playhead); `np:esc`; `np:verbatim:on|off`; `np:state` prints the page's state; frame pacing of
/// every open / close is printed as `PACING …`.
@MainActor
enum NowPlayingDebugHooks {
    static weak var page: NowPlayingViewController?

    static func run(_ arguments: [String]) {
        let settings = SettingsManager.shared
        switch arguments.first {
        case "demo":
            LyricsFeed.shared.debugOverride(demoLyrics(count: Int(arguments.dropFirst().first ?? "") ?? 80))
        case "demo-unsynced":
            var lyrics = demoLyrics(count: 30)
            lyrics.isSynced = false
            lyrics.lines = lyrics.lines.map {
                LyricLine(id: $0.id, time: 0, end: 0, text: $0.text, translation: $0.translation)
            }
            LyricsFeed.shared.debugOverride(lyrics)
        case "demo-off":
            LyricsFeed.shared.debugOverride(nil)
        case "active":
            LyricsFeed.shared.debugSetActive(arguments.dropFirst().first.flatMap { Int($0) })
        case "mode":
            settings.nowPlayingMode = arguments.last == "vinyl" ? .vinyl : .classic
        case "column":
            switch arguments.last {
            case "comments": page?.debugSelectColumn(.comments)
            case "queue": page?.debugSelectColumn(.queue)
            default: page?.debugSelectColumn(.lyrics)
            }
        case "scale":
            if let value = arguments.dropFirst().first.flatMap(Double.init) { settings.lyricsFontScale = value }
        case "play":
            // np:play:<id,id,…> — muted, so a test instance stays silent.
            let ids = (arguments.dropFirst().first ?? "").split(separator: ",").compactMap { Int($0) }
            PlayerService.shared.volume = 0
            Task { @MainActor in
                guard let songs = try? await MusicAPI.songDetails(ids: ids).songs, !songs.isEmpty else {
                    print("NPPLAY failed")
                    return
                }
                PlayerService.shared.play(tracks: songs, source: .none)
            }
        case "toggle":
            PlayerService.shared.togglePlayPause()
        case "time":
            // Moves the (paused) playhead, so a demo's cursor and wipe follow.
            if let seconds = arguments.dropFirst().first.flatMap(Double.init) {
                PlayerService.shared.progress = seconds
            }
        case "esc":
            let window = AppDelegate.shared?.mainWindow
            print("NPESC firstResponder=\(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
            window?.firstResponder?.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
        case "annotation":
            settings.lyricsAnnotation = LyricsAnnotation(rawValue: arguments.last ?? "") ?? .off
        case "translation":
            settings.showLyricsTranslation = arguments.last == "on"
        case "verbatim":
            settings.verbatimLyrics = arguments.last == "on"
        case "state":
            print("NPSTATE show=\(PlayerService.shared.showNowPlaying) onScreen=\(MainWindowVisibility.shared.isOnScreen) visible=\(MainWindowVisibility.shared.isVisible) \(page?.debugState ?? "no page")")
            fflush(stdout)
        default:
            break
        }
    }

    private static func demoLyrics(count: Int) -> ParsedLyrics {
        let samples: [(String, String?, String?, [RubySegment]?)] = [
            ("夜空に光る星を数えて", "Counting the stars that shine in the night sky", "yozora ni hikaru hoshi wo kazoete",
             [RubySegment("夜空", ruby: "よぞら"), RubySegment("に"), RubySegment("光", ruby: "ひか"),
              RubySegment("る"), RubySegment("星", ruby: "ほし"), RubySegment("を"),
              RubySegment("数", ruby: "かぞ"), RubySegment("えて")]),
            ("我还记得那年夏天的风", "I still remember that summer wind", nil, nil),
            ("Hold me close and never let me go", nil, nil, nil),
            ("这是一句特别特别长的歌词，用来检查换行以后高度是否正确，以及逐字高亮是否跟着第二行走下去", "A very long line that wraps", nil, nil),
            ("", nil, nil, nil),
            ("城市的灯火一盏一盏亮起", nil, nil, nil),
        ]
        var lines: [LyricLine] = []
        for index in 0..<max(count, 1) {
            let sample = samples[index % samples.count]
            let start = Double(index) * 4
            let characters = Array(sample.0)
            let per = characters.isEmpty ? 0 : 3.2 / Double(characters.count)
            let words = characters.enumerated().map { offset, character in
                LyricWord(text: String(character), start: start + Double(offset) * per, duration: per)
            }
            lines.append(LyricLine(id: index, time: start, end: start + 3.6, text: sample.0,
                                   translation: sample.1, romaji: sample.2, furigana: sample.3,
                                   words: words.isEmpty ? nil : words))
        }
        var lyrics = ParsedLyrics()
        lyrics.lines = lines
        lyrics.contributor = AppVersionInfo.name
        return lyrics
    }
}

/// Logs the frame cadence of the now-playing page's open / close animation:
/// a display link on the page's container records every frame for the
/// animation's length; the report lists the frames seen, the longest gap
/// and how many intervals ran past 1.5 frames (dropped).
@MainActor
final class FramePacingProbe: NSObject {
    static let shared = FramePacingProbe()

    private var link: CADisplayLink?
    private var stamps: [CFTimeInterval] = []
    private var label = ""
    private var started: CFTimeInterval = 0
    private var interval: CFTimeInterval = 1.0 / 60
    /// Main-thread stalls during the measurement, sampled by a 2ms timer —
    /// usable when the display link does not tick (a locked screen).
    private var stallTimer: DispatchSourceTimer?
    private var lastBeat: CFTimeInterval = 0
    private var beats: [CFTimeInterval] = []

    private var isEnabled: Bool { ProcessInfo.processInfo.environment["KUMONE_DEBUG_HOOKS"] == "1" }

    /// Main-thread time to build (or reuse) and lay out the page before
    /// the slide starts.
    func report(build seconds: CFTimeInterval, reused: Bool) {
        guard isEnabled else { return }
        print(String(format: "PACING build %@ %.1fms", reused ? "reused" : "new", seconds * 1000))
        fflush(stdout)
    }

    func measure(_ label: String, in view: NSView, duration: TimeInterval = MacMotion.smooth.duration + 0.1) {
        guard isEnabled else { return }
        link?.invalidate()
        stamps = []
        self.label = label
        started = CACurrentMediaTime()
        let link = view.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        stallTimer?.cancel()
        beats = []
        lastBeat = started
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let now = CACurrentMediaTime()
            self.beats.append(now - self.lastBeat)
            self.lastBeat = now
        }
        timer.resume()
        stallTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in self?.report() }
    }

    @objc private func tick(_ link: CADisplayLink) {
        stamps.append(link.timestamp)
        interval = link.duration > 0 ? link.duration : interval
    }

    private func report() {
        link?.invalidate()
        link = nil
        stallTimer?.cancel()
        stallTimer = nil
        // The first beat is the work before the transaction commits (the
        // animation's clock starts then); the rest is during the motion.
        let first = (beats.first ?? 0) * 1000
        let during = beats.dropFirst()
        let worst = (during.max() ?? 0) * 1000
        let stalls = during.filter { $0 > 1.0 / 60 }.count
        print(String(format: "PACING %@ main-thread start=%.1fms longest=%.1fms stalls>16.7ms=%d sum=%.0fms",
                     label, first, worst, stalls, during.filter { $0 > 1.0 / 60 }.reduce(0, +) * 1000))
        guard stamps.count > 1 else {
            print("PACING \(label) frames=\(stamps.count)")
            fflush(stdout)
            return
        }
        let gaps = zip(stamps.dropFirst(), stamps).map { $0 - $1 }
        let longest = gaps.max() ?? 0
        let dropped = gaps.filter { $0 > interval * 1.5 }.count
        let firstFrame = (stamps[0] - started) * 1000
        print(String(format: "PACING %@ frames=%d interval=%.1fms longest=%.1fms dropped=%d firstFrameAfter=%.1fms",
                     label, stamps.count, interval * 1000, longest * 1000, dropped, firstFrame))
        fflush(stdout)
    }
}
#endif
