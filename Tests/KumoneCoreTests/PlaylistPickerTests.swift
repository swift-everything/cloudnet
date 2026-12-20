#if os(macOS)
import AppKit
import Testing
@testable import KumoneCore

@MainActor
struct PlaylistPickerTests {
    private let parent = NSWindow(contentRect: NSRect(x: 20, y: 50, width: 860, height: 610),
                                  styleMask: .borderless, backing: .buffered, defer: false)
    private let sheet = NSWindow(contentRect: NSRect(x: 280, y: 330, width: 340, height: 300),
                                 styleMask: .borderless, backing: .buffered, defer: false)

    @Test func onlyPlainEscapeClosesThePicker() throws {
        func dismisses(_ target: NSWindow, code: UInt16 = 53, flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let key = code == 53 ? "\u{1B}" : "\r"
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: target.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            return AddToPlaylistController.shouldDismiss(for: event, sheet: sheet, parent: parent)
        }
        #expect(try dismisses(sheet))
        #expect(try dismisses(parent))
        #expect(try !dismisses(sheet, code: 36))
        #expect(try !dismisses(sheet, flags: .command))
        #expect(try !dismisses(NSWindow()))
    }

    @Test func clicksInsideOrInUnrelatedWindowsPassThrough() throws {
        func dismisses(_ target: NSWindow, _ screenPoint: NSPoint) throws -> Bool {
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown,
                location: target.convertPoint(fromScreen: screenPoint), modifierFlags: [], timestamp: 0,
                windowNumber: target.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            return AddToPlaylistController.shouldDismiss(for: event, sheet: sheet, parent: parent)
        }
        let inside = NSPoint(x: sheet.frame.midX, y: sheet.frame.midY)
        let outside = NSPoint(x: parent.frame.minX + 20, y: parent.frame.minY + 20)
        #expect(try dismisses(parent, outside))
        #expect(try !dismisses(parent, inside))
        #expect(try !dismisses(sheet, inside))
        #expect(try !dismisses(NSWindow(), outside))
    }
}
#endif
