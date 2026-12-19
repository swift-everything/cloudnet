import Testing
@testable import KumoneCore

@Suite("Navigation destination tests")
struct NavigationDestinationTests {
    @Test func doesNotAppendTheCurrentDestination() {
        var destinations: [Destination] = [.artist(42)]

        destinations.appendIfNotCurrent(.artist(42))

        #expect(destinations == [.artist(42)])
    }

    @Test func appendsADifferentDestination() {
        var destinations: [Destination] = [.album(7)]

        destinations.appendIfNotCurrent(.artist(42))

        #expect(destinations == [.album(7), .artist(42)])
    }
}

#if os(macOS)
import AppKit

@MainActor
@Suite("Page transitions")
struct PageStackTransitionTests {
    @Test func outgoingPageStaysInvisibleUntilCompletion() throws {
        let root = CALayer()
        let detail = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        for forward in [true, false] {
            let incoming = forward ? detail : root
            let outgoing = forward ? root : detail
            PageStackController.addPageAnimations(incoming: incoming, outgoing: outgoing,
                                                  forward: forward, width: 800, duration: 0.3)
            let fade = try #require(outgoing.animation(forKey: "pageFade") as? CAKeyframeAnimation)
            #expect(fade.values?.first as? NSNumber == 1)
            // Simulate Core Animation removing the fade before the view is
            // hidden or detached by the transaction's completion block.
            outgoing.removeAnimation(forKey: "pageFade")
            incoming.removeAnimation(forKey: "pageFade")
            #expect(outgoing.opacity == 0)
            #expect(incoming.opacity == 1)
        }
    }

    @Test func changingRootRemovesPagesStillFinishingAPop() {
        let stack = PageStackController()
        let root = NSViewController()
        root.view = NSView()
        stack.setRoot(root)
        // During pop the leaving controller is still attached but no longer
        // has a stack entry.
        let leaving = NSViewController()
        leaving.view = NSView()
        stack.addChild(leaving)
        stack.view.addSubview(leaving.view)

        let replacement = NSViewController()
        replacement.view = NSView()
        stack.setRoot(replacement)
        #expect(leaving.parent == nil)
        #expect(leaving.view.superview == nil)
        #expect(stack.view.subviews == [replacement.view])
        #expect(stack.topController === replacement)
    }
}
#endif
