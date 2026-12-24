#if os(macOS)
import AppKit
import Testing
@testable import KumoneCore

@Suite("Floating player bar", .serialized)
@MainActor
struct PlayerBarTests {
    @Test func songTitleUsesPlayerBarAppearanceDuringTrackChanges() throws {
        let bar = PlayerBarView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = bar
        defer { window.contentView = nil }
        let glass = try #require(bar.subviews.compactMap { $0 as? GlassBackgroundView }.first)
        let title = try #require(glass.contentView.subviews.compactMap { $0 as? MarqueeTextView }.first)
        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        let layers = try #require(title.layer?.sublayers?.flatMap { $0.sublayers ?? [] }.compactMap { $0 as? CATextLayer })
        #expect(layers.count == 2)
        for (appearance, other, text) in [(light, dark, "Love Songs"), (dark, light, "这是需要横向滚动的很长的一首歌曲")] {
            window.appearance = appearance
            window.layoutIfNeeded()
            other.performAsCurrentDrawingAppearance {
                title.update(text: text, fontSize: 13, weight: .medium)
            }
            #expect(title.accessibilityValue() as? String == text)
            for layer in layers {
                #expect(layer.string as? String == text)
                #expect(layer.foregroundColor == title.resolvedCGColor(.labelColor))
            }
            // A theme switch without a track change must also recolor both copies.
            window.appearance = other
            window.layoutIfNeeded()
            for layer in layers {
                #expect(layer.foregroundColor == title.resolvedCGColor(.labelColor))
            }
        }
    }

    @Test func widthIsCappedAndCentredWithinThePage() throws {
        let bar = PlayerBarView()
        let glass = try #require(bar.subviews.compactMap { $0 as? GlassBackgroundView }.first)
        for width: CGFloat in [784, 980, 1440, 1821, 710] {
            bar.frame = NSRect(x: 0, y: 0, width: width, height: Theme.Layout.playerChromeClearance)
            bar.layoutSubtreeIfNeeded()
            #expect(glass.frame.width == min(700, width - 40))
            #expect(abs(glass.frame.midX - width / 2) <= 0.5)
            #expect(glass.frame.height == Theme.Layout.playerBarHeight)
            #expect(bar.trackingAreas.contains { $0.rect == glass.frame })
        }
    }

    @Test func modeButtonsDescribeTheCurrentChoice() throws {
        let transport = TransportRowView()
        transport.configure()
        let controls = transport.subviews.compactMap { $0 as? NowPlayingCircleButton }
        let order = try #require(controls.first { $0.symbolName == "shuffle" })
        let loop = try #require(controls.first { $0.symbolName == "repeat" })
        for mini in [false, true] {
            if mini { transport.styleForMiniPlayer(hasTrack: true, overArtwork: true) }
            for mode in RepeatMode.allCases {
                transport.apply(repeat: mode)
                #expect(loop.toolTip == String(localized: "当前：\(mode.menuTitle)"))
                #expect(loop.accessibilityValue() as? String == mode.menuTitle)
                #expect(loop.isActive == (mode != .off))
                #expect(loop.symbolName == (mode == .one ? "repeat.1" : "repeat"))
            }
            for mode in QueueOrder.allCases {
                transport.apply(order: mode)
                #expect(order.toolTip == String(localized: "当前：\(mode.menuTitle)"))
                #expect(order.accessibilityValue() as? String == mode.menuTitle)
                #expect(order.isActive == (mode != .listed))
                #expect(order.symbolName == mode.symbolName)
            }
        }
        #expect(QueueOrder.listed.menuTitle != QueueOrder.shuffled.menuTitle)
    }

    @Test func modeMenusMarkOneChoiceAndRespectAvailability() throws {
        let player = PlayerService.shared
        let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let transport = TransportRowView()
        transport.configure()
        let controls = transport.subviews.compactMap { $0 as? NowPlayingCircleButton }
        let order = try #require(controls.first { $0.symbolName == "shuffle" })
        let loop = try #require(controls.first { $0.symbolName == "repeat" })
        let orders = QueueOrder.allCases.filter { $0 != .autoMix || player.autoMixOrderAvailable }
        let orderMenu = try #require(order.menu(for: event))
        let repeatMenu = try #require(loop.menu(for: event))
        #expect(orderMenu.items.map(\.title) == orders.map(\.menuTitle))
        #expect(repeatMenu.items.map(\.title) == RepeatMode.allCases.map(\.menuTitle))
        #expect(orderMenu.items.filter { $0.state == .on }.map(\.title) == [player.queueOrder.menuTitle])
        #expect(repeatMenu.items.filter { $0.state == .on }.map(\.title) == [player.repeatMode.menuTitle])
        transport.isFM = true
        #expect(order.menu(for: event) == nil)
        #expect(loop.menu(for: event) == nil)
    }

    @Test func gapsShieldTheSameCardAndExposedPageRestoresHover() throws {
        let rect = NSRect(x: 0, y: 0, width: 980, height: 300)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let page = FlippedView(frame: rect)
        window.contentView = page
        defer { window.contentView = nil }
        let card = CoverCardView(frame: NSRect(x: 90, y: 50, width: 160, height: 200))
        page.addSubview(card)
        let bar = PlayerBarView(frame: NSRect(x: 0, y: 150, width: rect.width, height: Theme.Layout.playerChromeClearance))
        page.addSubview(bar)
        page.layoutSubtreeIfNeeded()
        let exposed = page.convert(NSPoint(x: 130, y: 178), to: nil)
        let gap = page.convert(NSPoint(x: 148, y: 178), to: nil)
        HoverSync.sync(window, at: exposed)
        #expect(card.isHovering)
        HoverSync.sync(window, at: gap)
        #expect(!card.isHovering)
        #expect(HoverSync.containsHit(bar, at: gap))
        // An entry from a tracking area *behind* the bar must not undo the correction.
        let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: gap,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, trackingNumber: 1, userData: nil))
        card.mouseEntered(with: event)
        #expect(!card.isHovering)
        HoverSync.sync(window, at: exposed)
        #expect(card.isHovering)
    }

    @Test func coverAndSeekTrackRespondIndependently() throws {
        let rect = NSRect(x: 0, y: 0, width: 900, height: Theme.Layout.playerChromeClearance)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let bar = PlayerBarView(frame: rect)
        window.contentView = bar
        defer { window.contentView = nil }
        bar.layoutSubtreeIfNeeded()
        let glass = try #require(bar.subviews.compactMap { $0 as? GlassBackgroundView }.first)
        let content = glass.contentView
        let cover = try #require(content.subviews.first { $0.subviews.contains { $0 is ArtworkImageView } } as? PressableControl)
        let scrubber = try #require(content.subviews.compactMap { $0 as? ScrubberView }.first)
        let rail = try #require(scrubber.subviews.first { $0 is FlippedView }?.layer?.sublayers?.first)
        let coverPoint = content.convert(NSPoint(x: cover.frame.midX, y: cover.frame.midY), to: nil)
        let seekPoint = content.convert(NSPoint(x: scrubber.frame.midX, y: scrubber.frame.midY), to: nil)
        let coverLayer = try #require(cover.layer)
        let coverFrame = cover.frame
        let scrubberFrame = scrubber.frame
        cover.isEnabled = true
        scrubber.duration = 180
        HoverSync.sync(window, at: coverPoint)
        #expect(cover.isHovering)
        let transform = coverLayer.sublayerTransform
        if MacMotion.reduceMotion {
            #expect(CATransform3DIsIdentity(transform))
        } else {
            let spring = try #require(coverLayer.animation(forKey: "coverHover") as? CASpringAnimation)
            #expect(spring.damping < 2 * sqrt(spring.stiffness * spring.mass))
            #expect(abs(transform.m11 * coverFrame.width - 42) < 0.01)
            #expect(abs(transform.m41 + cover.bounds.midX * (transform.m11 - 1)) < 0.01)
            #expect(abs(transform.m42 + cover.bounds.midY * (transform.m22 - 1)) < 0.01)
        }
        #expect(cover.frame == coverFrame)
        #expect(scrubber.frame == scrubberFrame)
        #expect(rail.bounds.height == 3.5)
        HoverSync.sync(window, at: seekPoint)
        #expect(!cover.isHovering)
        #expect(CATransform3DIsIdentity(coverLayer.sublayerTransform))
        #expect(rail.bounds.height == 5)
        HoverSync.sync(window, clear: true)
        #expect(rail.bounds.height == 3.5)
        cover.isEnabled = false
        HoverSync.sync(window, at: coverPoint)
        #expect(!cover.isHovering)
        #expect(CATransform3DIsIdentity(coverLayer.sublayerTransform))
    }
}
#endif
