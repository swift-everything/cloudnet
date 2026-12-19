#if os(macOS)
import AppKit

/// Keep the page and segment in sync when a cloud track or FM removes an action.
final class RegularColumnSwitchView: NSView {
    private(set) var pages: [RegularColumnPage] = []
    var onChange: ((RegularColumnPage) -> Void)?
    private let control = GlassSegmentedControl(titles: [String(localized: "歌词")], controlSize: .large)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        appearance = NSAppearance(named: .darkAqua)
        control.onChange = { [weak self] index in
            guard let self, self.pages.indices.contains(index) else { return }
            self.onChange?(self.pages[index])
        }
        control.setAccessibilityLabel(String(localized: "播放视图"))
        control.setAccessibilityIdentifier("nowPlayingColumnSwitch")
        addSubview(control)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(selection: RegularColumnPage, comments: Bool, queue: Bool) {
        var options: [RegularColumnPage] = [.lyrics]
        if comments { options.append(.comments) }
        if queue { options.append(.queue) }
        if options != pages {
            pages = options
            // Reset before reducing the number of segments.
            control.selectedSegment = 0
            control.segments = options.map { page in
                switch page {
                case .lyrics: .init(String(localized: "歌词"), symbol: "quote.bubble.fill", iconOnly: true)
                case .comments: .init(String(localized: "评论"), symbol: "bubble.left.and.bubble.right.fill", iconOnly: true)
                case .queue: .init(String(localized: "播放队列"), symbol: "list.bullet", iconOnly: true)
                }
            }
            isHidden = options.count < 2
            invalidateIntrinsicContentSize()
        }
        control.selectedSegment = options.firstIndex(of: selection) ?? 0
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        // One square target per symbol, including the optional comments tab.
        let side = max(36, control.intrinsicContentSize.height)
        return NSSize(width: CGFloat(pages.count) * side, height: side)
    }

    override func layout() {
        super.layout()
        control.frame = bounds
    }
}
#endif
