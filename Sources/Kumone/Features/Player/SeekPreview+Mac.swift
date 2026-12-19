#if os(macOS)
import AppKit
import Combine

/// A single non-interactive bubble, positioned in window content coordinates.
@MainActor
final class SeekPreview: NSView {
    private let glass = GlassBackgroundView(shape: .rounded(13))
    private let time = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold))
    private let lyric = NSTextField.label(font: .systemFont(ofSize: 12, weight: .medium))
    private var bag = CancellableBag()

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(glass)
        for label in [time, lyric] {
            label.lineBreakMode = .byTruncatingTail
            glass.contentView.addSubview(label)
        }
        SettingsManager.shared.$showsSeekPreview.sinkOnMain { [weak self] on in
            if !on { self?.hide() }
        }.store(in: &bag)
        PlayerService.shared.$currentTrack.dropFirst().sinkOnMain { [weak self] _ in self?.hide() }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
            .sinkOnMain { [weak self] _ in self?.hide() }.store(in: &bag)
        PlayerService.shared.$showNowPlaying.dropFirst().sinkOnMain { [weak self] _ in self?.hide() }.store(in: &bag)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func hide() { removeFromSuperview() }

    static func line(at seconds: Double, in lyrics: ParsedLyrics?) -> String {
        guard let lyrics, !lyrics.isInstrumental, let i = lyrics.activeIndex(at: seconds),
              lyrics.lines[i].end >= seconds else { return "" }
        return lyrics.lines[i].text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func show(_ event: NSEvent, from source: NSView, rail: CGRect, duration: Double) {
        let point = source.convert(event.locationInWindow, from: nil)
        guard SettingsManager.shared.showsSeekPreview, duration > 0, duration.isFinite, rail.width > 0,
              let container = source.window?.contentView, !source.isHiddenOrHasHiddenAncestor,
              rail.insetBy(dx: -1, dy: -4).contains(point),
              HoverSync.containsHit(source, at: event.locationInWindow) else { hide(); return }
        let seconds = min(1, max(0, (point.x - rail.minX) / rail.width)) * duration
        time.stringValue = Formatters.duration(seconds)
        lyric.stringValue = Self.line(at: seconds, in: LyricsFeed.shared.lyrics)
        let tw = ceil(time.textSize.width)
        let w = min(320, container.bounds.width - 20, tw + 24 + (lyric.stringValue.isEmpty ? 0 : ceil(lyric.textSize.width) + 10))
        let anchor = source.convert(CGPoint(x: point.x, y: rail.minY), to: container)
        let x = min(max(10, anchor.x - w/2), container.bounds.width - 10 - w)
        frame = CGRect(x: round(x), y: round(anchor.y + (container.isFlipped ? -44 : 12)), width: w, height: 32)
        glass.frame = bounds
        time.frame = CGRect(x: 12, y: 8, width: tw+1, height: 16)
        lyric.frame = CGRect(x: 22+tw, y: 8, width: max(0, w-tw-34), height: 16)
        if superview !== container { container.addSubview(self, positioned: .above, relativeTo: nil) }
    }
}
#endif
