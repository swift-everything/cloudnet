#if os(macOS)
import AppKit
import Testing
@testable import KumoneCore

@Suite("Mini player")
struct MiniPlayerLayoutTests {
    private let area = NSRect(x: 50, y: 40, width: 1440, height: 860)
    private let initial = NSRect(x: 150, y: 510, width: 320, height: 320)

    @Test func detailGrowsVerticallyAndCollapsesToTheSameSquare() {
        let open = MiniPlayerLayout(showsArtwork: true, showsDetail: true)
        let closed = MiniPlayerLayout(showsArtwork: true, showsDetail: false)
        let loaded = open.frame(from: initial, detailHeight: 310, in: area)
        #expect(loaded.width == initial.width)
        #expect(loaded.maxY == initial.maxY)
        #expect(loaded.height == initial.height + 310)
        #expect(closed.frame(from: loaded, detailHeight: 310, in: area) == initial)
        for height: CGFloat in [520, 610, 770] {
            let proposed = NSSize(width: 320, height: height)
            #expect(open.size(for: proposed, availableHeight: area.height) == proposed)
            #expect(closed.size(for: proposed, availableHeight: area.height) == initial.size)
        }
    }

    @Test func expansionRespectsTheVisibleScreenAndMinimumDetail() {
        let open = MiniPlayerLayout(showsArtwork: true, showsDetail: true)
        let nearBottom = NSRect(x: 1300, y: area.minY, width: 490, height: 490)
        let frame = open.frame(from: nearBottom, detailHeight: 900, in: area)
        #expect(area.contains(frame))
        #expect(frame.height == area.height)
        let short = open.size(for: NSSize(width: 480, height: 400), availableHeight: 610)
        #expect(short.height == 610)
        #expect(short.height - short.width == MiniPlayerLayout.minimumDetail)
    }

    @Test func scaleKeepsArtworkSquareAndDrawerInsideScreen() {
        let open = MiniPlayerLayout(showsArtwork: true, showsDetail: true)
        let closed = MiniPlayerLayout(showsArtwork: true, showsDetail: false)
        let scaled = NSRect(x: 100, y: 80, width: 480, height: 480)
        let frame = open.frame(from: scaled, detailHeight: 310, in: area, scale: 1.5)
        #expect(area.contains(frame))
        #expect(frame.height == area.height)
        #expect(frame.height - frame.width >= 1.5 * MiniPlayerLayout.minimumDetail)
        #expect(closed.frame(from: frame, detailHeight: 0, in: area, scale: 1.5).size == scaled.size)
    }

    @Test func compactModeAlsoAllowsResizingThePage() {
        let compact = MiniPlayerLayout(showsArtwork: false, showsDetail: true)
        let closed = MiniPlayerLayout(showsArtwork: false, showsDetail: false)
        let frame = compact.frame(from: initial, detailHeight: 420, in: area)
        #expect(frame.height == MiniPlayerLayout.compactHeight + 420)
        #expect(closed.frame(from: frame, detailHeight: 420, in: area).height == MiniPlayerLayout.compactHeight)
    }
}
#endif
