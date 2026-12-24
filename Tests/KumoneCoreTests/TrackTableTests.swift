#if os(macOS)
import AppKit
import Testing
@testable import KumoneCore

/// The native song list (`TrackListController`): the page header scrolls as
/// the first row and its footer as the last, song rows keep a fixed height,
/// and content updates leave the chrome and the scroll position alone.
@Suite("Native song-list geometry")
@MainActor
struct TrackTableTests {
    private let songHeight = TrackRowStyle.full.desktopRowHeight + 1

    @Test func libraryRowSizesStayConsistentAcrossReloads() throws {
        for (layout, height, cover) in [(TrackRowLayout.compactLibrary, CGFloat(38), CGFloat(30)),
                                        (.spaciousLibrary, 56, 42)] {
            let list = TrackListController(style: .compact, rowLayout: layout)
            list.view.frame = NSRect(x: 0, y: 0, width: 784, height: 640)
            list.view.layoutSubtreeIfNeeded()
            let table = try #require(list.scrollView.documentView as? NSTableView)
            for detail in ["16 分钟前", "100 次"] {
                list.trailingTexts = [1: detail]
                list.setTracks(tracks(12))
                table.layoutSubtreeIfNeeded()
                #expect(table.rect(ofRow: 1).height == height + 1)
                #expect(table.rect(ofRow: 12).height == height + 1)
                let row = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TrackRowView)
                row.layoutSubtreeIfNeeded()
                let views = row.subviews.flatMap(\.subviews)
                let artwork = try #require(views.compactMap { $0 as? TrackArtworkButton }.first)
                #expect(artwork.frame.size == NSSize(width: cover, height: cover))
                let artists = try #require(views.compactMap { $0 as? InlineLinksLabel }.first { !$0.isHidden })
                let labels = views.compactMap { $0 as? NSTextField }
                let title = try #require(labels.first { $0.stringValue == "Song 0" })
                let trailing = try #require(labels.first { $0.stringValue == detail })
                #expect(title.frame.maxX < artists.frame.minX)
                #expect(artists.frame.maxX < trailing.frame.minX)
                #expect(abs(title.frame.midY - artists.frame.midY) <= 1)
            }
        }
    }

    @Test func offscreenHeaderRetainsItsHeightAcrossContentUpdates() throws {
        let list = makeList(header: 246)
        list.setTracks(tracks(1_200))
        let table = try #require(list.scrollView.documentView as? NSTableView)
        table.scrollRowToVisible(1_200)
        table.layoutSubtreeIfNeeded()
        let lastSong = table.rect(ofRow: 1_200)
        #expect(lastSong.height == songHeight)
        #expect(table.rect(ofRow: 0).height == 246)

        list.scrollView.contentView.scroll(to: NSPoint(x: 0, y: lastSong.minY - 500))
        let offset = list.scrollView.contentView.bounds.origin
        list.setTracks(tracks(1_200))
        table.layoutSubtreeIfNeeded()
        #expect(table.rect(ofRow: 1_200) == lastSong)
        #expect(list.scrollView.contentView.bounds.origin == offset)
    }

    @Test func filteringKeepsHeaderAndFooterHeightsIncludingEmptyResults() throws {
        let list = makeList(header: 246, footer: 100)
        let table = try #require(list.scrollView.documentView as? NSTableView)
        let footerHeight = table.rect(ofRow: 1).height
        for count in [1_200, 2, 0, 90] {
            list.setTracks(tracks(count))
            #expect(table.numberOfRows == count + 2)
            #expect(table.rect(ofRow: 0).height == 246)
            if count > 0 { #expect(table.rect(ofRow: count).height == songHeight) }
            let footer = table.rect(ofRow: count + 1)
            if count == 0 { #expect(footer.minY == 246) }
            #expect(footer.height == footerHeight)
        }
        // The footer row carries the player clearance after its content.
        #expect(footerHeight == 100 + list.bottomClearance)
    }

    @Test func listSearchAcceptsTheFirstClickAndKeepsEditingAcrossResults() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let header = FixedHeightView(height: 120)
        let search = CapsuleSearchField(listPlaceholder: "搜索歌单内歌曲")
        header.addSubview(search)
        NSLayoutConstraint.activate([
            search.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -24),
            search.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])
        let list = makeList(headerView: header)
        window.contentView = list.view
        let table = try #require(list.scrollView.documentView as? NSTableView)
        let songs = tracks(335)
        list.setTracks(songs)
        table.layoutSubtreeIfNeeded()

        for point in [NSPoint(x: 14, y: 16), NSPoint(x: 78, y: 16), NSPoint(x: 154, y: 4)] {
            _ = window.makeFirstResponder(table)
            let location = search.convert(point, to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
            let target = try #require(list.view.hitTest(location) as? CapsuleSearchField)
            #expect(target === search)
            #expect(search.acceptsFirstMouse(for: event))
            #expect(table.validateProposedFirstResponder(search, for: event))
            // The unit test window is not ordered on screen.
            target.mouseDown(with: event)
            #expect(search.hasFocus)
        }
        var changes: [String] = []
        search.onTextChange = { changes.append($0) }
        let editor = try #require(window.firstResponder as? NSTextView)
        let selection = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("xuan", selectedRange: NSRange(location: 4, length: 0), replacementRange: selection)
        #expect(changes.isEmpty)
        editor.insertText("旋转", replacementRange: selection)
        #expect(changes.last == "旋转")
        list.setTracks([], queue: songs)
        table.layoutSubtreeIfNeeded()
        let next = try #require(window.firstResponder as? NSTextView)
        next.insertText("门", replacementRange: selection)
        #expect(changes.last == "旋转门")
        next.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(changes.last == "")
        #expect(search.hasFocus)
    }

    @Test func filteringKeepsTheHeaderSearchFieldEditing() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let header = FixedHeightView(height: 246)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
        header.addSubview(field)
        let list = makeList(footer: 40, headerView: header)
        window.contentView = list.view
        list.setTracks(tracks(1_200))
        let table = try #require(list.scrollView.documentView as? NSTableView)
        table.layoutSubtreeIfNeeded()
        #expect(window.makeFirstResponder(field))
        field.stringValue = "abc"
        field.currentEditor()?.selectedRange = NSRange(location: 3, length: 0)

        for count in [2, 0, 90, 1_200] {
            list.setTracks(tracks(count))
            table.layoutSubtreeIfNeeded()
            #expect(field.currentEditor() != nil)
            #expect(window.firstResponder === field.currentEditor())
            // Still typing at the end, not with the text selected.
            #expect(field.currentEditor()?.selectedRange == NSRange(location: 3, length: 0))
            // The footer moved to a row that may have shown a song before.
            if count < 10 {
                let footer = table.view(atColumn: 0, row: count + 1, makeIfNecessary: false)
                #expect(footer != nil)
                #expect(!(footer is TrackRowView))
            }
        }
    }

    @Test func contentSizedChromeUpdatesWithoutChangingSongHeights() throws {
        let header = FixedHeightView(height: 220)
        let footer = FixedHeightView(height: 80)
        let list = makeList(headerView: header, footerView: footer)
        list.setTracks(tracks(30))
        let table = try #require(list.scrollView.documentView as? NSTableView)
        #expect(table.rect(ofRow: 0).height == 220)
        #expect(table.rect(ofRow: 31).height == 80 + list.bottomClearance)
        header.height = 60
        footer.height = 320
        list.headerDidChange()
        list.footerDidChange()
        #expect(table.rect(ofRow: 0).height == 60)
        #expect(table.rect(ofRow: 31).height == 320 + list.bottomClearance)
        #expect(table.rect(ofRow: 1).height == songHeight)
    }

    @Test func wrappedHeaderAdaptsToWindowWidth() throws {
        let label = WrappingLabel(wrappingLabelWithString: String(repeating: "An artist and a long album description. ",
                                                                  count: 12))
        label.font = .systemFont(ofSize: 14)
        let list = makeList(headerView: label, insets: NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24))
        list.setTracks(tracks(1))
        let table = try #require(list.scrollView.documentView as? NSTableView)
        list.view.layoutSubtreeIfNeeded()
        let wideHeight = table.rect(ofRow: 0).height
        list.view.frame.size.width = 300
        list.view.needsLayout = true
        list.view.layoutSubtreeIfNeeded()
        #expect(table.rect(ofRow: 0).height > wideHeight)
        #expect(table.rect(ofRow: 1).height == songHeight)
    }

    @Test func mouseMovementUnderThePlayerCannotHighlightASong() throws {
        let list = makeList()
        let rect = list.view.bounds
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let page = FlippedView(frame: rect)
        window.contentView = page
        defer { window.contentView = nil }
        page.addSubview(list.view)
        list.setTracks(tracks(20))
        page.layoutSubtreeIfNeeded()
        let table = try #require(list.scrollView.documentView as? NSTableView)
        let row = try #require(table.view(atColumn: 0, row: 5, makeIfNecessary: true) as? TrackRowView)
        let y = table.convert(table.rect(ofRow: 5), to: page).midY
        let bar = PlayerBarView(frame: NSRect(x: 0, y: y - 28, width: rect.width, height: Theme.Layout.playerChromeClearance))
        page.addSubview(bar)
        page.layoutSubtreeIfNeeded()
        func move(to x: CGFloat) throws {
            let point = page.convert(NSPoint(x: x, y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0))
            table.mouseMoved(with: event)
        }
        try move(to: 60)
        #expect(row.isHovering)
        try move(to: 108)
        #expect(!row.isHovering)
        try move(to: 450)
        #expect(!row.isHovering)
        try move(to: 840)
        #expect(row.isHovering)
    }

    // MARK: Fixtures

    private func makeList(header: CGFloat? = nil, footer: CGFloat? = nil, headerView: NSView? = nil,
                          footerView: NSView? = nil, insets: NSEdgeInsets = NSEdgeInsets()) -> TrackListController {
        let list = TrackListController(style: .full)
        list.view.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        list.view.layoutSubtreeIfNeeded()
        list.setHeader(headerView ?? header.map(FixedHeightView.init(height:)), insets: insets)
        list.setFooter(footerView ?? footer.map(FixedHeightView.init(height:)))
        return list
    }

    private func tracks(_ count: Int) -> [Track] {
        (0..<count).map { index in
            Track(id: index + 1, name: "Song \(index)", artists: [ArtistRef(id: 1, name: "Artist")],
                  album: AlbumRef(id: 1, name: "Album", picUrl: nil), durationMS: 180_000)
        }
    }

    /// Wraps at the width it is laid out at, as the pages' description labels do.
    private final class WrappingLabel: NSTextField {
        override func layout() {
            super.layout()
            if abs(preferredMaxLayoutWidth - bounds.width) > 0.5 { preferredMaxLayoutWidth = bounds.width }
        }
    }

    /// Chrome of a set height, like a page header measured by Auto Layout.
    private final class FixedHeightView: NSView {
        var height: CGFloat { didSet { invalidateIntrinsicContentSize() } }

        init(height: CGFloat) {
            self.height = height
            super.init(frame: NSRect(x: 0, y: 0, width: 100, height: height))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: height) }
    }
}
#endif
