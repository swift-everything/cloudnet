#if os(macOS)
// The search page, queue and song lists share one AppKit editor.
import AppKit
import Combine

final class CapsuleSearchField: NSView, NSTextFieldDelegate {
    enum Style { case page, queue, list }

    var onSubmit: ((String) -> Void)?
    /// Invoked when the user explicitly clicks the clear (×) button.
    var onClear: (() -> Void)?
    /// Every edit, with the field's text.
    var onTextChange: ((String) -> Void)?
    /// Focus gained or lost.
    var onFocusChange: ((Bool) -> Void)?
    /// Gets first claim on moveUp:, moveDown:, insertNewline: and
    /// cancelOperation:; return true when handled.
    var commandHandler: ((Selector) -> Bool)?

    var stringValue: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            updateClearVisibility()
        }
    }

    /// The search field's frame in this view's coordinates.
    var capsuleFrame: NSRect { bounds }

    /// Whether the search field or its field editor currently owns window focus.
    var hasFocus: Bool {
        guard let responder = window?.firstResponder else { return isFocused }
        return responder === field || (responder as? NSView)?.isDescendant(of: field) == true
    }

    private let surface = NSView()
    private let focusRingLayer = CALayer()
    private let searchIcon = NSImageView()
    private let field = FocusReportingTextField()
    private let clearButton = NSButton()
    private var fieldTrailingConstraint: NSLayoutConstraint!
    private var placeholderQuery = ""
    private var suggestedKeyword: String?
    private var isFocused = false
    private let preferredWidth: CGFloat
    private let style: Style
    private var preferredHeight: CGFloat { style == .page ? 36 : (style == .list ? 32 : 30) }
    private var firstResponderObservation: NSKeyValueObservation?
    private var bag = CancellableBag()

    convenience init(listPlaceholder: String) {
        self.init(width: 180, style: .list)
        field.placeholderString = listPlaceholder
        field.setAccessibilityLabel(listPlaceholder)
        field.usesSingleLineMode = true
        field.backgroundColor = .clear
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        fixedSize(preferredWidth, preferredHeight)
    }

    init(width: CGFloat = 300, style: Style = .page) {
        self.style = style
        let local = style != .page
        preferredWidth = width
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        surface.wantsLayer = true
        surface.layer?.cornerCurve = local ? .circular : .continuous
        surface.layer?.cornerRadius = local ? preferredHeight / 2 : 10

        surface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)

        focusRingLayer.cornerCurve = local ? .circular : .continuous
        focusRingLayer.borderWidth = local ? 1 : 1.25
        focusRingLayer.opacity = 0
        layer?.addSublayer(focusRingLayer)

        searchIcon.image = NSImage.symbol("magnifyingglass", pointSize: local ? 12.5 : 14.5, weight: .medium)
        searchIcon.contentTintColor = .secondaryLabelColor
        searchIcon.imageScaling = .scaleNone
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: local ? 13 : 13.5)
        field.textColor = .labelColor
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byTruncatingTail
        field.placeholderString = style == .queue ? String(localized: "搜索播放队列") : String(localized: "搜索音乐、歌手、专辑")
        field.delegate = self
        field.translatesAutoresizingMaskIntoConstraints = false
        field.onFocusChange = { [weak self] focused in self?.setFocused(focused) }
        field.setAccessibilityLabel(local ? field.placeholderString : String(localized: "搜索"))
        if local { field.setAccessibilitySubrole(.searchField) }

        clearButton.bezelStyle = .inline
        clearButton.isBordered = false
        clearButton.image = NSImage.symbol("xmark.circle.fill", pointSize: 13.5, weight: .regular)
        clearButton.contentTintColor = .tertiaryLabelColor
        clearButton.target = self
        clearButton.action = #selector(clearText)
        clearButton.isHidden = true
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.setAccessibilityLabel(String(localized: "清除搜索"))

        surface.addSubview(searchIcon)
        surface.addSubview(field)
        surface.addSubview(clearButton)
        fieldTrailingConstraint = field.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -14)
        NSLayoutConstraint.activate([
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            searchIcon.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: local ? 10 : 13),
            searchIcon.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: local ? 15 : 17),
            field.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: local ? 4 : 6),
            fieldTrailingConstraint,
            field.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            clearButton.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: local ? -6 : -10),
            clearButton.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 18),
            clearButton.heightAnchor.constraint(equalToConstant: 18),
        ])
        updateFocusRing(animated: false)

        if style == .list { return }
        if local {
            let hint = NSColor.dynamic(light: .black.withAlphaComponent(0.57), dark: .white.withAlphaComponent(0.74))
            searchIcon.contentTintColor = hint
            clearButton.contentTintColor = hint
            return
        }

        Task { @MainActor [weak self] in
            guard let keyword = try? await MusicAPI.searchDefaultKeyword(), !keyword.isEmpty else { return }
            self?.suggestedKeyword = keyword
            self?.applyPlaceholder(showHotSearch: SettingsManager.shared.showHotSearch)
        }
        SettingsManager.shared.$showHotSearch.removeDuplicates()
            .sinkOnMain { [weak self] show in self?.applyPlaceholder(showHotSearch: show) }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: preferredWidth, height: preferredHeight)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let ringBounds = bounds
        focusRingLayer.frame = ringBounds
        focusRingLayer.cornerRadius = surface.layer?.cornerRadius ?? 0
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFocusRing(animated: false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        firstResponderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let responder = window.firstResponder
                let inside = responder === self.field || (responder as? NSView)?.isDescendant(of: self.field) == true
                self.setFocused(inside)
            }
        }
    }

    // Let the whole capsule start editing while keeping native selection and clear.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard style == .list, !hit.isDescendant(of: clearButton) else { return hit }
        if hasFocus && hit.isDescendant(of: field) { return hit }
        return self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        style == .list || super.acceptsFirstMouse(for: event)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }

    private func updateFocusRing(animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated && !MacMotion.reduceMotion ? MacMotion.quick.duration : 0)
        CATransaction.setDisableActions(!animated)
        let dark = effectiveAppearance.isDark
        if style == .list {
            let fill = dark ? NSColor.white.withAlphaComponent(isFocused ? 0.16 : 0.10)
                            : NSColor.white.withAlphaComponent(isFocused ? 0.84 : 0.55)
            surface.layer?.backgroundColor = resolvedCGColor(fill)
            surface.layer?.borderWidth = 0.75
            surface.layer?.borderColor = resolvedCGColor(.contrast(dark ? 0.14 : 0.12))
            focusRingLayer.borderColor = resolvedCGColor(NativeTheme.accent.withAlphaComponent(0.65))
            searchIcon.contentTintColor = isFocused ? NativeTheme.accent : .secondaryLabelColor
        } else if style == .queue {
            let darkFill: CGFloat = isFocused ? 0.17 : 0.115
            surface.layer?.backgroundColor = resolvedCGColor(.contrast(dark ? darkFill : 0.06))
            surface.layer?.borderWidth = 0.5
            surface.layer?.borderColor = resolvedCGColor(.contrast(dark ? 0.17 : 0.06))
            let tint: NSColor = dark ? .white : .keyboardFocusIndicatorColor
            focusRingLayer.borderColor = resolvedCGColor(tint.withAlphaComponent(0.60))
        } else {
            surface.layer?.backgroundColor = resolvedCGColor(NSColor.labelColor.withAlphaComponent(dark ? 0.10 : 0.055))
            focusRingLayer.borderColor = resolvedCGColor(NSColor.keyboardFocusIndicatorColor.withAlphaComponent(0.60))
        }
        focusRingLayer.opacity = isFocused ? 1 : 0
        CATransaction.commit()
    }

    private func updateClearVisibility() {
        let empty = field.stringValue.isEmpty
        clearButton.isHidden = empty
        fieldTrailingConstraint.constant = empty ? -14 : -32
    }

    private func applyPlaceholder(showHotSearch: Bool) {
        if showHotSearch, let suggestedKeyword {
            field.placeholderString = suggestedKeyword
            placeholderQuery = suggestedKeyword
        } else {
            field.placeholderString = String(localized: "搜索音乐、歌手、专辑")
            placeholderQuery = ""
        }
    }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func resignFocus() {
        window?.makeFirstResponder(nil)
    }

    private func setFocused(_ focused: Bool) {
        // AppKit can give the shared table editor an opaque text background.
        if focused, style == .list {
            field.currentEditor()?.drawsBackground = false
        }
        guard focused != isFocused else { return }
        isFocused = focused
        updateFocusRing(animated: true)
        onFocusChange?(focused)
    }

    @objc private func clearText() {
        field.stringValue = ""
        updateClearVisibility()
        onTextChange?("")
        onClear?()
        window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ obj: Notification) {
        updateClearVisibility()
        let editor = field.currentEditor() as? NSTextView
        // Reloading a table while the input method owns the editor breaks composition.
        if style == .list, editor?.hasMarkedText() == true { return }
        let current = editor?.string ?? field.stringValue
        onTextChange?(current)
        if current.isEmpty {
            onClear?()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if let commandHandler, commandHandler(selector) { return true }
        if style != .page, selector == #selector(NSResponder.cancelOperation(_:)) {
            if field.stringValue.isEmpty { resignFocus() } else { clearText() }
            return true
        }
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let query = field.stringValue.trimmingCharacters(in: .whitespaces)
        let effective = query.isEmpty ? placeholderQuery : query
        guard !effective.isEmpty else { return true }
        onSubmit?(effective)
        window?.makeFirstResponder(nil)
        return true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        setFocused(false)
    }
}

/// Reports when the transparent text field gains focus.
private final class FocusReportingTextField: NSTextField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }
}
#endif
