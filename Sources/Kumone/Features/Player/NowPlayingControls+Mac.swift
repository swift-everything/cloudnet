#if os(macOS)
// Controls shared by the immersive player and its column headers.
import Combine
import AppKit

extension NSTextField {
    /// The one-line width and height the text needs. `intrinsicContentSize`
    /// reports no width for the truncating labels `NSTextField.label` makes.
    var textSize: NSSize {
        let unbounded = NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude,
                               height: CGFloat.greatestFiniteMagnitude)
        let size = cell?.cellSize(forBounds: unbounded) ?? attributedStringValue.size()
        return NSSize(width: ceil(size.width) + 1, height: ceil(size.height))
    }
}

/// A white SF Symbol over a translucent white circle.
class NowPlayingCircleButton: PressableControl {
    var symbolName: String { didSet { if symbolName != oldValue { updateImage() } } }
    var symbolSize: CGFloat { didSet { updateImage() } }
    var tint: NSColor = .white { didSet { updateImage() } }
    var activeTint: NSColor = NativeTheme.accent { didSet { updateImage() } }
    var isActive = false { didSet { if isActive != oldValue { updateImage() } } }
    var fill: NSColor = NSColor.white.withAlphaComponent(0.1) { didSet { needsLayout = true } }
    /// Extra white over the fill while hovered (0 for none).
    var hoverHighlight: CGFloat = 0

    let diameter: CGFloat
    private let circle = CALayer()
    private let highlight = CAGradientLayer()
    private let glint = CAGradientLayer()
    private var motionArea: NSTrackingArea?
    private let imageView = NSImageView()
    private let weight: NSFont.Weight

    init(symbol: String, size: CGFloat, diameter: CGFloat = 40, weight: NSFont.Weight = .medium) {
        symbolName = symbol
        symbolSize = size
        self.diameter = diameter
        self.weight = weight
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        layer?.addSublayer(circle)
        circle.addSublayer(highlight)
        highlight.type = .radial
        highlight.colors = [0.22, 0.09, 0.045].map { NSColor.white.withAlphaComponent($0).cgColor }
        highlight.startPoint = CGPoint(x: 0.45, y: 0.25)
        highlight.endPoint = CGPoint(x: 1.15, y: 0.95)
        highlight.opacity = 0
        // The mask follows the pointer across the native symbol, so its
        // outline stays sharp at any display scale. No idle animation.
        glint.colors = [0.70, 0.78, 1, 0.80, 0.72].map { NSColor.white.withAlphaComponent($0).cgColor }
        glint.locations = [0, 0.31, 0.5, 0.69, 1]
        glint.startPoint = CGPoint(x: 0, y: 0.3)
        glint.endPoint = CGPoint(x: 1, y: 0.7)
        imageView.wantsLayer = true
        imageView.imageScaling = .scaleNone
        addSubview(imageView)
        updateImage()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: diameter, height: diameter) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let rect = CGRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2,
                          width: diameter, height: diameter)
        circle.frame = rect
        circle.cornerRadius = diameter / 2
        circle.backgroundColor = fill.cgColor
        highlight.frame = circle.bounds
        highlight.cornerRadius = diameter / 2
        imageView.frame = bounds
        glint.frame = imageView.bounds
        CATransaction.commit()
    }

    private var showsGlint: Bool {
        hoverHighlight > 0 && !MacMotion.reduceMotion
            && !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let motionArea { removeTrackingArea(motionArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInActiveApp, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        motionArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard isHovering, showsGlint, bounds.width > 0, bounds.height > 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let x = min(1, max(0, point.x / bounds.width))
        let y = min(1, max(0, point.y / bounds.height))
        let offset = (x - 0.5) * 0.72 + (y - 0.5) * 0.14
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.startPoint = CGPoint(x: x, y: y)
        highlight.endPoint = CGPoint(x: x + 0.7, y: y + 0.7)
        glint.startPoint = CGPoint(x: offset, y: 0.3)
        glint.endPoint = CGPoint(x: 1 + offset, y: 0.7)
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        // A click can arrive before mouseEntered when it activates the window.
        if isEnabled, hoverHighlight > 0 {
            setHovering(true)
            mouseMoved(with: event)
        }
        if isEnabled, showsGlint, let stops = glint.locations {
            // A brief reflection through the glyph while the button depresses.
            let reflection = CAKeyframeAnimation(keyPath: "locations")
            reflection.values = [stops, [0, 0.1, 0.22, 0.39, 1],
                                 [0, 0.63, 0.82, 0.96, 1], stops]
            reflection.keyTimes = [0, 0.18, 0.68, 1]
            reflection.duration = 0.34
            glint.add(reflection, forKey: "press")
        }
        super.mouseDown(with: event)
        HoverSync.schedule(window)
    }

    override func hoverDidChange() {
        guard hoverHighlight > 0 else { return }
        setHighlighted(isHovering)
    }

    func setHighlighted(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(MacMotion.reduceMotion ? 0 : MacMotion.quick.duration)
        highlight.opacity = on ? 1 : 0
        imageView.layer?.mask = on && showsGlint ? glint : nil
        CATransaction.commit()
    }

    private func updateImage() {
        let color = isActive ? activeTint : tint
        var configuration = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: weight)
        if #available(macOS 26.0, *), !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            // Explicitly tint every layer. Gradient mode otherwise chooses
            // multicolour variants (a red close icon and a yellow star).
            configuration = configuration.applying(.init(colorRenderingMode: .gradient))
                .applying(.init(paletteColors: [color, color, color]))
        }
        imageView.contentTintColor = color
        imageView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    /// Swaps the symbol with a short crossfade (`contentTransition(.opacity)`).
    func crossfadeSymbol(to name: String) {
        guard name != symbolName else { return }
        if !MacMotion.reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            imageView.layer?.add(fade, forKey: "symbol")
        }
        symbolName = name
    }
}

final class NowPlayingPlayButton: NowPlayingCircleButton {
    var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            crossfadeSymbol(to: isPlaying ? "pause.fill" : "play.fill")
            setAccessibilityLabel(isPlaying ? String(localized: "暂停") : String(localized: "播放"))
        }
    }

    init() {
        super.init(symbol: "play.fill", size: 27, diameter: 44, weight: .semibold)
        fill = .clear
        tint = .white
        hoverHighlight = 1
        setAccessibilityLabel(String(localized: "播放"))
    }
}

/// The output-device circle: accent while audio is routed away from the
/// default device; opens the native device popover.
@MainActor
final class NowPlayingRouteButton: NowPlayingCircleButton {
    private var popover: NSPopover?
    private var bag = CancellableBag()
    var onVisibilityChange: (() -> Void)?
    var shouldStayVisible: Bool { isActive || popover?.isShown == true }

    init(diameter: CGFloat = 40, glyphSize: CGFloat = 15) {
        super.init(symbol: "airplayaudio", size: glyphSize, diameter: diameter)
        hoverHighlight = 1
        setAccessibilityLabel(String(localized: "输出设备"))
        onPress = { [weak self] in self?.toggle() }
        coalescedChanges(of: AudioOutputController.shared) { [weak self] in self?.applyRoute() }
            .store(in: &bag)
        applyRoute()
    }

    private func applyRoute() {
        let controller = AudioOutputController.shared
        isActive = controller.isRoutedAway
        toolTip = String(localized: "输出设备：\(controller.currentDisplayName)")
        setAccessibilityValue(controller.currentDisplayName)
        onVisibilityChange?()
    }

    private func toggle() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        // Below the button (the SwiftUI popover's arrow on its top edge).
        let popover = OutputDevicePanelController.present(relativeTo: self, preferredEdge: .maxY)
        popover.appearance = NSAppearance(named: .darkAqua)
        self.popover = popover
        setHighlighted(true)
        NotificationCenter.default.addObserver(self, selector: #selector(popoverClosed),
                                               name: NSPopover.didCloseNotification, object: popover)
    }

    @objc private func popoverClosed(_ note: Notification) {
        setHighlighted(isHovering)
        popover = nil
        onVisibilityChange?()
        NotificationCenter.default.removeObserver(self, name: NSPopover.didCloseNotification, object: note.object)
    }
}

/// The slider controls Kumone's output gain only.
final class NowPlayingVolumeView: FlippedView, HoverSyncing {
    private let glass = GlassBackgroundView(shape: .capsule, glassStyle: .clear)
    private let routeGlass = GlassBackgroundView(shape: .capsule, glassStyle: .clear)
    private let route = NowPlayingRouteButton(diameter: 36, glyphSize: 16)
    private let speaker = NowPlayingCircleButton(symbol: "speaker.wave.3.fill", size: 16, diameter: 32)
    private let slider = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private var isHovering = false {
        didSet {
            guard isHovering != oldValue else { return }
            HoverSync.track(self, hovering: isHovering)
            updateRouteVisibility()
        }
    }
    private let capsuleWidth: CGFloat = 180
    private var audibleVolume: Float = 1
    private var bag = CancellableBag()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(glass)
        addSubview(routeGlass)
        routeGlass.contentView.addPinned(route)
        route.fill = .clear
        route.onVisibilityChange = { [weak self] in self?.updateRouteVisibility() }
        speaker.fill = .clear
        speaker.hoverHighlight = 1
        glass.contentView.addSubview(speaker)
        speaker.menu = NSMenu(trackEntries: [.action(.init(title: String(localized: "输出设备"),
                                                            symbol: "airplayaudio") { [weak self] in
            guard let self else { return }
            self.routeGlass.isHidden = false
            self.route.performPress()
        })])
        slider.controlSize = .regular
        slider.trackFillColor = .white
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(volumeChanged)
        slider.setAccessibilityLabel(String(localized: "音量"))
        updateRouteVisibility()
        glass.contentView.addSubview(slider)
        speaker.onPress = { [weak self] in
            guard let self else { return }
            let player = PlayerService.shared
            player.volume = player.volume > 0 ? 0 : self.audibleVolume
        }
        PlayerService.shared.$volume.sinkDistinctOnMain { [weak self] volume in
            guard let self else { return }
            if volume > 0 { self.audibleVolume = volume }
            self.slider.floatValue = volume
            switch volume {
            case ...0: self.speaker.symbolName = "speaker.slash.fill"
            case ..<0.33: self.speaker.symbolName = "speaker.wave.1.fill"
            case ..<0.67: self.speaker.symbolName = "speaker.wave.2.fill"
            default: self.speaker.symbolName = "speaker.wave.3.fill"
            }
            let label = volume == 0 ? String(localized: "取消静音") : String(localized: "静音")
            self.speaker.setAccessibilityLabel(label)
            self.speaker.toolTip = label
        }.store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func volumeChanged() {
        PlayerService.shared.volume = slider.floatValue
    }

    // Keep the slider fixed while revealing the output picker beside it.
    override var intrinsicContentSize: NSSize { NSSize(width: capsuleWidth + 8 + route.diameter, height: 36) }

    override func layout() {
        super.layout()
        routeGlass.frame = NSRect(x: 0, y: 0, width: route.diameter, height: route.diameter)
        glass.frame = NSRect(x: bounds.width - capsuleWidth, y: 0, width: capsuleWidth, height: bounds.height)
        slider.frame = NSRect(x: 15, y: 6, width: capsuleWidth - 66, height: 24)
        speaker.frame = NSRect(x: capsuleWidth - 43, y: 2, width: 32, height: 32)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .inVisibleRect,
                                                              .activeInActiveApp], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { isHovering = false }
        HoverSync.schedule(window)
    }

    func syncHover(chain: Set<ObjectIdentifier>, point: NSPoint?) {
        isHovering = chain.contains(ObjectIdentifier(self))
    }

    private func updateRouteVisibility() {
        routeGlass.isHidden = !isHovering && !route.shouldStayVisible && !NSWorkspace.shared.isVoiceOverEnabled
    }
}

// MARK: - Lyrics options

/// The player and the lyrics panel use the same card, anchored on opposite edges.
final class LyricsOptionsButton: NowPlayingCircleButton, NSPopoverDelegate {
    enum Placement { case player, panel }

    private let placement: Placement
    private var popover: NSPopover?
    var isCardOpen: Bool { popover?.isShown == true }
    var onCardClose: (() -> Void)?
    private static weak var openButton: LyricsOptionsButton?

    /// The main window handles Esc before AppKit dispatches it to its popovers.
    static func dismissCard(in window: NSWindow?) -> Bool {
        guard let window, let button = openButton, let card = button.popover,
              window === button.window || window === card.contentViewController?.view.window else { return false }
        card.performClose(nil)
        return true
    }

    init(placement: Placement) {
        let inPlayer = placement == .player
        self.placement = placement
        super.init(symbol: "slider.horizontal.3", size: inPlayer ? 15 : 13, diameter: inPlayer ? 36 : 28)
        fill = .clear
        hoverHighlight = 1
        tint = inPlayer ? .white : .secondaryLabelColor
        toolTip = inPlayer ? String(localized: "沉浸播放设置") : String(localized: "歌词设置")
        setAccessibilityLabel(toolTip)
        setAccessibilityIdentifier("lyricsOptions")
        onPress = { [weak self] in self?.toggle() }
    }

    private func toggle() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        guard window != nil, !isHiddenOrHasHiddenAncestor else { return }
        let card = NSPopover()
        card.behavior = .transient
        card.animates = !MacMotion.reduceMotion
        card.appearance = effectiveAppearance
        card.contentViewController = LyricsOptionsViewController(placement: placement)
        card.delegate = self
        popover = card
        Self.openButton = self
        card.show(relativeTo: bounds, of: self, preferredEdge: placement == .player ? .minY : .maxY)
        setHighlighted(true)
    }

    override func hoverDidChange() {
        setHighlighted(isHovering || popover?.isShown == true)
    }

    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else { return }
        if Self.openButton === self { Self.openButton = nil }
        popover = nil
        setHighlighted(isHovering)
        onCardClose?()
    }

    override func viewDidHide() {
        super.viewDidHide()
        popover?.close()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { popover?.close() }
    }
}

final class LyricsOptionsViewController: NSViewController {
    private var bag = CancellableBag()
    private let placement: LyricsOptionsButton.Placement

    init(placement: LyricsOptionsButton.Placement = .panel) {
        self.placement = placement
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let size = LyricsSizeControl()
        let stack = NSStackView(views: [size])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 10, right: 14)
        if placement == .player {
            let label = NSTextField.label(String(localized: "歌词对齐"), font: .systemFont(ofSize: 13, weight: .semibold))
            let alignment = GlassSegmentedControl(
                titles: [String(localized: "左对齐"), String(localized: "居中")],
                selected: SettingsManager.shared.immersiveLyricsCentered ? 1 : 0, controlSize: .small)
            alignment.setAccessibilityLabel(label.stringValue)
            alignment.setAccessibilityIdentifier("immersiveLyricsAlignment")
            alignment.onChange = { SettingsManager.shared.immersiveLyricsCentered = $0 == 1 }
            let row = NSStackView(views: [label, NSView(), alignment])
            row.alignment = .centerY
            row.spacing = 4
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: size.widthAnchor, constant: -10).isActive = true
            let settings = SettingsManager.shared
            func preference(_ title: String, values: [(String, Int)], key: ReferenceWritableKeyPath<SettingsManager, Int>) {
                let name = NSTextField.label(String(title), font: .systemFont(ofSize: 13, weight: .semibold))
                let picker = FormPopUp(options: values) { settings[keyPath: key] = $0 }
                picker.select(settings[keyPath: key])
                picker.setAccessibilityLabel(title)
                let line = NSStackView(views: [name, NSView(), picker])
                line.alignment = .centerY
                line.spacing = 4
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: size.widthAnchor, constant: -10).isActive = true
            }
            preference(String(localized: "控件显示"),
                       values: [(String(localized: "始终显示"), 0), (String(localized: "自动隐藏"), 1), (String(localized: "纯欣赏"), 2)], key: \.idleControls)
            preference(String(localized: "隐藏延迟"), values: [2,3,5,10].map { (String(localized: "\($0) 秒"), $0) }, key: \.idleDelay)

            let coverTitle = String(localized: "沉浸式封面")
            let coverToggle = FormSwitch(accessibilityLabel: coverTitle) { settings.immersiveCover = $0 }
            settings.$immersiveCover
                .sinkDistinctOnMain { [weak coverToggle] in coverToggle?.isOn = $0 }
                .store(in: &bag)
            let coverLabel = NSTextField.label(coverTitle, font: .systemFont(ofSize: 13, weight: .semibold))
            let coverRow = NSStackView(views: [coverLabel, NSView(), coverToggle])
            coverRow.alignment = .centerY
            stack.addArrangedSubview(coverRow)
            coverRow.widthAnchor.constraint(equalTo: size.widthAnchor, constant: -10).isActive = true

            let divider = NSBox()
            divider.boxType = .separator
            stack.addArrangedSubview(divider)
            divider.widthAnchor.constraint(equalTo: size.widthAnchor, constant: -10).isActive = true
            stack.addArrangedSubview(ImmersiveBackgroundControl())
        }
        stack.setFrameSize(stack.fittingSize)
        view = stack
        preferredContentSize = stack.fittingSize
    }
}

private extension ImmersiveBackground.Parameter {
    var title: String {
        switch self {
        case .glow: return String(localized: "封面柔光")
        case .speed: return String(localized: "流动速度")
        case .brightness: return String(localized: "亮度")
        case .saturation: return String(localized: "饱和度")
        case .dimming: return String(localized: "歌词区压暗")
        }
    }
}

final class ImmersiveBackgroundControl: FlippedView {
    private struct Row {
        let key: ImmersiveBackground.Parameter
        let label: NSTextField
        let slider: NSSlider
        let value: NSTextField
    }
    private let title = NSTextField.label(String(localized: "播放背景"), font: .systemFont(ofSize: 13, weight: .semibold))
    private let reset = NSButton(title: "", target: nil, action: nil)
    private var rows: [Row] = []
    private var bag = CancellableBag()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.translatesAutoresizingMaskIntoConstraints = true
        addSubview(title)
        reset.image = NSImage.symbol("arrow.counterclockwise", pointSize: 12, weight: .medium)
        reset.isBordered = false
        reset.toolTip = String(localized: "恢复默认播放背景")
        reset.setAccessibilityLabel(reset.toolTip)
        reset.target = self
        reset.action = #selector(resetBackground)
        addSubview(reset)
        for key in ImmersiveBackground.Parameter.allCases {
            let label = NSTextField.label(key.title, font: .systemFont(ofSize: 12))
            let value = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                          color: .secondaryLabelColor)
            value.alignment = .right
            let slider = NSSlider(value: 100, minValue: Double(key.range.lowerBound),
                                  maxValue: Double(key.range.upperBound), target: self, action: #selector(slid(_:)))
            slider.isContinuous = true
            slider.controlSize = .small
            slider.setAccessibilityLabel(key.title)
            slider.setAccessibilityIdentifier("immersiveBackground." + key.rawValue)
            for item in [label, slider, value] as [NSView] {
                item.translatesAutoresizingMaskIntoConstraints = true
                addSubview(item)
            }
            rows.append(Row(key: key, label: label, slider: slider, value: value))
        }
        SettingsManager.shared.$immersiveBackground.sinkDistinctOnMain { [weak self] mix in
            guard let self else { return }
            for row in rows {
                let percent = mix[row.key]
                row.slider.integerValue = percent
                row.value.stringValue = "\(percent)%"
                row.slider.setAccessibilityValue(row.value.stringValue)
            }
            reset.isEnabled = !mix.overrides.isEmpty
        }.store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func slid(_ slider: NSSlider) {
        guard let key = rows.first(where: { $0.slider === slider })?.key else { return }
        let percent = Int(slider.doubleValue.rounded())
        if SettingsManager.shared.immersiveBackground[key] != percent {
            SettingsManager.shared.immersiveBackground[key] = percent
        }
    }

    @objc private func resetBackground() {
        SettingsManager.shared.immersiveBackground = ImmersiveBackground()
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 218, height: 27 + 28 * CGFloat(rows.count)) }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 5, y: 3, width: bounds.width - 36, height: 19)
        reset.frame = NSRect(x: bounds.width - 25, y: 0, width: 24, height: 24)
        for (index, row) in rows.enumerated() {
            let y = 27 + 28 * CGFloat(index)
            row.label.frame = NSRect(x: 5, y: y + 5, width: 65, height: 18)
            row.slider.frame = NSRect(x: 74, y: y + 3, width: bounds.width - 122, height: 22)
            row.value.frame = NSRect(x: bounds.width - 45, y: y + 6, width: 41, height: 17)
        }
    }
}

final class LyricsSizeControl: FlippedView {
    private let title = NSTextField.label(String(localized: "歌词字号"), font: .systemFont(ofSize: 13, weight: .semibold))
    private let slider = NSSlider()
    private let smaller = NSButton(title: "A", target: nil, action: nil)
    private let reset = NSButton(title: "", target: nil, action: nil)
    private let larger = NSButton(title: "A", target: nil, action: nil)
    private var bag = CancellableBag()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.translatesAutoresizingMaskIntoConstraints = true
        addSubview(title)
        let range = SettingsManager.lyricsFontScaleRange
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.controlSize = .small
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(slid)
        slider.setAccessibilityLabel(title.stringValue)
        addSubview(slider)
        smaller.font = .systemFont(ofSize: 11, weight: .semibold)
        larger.font = .systemFont(ofSize: 17, weight: .semibold)
        reset.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        reset.image = NSImage.symbol("arrow.counterclockwise", pointSize: 10, weight: .medium)
        reset.imagePosition = .imageTrailing
        reset.alignment = .right
        for (button, command) in buttons {
            button.isBordered = false
            button.target = self
            button.action = #selector(pressed(_:))
            button.setAccessibilityLabel(command.displayName)
            addSubview(button)
        }
        updateToolTips()
        coalescedChanges(of: ShortcutManager.shared) { [weak self] in self?.updateToolTips() }.store(in: &bag)
        SettingsManager.shared.$lyricsFontScale.sinkDistinctOnMain { [weak self] scale in
            guard let self else { return }
            let percent = "\(Int((scale * 100).rounded()))%"
            reset.title = percent
            slider.doubleValue = scale
            slider.setAccessibilityValue(percent)
            smaller.isEnabled = scale > range.lowerBound
            larger.isEnabled = scale < range.upperBound
        }.store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var buttons: [(NSButton, ShortcutAction)] {
        [(smaller, .decreaseLyricsSize), (reset, .resetLyricsSize), (larger, .increaseLyricsSize)]
    }

    private func updateToolTips() {
        for (button, command) in buttons {
            let shortcut = ShortcutManager.shared.shortcut(for: command, isGlobal: false)
            button.toolTip = command.displayName + (shortcut.key.isEmpty ? "" : "  \(shortcut.displayString)")
        }
    }

    @objc private func slid() {
        let settings = SettingsManager.shared
        settings.setLyricsFontScaleFromSlider(slider.doubleValue)
        // A drag within the same step produces no settings notification.
        slider.doubleValue = settings.lyricsFontScale
    }

    @objc private func pressed(_ sender: NSButton) {
        guard let (_, command) = buttons.first(where: { $0.0 === sender }) else { return }
        ShortcutManager.shared.executeAction(command)
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 218, height: 56) }

    override func layout() {
        super.layout()
        title.frame = NSRect(x: 5, y: 3, width: bounds.width - 76, height: 19)
        reset.frame = NSRect(x: bounds.width - 66, y: 0, width: 62, height: 24)
        smaller.frame = NSRect(x: 0, y: 26, width: 26, height: 30)
        larger.frame = NSRect(x: bounds.width - 26, y: 26, width: 26, height: 30)
        slider.frame = NSRect(x: 30, y: 30, width: bounds.width - 60, height: 22)
    }
}

// MARK: - Scrubber

/// The white scrubber: a 14pt-tall hit strip with a 4pt track, then the two
/// times and audio quality below. Hovering grows a thumb; dragging seeks on release.
@MainActor
final class NowPlayingScrubberView: FlippedView {
    static let height: CGFloat = 14 + 5 + 13

    var progress: TimeInterval = 0 { didSet { if !isDragging { update() } } }
    var duration: TimeInterval = 0 { didSet { update() } }
    private let qualityLabel = NSTextField.label(font: .systemFont(ofSize: 10, weight: .medium),
                                                 color: NSColor.white.withAlphaComponent(0.65))

    func showQuality(_ level: String?) {
        qualityLabel.stringValue = level.flatMap { AudioQuality(rawValue: $0)?.badge } ?? ""
    }

    private var miniPlayer = false

    func styleForMiniPlayer(overArtwork: Bool) {
        miniPlayer = true
        let ink: NSColor = overArtwork ? .white : .black
        elapsedLabel.textColor = ink.withAlphaComponent(overArtwork ? 0.78 : 0.52)
        durationLabel.textColor = elapsedLabel.textColor
        rail.backgroundColor = ink.withAlphaComponent(overArtwork ? 0.26 : 0.08).cgColor
        fill.backgroundColor = ink.withAlphaComponent(overArtwork ? 0.87 : 0.65).cgColor
        needsLayout = true
    }

    private let rail = CALayer()
    private let fill = CALayer()
    private let thumb = CALayer()
    private let elapsedLabel = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                                                 color: NSColor.white.withAlphaComponent(0.55))
    private let durationLabel = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                                                  color: NSColor.white.withAlphaComponent(0.55))
    private var isHovering = false
    private var isDragging = false
    private var dragProgress: TimeInterval = 0
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        for sublayer in [rail, fill, thumb] { layer?.addSublayer(sublayer) }
        rail.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
        fill.backgroundColor = NSColor.white.withAlphaComponent(0.79).cgColor
        thumb.backgroundColor = NSColor.white.cgColor
        thumb.shadowColor = NSColor.black.cgColor
        thumb.shadowOpacity = 0.3
        thumb.shadowRadius = 2
        thumb.shadowOffset = CGSize(width: 0, height: 1)
        thumb.opacity = 0
        qualityLabel.alignment = .center
        for label in [elapsedLabel, durationLabel, qualityLabel] {
            label.translatesAutoresizingMaskIntoConstraints = true
            addSubview(label)
        }
        durationLabel.alignment = .right
        elapsedLabel.stringValue = Formatters.duration(0)
        durationLabel.stringValue = Formatters.duration(0)
        setAccessibilityElement(true)
        setAccessibilityRole(.slider)
        setAccessibilityLabel(String(localized: "播放进度"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let third = bounds.width / 3
        let timeY: CGFloat = miniPlayer ? 19 : 14
        elapsedLabel.frame = NSRect(x: 0, y: timeY, width: third, height: 15)
        qualityLabel.frame = NSRect(x: third, y: 14, width: third, height: 15)
        durationLabel.frame = NSRect(x: 2 * third, y: timeY, width: third, height: 15)
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: NSRect(x: 0, y: 0, width: bounds.width, height: 14),
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        update()
    }

    private var fraction: CGFloat {
        guard duration > 0 else { return 0 }
        let value = isDragging ? dragProgress : progress
        return CGFloat(min(max(value / duration, 0), 1))
    }

    private var thumbDiameter: CGFloat { isDragging ? 13 : (isHovering ? 11 : 9) }

    private func update(animated: Bool = false) {
        let width = bounds.width
        let midY: CGFloat = 7
        CATransaction.begin()
        CATransaction.setDisableActions(!animated || MacMotion.reduceMotion)
        CATransaction.setAnimationDuration(MacMotion.quick.duration)
        CATransaction.setAnimationTimingFunction(MacMotion.quick.timing)
        let thickness: CGFloat = miniPlayer ? 5 : 4
        rail.frame = CGRect(x: 0, y: midY - thickness / 2, width: width, height: thickness)
        rail.cornerRadius = thickness / 2
        fill.frame = CGRect(x: 0, y: rail.frame.minY, width: width * fraction, height: thickness)
        fill.cornerRadius = thickness / 2
        let diameter = thumbDiameter
        thumb.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        thumb.cornerRadius = diameter / 2
        thumb.position = CGPoint(x: width * fraction, y: midY)
        thumb.opacity = isHovering || isDragging ? 1 : 0
        CATransaction.commit()
        let current = isDragging ? dragProgress : progress
        let placeholder = miniPlayer && duration <= 0
        let remaining = placeholder ? "--:--" : "−" + Formatters.duration(max(0, duration - current))
        if durationLabel.stringValue != remaining { durationLabel.stringValue = remaining }
        let text = placeholder ? "--:--" : Formatters.duration(current)
        if elapsedLabel.stringValue != text { elapsedLabel.stringValue = text }
        setAccessibilityValue(text)
    }

    private let preview = SeekPreview(frame: .zero)
    private func updatePreview(_ event: NSEvent) {
        preview.show(event, from: self, rail: CGRect(x: 0, y: 0, width: bounds.width, height: 14), duration: duration)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { preview.hide() }
    }
    override func mouseMoved(with event: NSEvent) { updatePreview(event) }
    override func mouseEntered(with event: NSEvent) {
        updatePreview(event)
        isHovering = true
        update(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        preview.hide()
        isHovering = false
        update(animated: true)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return local.y >= 0 && local.y <= 14 && local.x >= 0 && local.x <= bounds.width ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let player = PlayerService.shared
        guard player.duration > 0 else { return }
        isDragging = true
        player.isScrubbing = true
        drag(to: event)
        update(animated: true)
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            drag(to: next)
            update()
            if next.type == .leftMouseUp { break }
        }
        preview.hide()
        player.seek(to: dragProgress)
        isDragging = false
        player.isScrubbing = false
        progress = dragProgress
        update(animated: true)
    }

    private func drag(to event: NSEvent) {
        updatePreview(event)
        let x = convert(event.locationInWindow, from: nil).x
        dragProgress = Double(min(max(x / max(bounds.width, 1), 0), 1)) * PlayerService.shared.duration
    }
}

// MARK: - Track links

/// Artists (each a link) and the album, one line, leading-aligned; the album
/// truncates first, then the artists.
@MainActor
final class TrackLinksView: FlippedView {
    var onOpenDestination: ((Destination) -> Void)?
    private var pieces: [NSView] = []
    private let font: NSFont
    private let color: NSColor

    init(font: NSFont, color: NSColor) {
        self.font = font
        self.color = color
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var lineHeight: CGFloat { ceil(font.ascender - font.descender + font.leading) + 6 }

    func update(track: Track?) {
        pieces.forEach { $0.removeFromSuperview() }
        pieces = []
        guard let track else { return }
        if track.isProgram {
            // A podcast episode (#133): the host, then its podcast, which opens.
            if !track.artistNames.isEmpty, track.artistNames != track.album.name {
                pieces.append(text(track.artistNames))
            }
            if !track.album.name.isEmpty {
                if !pieces.isEmpty { pieces.append(text(" — ")) }
                if let radioID = track.podcastRadioID {
                    pieces.append(link(track.album.name, label: String(localized: "打开播客：\(track.album.name)")) {
                        [weak self] in self?.onOpenDestination?(.radio(radioID))
                    })
                } else {
                    pieces.append(text(track.album.name))
                }
            }
            pieces.forEach(addSubview)
            needsLayout = true
            return
        }
        let artists = track.artists.filter { $0.id > 0 && !$0.name.isEmpty }
        if artists.isEmpty {
            if !track.artistNames.isEmpty { pieces.append(text(track.artistNames)) }
        } else {
            for (index, artist) in artists.enumerated() {
                if index > 0 { pieces.append(text(" / ")) }
                pieces.append(link(artist.name, label: String(localized: "打开歌手：\(artist.name)")) { [weak self] in
                    self?.onOpenDestination?(.artist(artist.id))
                })
            }
        }
        if track.album.id > 0, !track.album.name.isEmpty {
            if !track.artistNames.isEmpty { pieces.append(text(" — ")) }
            let albumID = track.album.id
            pieces.append(link(track.album.name, label: String(localized: "打开专辑：\(track.album.name)")) { [weak self] in
                self?.onOpenDestination?(.album(albumID))
            })
        }
        pieces.forEach(addSubview)
        needsLayout = true
    }

    private func label(_ string: String) -> NSTextField {
        let field = NSTextField.label(string, font: font, color: color)
        field.translatesAutoresizingMaskIntoConstraints = true
        return field
    }

    private func text(_ string: String) -> NSView { label(string) }

    private func link(_ string: String, label accessibility: String, action: @escaping () -> Void) -> NSView {
        let control = LinkControl(label: label(string))
        control.onPress = action
        control.setAccessibilityLabel(accessibility)
        return control
    }

    private func naturalWidth(_ view: NSView) -> CGFloat {
        let field = (view as? LinkControl)?.label ?? (view as? NSTextField)
        return field?.textSize.width ?? 0
    }

    override func layout() {
        super.layout()
        var widths = pieces.map(naturalWidth)
        var overflow = widths.reduce(0, +) - bounds.width
        // Shrink links from the last (the album) backwards.
        for index in pieces.indices.reversed() where overflow > 0 && pieces[index] is LinkControl {
            let cut = min(overflow, max(0, widths[index] - 24))
            widths[index] -= cut
            overflow -= cut
        }
        var x: CGFloat = 0
        let height = lineHeight
        for (piece, width) in zip(pieces, widths) {
            let available = max(0, min(width, bounds.width - x))
            piece.isHidden = available == 0
            piece.frame = NSRect(x: x, y: (bounds.height - height) / 2, width: available, height: height)
            x += available
        }
    }
}

/// A plain link (`buttonStyle(.plain)`): dims while pressed, nothing else.
private final class LinkControl: PressableControl {
    let label: NSTextField

    init(label: NSTextField) {
        self.label = label
        super.init(frame: .zero)
        pressScale = 1
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let height = label.textSize.height
        label.frame = NSRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
    }
}

#endif
