#if os(macOS)
// macOS 27 supplies its own refracting selection lens for segmented tabs.
// macOS 26 keeps the custom glass control. Older systems use standard segments.
import AppKit

final class GlassSegmentedControl: NSView, HoverSyncing {
    struct Segment: Equatable {
        var title: String
        var symbol: String?

        var iconOnly: Bool

        init(_ title: String, symbol: String? = nil, iconOnly: Bool = false) {
            self.title = title
            self.symbol = symbol
            self.iconOnly = iconOnly
        }
    }

    var segments: [Segment] { didSet { if segments != oldValue { rebuild() } } }
    /// Setting it moves the selection without sending the action.
    var selectedSegment: Int {
        didSet {
            guard selectedSegment != oldValue else { return }
            nativeControl?.selectedSegment = selectedSegment
            updateSelection(animated: window != nil)
        }
    }
    weak var target: AnyObject?
    var action: Selector?
    /// Called with the new index after the user changes the selection.
    var onChange: ((Int) -> Void)?
    var isEnabled = true {
        didSet {
            nativeControl?.isEnabled = isEnabled
            alphaValue = isEnabled || nativeControl != nil ? 1 : 0.5
            if !isEnabled {
                hovered = nil
                cancelInteraction()
            }
        }
    }

    let controlSize: NSControl.ControlSize
    private let nativeControl: NSSegmentedControl?
    private let track: GlassBackgroundView?
    private let lensContainer = PassthroughView()
    private let lensGlass: GlassBackgroundView?
    private let selectionLayer = CALayer()
    private let hoverLayer = CALayer()
    private var segmentViews: [SegmentView] = []
    private var hovered: Int? {
        didSet {
            guard hovered != oldValue else { return }
            HoverSync.track(self, hovering: hovered != nil)
            updateHover()
        }
    }
    private var pressed: Int?
    private var isTrackingPress = false
    private var isLensActive = false
    private var isDraggingLens = false
    private var dragDownPoint: NSPoint = .zero
    private var dragGrabOffset: CGFloat = 0
    private var lensCenterX: CGFloat = 0
    private var lensBaseWidth: CGFloat = 0
    private var longPressItem: DispatchWorkItem?

    /// Height and font follow Apple Music's Liquid Glass segmented control
    /// metrics (small 22pt, regular 28pt, large 32pt, extraLarge 36pt).
    private var height: CGFloat {
        switch controlSize {
        case .mini: return 18
        case .small: return 22
        case .large: return 32
        case .extraLarge: return 36
        default: return 28
        }
    }
    private var fontSize: CGFloat { controlSize == .small || controlSize == .mini ? 11.5 : 13 }
    private var padding: CGFloat { controlSize == .small || controlSize == .mini ? 12 : 16 }
    private static let inset: CGFloat = 3.5

    // AppKit otherwise adds a second, gray track and extra padding when the
    // tab strip is in a scrollable header. Only the inner control opts out;
    // the surrounding view still scrolls and clips with the page.
    private final class GlassTabs: NSSegmentedControl {
        override var enclosingScrollView: NSScrollView? { nil }
    }

    private static func makeNativeControl(size: NSControl.ControlSize) -> NSSegmentedControl? {
        // The tabs role was introduced with the macOS 27 SDK.
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            let control = GlassTabs()
            control.role = .tabs
            control.borderShape = .capsule
            // The system's large and extra-large tabs are 28 and 36 pt tall.
            switch size {
            case .mini: control.controlSize = .mini
            case .small: control.controlSize = .regular
            case .regular: control.controlSize = .large
            default: control.controlSize = .extraLarge
            }
            return control
        }
        #endif
        if #available(macOS 26.0, *) { return nil }
        let control = NSSegmentedControl()
        control.controlSize = size
        return control
    }

    init(segments: [Segment], selected: Int = 0, controlSize: NSControl.ControlSize = .regular) {
        self.segments = segments
        selectedSegment = selected
        self.controlSize = controlSize
        nativeControl = Self.makeNativeControl(size: controlSize)
        if nativeControl == nil {
            track = GlassBackgroundView(shape: .capsule, interactive: false)
            lensGlass = GlassBackgroundView(shape: .capsule, glassStyle: .clear, strokeOpacity: 0.14, interactive: true)
        } else {
            track = nil
            lensGlass = nil
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        if let nativeControl {
            nativeControl.trackingMode = .selectOne
            nativeControl.target = self
            nativeControl.action = #selector(nativeControlChanged)
            if #available(macOS 26.0, *) {
                // Inside a glass surface AppKit drops its opaque track and draws
                // the lens, including refraction of the native segment labels.
                let glass = GlassBackgroundView(shape: .capsule)
                addPinned(glass)
                glass.contentView.addPinned(nativeControl)
            } else {
                addPinned(nativeControl)
            }
        } else if let track {
            track.setDropShadow(opacity: 0.06, radius: 8, y: 2)
            addSubview(track)
            track.contentView.wantsLayer = true
            track.contentView.layer?.masksToBounds = true
            track.contentView.layer?.cornerCurve = .continuous
            selectionLayer.cornerCurve = .continuous
            hoverLayer.cornerCurve = .continuous
            hoverLayer.opacity = 0
            track.contentView.layer?.addSublayer(hoverLayer)
            track.contentView.layer?.addSublayer(selectionLayer)
            if let lensGlass {
                lensContainer.wantsLayer = true
                lensContainer.layer?.masksToBounds = false
                lensContainer.setDropShadow(opacity: 0.05, radius: 5, y: 1)
                lensContainer.alphaValue = 0
                lensContainer.addSubview(lensGlass)
                addSubview(lensContainer)
            }
            setAccessibilityElement(true)
            setAccessibilityRole(.radioGroup)
        }
        rebuild()
    }

    convenience init(titles: [String], selected: Int = 0, controlSize: NSControl.ControlSize = .regular) {
        self.init(segments: titles.map { Segment($0) }, selected: selected, controlSize: controlSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func setAccessibilityIdentifier(_ identifier: String?) {
        super.setAccessibilityIdentifier(identifier)
        nativeControl?.setAccessibilityIdentifier(identifier)
    }

    override func setAccessibilityLabel(_ label: String?) {
        super.setAccessibilityLabel(label)
        nativeControl?.setAccessibilityLabel(label)
    }

    // MARK: Building

    private func rebuild() {
        if let nativeControl {
            nativeControl.segmentCount = segments.count
            for (index, segment) in segments.enumerated() {
                let image = segment.symbol.flatMap {
                    NSImage(systemSymbolName: $0, accessibilityDescription: segment.iconOnly ? segment.title : nil)
                }
                let iconOnly = segment.iconOnly && image != nil
                nativeControl.setLabel(iconOnly ? "" : segment.title, forSegment: index)
                nativeControl.setToolTip(iconOnly ? segment.title : nil, forSegment: index)
                nativeControl.setImage(image, forSegment: index)
                nativeControl.setWidth(0, forSegment: index)
            }
            nativeControl.selectedSegment = selectedSegment
            invalidateIntrinsicContentSize()
            return
        }
        segmentViews.forEach { $0.removeFromSuperview() }
        segmentViews = segments.enumerated().map { index, segment in
            let view = SegmentView(segment: segment, fontSize: fontSize, owner: self, index: index)
            // Render text and symbols above both glass surfaces. The moving
            // lens must sample the backdrop without blurring the labels.
            addSubview(view)
            return view
        }
        setAccessibilityChildren(segmentViews)
        invalidateIntrinsicContentSize()
        needsLayout = true
        updateSelection(animated: false)
    }

    private func naturalWidth(_ index: Int) -> CGFloat {
        ceil(segmentViews[index].contentWidth) + padding * 2
    }

    override var intrinsicContentSize: NSSize {
        if let nativeControl {
            var size = nativeControl.intrinsicContentSize
            if #available(macOS 26.0, *) {
                // Tabs on glass lose their standalone horizontal padding.
                size.width += CGFloat(segments.count) * 12
            }
            return size
        }
        let widths = segmentViews.indices.map(naturalWidth)
        return NSSize(width: widths.reduce(0, +) + Self.inset * 2, height: height)
    }

    /// Segment frames in the control's (flipped) coordinates.
    private func segmentFrames() -> [NSRect] {
        guard !segmentViews.isEmpty else { return [] }
        let contentWidths = segmentViews.map { ceil($0.contentWidth) }
        let naturalWidths = contentWidths.map { $0 + padding * 2 }
        let naturalTotal = naturalWidths.reduce(0, +)
        let available = bounds.width > 0 ? max(0, bounds.width - Self.inset * 2) : naturalTotal
        let finalWidths: [CGFloat]
        if available >= naturalTotal {
            let extra = (available - naturalTotal) / CGFloat(naturalWidths.count)
            finalWidths = naturalWidths.map { $0 + extra }
        } else {
            let contentTotal = contentWidths.reduce(0, +)
            if available >= contentTotal {
                let padShare = (available - contentTotal) / CGFloat(contentWidths.count)
                finalWidths = contentWidths.map { $0 + padShare }
            } else {
                let scale = available / max(contentTotal, 1)
                finalWidths = contentWidths.map { $0 * scale }
            }
        }
        var x = Self.inset
        let h = max(0, bounds.height - Self.inset * 2)
        return finalWidths.map { width in
            defer { x += width }
            return NSRect(x: x, y: Self.inset, width: width, height: h)
        }
    }

    override func layout() {
        super.layout()
        guard let track else { return }
        track.frame = bounds
        let r = bounds.height / 2
        track.layer?.shadowPath = CGPath(roundedRect: track.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
        track.contentView.layer?.cornerRadius = track.cornerRadius
        for (view, frame) in zip(segmentViews, segmentFrames()) { view.frame = frame }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeSelection()
        updateHover()
        CATransaction.commit()
        updateColors()
    }

    // MARK: Selection

    private func placeSelection() {
        let frames = segmentFrames()
        guard frames.indices.contains(selectedSegment) else {
            selectionLayer.opacity = 0
            return
        }
        selectionLayer.opacity = isLensActive ? 0 : 1
        selectionLayer.frame = frames[selectedSegment]
        selectionLayer.cornerRadius = frames[selectedSegment].height / 2
    }

    private func updateSelection(animated: Bool) {
        for (index, view) in segmentViews.enumerated() { view.isSelected = index == selectedSegment }
        guard track != nil else { return }
        updateHover()
        guard animated, selectionLayer.opacity > 0, selectionLayer.bounds.width > 0 else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeSelection()
            CATransaction.commit()
            return
        }
        let from = selectionLayer.presentation() ?? selectionLayer
        let fromPosition = from.position, fromBounds = from.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        placeSelection()
        if MacMotion.reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            track?.contentView.layer?.add(fade, forKey: "selectionFade")
        } else {
            // A snappy spring (response 0.3, damping fraction 0.85).
            let response = 0.3, dampingFraction = 0.85
            for (key, value) in [("position", NSValue(point: fromPosition)), ("bounds", NSValue(rect: fromBounds))] {
                let spring = CASpringAnimation(keyPath: key)
                spring.mass = 1
                spring.stiffness = pow(2 * .pi / response, 2)
                spring.damping = 4 * .pi * dampingFraction / response
                spring.fromValue = value
                spring.duration = spring.settlingDuration
                selectionLayer.add(spring, forKey: key)
            }
        }
        CATransaction.commit()
    }

    fileprivate func userSelect(_ index: Int) {
        guard isEnabled, segments.indices.contains(index), index != selectedSegment else { return }
        selectedSegment = index
        sendChange()
    }

    #if DEBUG
    /// The debug hooks' click; `slow` plays the slide at a tenth of the speed.
    func debugSelect(_ index: Int, slow: Bool) {
        if slow, nativeControl == nil {
            selectionLayer.speed = 0.1
            track?.contentView.layer?.speed = 0.1
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                self?.selectionLayer.speed = 1
                self?.track?.contentView.layer?.speed = 1
            }
        }
        userSelect(index)
    }
    #endif

    private func sendChange() {
        onChange?(selectedSegment)
        if let action { NSApp.sendAction(action, to: target, from: self) }
    }

    @objc private func nativeControlChanged() {
        guard let nativeControl, nativeControl.selectedSegment != selectedSegment else { return }
        selectedSegment = nativeControl.selectedSegment
        sendChange()
    }

    // MARK: Appearance

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        guard track != nil else { return }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Apple Music resting selection pill: subtle translucent neutral cushion
        // inset inside the Liquid Glass track so background colors stay visible.
        selectionLayer.backgroundColor = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.16 : 0.085).cgColor
        selectionLayer.shadowOpacity = 0
        selectionLayer.borderWidth = 0
        selectionLayer.borderColor = nil
        hoverLayer.backgroundColor = NSColor(white: dark ? 1 : 0, alpha: dark ? 0.08 : 0.045).cgColor
        CATransaction.commit()
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard track != nil else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp,
                                                              .inVisibleRect], owner: self))
    }

    func syncHover(chain: Set<ObjectIdentifier>, point: NSPoint?) {
        guard isEnabled, track != nil, let point, chain.contains(ObjectIdentifier(self)) else { return hovered = nil }
        hovered = index(atWindowPoint: point)
    }

    private func index(at event: NSEvent) -> Int? { index(atWindowPoint: event.locationInWindow) }

    private func index(atWindowPoint windowPoint: NSPoint) -> Int? {
        let point = convert(windowPoint, from: nil)
        return segmentFrames().firstIndex { $0.insetBy(dx: 0, dy: -Self.inset).contains(point) }
    }

    override func mouseMoved(with event: NSEvent) {
        hovered = isEnabled && HoverSync.containsHit(self, at: event.locationInWindow) ? index(at: event) : nil
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    private func updateHover() {
        guard track != nil else { return }
        let frames = segmentFrames()
        let show = !isLensActive && (hovered.map { $0 != selectedSegment && frames.indices.contains($0) } ?? false)
        if show, let hovered {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            hoverLayer.frame = frames[hovered]
            hoverLayer.cornerRadius = frames[hovered].height / 2
            CATransaction.commit()
        }
        hoverLayer.opacity = show ? 1 : 0
    }

    // MARK: Liquid Glass droplet lens (long-press & drag)

    private static let lensExpandX: CGFloat = 14
    private static let lensExpandY: CGFloat = 14

    private func applyLensFrame(_ rect: NSRect) {
        lensContainer.frame = rect
        lensGlass?.frame = lensContainer.bounds
        lensGlass?.layoutSubtreeIfNeeded()
        let r = rect.height / 2
        lensContainer.layer?.shadowPath = CGPath(roundedRect: lensContainer.bounds, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    private func interpolatedLensSpec(for rawX: CGFloat, frames: [NSRect]) -> (centerX: CGFloat, width: CGFloat, nearest: Int) {
        guard let first = frames.first, let last = frames.last else { return (rawX, 60, 0) }
        let clampedX: CGFloat
        if rawX < first.midX {
            clampedX = first.midX - (first.midX - rawX) * 0.22
        } else if rawX > last.midX {
            clampedX = last.midX + (rawX - last.midX) * 0.22
        } else {
            clampedX = rawX
        }
        var interpWidth = first.width
        for i in 0..<(frames.count - 1) {
            let a = frames[i], b = frames[i + 1]
            if rawX >= a.midX && rawX <= b.midX {
                let span = max(1, b.midX - a.midX)
                let t = (rawX - a.midX) / span
                interpWidth = a.width + (b.width - a.width) * t
                break
            } else if rawX > b.midX {
                interpWidth = b.width
            }
        }
        let nearest = frames.enumerated().min(by: { abs($0.element.midX - clampedX) < abs($1.element.midX - clampedX) })?.offset ?? selectedSegment
        return (clampedX, interpWidth, nearest)
    }

    private func activateLens(anchorIndex: Int, targetRawX: CGFloat) {
        guard !isLensActive, lensGlass != nil else { return }
        let frames = segmentFrames()
        guard frames.indices.contains(anchorIndex) else { return }
        isLensActive = true
        let startRect = frames[anchorIndex]
        applyLensFrame(startRect)
        lensContainer.alphaValue = 0.2
        selectionLayer.opacity = 0
        hoverLayer.opacity = 0

        let spec = interpolatedLensSpec(for: targetRawX, frames: frames)
        lensCenterX = spec.centerX
        lensBaseWidth = spec.width
        let w = spec.width + Self.lensExpandX
        let h = startRect.height + Self.lensExpandY
        let expanded = NSRect(x: spec.centerX - w / 2, y: (bounds.height - h) / 2, width: w, height: h)
        for (i, v) in segmentViews.enumerated() { v.isSelected = (i == spec.nearest) }

        MacMotion.animate(duration: 0.22, timing: CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1), {
            // Two full-strength glass surfaces stack their tint during a drag.
            // Fade the track and its shadow together as the clear lens lifts.
            let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            self.track?.animator().alphaValue = opaque ? 1 : 0.32
            self.lensContainer.animator().alphaValue = opaque ? 1 : 0.64
            self.lensContainer.animator().frame = expanded
            self.lensGlass?.animator().frame = NSRect(origin: .zero, size: expanded.size)
        }, completion: { [weak self] in
            guard let self, self.isLensActive else { return }
            self.applyLensFrame(self.lensContainer.frame)
        })
    }

    private func moveLens(toRawX rawX: CGFloat) {
        let frames = segmentFrames()
        guard !frames.isEmpty else { return }
        let spec = interpolatedLensSpec(for: rawX, frames: frames)
        lensCenterX = spec.centerX
        lensBaseWidth = spec.width
        let w = spec.width + Self.lensExpandX
        let h = (bounds.height - Self.inset * 2) + Self.lensExpandY
        let rect = NSRect(x: spec.centerX - w / 2, y: (bounds.height - h) / 2, width: w, height: h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyLensFrame(rect)
        CATransaction.commit()
        for (i, v) in segmentViews.enumerated() { v.isSelected = (i == spec.nearest) }
    }

    private static let verticalCancelSlop: CGFloat = 32

    private func isWithinVerticalSlop(_ pt: NSPoint) -> Bool {
        pt.y >= -Self.verticalCancelSlop && pt.y <= bounds.height + Self.verticalCancelSlop
    }

    private func cancelInteraction() {
        isTrackingPress = false
        longPressItem?.cancel()
        longPressItem = nil
        if let p = pressed, segmentViews.indices.contains(p) {
            segmentViews[p].isPressed = false
        }
        pressed = nil
        guard isLensActive else { return }
        settleLens(stationaryHit: nil, cancelled: true)
    }

    private func settleLens(stationaryHit: Int?, cancelled: Bool = false) {
        let frames = segmentFrames()
        guard !frames.isEmpty else {
            isLensActive = false
            isDraggingLens = false
            lensContainer.alphaValue = 0
            track?.alphaValue = 1
            return
        }
        let wasDragging = isDraggingLens
        let targetIndex: Int
        if cancelled || !isEnabled {
            targetIndex = selectedSegment
        } else if wasDragging {
            targetIndex = frames.enumerated()
                .min(by: { abs($0.element.midX - lensCenterX) < abs($1.element.midX - lensCenterX) })?.offset ?? selectedSegment
        } else if let stationaryHit, frames.indices.contains(stationaryHit) {
            targetIndex = stationaryHit
        } else {
            targetIndex = selectedSegment
        }
        isLensActive = false
        isDraggingLens = false
        if !cancelled, isEnabled, targetIndex != selectedSegment {
            userSelect(targetIndex)
        } else {
            for (i, v) in segmentViews.enumerated() { v.isSelected = (i == selectedSegment) }
        }
        let safeIndex = frames.indices.contains(selectedSegment) ? selectedSegment : 0
        let dest = frames[safeIndex]
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        selectionLayer.frame = dest
        selectionLayer.cornerRadius = dest.height / 2
        selectionLayer.opacity = 1
        CATransaction.commit()

        MacMotion.animate(duration: 0.22, timing: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1), {
            self.lensContainer.animator().frame = dest
            self.lensGlass?.animator().frame = NSRect(origin: .zero, size: dest.size)
            self.track?.animator().alphaValue = 1
            self.lensContainer.animator().alphaValue = 0
        })
    }

    override func mouseDown(with event: NSEvent) {
        guard track != nil, isEnabled else {
            isTrackingPress = false
            return super.mouseDown(with: event)
        }
        isTrackingPress = true
        let pt = convert(event.locationInWindow, from: nil)
        dragDownPoint = pt
        isDraggingLens = false
        let frames = segmentFrames()
        let hit = index(at: event)
        pressed = hit
        if let hit { segmentViews[hit].isPressed = true }
        let anchor = frames.indices.contains(selectedSegment) ? selectedSegment : (hit ?? 0)
        dragGrabOffset = (hit == selectedSegment && frames.indices.contains(anchor)) ? (pt.x - frames[anchor].midX) : 0

        longPressItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isEnabled, self.isTrackingPress, let p = self.pressed else { return }
            self.segmentViews[p].isPressed = false
            let currentFrames = self.segmentFrames()
            let targetX = currentFrames.indices.contains(p)
                ? currentFrames[p].midX
                : (self.dragDownPoint.x - self.dragGrabOffset)
            self.activateLens(anchorIndex: anchor, targetRawX: targetX)
        }
        longPressItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.11, execute: work)
    }

    override func mouseDragged(with event: NSEvent) {
        guard track != nil, isEnabled, isTrackingPress else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if !isWithinVerticalSlop(pt) {
            longPressItem?.cancel()
            if let p = pressed, segmentViews.indices.contains(p) {
                segmentViews[p].isPressed = false
            }
            if isLensActive {
                let frames = segmentFrames()
                if frames.indices.contains(selectedSegment) {
                    moveLens(toRawX: frames[selectedSegment].midX)
                }
            }
            return
        }
        let movedHorizontally = abs(pt.x - dragDownPoint.x) > 2.5
        if !isLensActive, movedHorizontally {
            longPressItem?.cancel()
            if let p = pressed { segmentViews[p].isPressed = false }
            let frames = segmentFrames()
            let anchor = frames.indices.contains(selectedSegment) ? selectedSegment : (pressed ?? 0)
            isDraggingLens = true
            activateLens(anchorIndex: anchor, targetRawX: pt.x - dragGrabOffset)
            return
        }
        if isLensActive {
            if movedHorizontally {
                isDraggingLens = true
            }
            if isDraggingLens {
                moveLens(toRawX: pt.x - dragGrabOffset)
            }
        } else if let pressed {
            segmentViews[pressed].isPressed = index(at: event) == pressed
        }
    }

    override func mouseUp(with event: NSEvent) {
        let wasTracking = isTrackingPress
        isTrackingPress = false
        longPressItem?.cancel()
        longPressItem = nil
        if let p = pressed, segmentViews.indices.contains(p) { segmentViews[p].isPressed = false }
        let tapped = pressed
        pressed = nil
        guard track != nil, isEnabled, wasTracking else {
            cancelInteraction()
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        let cancelledVertically = !isWithinVerticalSlop(pt)
        if isLensActive {
            let stationaryHit = (!cancelledVertically && tapped != nil && index(at: event) == tapped) ? tapped : nil
            settleLens(stationaryHit: stationaryHit, cancelled: cancelledVertically)
            return
        }
        if !cancelledVertically, let tapped, index(at: event) == tapped {
            userSelect(tapped)
        } else {
            super.mouseUp(with: event)
        }
    }

    // MARK: Keyboard

    override var acceptsFirstResponder: Bool { track != nil && isEnabled }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && NSApp.isFullKeyboardAccessEnabled }

    override func becomeFirstResponder() -> Bool {
        noteFocusRingMaskChanged()
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        noteFocusRingMaskChanged()
        return super.resignFirstResponder()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func keyDown(with event: NSEvent) {
        guard track != nil else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .leftArrow: userSelect(selectedSegment - 1)
        case .rightArrow: userSelect(selectedSegment + 1)
        default: super.keyDown(with: event)
        }
    }

    // MARK: Segment

    /// One segment's symbol and title; a VoiceOver radio button.
    private final class SegmentView: NSView {
        let index: Int
        weak var owner: GlassSegmentedControl?
        private let stack = NSStackView()
        private let label: NSTextField
        private let icon: NSImageView?

        var isSelected = false { didSet { updateTint() } }
        var isPressed = false { didSet { updateTint() } }

        var contentWidth: CGFloat { stack.fittingSize.width }

        init(segment: Segment, fontSize: CGFloat, owner: GlassSegmentedControl, index: Int) {
            self.index = index
            self.owner = owner
            label = NSTextField.label(segment.title, font: .systemFont(ofSize: fontSize, weight: .medium))
            icon = segment.symbol.map {
                let view = NSImageView(image: NSImage(systemSymbolName: $0, accessibilityDescription: nil) ?? NSImage())
                view.symbolConfiguration = .init(pointSize: fontSize, weight: .medium)
                return view
            }
            super.init(frame: .zero)
            stack.orientation = .horizontal
            stack.spacing = 4
            if let icon { stack.addArrangedSubview(icon) }
            if segment.iconOnly && icon?.image != nil {
                toolTip = segment.title
            } else {
                stack.addArrangedSubview(label)
            }
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(segment.title)
            updateTint()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        // Clicks go to the control, which tracks across segments.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func updateTint() {
            let color: NSColor = isSelected ? .labelColor : .secondaryLabelColor
            label.textColor = color
            icon?.contentTintColor = color
            alphaValue = isPressed ? 0.6 : 1
            setAccessibilityValue(NSNumber(value: isSelected ? 1 : 0))
        }

        override func isAccessibilitySelected() -> Bool { isSelected }

        override func accessibilityPerformPress() -> Bool {
            owner?.userSelect(index)
            return true
        }
    }
}
#endif
