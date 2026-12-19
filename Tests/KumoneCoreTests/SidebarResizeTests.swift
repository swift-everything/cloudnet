#if os(macOS)
import AppKit
import Testing
@testable import KumoneCore

@MainActor
@Suite("Sidebar resizing", .serialized)
struct SidebarResizeTests {
    @Test func windowWidthTemporarilyLimitsTheSidebar() {
        for style: MacSidebarStyle in [.classicMaterial, .floatingGlass, .integrated] {
            let padding = style == .floatingGlass ? 2 * SidebarMetrics.contentInset : 0
            let minimum = Theme.Layout.minWindowWidth
            #expect(SidebarMetrics.contentWidth(0, in: minimum, style: style) == SidebarMetrics.minimumWidth)
            #expect(SidebarMetrics.contentWidth(220, in: minimum, style: style) == 220)
            let large = SidebarMetrics.contentWidth(380, in: minimum, style: style)
            #expect(minimum - large - padding == SidebarMetrics.minimumPageWidth)
            #expect(SidebarMetrics.contentWidth(900, in: 1400, style: style) == SidebarMetrics.maximumWidth)
        }
    }

    @Test func movingEdgeUsesWindowCoordinatesAndDoubleClickRestoresDefault() throws {
        let handle = SidebarResizeHandle(frame: NSRect(x: 222, y: 52, width: 10, height: 540))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1220, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView?.addSubview(handle)
        defer { window.contentView = nil }
        var saved: [CGFloat] = []
        handle.onResize = { [weak handle] value, finished in
            handle?.currentWidth = value
            handle?.frame.origin.x = value + 2
            if finished { saved.append(value) }
        }
        func send(_ type: NSEvent.EventType, x: CGFloat, clicks: Int = 1) throws {
            let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 140),
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: clicks, pressure: 0))
            switch type {
            case .leftMouseDown: handle.mouseDown(with: event)
            case .leftMouseUp: handle.mouseUp(with: event)
            default: handle.mouseDragged(with: event)
            }
        }
        try send(.leftMouseDown, x: 225)
        try send(.leftMouseDragged, x: 268)
        #expect(handle.currentWidth == 263 && saved.isEmpty)
        try send(.leftMouseDragged, x: 306)
        #expect(handle.currentWidth == 301 && saved.isEmpty)
        try send(.leftMouseUp, x: 306)
        #expect(saved == [301])
        try send(.leftMouseDown, x: 306, clicks: 2)
        try send(.leftMouseUp, x: 306, clicks: 2)
        #expect(saved == [301, Theme.Layout.sidebarWidth])
    }
}
#endif
