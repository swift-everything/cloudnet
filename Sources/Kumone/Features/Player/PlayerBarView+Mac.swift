#if os(macOS)
import AppKit
import Combine

/// A fixed-size glass capsule centred in the page column, 16pt above the
/// bottom edge over a full-width fade. Transport sits on the left, current artwork,
/// metadata and the scrubber in the centre, and library and audio controls
/// on the right.
///
///
/// Every control observes only the `@Published` value it shows, and the
/// scrubber moves layers on a progress tick — nothing here relayouts the
/// window while music plays.
@MainActor
final class PlayerBarView: FlippedView {
    private let fade = CAGradientLayer()
    private let capsule = GlassBackgroundView(shape: .capsule, strokeOpacity: 0.06)
    private var capsuleTrackingArea: NSTrackingArea?

    // Now playing
    private let artworkButton = ArtworkButton()
    var transitionSource: NSView { artworkButton }
    var transitionArtwork: NSImage? { artworkButton.thumbnail }
    private let titleView = MarqueeTextView(text: String(localized: "未在播放"), fontSize: 13, weight: .medium)
    private let vipBadge = BadgeLabel(.vip)
    private let artistLabel = NSTextField.label(AppVersionInfo.name, font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
    private let likeButton = IconButton(symbol: "heart", size: 13, help: String(localized: "喜欢"))
    private let addButton = IconButton(symbol: "rectangle.stack.badge.plus", size: 13,
                                       help: String(localized: "收藏到歌单…"))

    // Transport
    private let center = FlippedView()
    private let orderButton = IconButton(symbol: "shuffle", size: 12)
    private let trashButton = IconButton(symbol: "trash", size: 12, help: String(localized: "不喜欢，换一首"))
    private let previousButton = IconButton(symbol: "backward.fill", size: 14, help: String(localized: "上一首"))
    private let playButton = PlayPauseButton()
    private let nextButton = IconButton(symbol: "forward.fill", size: 14, help: String(localized: "下一首"))
    private let repeatButton = IconButton(symbol: "repeat", size: 12)
    private let fmMark = NSImageView()
    private let scrubber = ScrubberView()

    // Right
    private let qualityTag = BadgeLabel(.quality(""))
    private let lyricsButton = IconButton(symbol: "quote.bubble", size: 13, help: String(localized: "歌词"))
    private let desktopLyricsButton = IconButton(symbol: "inset.filled.bottomthird.square", size: 13,
                                                 help: String(localized: "桌面歌词"))
    private let queueButton = IconButton(symbol: "list.bullet", size: 13, help: String(localized: "播放队列"))
    private let routeButton = IconButton(symbol: "airplayaudio", size: 13)
    private let volumeButton = IconButton(symbol: "speaker.wave.3", size: 13, help: String(localized: "音量"))

    private var track: Track?
    private var isFM = false
    private var servedQuality: String?
    private var unblockSource: String?
    private var popover: NSPopover?
    private var bag = CancellableBag()

    private var player: PlayerService { .shared }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(fade)
        addSubview(capsule)
        let content = capsule.contentView
        for view in [artworkButton, titleView, vipBadge, artistLabel, likeButton, addButton, center, scrubber,
                     qualityTag, lyricsButton, desktopLyricsButton, queueButton, routeButton, volumeButton] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            content.addSubview(view)
        }
        for view in [orderButton, trashButton, previousButton, playButton, nextButton, repeatButton, fmMark] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            center.addSubview(view)
        }
        for button in [orderButton, trashButton, previousButton, nextButton, repeatButton, likeButton, addButton,
                       lyricsButton, desktopLyricsButton, queueButton, routeButton, volumeButton] {
            button.backgroundRadius = 13
            button.hoverFill = .contrast(0.12)
        }
        artistLabel.cell?.lineBreakMode = .byTruncatingTail
        fmMark.image = NSImage.symbol("wave.3.right.circle.fill", pointSize: 12)
        fmMark.contentTintColor = NativeTheme.accent
        fmMark.imageScaling = .scaleNone
        fmMark.toolTip = String(localized: "私人漫游中")
        routeButton.tint = .secondaryLabelColor
        routeButton.setAccessibilityLabel(String(localized: "输出设备"))
        configureActions()
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Only the capsule owns hits. Its empty spaces are opaque to the page,
    /// but the exposed page on either side of the bar remains interactive.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, alphaValue > 0.01 else { return nil }
        let local = convert(point, from: superview)
        guard capsule.frame.contains(local) else { return nil }
        return super.hitTest(point) ?? self
    }

    // Crossing the capsule edge can leave the pointer inside the *same*
    // underlying card. AppKit won't send that card another enter/exit.
    override func mouseEntered(with event: NSEvent) { HoverSync.schedule(window) }
    override func mouseExited(with event: NSEvent) { HoverSync.schedule(window) }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}

    // MARK: Actions

    private func configureActions() {
        artworkButton.onPress = { [weak self] in
            guard self?.player.hasCurrentTrack == true else { return }
            self?.player.showNowPlaying = true
        }
        likeButton.onPress = { [weak self] in
            guard let id = self?.track?.id else { return }
            Task { await AccountStore.shared.toggleLike(trackID: id) }
        }
        addButton.onPress = { [weak self] in self?.presentAddToPlaylist() }
        // An episode's line names its podcast, which a click opens (#133).
        let radioClick = NSClickGestureRecognizer(target: self, action: #selector(openRadio))
        artistLabel.addGestureRecognizer(radioClick)
        PlaybackModeMenu.order.configure(orderButton, player: player)
        trashButton.onPress = { [weak self] in self?.player.fmTrash() }
        previousButton.onPress = { [weak self] in self?.player.previous() }
        playButton.onPress = { [weak self] in self?.player.togglePlayPause() }
        nextButton.onPress = { [weak self] in self?.player.next() }
        PlaybackModeMenu.repeatMode.configure(repeatButton, player: player)
        lyricsButton.onPress = { [weak self] in
            guard let player = self?.player else { return }
            player.activePanel = player.activePanel == .lyrics ? nil : .lyrics
        }
        desktopLyricsButton.onPress = { SettingsManager.shared.showDesktopLyrics.toggle() }
        queueButton.onPress = { [weak self] in
            guard let player = self?.player else { return }
            player.activePanel = player.activePanel == .queue ? nil : .queue
        }
        routeButton.onPress = { [weak self] in self?.showOutputDevices() }
        volumeButton.onPress = { [weak self] in self?.showVolume() }
    }

    private func presentAddToPlaylist() {
        // Keeps the song it was tapped for, so the sheet can't retarget when
        // playback moves on under it.
        guard let track, let presenter = window?.contentViewController else { return }
        AddToPlaylistController.present(tracks: [track], from: presenter)
    }

    private func showOutputDevices() {
        popover = OutputDevicePanelController.present(relativeTo: routeButton, preferredEdge: .maxY)
    }

    #if DEBUG
    func debugShowOutputDevices() { showOutputDevices() }
    #endif

    private func showVolume() {
        if let popover, popover.isShown, popover.contentViewController is VolumePopoverController {
            popover.performClose(nil)
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = VolumePopoverController()
        popover.show(relativeTo: volumeButton.bounds, of: volumeButton, preferredEdge: .maxY)
        self.popover = popover
    }

    // MARK: Observation

    private func observe() {
        player.$currentTrack
            .sinkOnMain { [weak self] track in self?.apply(track: track) }
            .store(in: &bag)
        AccountStore.shared.$likedTrackIDs
            .sinkOnMain { [weak self] ids in self?.applyLiked(ids) }
            .store(in: &bag)
        player.$isPlaying
            .sinkDistinctOnMain { [weak self] playing in self?.playButton.isPlaying = playing }
            .store(in: &bag)
        player.$isBuffering
            .sinkDistinctOnMain { [weak self] buffering in self?.playButton.isBuffering = buffering }
            .store(in: &bag)
        player.$isFMMode
            .sinkDistinctOnMain { [weak self] fm in
                self?.isFM = fm
                self?.applyFM()
            }
            .store(in: &bag)
        player.$queueOrder
            .sinkDistinctOnMain { [weak self] order in
                self?.orderButton.symbolName = order.symbolName
                self?.orderButton.isActive = order != .listed
                self?.orderButton.showPlaybackMode(order.menuTitle)
            }
            .store(in: &bag)
        player.$repeatMode
            .sinkDistinctOnMain { [weak self] mode in
                self?.repeatButton.symbolName = mode == .one ? "repeat.1" : "repeat"
                self?.repeatButton.isActive = mode != .off
                self?.repeatButton.showPlaybackMode(mode.menuTitle)
            }
            .store(in: &bag)
        player.$servedQuality
            .sinkDistinctOnMain { [weak self] quality in
                self?.servedQuality = quality
                self?.applyQuality()
            }
            .store(in: &bag)
        player.$unblockSource
            .sinkDistinctOnMain { [weak self] source in
                self?.unblockSource = source
                self?.applyQuality()
            }
            .store(in: &bag)
        player.$activePanel
            .sinkDistinctOnMain { [weak self] panel in
                self?.lyricsButton.isActive = panel == .lyrics
                self?.queueButton.isActive = panel == .queue
            }
            .store(in: &bag)
        SettingsManager.shared.$showDesktopLyrics
            .sinkDistinctOnMain { [weak self] on in self?.desktopLyricsButton.isActive = on }
            .store(in: &bag)
        player.$volume
            .sinkDistinctOnMain { [weak self] volume in
                self?.volumeButton.symbolName = Self.volumeSymbol(volume)
            }
            .store(in: &bag)
        player.clock.$progress
            .sinkOnMain { [weak self] progress in self?.scrubber.progress = progress }
            .store(in: &bag)
        player.$duration
            .sinkDistinctOnMain { [weak self] duration in self?.scrubber.duration = duration }
            .store(in: &bag)
        coalescedChanges(of: AudioOutputController.shared) { [weak self] in self?.applyRoute() }
            .store(in: &bag)
        applyRoute()
    }

    private func apply(track: Track?) {
        self.track = track
        titleView.update(text: track?.name ?? String(localized: "未在播放"), fontSize: 13, weight: .medium)
        artistLabel.stringValue = "  —  " + (track?.playerSubtitle ?? AppVersionInfo.name)
        let radioName = track?.podcastRadioID != nil ? track?.album.name : nil
        artistLabel.toolTip = radioName.map { String(localized: "打开播客：\($0)") }
        vipBadge.isHidden = track?.fee != 1
        likeButton.isHidden = track == nil
        addButton.isHidden = track == nil
        artworkButton.isEnabled = track != nil
        artworkButton.url = track?.album.picUrl?.resizedImageURL(128)
        center.alphaValue = track == nil ? 0.5 : 1
        scrubber.alphaValue = center.alphaValue
        applyLiked(AccountStore.shared.likedTrackIDs)
        needsLayout = true
    }

    @objc private func openRadio() {
        guard let radioID = track?.podcastRadioID else { return }
        AppRouter.shared.open(.radio(radioID))
    }

    private func applyLiked(_ ids: Set<Int>) {
        let liked = track.map { ids.contains($0.id) } ?? false
        likeButton.symbolName = liked ? "heart.fill" : "heart"
        likeButton.isActive = liked
        let help = liked ? String(localized: "取消喜欢") : String(localized: "喜欢")
        likeButton.toolTip = help
        likeButton.setAccessibilityLabel(help)
    }

    private func applyFM() {
        orderButton.isHidden = isFM
        trashButton.isHidden = !isFM
        repeatButton.isHidden = isFM
        fmMark.isHidden = !isFM
        previousButton.isEnabled = !isFM
        queueButton.isEnabled = !isFM
        needsLayout = true
    }

    private func applyQuality() {
        if let level = servedQuality, let quality = AudioQuality(rawValue: level) {
            qualityTag.text = quality.badge
            qualityTag.toolTip = nil
        } else if let source = unblockSource {
            qualityTag.text = String(localized: "音源")
            qualityTag.toolTip = String(localized: "来自 \(source)")
        } else {
            qualityTag.text = ""
        }
        needsLayout = true
    }

    private func applyRoute() {
        let controller = AudioOutputController.shared
        routeButton.tint = controller.isRoutedAway ? NativeTheme.accent : .secondaryLabelColor
        routeButton.toolTip = String(localized: "输出设备：\(controller.currentDisplayName)")
        routeButton.setAccessibilityValue(controller.currentDisplayName)
    }

    private static func volumeSymbol(_ volume: Float) -> String {
        switch volume {
        case 0: return "speaker.slash"
        case ..<0.4: return "speaker.wave.1"
        case ..<0.75: return "speaker.wave.2"
        default: return "speaker.wave.3"
        }
    }

    // MARK: Layout

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFade()
    }

    private func updateFade() {
        let color = NSColor.windowBackgroundColor
        fade.colors = [resolvedCGColor(color.withAlphaComponent(0)), resolvedCGColor(color.withAlphaComponent(0.25))]
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = NSRect(x: 0, y: bounds.height - 50, width: bounds.width, height: 50)
        updateFade()
        CATransaction.commit()

        let width = min(700, max(0, bounds.width - 40))
        let height = Theme.Layout.playerBarHeight
        let capsuleFrame = NSRect(x: (bounds.midX - width / 2).rounded(), y: 0, width: width, height: height)
        capsule.frame = capsuleFrame
        if capsuleTrackingArea?.rect != capsuleFrame {
            if let capsuleTrackingArea { removeTrackingArea(capsuleTrackingArea) }
            let area = NSTrackingArea(rect: capsuleFrame, options: [.mouseEnteredAndExited, .activeInActiveApp],
                                      owner: self)
            addTrackingArea(area)
            capsuleTrackingArea = area
            HoverSync.schedule(window)
        }
        let inner = NSRect(x: 14, y: 0, width: max(0, width - 28), height: height)

        // Right section, laid out from the trailing edge.
        var x = inner.maxX
        for button in [volumeButton, routeButton, queueButton, desktopLyricsButton, lyricsButton] {
            x -= 26
            button.frame = NSRect(x: x, y: (height - 26) / 2, width: 26, height: 26)
            x -= 2
        }
        if track != nil {
            for button in [addButton, likeButton] {
                x -= 26
                button.frame = NSRect(x: x, y: (height - 26) / 2, width: 26, height: 26)
                x -= 2
            }
        }
        center.frame = NSRect(x: inner.minX, y: 0, width: 162, height: height)
        layoutCenter(width: center.bounds.width, height: height)

        // Keep the cover and seek track stationary when quality changes.
        let origin = center.frame.maxX + 12
        let span = max(0, x - 8 - origin)
        artworkButton.frame = NSRect(x: origin, y: (height - 38) / 2, width: 38, height: 38)
        let textX = artworkButton.frame.maxX + 10
        let textWidth = max(0, span - 48)
        scrubber.frame = NSRect(x: textX, y: height / 2 + 2, width: textWidth, height: 14)

        let vipWidth: CGFloat = vipBadge.isHidden ? 0 : 6 + vipBadge.intrinsicContentSize.width
        let titleNeeded = MarqueeTextView.textWidth(titleView.currentText, fontSize: 13, weight: .medium)
        let artistNeeded = MarqueeTextView.textWidth(artistLabel.stringValue, fontSize: 12, weight: .regular) + 8
        let tagSize = qualityTag.intrinsicContentSize
        qualityTag.isHidden = qualityTag.text.isEmpty || titleNeeded + artistNeeded + vipWidth + 6 + tagSize.width > textWidth
        let tagWidth = qualityTag.isHidden ? 0 : 6 + tagSize.width
        let available = max(0, textWidth - vipWidth - tagWidth)
        let titleWidth = min(titleNeeded, max(available * 0.58, available - artistNeeded))
        let artistWidth = min(artistNeeded, available - titleWidth)
        let start = textX + floor((available - titleWidth - artistWidth) / 2)
        let y = height / 2 - 17
        titleView.frame = NSRect(x: start, y: y, width: titleWidth, height: 17)
        if !vipBadge.isHidden {
            let size = vipBadge.intrinsicContentSize
            vipBadge.frame = NSRect(x: start + titleWidth + 6, y: y + (17 - size.height) / 2,
                                    width: size.width, height: size.height)
        }
        artistLabel.frame = NSRect(x: start + titleWidth + vipWidth, y: y + 1, width: artistWidth, height: 17)
        if !qualityTag.isHidden {
            qualityTag.frame = NSRect(x: artistLabel.frame.maxX + 6, y: y + (17 - tagSize.height) / 2,
                                      width: tagSize.width, height: tagSize.height)
        }
    }

    private func layoutCenter(width: CGFloat, height: CGFloat) {
        let top = ((height - 30) / 2).rounded()
        let rowWidth: CGFloat = 26 * 4 + 34 + 6 * 4
        var x = ((width - rowWidth) / 2).rounded()
        let iconY = top + 2
        let leading: NSView = isFM ? trashButton : orderButton
        for view in [leading, previousButton] {
            view.frame = NSRect(x: x, y: iconY, width: 26, height: 26)
            x += 26 + 6
        }
        playButton.frame = NSRect(x: x + 2, y: top, width: 30, height: 30)
        x += 34 + 6
        nextButton.frame = NSRect(x: x, y: iconY, width: 26, height: 26)
        x += 26 + 6
        repeatButton.frame = NSRect(x: x, y: iconY, width: 26, height: 26)
        fmMark.frame = repeatButton.frame
    }
}


// MARK: - Artwork button

/// 38pt cover with a hairline border and soft shadow; opens Now Playing.
private final class ArtworkButton: PressableControl {
    @objc private func openMini() { MiniPlayerWindow.toggle() }
    private let artwork = ArtworkImageView(cornerRadius: Theme.Radius.small)
    var thumbnail: NSImage? { artwork.image }
    private let shade = FlippedView()
    private let expand = NSImageView()

    var url: URL? {
        get { artwork.url }
        set { artwork.url = newValue }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        disabledOpacity = 1
        isEnabled = false
        clipsToBounds = false
        artwork.borderOpacity = 0.1
        addSubview(artwork)
        shade.wantsLayer = true
        shade.layer?.cornerCurve = .continuous
        shade.layer?.cornerRadius = Theme.Radius.small
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        shade.alphaValue = 0
        shade.setAccessibilityElement(false)
        expand.image = NSImage.symbol("arrow.down.left.and.arrow.up.right", pointSize: 18, weight: .bold)
        expand.imageScaling = .scaleNone
        expand.contentTintColor = .white
        expand.setDropShadow(opacity: 0.25, radius: 1.5, y: 0.5)
        expand.setAccessibilityElement(false)
        shade.addSubview(expand)
        addSubview(shade)
        setDropShadow(opacity: 0.2, radius: 4, y: 2)
        toolTip = String(localized: "打开播放页")
        let options = NSMenu()
        let mini = NSMenuItem(title: String(localized: "迷你播放器"), action: #selector(openMini), keyEquivalent: "")
        mini.target = self
        options.addItem(mini)
        menu = options
        setAccessibilityLabel(String(localized: "打开播放页"))
        setAccessibilityHelp(String(localized: "打开播放页"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        artwork.frame = bounds
        shade.frame = bounds
        expand.frame = shade.bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Theme.Radius.small,
                                   cornerHeight: Theme.Radius.small, transform: nil)
    }

    override func hoverDidChange() {
        animateCover()
        MacMotion.animate(duration: MacMotion.quick.duration, timing: MacMotion.quick.timing) {
            self.shade.animator().alphaValue = self.isHovering ? 1 : 0
        }
        guard let layer = expand.layer, !MacMotion.reduceMotion else { return }
        // Animate about the symbol's centre without changing AppKit's anchor
        // or its hit target. Reverse from the visible size on quick crossings.
        let scale: CGFloat = 0.58
        let inset = bounds.midX * (1 - scale)
        let small = CATransform3DScale(CATransform3DMakeTranslation(inset, inset, 0), scale, scale, 1)
        let animation = CABasicAnimation(keyPath: "transform")
        let current = layer.animation(forKey: "expand") != nil ? layer.presentation()?.transform : nil
        animation.fromValue = current ?? (isHovering ? small : CATransform3DIdentity)
        animation.toValue = isHovering ? CATransform3DIdentity : small
        animation.duration = MacMotion.quick.duration
        animation.timingFunction = MacMotion.quick.timing
        layer.add(animation, forKey: "expand")
    }

    /// Scale the cover and overlay together, leaving the hit area, press
    /// transform and neighbouring controls in their original positions.
    private func animateCover() {
        guard let layer else { return }
        let animated = !MacMotion.reduceMotion && window != nil && isEnabled
        let from = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
        let scale: CGFloat = isHovering && animated ? 42.0 / 38.0 : 1
        let offset = 1 - scale
        let centre = CATransform3DMakeTranslation(bounds.midX * offset, bounds.midY * offset, 0)
        let target = CATransform3DScale(centre, scale, scale, 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayerTransform = target
        CATransaction.commit()

        layer.removeAnimation(forKey: "coverHover")
        guard animated, !CATransform3DEqualToTransform(from, target) else { return }
        let spring = CASpringAnimation(keyPath: "sublayerTransform")
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: target)
        spring.stiffness = 625
        spring.damping = isHovering ? 20 : 36
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "coverHover")
    }
}

// MARK: - Play / pause

/// A monochrome transport symbol or a small spinner while buffering.
private final class PlayPauseButton: PressableControl {
    var isPlaying = false { didSet { if isPlaying != oldValue { update(animated: true) } } }
    var isBuffering = false { didSet { if isBuffering != oldValue { update(animated: true) } } }

    private let icon = NSImageView()
    private let spinner = NSProgressIndicator()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        layer?.cornerRadius = 15
        icon.imageScaling = .scaleNone
        icon.contentTintColor = .labelColor
        addSubview(icon)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(spinner)
        update(animated: false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        icon.frame = bounds
        let side: CGFloat = 16 * 0.7 / 0.7
        spinner.frame = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
    }

    override func hoverDidChange() {
        MacMotion.animate(duration: MacMotion.quick.duration, timing: MacMotion.quick.timing) {
            self.layer?.backgroundColor = self.resolvedCGColor(.contrast(self.isHovering ? 0.12 : 0))
        }
    }

    private func update(animated: Bool) {
        let spinning = isBuffering && isPlaying
        if spinning {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
        icon.isHidden = spinning
        if animated, !MacMotion.reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            icon.layer?.add(fade, forKey: "symbol")
        }
        icon.image = NSImage.symbol(isPlaying ? "pause.fill" : "play.fill", pointSize: 18, weight: .bold)
        let label = isPlaying ? String(localized: "暂停") : String(localized: "播放")
        setAccessibilityLabel(label)
    }
}

// MARK: - Scrubber

/// Elapsed time, the 3.5pt track with its accent fill and a hover/drag
/// thumb, and the duration. Progress ticks only move layers.
final class ScrubberView: FlippedView, HoverSyncing {
    var progress: TimeInterval = 0 { didSet { if !isDragging { updateProgress() } } }
    var duration: TimeInterval = 0 { didSet { durationLabel.stringValue = Formatters.duration(duration); updateProgress() } }

    private let elapsedLabel = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                 color: .secondaryLabelColor)
    private let durationLabel = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                  color: .secondaryLabelColor)
    private let trackArea = FlippedView()
    private let rail = CALayer()
    private let fill = CALayer()
    private let thumb = CALayer()
    private var isHovering = false
    private var isDragging = false
    private var dragProgress: TimeInterval = 0
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for label in [elapsedLabel, durationLabel] {
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = true
            addSubview(label)
        }
        elapsedLabel.stringValue = Formatters.duration(0)
        durationLabel.stringValue = Formatters.duration(0)
        trackArea.wantsLayer = true
        addSubview(trackArea)
        trackArea.layer?.addSublayer(rail)
        trackArea.layer?.addSublayer(fill)
        trackArea.layer?.addSublayer(thumb)
        fill.backgroundColor = NativeTheme.accent.cgColor
        thumb.backgroundColor = NSColor.white.cgColor
        thumb.shadowColor = NSColor.black.cgColor
        thumb.shadowOpacity = 0.25
        thumb.shadowRadius = 1.5
        // A sublayer of a flipped view: y runs down.
        thumb.shadowOffset = CGSize(width: 0, height: 0.5)
        thumb.opacity = 0
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(String(localized: "播放进度"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        // 40pt fits an hour-long podcast episode's "62:47" (#133).
        elapsedLabel.frame = NSRect(x: 0, y: (bounds.height - 13) / 2, width: 40, height: 13)
        durationLabel.frame = NSRect(x: bounds.width - 40, y: (bounds.height - 13) / 2, width: 40, height: 13)
        trackArea.frame = NSRect(x: 40 + 6, y: 0, width: max(0, bounds.width - 2 * (40 + 6)), height: bounds.height)
        updateHoverArea()
        updateColors()
        updateProgress()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let dark = effectiveAppearance.isDark
        rail.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.15)).cgColor
    }

    private var fraction: CGFloat {
        guard duration > 0 else { return 0 }
        let value = isDragging ? dragProgress : progress
        return CGFloat(min(max(value / duration, 0), 1))
    }

    private var thumbDiameter: CGFloat { isDragging ? 12 : (isHovering ? 10 : 8) }

    private func updateProgress(animatedThumb: Bool = false) {
        let width = trackArea.bounds.width
        let midY = trackArea.bounds.height / 2
        let expanded = isDragging || (isHovering && duration > 0)
        let thickness: CGFloat = expanded ? 5 : 3.5
        CATransaction.begin()
        CATransaction.setDisableActions(!animatedThumb || MacMotion.reduceMotion)
        CATransaction.setAnimationDuration(MacMotion.quick.duration)
        rail.frame = NSRect(x: 0, y: midY - thickness / 2, width: width, height: thickness)
        rail.cornerRadius = thickness / 2
        fill.frame = NSRect(x: 0, y: rail.frame.minY, width: min(width, max(thickness, width * fraction)), height: thickness)
        fill.cornerRadius = thickness / 2
        let diameter = thumbDiameter
        thumb.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        thumb.position = CGPoint(x: width * fraction, y: midY)
        thumb.cornerRadius = diameter / 2
        thumb.opacity = expanded ? 1 : 0
        CATransaction.commit()
        let text = Formatters.duration(isDragging ? dragProgress : progress)
        if elapsedLabel.stringValue != text { elapsedLabel.stringValue = text }
        setAccessibilityValue(text)
    }

    private func updateHoverArea() {
        guard trackingArea?.rect != trackArea.frame else { return }
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: trackArea.frame, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private let preview = SeekPreview(frame: .zero)
    private func updatePreview(_ event: NSEvent) {
        preview.show(event, from: self, rail: trackArea.frame, duration: duration)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { preview.hide() }
    }
    override func mouseMoved(with event: NSEvent) { updatePreview(event) }
    override func mouseEntered(with event: NSEvent) {
        updatePreview(event)
        setHovering(HoverSync.containsHit(self, at: event.locationInWindow))
    }

    override func mouseExited(with event: NSEvent) { preview.hide(); setHovering(false) }

    func syncHover(chain: Set<ObjectIdentifier>, point: NSPoint?) {
        setHovering(chain.contains(ObjectIdentifier(self)))
    }

    private func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        if !hovering { preview.hide() }
        isHovering = hovering
        HoverSync.track(self, hovering: hovering)
        updateProgress(animatedThumb: true)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return trackArea.frame.contains(local) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let player = PlayerService.shared
        guard player.duration > 0 else { return }
        isDragging = true
        player.isScrubbing = true
        drag(to: event)
        updateProgress(animatedThumb: true)
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            drag(to: next)
            updateProgress()
            if next.type == .leftMouseUp { break }
        }
        preview.hide()
        player.seek(to: dragProgress)
        isDragging = false
        player.isScrubbing = false
        progress = dragProgress
        updateProgress(animatedThumb: true)
        HoverSync.schedule(window)
    }

    private func drag(to event: NSEvent) {
        updatePreview(event)
        let x = trackArea.convert(event.locationInWindow, from: nil).x
        let width = max(1, trackArea.bounds.width)
        dragProgress = Double(min(max(x / width, 0), 1)) * PlayerService.shared.duration
    }
}

// MARK: - Volume

/// The volume popover: a 22×110 vertical slider.
final class VolumePopoverController: NSViewController {
    override func loadView() {
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: 22 + 20, height: 110 + 24))
        let slider = VolumeSliderView(frame: NSRect(x: 10, y: 12, width: 22, height: 110))
        container.addSubview(slider)
        view = container
        preferredContentSize = container.frame.size
    }
}

private final class VolumeSliderView: FlippedView {
    private let rail = CALayer()
    private let fill = CALayer()
    private var cancellable: AnyCancellable?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.addSublayer(rail)
        layer?.addSublayer(fill)
        fill.backgroundColor = NativeTheme.accent.cgColor
        cancellable = PlayerService.shared.$volume.sinkOnMain { [weak self] volume in self?.apply(volume) }
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(String(localized: "音量"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        apply(PlayerService.shared.volume)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        apply(PlayerService.shared.volume)
    }

    private func apply(_ volume: Float) {
        let dark = effectiveAppearance.isDark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rail.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.18) : NSColor.black.withAlphaComponent(0.15)).cgColor
        let x = (bounds.width - 4) / 2
        rail.frame = NSRect(x: x, y: 0, width: 4, height: bounds.height)
        rail.cornerRadius = 2
        let height = max(4, bounds.height * CGFloat(volume))
        fill.frame = NSRect(x: x, y: bounds.height - height, width: 4, height: height)
        fill.cornerRadius = 2
        CATransaction.commit()
        setAccessibilityValue(Int(volume * 100))
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        set(from: event)
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            set(from: next)
            if next.type == .leftMouseUp { break }
        }
    }

    private func set(from event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        PlayerService.shared.volume = Float(min(max(1 - y / bounds.height, 0), 1))
    }
}
#endif
