#if os(macOS)
import AppKit
import Combine

enum MacInterfaceScale: Int, CaseIterable {
    case automatic = 0, small = 90, standard = 100, medium = 110, large = 125
    case larger = 150, extraLarge = 175, maximum = 200

    var title: String {
        self == .automatic ? String(localized: "自动（按显示器）") : "\(rawValue)%"
    }

    // NSScreen.frame is already in macOS points. A 4K panel running in
    // 1920 × 1080 HiDPI mode must not get a second 2× multiplier.
    func factor(for screen: NSSize) -> CGFloat {
        if self != .automatic { return CGFloat(rawValue) / 100 }
        let short = min(screen.width, screen.height)
        let long = max(screen.width, screen.height)
        switch min(short, long * 9 / 16) {
        case 2160...: return 1.75
        case 1620...: return 1.5
        case 1260...: return 1.25
        case 1152...: return 1.1
        default: return 1
        }
    }

    func fittedFactor(for screen: NSSize, available: NSSize, minimum: NSSize) -> CGFloat {
        let requested = factor(for: screen)
        guard available.width > 0, available.height > 0 else { return requested }
        return min(requested, available.width / minimum.width, available.height / minimum.height)
    }
}

extension NSSize {
    func scaled(by factor: CGFloat) -> NSSize {
        NSSize(width: width * factor, height: height * factor)
    }
}

/// Keep the window's coordinate system native. Only the canvas below it
/// uses logical layout points, including AppKit hit tests and text editing.
final class InterfaceScaleView: NSView {
    private let canvas = NSView()
    private let content: NSView
    var factor: CGFloat = 1 {
        didSet { if oldValue != factor { arrange() } }
    }

    init(content: NSView) {
        self.content = content
        super.init(frame: NSRect(origin: .zero, size: content.frame.size))
        addSubview(canvas)
        canvas.addSubview(content)
        arrange()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resizeSubviews(withOldSize oldSize: NSSize) { arrange() }

    private func arrange() {
        let logical = NSRect(origin: .zero, size: bounds.size.scaled(by: 1 / factor))
        if canvas.frame != bounds { canvas.frame = bounds }
        if canvas.bounds != logical { canvas.bounds = logical }
        if content.frame != logical { content.frame = logical }
    }
}

/// Each window follows its own screen, including while Settings is on a
/// different display. AppKit owns the title bar and standard window buttons.
final class InterfaceScaleController: NSViewController {
    private let page: NSViewController
    private let minimum: NSSize
    private let preferred: NSSize?
    private var bag = CancellableBag()
    private var updating = false
    private var selection = MacInterfaceScale.automatic
    private(set) var factor: CGFloat = 1
    // The mini player keeps its square cover and resizable drawer.
    var resizePlayer: ((_ previousFactor: CGFloat) -> Void)?

    init(_ page: NSViewController, minimum: NSSize, preferred: NSSize? = nil) {
        self.page = page
        self.minimum = minimum
        self.preferred = preferred
        super.init(nibName: nil, bundle: nil)
        addChild(page)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = InterfaceScaleView(content: page.view)
    }

    func observe(_ window: NSWindow) {
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeScreenNotification, NSWindow.didChangeBackingPropertiesNotification,
                     NSApplication.didChangeScreenParametersNotification] {
            center.publisher(for: name)
                .sinkOnMain { [weak self, weak window] note in
                    guard note.name == NSApplication.didChangeScreenParametersNotification
                            || note.object as? NSWindow === window else { return }
                    self?.update()
                }
                .store(in: &bag)
        }
        SettingsManager.shared.$interfaceScale
            .sinkDistinctOnMain { [weak self] selection in
                self?.selection = selection
                self?.update()
            }.store(in: &bag)
    }

    private func update() {
        guard !updating, let window = view.window, let screen = window.screen ?? NSScreen.main else { return }
        updating = true
        defer { updating = false }
        let area = screen.visibleFrame
        guard !area.isEmpty else { return }
        let chrome = window.frame.height - view.frame.height
        let available = NSSize(width: area.width, height: area.height - max(0, chrome))
        guard available.height > 0 else { return }
        let next = selection.fittedFactor(for: screen.frame.size, available: available, minimum: minimum)
        let old = factor
        factor = next
        if let resizePlayer {
            resizePlayer(old)
        } else {
            fitWindow(window, in: area, available: available, scaleChanged: old != next)
        }
        (view as? InterfaceScaleView)?.factor = next
        page.view.needsLayout = true
    }

    private func fitWindow(_ window: NSWindow, in area: NSRect, available: NSSize, scaleChanged: Bool) {
        let scaled = minimum.scaled(by: factor)
        let minSize = NSSize(width: min(available.width, ceil(scaled.width)),
                             height: min(available.height, ceil(scaled.height)))
        window.contentMinSize = minSize
        guard !window.styleMask.contains(.fullScreen) else { return }
        let current = view.frame.size
        let ideal = scaleChanged ? preferred?.scaled(by: factor) ?? current : current
        let target = NSSize(width: min(available.width, max(minSize.width, round(ideal.width))),
                            height: min(available.height, max(minSize.height, round(ideal.height))))
        guard target != current else { return }
        var frame = window.frame
        frame.size.width += target.width - current.width
        frame.size.height += target.height - current.height
        frame.origin.x = max(area.minX, min(frame.minX, area.maxX - frame.width))
        frame.origin.y = max(area.minY, min(window.frame.maxY, area.maxY) - frame.height)
        window.setFrame(frame, display: true)
    }
}

extension NSWindow {
    var interfaceScale: CGFloat { (contentViewController as? InterfaceScaleController)?.factor ?? 1 }

    // Leave enough logical room for the page's own back button.
    var pageTitleBarHeight: CGFloat {
        let height = frame.height - contentLayoutRect.height
        return max(32, height / interfaceScale)
    }
}
#endif
