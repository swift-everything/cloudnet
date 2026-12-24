#if os(macOS)
import AppKit
#endif
import Foundation
import Testing
@testable import KumoneCore

// The hot-search switch (#101) and the lyrics text size (#187). The edits
// to the shared settings are put back afterwards.
@Suite("Display settings", .serialized)
@MainActor
struct DisplaySettingsTests {
    @Test func lyricsFontScaleStaysWithinItsRange() {
        #expect(SettingsManager.normalizedLyricsFontScale(1) == 1)
        #expect(SettingsManager.normalizedLyricsFontScale(1.25) == 1.25)
        #expect(SettingsManager.normalizedLyricsFontScale(0.1) == SettingsManager.lyricsFontScaleRange.lowerBound)
        #expect(SettingsManager.normalizedLyricsFontScale(9) == SettingsManager.lyricsFontScaleRange.upperBound)
        #expect(SettingsManager.normalizedLyricsFontScale(.nan) == 1)
        #expect(SettingsManager.normalizedLyricsFontScale(.infinity) == 1)
        #expect(SettingsManager.lyricsFontScaleRange.contains(1))
    }

    @Test func lyricsFontScaleIsClampedAndKept() {
        let settings = SettingsManager.shared
        let original = settings.lyricsFontScale
        let stored = UserDefaults.standard.object(forKey: SettingsManager.Keys.lyricsFontScale)
        defer {
            settings.lyricsFontScale = original
            UserDefaults.standard.set(stored, forKey: SettingsManager.Keys.lyricsFontScale)
        }

        settings.lyricsFontScale = 1.2
        #expect(settings.lyricsFontScale == 1.2)
        #expect(UserDefaults.standard.double(forKey: SettingsManager.Keys.lyricsFontScale) == 1.2)

        settings.lyricsFontScale = 5
        #expect(settings.lyricsFontScale == SettingsManager.lyricsFontScaleRange.upperBound)
        #expect(UserDefaults.standard.double(forKey: SettingsManager.Keys.lyricsFontScale)
                == SettingsManager.lyricsFontScaleRange.upperBound)
    }

    #if os(macOS)
    @Test func lyricsSizeButtonsFollowTheStoredScaleAndLimits() async throws {
        let settings = SettingsManager.shared
        let original = settings.lyricsFontScale
        let stored = UserDefaults.standard.object(forKey: SettingsManager.Keys.lyricsFontScale)
        defer {
            settings.lyricsFontScale = original
            UserDefaults.standard.set(stored, forKey: SettingsManager.Keys.lyricsFontScale)
        }
        settings.lyricsFontScale = 1
        let card = LyricsOptionsViewController()
        let stack = try #require(card.view as? NSStackView)
        stack.layoutSubtreeIfNeeded()
        let control = try #require(stack.arrangedSubviews.first as? LyricsSizeControl)
        #expect(control.frame.size == control.intrinsicContentSize)
        let slider = try #require(control.subviews.compactMap { $0 as? NSSlider }.first)
        let buttons = control.subviews.compactMap { $0 as? NSButton }
        try #require(buttons.count == 3)
        #expect(buttons[1].title == "100%")
        #expect(control.subviews.allSatisfy { control.bounds.contains($0.frame) })
        #expect(!buttons.contains { $0.frame.intersects(slider.frame) })
        slider.doubleValue = 1.38
        slider.sendAction(slider.action, to: slider.target)
        #expect(settings.lyricsFontScale == 1.4)
        #expect(buttons[1].title == "140%")
        slider.doubleValue = 1.41
        slider.sendAction(slider.action, to: slider.target)
        #expect(slider.doubleValue == 1.4)
        for (button, expected) in [(buttons[0], 1.3), (buttons[2], 1.4), (buttons[1], 1.0)] {
            button.sendAction(button.action, to: button.target)
            // The shortcut and button share the main-actor task in ShortcutManager.
            for _ in 0..<50 where settings.lyricsFontScale != expected { await Task.yield() }
            #expect(settings.lyricsFontScale == expected)
            #expect(slider.doubleValue == expected)
        }
        for _ in 0..<12 { settings.stepLyricsFontScale(by: 1) }
        #expect(settings.lyricsFontScale == 1.6)
        #expect(buttons[1].title == "160%")
        #expect(!buttons[2].isEnabled && buttons[0].isEnabled)
        for _ in 0..<12 { settings.stepLyricsFontScale(by: -1) }
        #expect(settings.lyricsFontScale == 0.8)
        #expect(buttons[1].title == "80%")
        #expect(slider.doubleValue == 0.8)
        #expect(!buttons[0].isEnabled && buttons[2].isEnabled)
        settings.stepLyricsFontScale(by: 1)
        #expect(settings.lyricsFontScale == 0.9)
        #expect(UserDefaults.standard.double(forKey: SettingsManager.Keys.lyricsFontScale) == 0.9)
    }

    @Test func lyricsOptionsOnlyShowsOneButtonBeforeOpening() {
        for placement in [LyricsOptionsButton.Placement.player, .panel] {
            let button = LyricsOptionsButton(placement: placement)
            #expect(button.intrinsicContentSize.width <= 36)
            #expect(button.intrinsicContentSize.width == button.intrinsicContentSize.height)
            let label = placement == .player ? String(localized: "沉浸播放设置") : String(localized: "歌词设置")
            #expect(button.accessibilityLabel() == label)
            #expect(button.subviews.allSatisfy { !($0 is LyricsSizeControl) })
        }
    }

    @Test func interfaceScaleUsesLogicalDisplaySizeAndFitsSmallScreens() {
        let auto = MacInterfaceScale.automatic
        for (width, height, expected) in [(1512, 993, 1.0), (1920, 1080, 1.0), (2560, 1080, 1.0),
                                          (2560, 1440, 1.25), (1440, 2560, 1.25), (3200, 1800, 1.5),
                                          (3840, 2160, 1.75)] {
            let size = NSSize(width: width, height: height)
            #expect(auto.factor(for: size) == CGFloat(expected))
            #expect(MacInterfaceScale.standard.factor(for: size) == 1)
            #expect(MacInterfaceScale.larger.factor(for: size) == 1.5)
        }
        let screen = NSSize(width: 1512, height: 993)
        let available = NSSize(width: 1512, height: 948)
        let minimum = NSSize(width: Theme.Layout.minWindowWidth, height: Theme.Layout.minWindowHeight)
        let capped = MacInterfaceScale.maximum.fittedFactor(for: screen, available: available, minimum: minimum)
        #expect(capped > 1.4 && capped < 1.5)
        #expect(minimum.width * capped <= available.width)
        #expect(minimum.height * capped <= available.height)
        let desktop = NSSize(width: 2560, height: 1440)
        #expect(MacInterfaceScale.maximum.fittedFactor(for: desktop, available: desktop, minimum: minimum) == 2)
    }

    @Test func interfaceScaleUpdatesTheOpenWindowAndPreservesHitTesting() throws {
        let settings = SettingsManager.shared
        let original = settings.interfaceScale
        let key = SettingsManager.Keys.interfaceScale
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            settings.interfaceScale = original
            UserDefaults.standard.set(saved, forKey: key)
        }
        settings.interfaceScale = .standard
        let page = NSViewController()
        page.view = FlippedView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let button = NSView(frame: NSRect(x: 160, y: 40, width: 40, height: 32))
        page.view.addSubview(button)
        let host = InterfaceScaleController(page, minimum: NSSize(width: 240, height: 160))
        let window = NSWindow(contentRect: page.view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentViewController = host
        host.observe(window)
        defer { window.contentViewController = nil }
        let form = SettingsViewController()
        func findPicker(_ parent: NSView) -> FormPopUp<MacInterfaceScale>? {
            if let picker = parent as? FormPopUp<MacInterfaceScale> { return picker }
            for child in parent.subviews {
                if let picker = findPicker(child) { return picker }
            }
            return nil
        }
        let picker = try #require(findPicker(form.view))
        #expect(picker.selectedValue == .standard)
        picker.onSelect?(.large)
        #expect(UserDefaults.standard.integer(forKey: key) == 125)
        #expect(window.interfaceScale == 1.25)
        #expect(page.view.frame.size == NSSize(width: 640, height: 480))
        let center = button.convert(NSPoint(x: 20, y: 16), to: host.view)
        #expect(center.x == 225)
        let hit = host.view.hitTest(host.view.convert(center, to: host.view.superview))
        #expect(hit === button)
        settings.interfaceScale = .standard
        #expect(page.view.frame.size == NSSize(width: 800, height: 600))
        #expect(picker.selectedValue == .standard)
    }

    @Test func immersiveCoverSwitchPersistsAndUpdatesTheOpenPlayer() throws {
        let settings = SettingsManager.shared
        let defaults = UserDefaults.standard
        let keys = [SettingsManager.Keys.immersiveCover, SettingsManager.Keys.nowPlayingMode]
        let saved = keys.map { defaults.object(forKey: $0) }
        let original = (settings.immersiveCover, settings.nowPlayingMode)
        defer {
            (settings.immersiveCover, settings.nowPlayingMode) = original
            for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        }
        settings.nowPlayingMode = .classic
        settings.immersiveCover = false
        let card = LyricsOptionsViewController(placement: .player)
        let stack = try #require(card.view as? NSStackView)
        stack.layoutSubtreeIfNeeded()
        let switches = stack.arrangedSubviews.compactMap { $0 as? NSStackView }
            .flatMap { $0.arrangedSubviews.compactMap { $0 as? FormSwitch } }
        try #require(switches.count == 1)
        let toggle = switches[0]
        #expect(!toggle.isOn)
        let page = NowPlayingViewController()
        page.view.frame = NSRect(x: 0, y: 0, width: 1200, height: 750)
        page.view.layoutSubtreeIfNeeded()
        let cover = try #require(page.coverView)
        let square = cover.frame
        toggle.onChange?(true)
        page.view.layoutSubtreeIfNeeded()
        #expect(page.coverBleed == nil)
        page.prepareCover(NSImage(size: NSSize(width: 100, height: 100)))
        let bleed = try #require(page.coverBleed)
        #expect(cover.frame == bleed.frame)
        #expect(cover.frame.width > square.width)
        #expect(toggle.isOn)
        #expect(defaults.bool(forKey: SettingsManager.Keys.immersiveCover))
        settings.nowPlayingMode = .vinyl
        page.view.layoutSubtreeIfNeeded()
        #expect(page.coverBleed == nil)
        settings.nowPlayingMode = .classic
        settings.immersiveCover = false
        page.view.layoutSubtreeIfNeeded()
        #expect(cover.frame == square)
        #expect(!toggle.isOn)
    }

    @Test func immersiveCoverShadeTracksControlsAndFlippedTransitionPlane() throws {
        for size in [CGSize(width: 960, height: 660), CGSize(width: 1512, height: 982), CGSize(width: 1800, height: 720)] {
            for column in [true, false] {
                let layout = ImmersivePlayerLayout(size: size, hasColumn: column, vinyl: false)
                let cover = ImmersiveCover(layout: layout, size: size, hasColumn: column, controlsHidden: false)
                let idle = ImmersiveCover(layout: layout, size: size, hasColumn: column, controlsHidden: true)
                #expect(idle.frame == cover.frame)
                #expect(abs(cover.frame.midX - layout.artwork.midX) <= 0.5)
                let shade = try #require(cover.mask().mask as? CAGradientLayer)
                let planeShade = try #require(cover.mask(flipped: true).mask as? CAGradientLayer)
                #expect(shade.startPoint == planeShade.endPoint)
                #expect(shade.endPoint == planeShade.startPoint)
                let last = try #require(shade.locations?.last)
                #expect(cover.frame.minY + cover.frame.height * CGFloat(last.doubleValue) <= layout.metadata.minY + 1)
                #expect(idle.controlsStart == nil)
            }
        }
    }

    @Test func immersiveBackgroundSettingsAreLocalToThePlayerCard() throws {
        let defaults = UserDefaults.standard
        let settings = SettingsManager.shared
        let key = SettingsManager.Keys.immersiveBackground
        let stored = defaults.object(forKey: key)
        let original = settings.immersiveBackground
        let scale = settings.lyricsFontScale
        let ambient = settings.mainWindowAmbientBackgroundIntensity
        defer {
            settings.immersiveBackground = original
            defaults.set(stored, forKey: key)
        }
        let panel = LyricsOptionsViewController(placement: .panel)
        #expect((panel.view as? NSStackView)?.arrangedSubviews.count == 1)
        let player = LyricsOptionsViewController(placement: .player)
        let stack = try #require(player.view as? NSStackView)
        stack.layoutSubtreeIfNeeded()
        let control = try #require(stack.arrangedSubviews.last as? ImmersiveBackgroundControl)
        #expect(control.frame.size == control.intrinsicContentSize)
        #expect(control.subviews.allSatisfy { control.bounds.contains($0.frame) })
        let sliders = control.subviews.compactMap { $0 as? NSSlider }
        let reset = try #require(control.subviews.compactMap { $0 as? NSButton }.first)
        let keys = ImmersiveBackground.Parameter.allCases
        try #require(sliders.count == keys.count)
        settings.immersiveBackground = ImmersiveBackground()
        #expect(!reset.isEnabled)
        for (slider, parameter) in zip(sliders, keys) {
            #expect(slider.integerValue == 100)
            slider.doubleValue = slider.minValue
            slider.sendAction(slider.action, to: slider.target)
            #expect(settings.immersiveBackground[parameter] == parameter.range.lowerBound)
        }
        let saved = try #require(defaults.dictionary(forKey: key) as? [String: Int])
        #expect(ImmersiveBackground(saved) == settings.immersiveBackground)
        #expect(reset.isEnabled)
        reset.sendAction(reset.action, to: reset.target)
        #expect(sliders.allSatisfy { $0.integerValue == 100 })
        #expect(settings.immersiveBackground == ImmersiveBackground())
        #expect(settings.lyricsFontScale == scale)
        #expect(settings.mainWindowAmbientBackgroundIntensity == ambient)
        let invalid = ImmersiveBackground(["speed": -1, "brightness": 1000, "unknown": 10])
        #expect(invalid.overrides == ["speed": 0, "brightness": 125])
    }

    @Test func backgroundTracksCoverAndKeepsTextShadeStill() throws {
        let view = NowPlayingBackdropView(frame: NSRect(x: 0, y: 0, width: 980, height: 756))
        let layers = try #require(view.layer?.sublayers?.compactMap { $0 as? CAGradientLayer })
        let shade = try #require(layers.last)
        let glow = try #require(layers.dropLast().last)
        for hasColumn in [true, false] {
            let layout = ImmersivePlayerLayout(size: view.bounds.size, hasColumn: hasColumn, vinyl: false)
            view.setLayout(layout, hasColumn: hasColumn)
            #expect(glow.position.x == layout.artwork.midX)
            #expect(shade.isHidden == !hasColumn)
            #expect(shade.position.x == layout.column.midX)
            #expect(shade.animation(forKey: "drift") == nil)
        }
        view.mix[.glow] = 0
        #expect(glow.opacity == 0 && shade.opacity > 0)
        view.mix[.dimming] = 0
        #expect(shade.opacity == 0)
        view.apply(ArtworkColors(primaryColor: .red, secondaryColor: .yellow), animated: false)
        let wash = try #require(layers.first)
        let normal = try #require((wash.colors as? [CGColor])?.first)
        view.mix[.saturation] = 0
        let gray = try #require((wash.colors as? [CGColor])?.first)
        #expect(normal != gray)
        #expect(NSColor(cgColor: gray)?.saturationComponent == 0)
        #expect(view.hitTest(.zero) == nil)
    }

    @Test func backgroundFlowScalesWithTheWindowWithoutRestarting() throws {
        let view = NowPlayingBackdropView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.isPlaying = true
        func layout(_ width: CGFloat) throws -> CAKeyframeAnimation {
            let size = CGSize(width: width, height: width * 0.7)
            view.setFrameSize(size)
            view.setLayout(ImmersivePlayerLayout(size: size, hasColumn: true, vinyl: false), hasColumn: true)
            let pool = try #require(view.layer?.sublayers?.first { $0.animation(forKey: "drift") != nil })
            return try #require(pool.animation(forKey: "drift") as? CAKeyframeAnimation)
        }
        _ = try layout(1000)
        view.isPlaying = false
        let original = try layout(1000)
        let frames = try #require(original.values as? [NSValue]).map(\.caTransform3DValue)
        let span = try #require(frames.map { abs($0.m41) }.max())
        #expect(span > 180)
        #expect(frames.contains { abs($0.m12) > 0.1 })
        let start = try #require(frames.first)
        let end = try #require(frames.last)
        #expect(abs(start.m41 - end.m41) < 0.001 && abs(start.m42 - end.m42) < 0.001)
        let larger = try layout(2000)
        let scaled = try #require(larger.values as? [NSValue]).map(\.caTransform3DValue)
        let scaledSpan = try #require(scaled.map { abs($0.m41) }.max())
        #expect(abs(scaledSpan - 2 * span) < 0.001)
        #expect(larger.duration == original.duration)
        #expect(larger.timeOffset == original.timeOffset)
        #expect(larger.speed == 0)
    }

    @Test func backgroundMotionOnlyRunsDuringVisiblePlayback() throws {
        let bounds = NSRect(x: 0, y: 0, width: 1020, height: 680)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let view = NowPlayingBackdropView(frame: bounds)
        window.contentView = view
        defer { window.contentView = nil }
        view.setLayout(ImmersivePlayerLayout(size: bounds.size, hasColumn: true, vinyl: false), hasColumn: true)
        let pools = try #require(view.layer?.sublayers?.filter { $0.animation(forKey: "drift") != nil })
        try #require(pools.count == 3)
        func rates() -> [Float] { pools.compactMap { $0.animation(forKey: "drift")?.speed } }
        #expect(rates() == [0, 0, 0])
        view.isPlaying = true
        view.mix[.speed] = 150
        let playing: [Float] = MacMotion.reduceMotion ? [0, 0, 0] : [1.5, 1.5, 1.5]
        #expect(rates() == playing)
        view.isWindowVisible = false
        #expect(rates() == [0, 0, 0])
        view.isWindowVisible = true
        #expect(rates() == playing)
        view.mix[.speed] = 0
        #expect(rates() == [0, 0, 0])
        view.apply(ArtworkColors(primaryColor: .red, secondaryColor: .blue), animated: true)
        for pool in pools {
            #expect(pool.speed == 1)
            let fade = pool.animation(forKey: "colors")
            #expect(MacMotion.reduceMotion ? fade == nil : fade?.duration == 1.5)
        }
    }

    @Test func immersiveContextClicksStopAtThePlayerUntilItCloses() throws {
        final class MenuProbe: NSView {
            var queries = 0
            override func menu(for event: NSEvent) -> NSMenu? {
                queries += 1
                return nil
            }
        }

        let bounds = NSRect(x: 0, y: 0, width: 960, height: 660)
        let window = MainAppWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let shell = FlippedView(frame: bounds)
        window.contentView = shell
        defer { window.contentView = nil }
        let playlist = MenuProbe(frame: bounds)
        let overlay = NowPlayingContainerView(frame: bounds)
        let comment = MenuProbe(frame: NSRect(x: 550, y: 100, width: 270, height: 60))
        shell.addSubview(playlist)
        shell.addSubview(overlay)
        overlay.addSubview(comment)
        comment.addSubview(NSView(frame: comment.bounds))
        #expect(window.nowPlayingContainer === overlay)
        func click(_ type: NSEvent.EventType, at point: NSPoint, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: shell.convert(point, to: nil),
                modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let gap = NSPoint(x: 490, y: 290)
        let row = NSPoint(x: 600, y: 130)
        let right = try click(.rightMouseDown, at: gap)
        #expect(!overlay.handleMouseDown(right))
        let page = NowPlayingViewController()
        overlay.controller = page
        defer { overlay.controller = nil }
        overlay.isActive = true
        #expect(overlay.handleMouseDown(right))
        let left = try click(.leftMouseDown, at: row)
        #expect(!overlay.handleMouseDown(left))
        window.sendEvent(try click(.rightMouseDown, at: row))
        window.sendEvent(try click(.leftMouseDown, at: row, flags: .control))
        #expect(comment.queries == 2)
        #expect(playlist.queries == 0)
        overlay.isActive = false
        #expect(!overlay.handleMouseDown(right))
        #expect(HoverSync.containsHit(playlist, at: right.locationInWindow))
    }

    #if DEBUG
    @Test func hiddenPlayerButtonsOnlyWakeControlsAndNeverReachTheLibrary() throws {
        final class ClickProbe: NSView {
            var clicks = 0
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) { clicks += 1 }
        }

        let settings = SettingsManager.shared
        let original = settings.idleControls
        let stored = UserDefaults.standard.object(forKey: "mac.idleControls")
        defer {
            settings.idleControls = original
            UserDefaults.standard.set(stored, forKey: "mac.idleControls")
        }
        settings.idleControls = 2
        let bounds = NSRect(x: 0, y: 0, width: 1020, height: 740)
        let window = MainAppWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let shell = FlippedView(frame: bounds)
        let library = ClickProbe(frame: bounds)
        let overlay = NowPlayingContainerView(frame: bounds)
        window.contentView = shell
        shell.addSubview(library)
        shell.addSubview(overlay)
        let page = NowPlayingViewController()
        page.view.frame = bounds
        overlay.addSubview(page.view)
        page.view.layoutSubtreeIfNeeded()
        overlay.isActive = true
        overlay.controller = page
        defer { overlay.controller = nil; window.contentView = nil }

        let transport = try #require(page.view.subviews.first { $0 is TransportRowView })
        let button = ClickProbe(frame: transport.bounds)
        transport.addSubview(button)
        let point = NSPoint(x: transport.frame.midX, y: transport.frame.midY)
        let location = page.view.convert(point, to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: location,
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))

        #expect(transport.alphaValue == 0)
        #expect(overlay.hitTest(point) === overlay)
        #expect(overlay.handleMouseDown(click))
        window.sendEvent(click)
        #expect(page.debugIdleTimer != nil)
        #expect(button.clicks == 0 && library.clicks == 0)

        settings.idleControls = 0
        page.beginIdle()
        #expect(overlay.hitTest(point) === button)
        #expect(!overlay.handleMouseDown(click))
        overlay.controller = nil
        #expect(overlay.handleMouseDown(click))
        overlay.isActive = false
        #expect(!overlay.handleMouseDown(click))
        #expect(HoverSync.containsHit(library, at: location))
    }

    @Test func immersiveIdleIgnoresLyricsAndStationaryPointerButRearmsAtHiddenControls() async throws {
        let settings = SettingsManager.shared
        let original = settings.idleControls
        let stored = UserDefaults.standard.object(forKey: "mac.idleControls")
        defer {
            settings.idleControls = original
            UserDefaults.standard.set(stored, forKey: "mac.idleControls")
        }
        settings.idleControls = 1
        let bounds = NSRect(x: 0, y: 0, width: 960, height: 660)
        let window = MainAppWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let overlay = NowPlayingContainerView(frame: bounds)
        window.contentView = overlay
        let page = NowPlayingViewController()
        page.view.frame = bounds
        overlay.addSubview(page.view)
        page.view.layoutSubtreeIfNeeded()
        overlay.controller = page
        defer { overlay.controller = nil; window.contentView = nil }
        func move(_ x: CGFloat, _ y: CGFloat) throws {
            let point = page.view.convert(NSPoint(x: x, y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 0, pressure: 0))
            window.sendEvent(event)
        }
        let timer = try #require(page.debugIdleTimer)
        let deadline = timer.fireDate
        try move(710, 300)
        try move(740, 295)
        #expect(timer.fireDate == deadline)
        try move(120, 25)
        let cover = try #require(page.coverView)
        let originalCover = cover.frame
        let links = try #require(page.view.subviews.first { $0 is TrackLinksView })
        let transport = try #require(page.view.subviews.first { $0 is TransportRowView })
        let originalTransport = transport.frame
        await NSAnimationContext.runAnimationGroup { _ in timer.fire() }
        #expect(abs(cover.frame.midY - bounds.midY) <= 0.5)
        #expect(links.alphaValue == 0 && transport.alphaValue == 0)
        #expect(transport.frame == originalTransport)
        try move(120, 25)
        try move(680, 340)
        #expect(page.debugIdleTimer == nil)
        try move(124, 25)
        #expect(cover.frame == originalCover)
        #expect(transport.frame == originalTransport)
        let rearmed = try #require(page.debugIdleTimer)
        overlay.controller = nil
        #expect(!rearmed.isValid)
    }

    @Test func artworkOnlyStartsQuietAndDistinguishesCrossingFromHovering() throws {
        let settings = SettingsManager.shared
        let original = settings.idleControls
        let stored = UserDefaults.standard.object(forKey: "mac.idleControls")
        defer {
            settings.idleControls = original
            UserDefaults.standard.set(stored, forKey: "mac.idleControls")
        }
        settings.idleControls = 2
        let bounds = NSRect(x: 0, y: 0, width: 1020, height: 740)
        let window = MainAppWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let overlay = NowPlayingContainerView(frame: bounds)
        window.contentView = overlay
        let page = NowPlayingViewController()
        page.view.frame = bounds
        overlay.addSubview(page.view)
        page.view.layoutSubtreeIfNeeded()
        overlay.controller = page
        defer { overlay.controller = nil; window.contentView = nil }
        let cover = try #require(page.coverView)
        let frame = cover.frame
        let links = try #require(page.view.subviews.first { $0 is TrackLinksView })
        let transport = try #require(page.view.subviews.first { $0 is TransportRowView })
        func move(_ x: CGFloat, _ y: CGFloat) throws {
            let point = page.view.convert(NSPoint(x: x, y: y), to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point,
                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1, clickCount: 0, pressure: 0))
            window.sendEvent(event)
        }
        #expect(links.alphaValue == 0 && transport.alphaValue == 0)
        #expect(page.debugIdleTimer == nil)
        try move(frame.midX, frame.midY)
        let pending = try #require(page.debugCoverHoverTimer)
        try move(840, 300)
        #expect(!pending.isValid && page.debugIdleTimer == nil)
        try move(frame.midX, frame.midY)
        try #require(page.debugCoverHoverTimer).fire()
        let activeFrame = cover.frame
        let originalLayout = ImmersivePlayerLayout(size: bounds.size, hasColumn: true, vinyl: false)
        #expect(activeFrame == originalLayout.artwork)
        #expect(transport.frame == originalLayout.transport)
        try #require(page.debugIdleTimer).fire()
        #expect(cover.frame == frame)
        #expect(transport.frame == originalLayout.transport)
        try move(frame.midX, frame.maxY + 6)
        #expect(page.debugIdleTimer != nil)
        #expect(page.debugCoverHoverTimer == nil)
        #expect(cover.frame == activeFrame)
        overlay.controller = nil
        overlay.controller = page
        #expect(cover.frame == frame)
        #expect(links.alphaValue == 0 && transport.alphaValue == 0)
        try move(frame.midX - 12, frame.midY)
        let leaving = try #require(page.debugCoverHoverTimer)
        overlay.controller = nil
        #expect(!leaving.isValid)
    }

    @Test func immersiveWindowControlsFollowFullScreenWithoutResizingOrRebuilding() {
        let bounds = NSRect(x: 0, y: 0, width: 960, height: 660)
        let window = MainAppWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        let overlay = NowPlayingContainerView(frame: bounds)
        window.contentView = overlay
        let page = NowPlayingViewController()
        page.view.frame = bounds
        overlay.addSubview(page.view)
        overlay.controller = page
        defer { overlay.controller = nil; window.contentView = nil }
        #expect(page.debugWindowControls.frame.minX == 100)
        window.fullScreenTarget = true
        #expect(page.debugWindowControls.frame.minX == 8)
        window.fullScreenTarget = false
        #expect(page.debugWindowControls.frame.minX == 100)
        overlay.controller = nil
        window.fullScreenTarget = true
        overlay.controller = page
        #expect(page.debugWindowControls.frame.minX == 8)
        window.fullScreenTarget = nil
        #expect(page.debugWindowControls.frame.minX == 100)
    }

    @Test func miniPlayerReanchorsPausedLyricsAfterExpandingVertically() async throws {
        let feed = LyricsFeed.shared
        let lines = (0..<28).map { i in
            LyricLine(id: i, time: Double(i), end: Double(i + 1), text: "Line \(i)")
        }
        feed.debugOverride(ParsedLyrics(lines: lines))
        defer { feed.debugOverride(nil) }
        let list = LyricsListView(metrics: .panel)
        let scroll = try #require(list.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        list.setFrameSize(NSSize(width: 326, height: 4))
        list.layoutSubtreeIfNeeded()
        feed.debugSetActive(13)
        for height in [204, 156, 210] {
            list.setFrameSize(NSSize(width: 326, height: CGFloat(height)))
            list.layoutSubtreeIfNeeded()
            let row = try #require(document.subviews.first {
                !$0.isHidden && $0.accessibilityLabel() == lines[13].text
            })
            #expect(abs(row.frame.midY - scroll.contentView.bounds.midY) <= 1)
        }
    }

    @Test func immersiveLyricsCenterTheWholeLineAtBothEndsAndAfterResize() async throws {
        let settings = SettingsManager.shared
        let key = SettingsManager.Keys.immersiveLyricsCentered
        let stored = UserDefaults.standard.object(forKey: key)
        let original = settings.immersiveLyricsCentered
        defer {
            settings.immersiveLyricsCentered = original
            UserDefaults.standard.set(stored, forKey: key)
        }
        settings.immersiveLyricsCentered = true
        let player = LyricsOptionsViewController(placement: .player)
        let stack = try #require(player.view as? NSStackView)
        stack.layoutSubtreeIfNeeded()
        let alignmentRow = try #require(stack.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
        let control = try #require(alignmentRow.arrangedSubviews.last as? GlassSegmentedControl)
        #expect(control.selectedSegment == 1)
        #expect(alignmentRow.bounds.contains(control.frame))
        #expect(control.frame.width >= control.intrinsicContentSize.width - 1)
        let samples = ["第一句", String(repeating: "一行放不下的歌词", count: 5), "最后一句"]
        let lines = samples.enumerated().map { index, text in
            LyricLine(id: index, time: Double(index), end: Double(index + 1), text: text,
                      translation: "Line \(index + 1)")
        }
        let feed = LyricsFeed.shared
        feed.debugOverride(ParsedLyrics(lines: lines))
        defer { feed.debugOverride(nil) }
        let list = LyricsListView(metrics: .nowPlaying)
        let scroll = try #require(list.subviews.compactMap { $0 as? NSScrollView }.first)
        let document = try #require(scroll.documentView)
        // LyricsListView defers its initial reload until published values have settled.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        for size in [CGSize(width: 440, height: 644), CGSize(width: 445, height: 527)] {
            list.setFrameSize(size)
            list.layoutSubtreeIfNeeded()
            for index in samples.indices {
                feed.debugSetActive(index)
                list.layoutSubtreeIfNeeded()
                let row = try #require(document.subviews.first {
                    !$0.isHidden && $0.accessibilityLabel() == samples[index]
                })
                let line = try #require(row.subviews.first as? NativeKaraokeLineView)
                #expect(line.style.alignment == .center)
                #expect(line.maximumWidth == row.bounds.width)
                #expect(abs(row.frame.midX - scroll.contentView.bounds.midX) <= 1)
                #expect(abs(row.frame.midY - scroll.contentView.bounds.midY) <= 1)
            }
        }
        for segment in [0, 1] {
            control.onChange?(segment)
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            list.layoutSubtreeIfNeeded()
            #expect((UserDefaults.standard.object(forKey: key) as? Bool) == (segment == 1))
            let active = try #require(document.subviews.first {
                !$0.isHidden && $0.accessibilityLabel() == samples.last
            })
            let lines = document.subviews.filter { !$0.isHidden }.flatMap { $0.subviews }.compactMap { $0 as? NativeKaraokeLineView }
            #expect(!lines.isEmpty)
            #expect(lines.allSatisfy { $0.style.alignment == (segment == 1 ? .center : .left) })
            #expect(abs(active.frame.midY - scroll.contentView.bounds.midY) <= 1)
        }
    }
    #endif

    @Test func immersivePlayerSeparatesCoverAndPlaybackWidths() {
        let size = CGSize(width: 980, height: 756)
        let layout = ImmersivePlayerLayout(size: size, hasColumn: true, vinyl: false)
        #expect(layout.artwork.width == 274)
        #expect(layout.artwork.midY == 300)
        #expect(layout.metadata.midY == 518)
        #expect(layout.scrubber.minY + 7 == 561)
        #expect(layout.metadata.width == 360)
        #expect(layout.metadata.minX == layout.scrubber.minX)
        #expect(layout.metadata.maxX == layout.transport.maxX)
        #expect(layout.transport.midX == size.width / 4)
        #expect(abs(layout.transport.midY - 618) <= 2)
    }

    @Test func idleCoverMovesOnlyVerticallyAndKeepsItsOriginalSize() {
        for size in [CGSize(width: 1020, height: 640), CGSize(width: 1250, height: 880),
                     CGSize(width: 1512, height: 948), CGSize(width: 3440, height: 1440)] {
            for hasColumn in [true, false] {
                for vinyl in [true, false] {
                    let layout = ImmersivePlayerLayout(size: size, hasColumn: hasColumn, vinyl: vinyl)
                    #expect(layout.artwork.maxY < layout.metadata.minY)
                    #expect(layout.transport.maxY <= size.height - 50)
                    #expect(abs(layout.transport.midX - layout.artwork.midX) <= 1)
                    #expect(layout.artwork.size == layout.idleArtwork.size)
                    #expect(layout.artwork.midX == layout.idleArtwork.midX)
                    #expect(abs(layout.idleArtwork.midY - size.height / 2) <= 0.5)
                    if hasColumn { #expect(layout.transport.maxX < layout.column.minX) }
                }
            }
        }
    }

    @Test func immersivePlayerKeepsControlsInsideItsColumn() {
        for size in [CGSize(width: 1020, height: 640), CGSize(width: 1203, height: 867),
                     CGSize(width: 1920, height: 1080), CGSize(width: 3440, height: 1440)] {
            for vinyl in [false, true] {
                for hasColumn in [false, true] {
                    let layout = ImmersivePlayerLayout(size: size, hasColumn: hasColumn, vinyl: vinyl)
                    #expect(layout.artwork.minY > 46)
                    #expect(layout.artwork.maxY < layout.metadata.minY)
                    #expect(layout.metadata.maxY < layout.scrubber.minY)
                    #expect(layout.scrubber.maxY < layout.transport.minY)
                    #expect(layout.transport.maxY <= size.height - 50)
                    #expect(layout.transport.midX == layout.scrubber.midX)
                    #expect(abs(layout.artwork.midX - layout.transport.midX) <= 1)
                    if hasColumn {
                        #expect(layout.column.midY == size.height / 2)
                        #expect(layout.transport.maxX < layout.column.minX)
                        #expect(layout.artwork.maxX < layout.column.minX)
                        #expect(layout.column.maxX <= size.width)
                    } else {
                        #expect(abs(layout.artwork.midX - size.width * 0.5) <= 1)
                    }
                }
            }
        }
    }

    @Test func immersivePlaybackUsesScalableSystemSymbols() throws {
        let button = NowPlayingPlayButton()
        let icon = try #require(button.subviews.compactMap { $0 as? NSImageView }.first)
        for playing in [false, true, false] {
            button.isPlaying = playing
            #expect(button.symbolName == (playing ? "pause.fill" : "play.fill"))
            #expect(icon.image?.symbolConfiguration != nil)
        }
        button.setHovering(true)
        if !MacMotion.reduceMotion, !NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
           !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            #expect(icon.layer?.mask is CAGradientLayer)
        }
        button.setHovering(false)
        #expect(icon.layer?.mask == nil)
    }

    @Test func immersiveOutputPickerDoesNotShiftTheVolumeSlider() throws {
        let volume = NowPlayingVolumeView()
        volume.setFrameSize(volume.intrinsicContentSize)
        volume.layoutSubtreeIfNeeded()
        let surfaces = volume.subviews.compactMap { $0 as? GlassBackgroundView }
        let capsule = try #require(surfaces.first { $0.frame.width > $0.frame.height })
        let output = try #require(surfaces.first { $0 !== capsule })
        let original = capsule.frame
        let originallyHidden = output.isHidden
        #expect(original.width == 180)
        #expect(original.maxX == volume.bounds.maxX)
        #expect(original.minX - output.frame.maxX == 8)
        volume.syncHover(chain: [ObjectIdentifier(volume)], point: .zero)
        volume.layoutSubtreeIfNeeded()
        #expect(!output.isHidden)
        #expect(capsule.frame == original)
        volume.syncHover(chain: [], point: nil)
        #expect(output.isHidden == originallyHidden)
    }

    @Test func immersiveColumnSwitchAdaptsToAvailableActions() {
        let tabs = RegularColumnSwitchView()
        tabs.update(selection: .queue, comments: true, queue: true)
        #expect(tabs.pages == [.lyrics, .comments, .queue])
        let side = tabs.intrinsicContentSize.height
        #expect(side >= 36)
        #expect(tabs.intrinsicContentSize.width == 3 * side)
        tabs.update(selection: .queue, comments: false, queue: true)
        #expect(tabs.pages == [.lyrics, .queue])
        #expect(tabs.intrinsicContentSize.width == 2 * side)
        tabs.update(selection: .comments, comments: true, queue: false)
        #expect(tabs.pages == [.lyrics, .comments])
        tabs.update(selection: .lyrics, comments: false, queue: false)
        #expect(tabs.isHidden)
    }

    @Test func albumPaletteKeepsDistinctCoverColors() throws {
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { bounds in
            NSColor.red.setFill()
            bounds.fill()
            NSColor.cyan.setFill()
            NSRect(x: 16, y: 0, width: 8, height: 24).fill()
            return true
        }
        let palette = try #require(ArtworkPalette.album(from: image))
        #expect(palette.primaryColor.redComponent > 0.9)
        #expect(palette.primaryColor.greenComponent < 0.1)
        #expect(palette.secondaryColor.redComponent < 0.1)
        #expect(palette.secondaryColor.blueComponent > 0.9)
        #expect(palette.secondaryColor.greenComponent > 0.9)
    }

    @Test func albumPaletteRespectsNeutralAndEmptyCovers() throws {
        let image = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { bounds in
            NSColor.gray.setFill()
            bounds.fill()
            return true
        }
        let palette = try #require(ArtworkPalette.album(from: image))
        #expect(palette.primaryColor.saturationComponent < 0.01)
        #expect(palette.secondaryColor.saturationComponent < 0.01)
        let empty = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { _ in true }
        #expect(ArtworkPalette.album(from: empty) == nil)
    }

    @Test func mainGradientRespondsToIntensityAndClearsWithoutArtwork() throws {
        let tint = AmbientTintView(frame: NSRect(x: 0, y: 0, width: 900, height: 720))
        tint.appearance = NSAppearance(named: .aqua)
        let wash = try #require(tint.layer?.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
        let palette = ArtworkColors(primaryColor: .red, secondaryColor: .blue)
        #expect(wash.opacity == 0)
        tint.setGradient(palette, intensity: 0.5)
        let low = wash.opacity
        tint.setGradient(palette, intensity: 1)
        let normal = wash.opacity
        tint.setGradient(palette, intensity: 1.5)
        #expect(low > 0 && low < normal)
        #expect(normal < wash.opacity && wash.opacity < 1)
        tint.setGradient(nil, intensity: 1)
        #expect(wash.opacity == 0)
        tint.setGradient(palette, intensity: 1)
        #expect(wash.opacity == normal)
        #expect(tint.hitTest(.zero) == nil)
    }

    @Test func sidebarSelectionStaysBehindTheCellAndClearsOnReuse() throws {
        let row = SidebarRowView(frame: NSRect(x: 0, y: 0, width: 230, height: 34))
        let cell = NSTableCellView(frame: row.bounds)
        row.addSubview(cell)
        row.isChosen = true
        row.layoutSubtreeIfNeeded()
        let fill = try #require(row.subviews.first as? PassthroughView)
        #expect(fill.frame == NSRect(x: 10, y: 1, width: 210, height: 32))
        #expect(fill.hitTest(NSPoint(x: 28, y: 14)) == nil)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            row.appearance = NSAppearance(named: name)
            let layer = try #require(fill.layer)
            let neutral = try #require(layer.backgroundColor)
            #expect(neutral == row.resolvedCGColor(.systemFill))
            #expect(neutral.alpha > 0 && neutral.alpha < 1)
            let tint = try #require(NSColor(cgColor: neutral)?.usingColorSpace(.sRGB))
            #expect(name == .aqua ? tint.brightnessComponent < 0.5 : tint.brightnessComponent > 0.5)
            #expect(layer.borderWidth == 0)
            #expect(layer.borderColor == nil)
        }
        row.isChosen = false
        #expect(fill.superview == nil)
        #expect(cell.superview === row)
    }

    @Test func sidebarMaterialsRevealTheWindowGradientAndRestoreWhenDisabled() throws {
        let content = NSView()
        let panel = SidebarPanelView(content: content)
        let material = try #require(panel.subviews.compactMap { $0 as? NSVisualEffectView }.first)
        let light = try #require(panel.subviews.compactMap { $0 as? PassthroughView }.first)
        #expect(light.isHidden)
        panel.style = .classicMaterial
        #expect(material.blendingMode == .behindWindow)
        panel.hasGradient = true
        #expect(!material.isHidden)
        #expect(material.blendingMode == .withinWindow)
        #expect(material.alphaValue > 0 && material.alphaValue < 1)
        #expect(!light.isHidden && light.hitTest(.zero) == nil)
        panel.appearance = NSAppearance(named: .aqua)
        let lightOpacity = light.alphaValue
        panel.appearance = NSAppearance(named: .darkAqua)
        #expect(light.alphaValue > 0 && light.alphaValue < lightOpacity && lightOpacity < 1)
        #expect(content.alphaValue == 1)
        panel.style = .integrated
        #expect(material.isHidden)
        panel.style = .floatingGlass
        if #available(macOS 26.0, *), !GlassBackgroundView.forcesMaterialFallback {
            let glass = try #require(panel.subviews.compactMap { $0 as? NSGlassEffectView }.first)
            #expect(!glass.isHidden && material.isHidden)
            #expect(glass.style == .clear)
            panel.hasGradient = false
            #expect(glass.style == .regular)
        } else {
            #expect(!material.isHidden && material.blendingMode == .withinWindow)
            panel.hasGradient = false
        }
        panel.style = .classicMaterial
        #expect(!material.isHidden && material.blendingMode == .behindWindow)
        #expect(material.alphaValue == 1)
        #expect(light.isHidden)
    }

    @Test func albumGradientIsIndependentOfSidebarAndPlaybackTint() {
        let settings = SettingsManager.shared
        let defaults = UserDefaults.standard
        let oldStyle = settings.macSidebarStyle
        let oldGradient = settings.albumCoverGradient
        let oldAmbient = settings.showMainWindowAmbientBackground
        let keys = [SettingsManager.Keys.sidebarStyle, SettingsManager.Keys.albumGradient,
                    SettingsManager.Keys.mainWindowAmbientBackground]
        let stored = keys.map { defaults.object(forKey: $0) }
        defer {
            settings.macSidebarStyle = oldStyle
            settings.albumCoverGradient = oldGradient
            settings.showMainWindowAmbientBackground = oldAmbient
            for (key, value) in zip(keys, stored) { defaults.set(value, forKey: key) }
        }

        settings.showMainWindowAmbientBackground = false
        for style in MacSidebarStyle.allCases {
            settings.macSidebarStyle = style
            for enabled in [true, false] {
                settings.albumCoverGradient = enabled
                #expect(defaults.object(forKey: SettingsManager.Keys.albumGradient) as? Bool == enabled)
                #expect(settings.macSidebarStyle == style)
                #expect(!settings.showMainWindowAmbientBackground)
            }
        }
    }
    #endif

    @Test func hotSearchCanBeHidden() {
        let settings = SettingsManager.shared
        let original = settings.showHotSearch
        let stored = UserDefaults.standard.object(forKey: SettingsManager.Keys.showHotSearch)
        defer {
            settings.showHotSearch = original
            UserDefaults.standard.set(stored, forKey: SettingsManager.Keys.showHotSearch)
        }

        settings.showHotSearch = false
        #expect(UserDefaults.standard.object(forKey: SettingsManager.Keys.showHotSearch) as? Bool == false)
        settings.showHotSearch = true
        #expect(UserDefaults.standard.object(forKey: SettingsManager.Keys.showHotSearch) as? Bool == true)
    }
}
