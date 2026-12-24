#if os(macOS)
import AppKit
import Combine

/// The Settings window's root page: the grouped form SwiftUI's
/// `SettingsView` drew on macOS — 播放, AutoMix, 音源, 外观, 存储, 通用,
/// iCloud, 账号, 更新 and the version footer.
@MainActor
final class SettingsViewController: NSViewController {
    private let settings = SettingsManager.shared
    private let account = AccountStore.shared
    private var bag = CancellableBag()
    private let form = FormScrollView()
    var category = 0
    private var autoMix: AutoMixSettingsRows?
    private var sources: AudioSourcesSettingsSection?
    private var sync: SyncSettingsRows?

    override func loadView() {
        title = String(localized: "设置")
        view = form
        if category == 0 { buildAppearance(); return }
        if category == 2 { buildStorage(); buildDownloads(); return }
        if category == 3 { buildGeneral(); buildUpdates(); buildFooter(); return }
        if category == 5 { buildMCP(); return }
        if category == 4 {
            let sync = SyncSettingsRows(presentingWindow: { [weak self] in self?.view.window })
            self.sync = sync
            form.add(sync.section)
            buildAccount()
            return
        }
        buildPlayback()
        let autoMix = AutoMixSettingsRows()
        self.autoMix = autoMix
        form.add(autoMix.section)
        let sources = AudioSourcesSettingsSection { [weak self] page in self?.settingsNavigation?.push(page) }
        self.sources = sources
        form.add(sources.section)
        settings.$enableUnblock
            .sinkDistinctOnMain { [weak sources] enabled in sources?.setShown(enabled) }
            .store(in: &bag)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        autoMix?.pageWillAppear()
    }

    #if DEBUG
    func debugScroll(to y: CGFloat) {
        let maxY = max(0, (form.documentView?.frame.height ?? 0) - form.contentView.bounds.height)
        form.contentView.scroll(to: NSPoint(x: 0, y: min(y, maxY)))
        form.reflectScrolledClipView(form.contentView)
    }
    #endif

    // MARK: Binding helpers

    private func bind(_ toggle: FormSwitch,
                      _ value: ReferenceWritableKeyPath<SettingsManager, Bool>,
                      _ publisher: KeyPath<SettingsManager, Published<Bool>.Publisher>) {
        settings[keyPath: publisher].sinkDistinctOnMain { [weak toggle] in toggle?.isOn = $0 }.store(in: &bag)
        toggle.onChange = { [settings] in settings[keyPath: value] = $0 }
    }

    private func toggleRow(_ title: String, subtitle: String? = nil,
                           _ value: ReferenceWritableKeyPath<SettingsManager, Bool>,
                           _ publisher: KeyPath<SettingsManager, Published<Bool>.Publisher>) -> FormControlRow {
        let toggle = FormSwitch(accessibilityLabel: title)
        bind(toggle, value, publisher)
        let row = FormControlRow(title, subtitle: subtitle, accessory: toggle)
        if let subtitle { toggle.setAccessibilityHelp(subtitle) }
        return row
    }

    private func pickerRow<Value: Equatable>(_ title: String, options: [(title: String, value: Value)],
                                             _ value: ReferenceWritableKeyPath<SettingsManager, Value>,
                                             _ publisher: KeyPath<SettingsManager, Published<Value>.Publisher>,
                                             map: @escaping (Value) -> Value = { $0 }) -> FormControlRow {
        let popUp = FormPopUp(options: options) { [settings] in settings[keyPath: value] = $0 }
        popUp.setAccessibilityLabel(title)
        settings[keyPath: publisher].sinkOnMain { [weak popUp] in popUp?.select(map($0)) }.store(in: &bag)
        return FormControlRow(title, accessory: popUp)
    }

    // MARK: 播放

    private func buildPlayback() {
        let section = FormSection(String(localized: "播放"))
        section.add(pickerRow(String(localized: "音质"),
                              options: AudioQuality.allCases.map { ($0.displayName, $0) },
                              \.audioQuality, \.$audioQuality))
        section.add(FormCaptionRow(String(localized: "无损与 Hi-Res 需要黑胶 VIP，未开通时自动回落到可用音质")))
        section.add(toggleRow(String(localized: "灰色歌曲解锁"), \.enableUnblock, \.$enableUnblock))
        section.add(FormCaptionRow(String(localized: "无版权或下架歌曲将从已启用音源中匹配播放")))
        form.add(section)
    }

    // MARK: 下载 (#256)

    private func buildDownloads() {
        let section = FormSection(String(localized: "下载"))
        let options: [(String, AudioQuality?)] = [(String(localized: "跟随播放音质"), nil)]
            + AudioQuality.allCases.map { ($0.displayName, $0) }
        section.add(pickerRow(String(localized: "下载音质"), options: options, \.downloadQuality, \.$downloadQuality))
        section.add(toggleRow(String(localized: "使用第三方音源下载"), \.downloadFromSources, \.$downloadFromSources))
        section.add(FormCaptionRow(String(localized: "官方无法下载的歌曲，从已启用的音源下载（需开启灰色歌曲解锁）")))
        form.add(section)
    }

    // MARK: 外观

    private func buildAppearance() {
        let section = FormSection(String(localized: "外观"))
        section.add(pickerRow(String(localized: "界面缩放"),
                              options: MacInterfaceScale.allCases.map { ($0.title, $0) },
                              \.interfaceScale, \.$interfaceScale))
        section.add(pickerRow(String(localized: "歌曲列表密度"),
                              options: [(String(localized: "紧凑"), -1), (String(localized: "标准"), 0), (String(localized: "宽松"), 1)],
                              \.listDensity, \.$listDensity))
        section.add(toggleRow(String(localized: "进度条歌词预览"), \.showsSeekPreview, \.$showsSeekPreview))
        section.add(pickerRow(String(localized: "主题"),
                              options: AppAppearance.allCases.map { ($0.displayName, $0) },
                              \.appearance, \.$appearance))
        section.add(pickerRow(String(localized: "侧边栏样式"),
                              options: MacSidebarStyle.allCases.map { ($0.displayName, $0) },
                              \.macSidebarStyle, \.$macSidebarStyle))
        section.add(toggleRow(String(localized: "专辑封面渐变背景"),
                              \.albumCoverGradient, \.$albumCoverGradient))
        section.add(toggleRow(String(localized: "主界面背景跟随歌曲封面"),
                              \.showMainWindowAmbientBackground, \.$showMainWindowAmbientBackground))
        let intensity = AmbientIntensityRow(settings: settings)
        section.add(intensity)
        settings.$showMainWindowAmbientBackground
            .sinkDistinctOnMain { [weak intensity] in intensity?.isHidden = !$0 }
            .store(in: &bag)

        section.add(FormNavigationRow(String(localized: "自定义侧边栏"), symbol: "sidebar.left") { [weak self] in
            self?.settingsNavigation?.push(SidebarCustomizationViewController())
        })
        // macOS only renders two now-playing layouts — 黑胶 and the regular
        // page; the iOS 沉浸/简洁 options all fall back to the regular page
        // here, so offering four was misleading (#105). Map any non-vinyl
        // value onto 经典模式 so a stored default (e.g. 沉浸模式) still shows a
        // valid selection.
        section.add(pickerRow(String(localized: "播放页模式"),
                              options: [(NowPlayingMode.vinyl.displayName, NowPlayingMode.vinyl),
                                        (NowPlayingMode.classic.displayName, NowPlayingMode.classic)],
                              \.nowPlayingMode, \.$nowPlayingMode,
                              map: { $0 == .vinyl ? .vinyl : .classic }))
        section.add(toggleRow(String(localized: "沉浸式封面"), \.immersiveCover, \.$immersiveCover))
        section.add(toggleRow(String(localized: "点击封面打开专辑"), \.openAlbumOnArtworkClick, \.$openAlbumOnArtworkClick))
        section.add(toggleRow(String(localized: "显示歌词翻译"), \.showLyricsTranslation, \.$showLyricsTranslation))
        section.add(toggleRow(String(localized: "逐字歌词（卡拉OK）"), \.verbatimLyrics, \.$verbatimLyrics))
        section.add(pickerRow(String(localized: "日文歌词读音"),
                              options: LyricsAnnotation.allCases.map { ($0.displayName, $0) },
                              \.lyricsAnnotation, \.$lyricsAnnotation))
        section.add(FormCaptionRow(String(localized: "罗马音在歌词上方另起一行，汉字读音把假名标在汉字正上方；缺少官方罗马音时自动生成读音")))
        section.add(LyricsFontScaleRow(settings: settings))
        section.add(toggleRow(String(localized: "显示热搜"), subtitle: String(localized: "在搜索页显示热搜榜"),
                              \.showHotSearch, \.$showHotSearch))

        section.add(toggleRow(String(localized: "桌面歌词"), \.showDesktopLyrics, \.$showDesktopLyrics))
        let centered = toggleRow(String(localized: "桌面歌词水平居中"), \.desktopLyricsCentered, \.$desktopLyricsCentered)
        section.add(centered)
        settings.$showDesktopLyrics
            .sinkDistinctOnMain { [weak centered] in centered?.isHidden = !$0 }
            .store(in: &bag)
        section.add(FormCaptionRow(String(localized: "在屏幕上悬浮显示当前歌词，可拖动调整位置")))
        form.add(section)
    }

    // MARK: 存储 / 通用

    private func buildStorage() {
        let section = FormSection(String(localized: "存储"))
        section.add(FormNavigationRow(String(localized: "存储空间"), symbol: "internaldrive") { [weak self] in
            self?.settingsNavigation?.push(StorageSpaceViewController())
        })
        form.add(section)
    }

    private func buildGeneral() {
        let listening = FormSection(String(localized: "听歌统计"))
        listening.add(toggleRow(String(localized: "在此 Mac 上记录收听"), \.listeningLog, \.$listeningLog))
        listening.add(FormNavigationRow(String(localized: "听歌统计"), symbol: "chart.bar.fill") { [weak self] in
            self?.presentAsSheet(ListeningReportController())
        })
        form.add(listening)
        let section = FormSection(String(localized: "通用"))
        let menuBar = FormSwitch(accessibilityLabel: String(localized: "在菜单栏显示"))
        let key = SettingsManager.Keys.menuBarPlayer
        menuBar.isOn = UserDefaults.standard.bool(forKey: key)
        menuBar.onChange = { UserDefaults.standard.set($0, forKey: key) }
        // Removing the item from the menu bar (⌘-drag) turns the setting off.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in UserDefaults.standard.bool(forKey: key) }
            .sinkDistinctOnMain { [weak menuBar] in menuBar?.isOn = $0 }
            .store(in: &bag)
        section.add(FormControlRow(String(localized: "在菜单栏显示"), accessory: menuBar))
        section.add(FormNavigationRow(String(localized: "快捷键"), symbol: "keyboard") { [weak self] in
            self?.settingsNavigation?.push(ShortcutSettingsViewController())
        })
        form.add(section)
    }

    // MARK: AI 与 MCP

    private func buildMCP() {
        let server = MCPServer.shared
        let title = String(localized: "启用本机 MCP")
        let main = FormSwitch(accessibilityLabel: title) { server.setEnabled($0) }
        let service = FormSection(nil, footer: String(localized: "把 Prompt 粘贴到支持本地 MCP 的 AI 客户端。仅在可信客户端使用，获准的数据可能发送给模型服务商。"))
        service.add(FormControlRow(title, symbol: "sparkles", accessory: main))
        let error = FormCaptionRow("", color: .systemRed)
        service.add(error)
        let copy = FormButton(String(localized: "复制 Prompt")) { Self.copyMCPPrompt() }
        service.add(FormControlRow(String(localized: "连接 AI 客户端"), accessory: copy))
        form.add(service)

        let rights = FormSection(String(localized: "访问权限"), footer: String(localized: "新建歌单、添加或移除歌曲都需要在 \(AppVersionInfo.name) 中确认。"))
        for grant in MCPGrant.allCases {
            let toggle = FormSwitch(accessibilityLabel: grant.title) { server.set(grant, allowed: $0) }
            toggle.isOn = server.allows(grant)
            rights.add(FormControlRow(grant.title, accessory: toggle))
        }
        form.add(rights)

        let connections = FormSection(String(localized: "连接与活动"))
        let clients = FormNavigationRow(String(localized: "已连接的客户端"), value: "0") { [weak self] in
            self?.showMCPList(String(localized: "已连接的客户端"), lines: server.clientNames)
        }
        let recent = FormNavigationRow(String(localized: "最近调用"), value: "0") { [weak self] in
            self?.showMCPList(String(localized: "最近调用"), lines: server.log)
        }
        connections.add(clients)
        connections.add(recent)
        let rotate = FormButton(String(localized: "重置密钥"), destructive: true) { [weak self] in
            guard let window = self?.view.window else { return }
            let alert = NSAlert()
            alert.messageText = String(localized: "断开所有客户端并重置密钥？")
            alert.informativeText = String(localized: "旧连接将失效，需重新复制 Prompt 并配置客户端。")
            alert.addButton(withTitle: String(localized: "取消"))
            alert.addButton(withTitle: String(localized: "重置密钥"))
            alert.beginSheetModal(for: window) { response in
                if response == .alertSecondButtonReturn { server.rotate() }
            }
        }
        connections.add(FormControlRow(String(localized: "连接密钥"), accessory: rotate))
        form.add(connections)
        server.changed.prepend(()).sinkOnMain { _ in
            main.isOn = server.enabled
            copy.isEnabled = server.enabled
            error.text = server.error ?? ""
            error.isHidden = server.error == nil
            clients.valueLabel.stringValue = String(server.clientNames.count)
            recent.valueLabel.stringValue = String(server.log.count)
        }.store(in: &bag)
    }

    private static func copyMCPPrompt() {
        guard let prompt = try? MCPServer.shared.setupPrompt() else {
            ToastCenter.shared.show(String(localized: "无法生成 Prompt，请检查 MCP 是否已启用。"))
            return
        }
        let item = NSPasteboardItem()
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        item.setString(prompt, forType: .string)
        let board = NSPasteboard.general
        board.clearContents()
        let copied = board.writeObjects([item])
        ToastCenter.shared.show(copied ? String(localized: "已复制 Prompt") : String(localized: "复制失败，请重试。"))
    }

    private func showMCPList(_ title: String, lines: [String]) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = title
        if lines.isEmpty { alert.informativeText = String(localized: "暂无记录") }
        else { alert.accessoryView = MCPTextView.make(lines) }
        alert.addButton(withTitle: String(localized: "完成"))
        alert.beginSheetModal(for: window)
    }

    // MARK: 账号

    private func buildAccount() {
        let section = FormSection(String(localized: "账号"))
        let current = FormValueRow(String(localized: "当前账号"))
        let logout = FormButton(String(localized: "退出登录"), destructive: true) {
            Task {
                do { try await AccountStore.shared.logout() }
                catch { ToastCenter.shared.show(error.localizedDescription) }
            }
        }
        let logoutRow = FormRow(content: leading(logout))
        let signedOut = FormCaptionRow(String(localized: "未登录"), font: FormMetrics.bodyFont)
        section.add(current)
        section.add(logoutRow)
        section.add(signedOut)
        account.$profile
            .sinkOnMain { profile in
                current.value = profile?.nickname ?? ""
                current.isHidden = profile == nil
                logoutRow.isHidden = profile == nil
                signedOut.isHidden = profile != nil
            }
            .store(in: &bag)
        form.add(section)
    }

    // MARK: 更新

    private func buildUpdates() {
        guard UpdaterManager.isConfigured else { return }
        let section = FormSection(String(localized: "更新"))
        section.add(toggleRow(String(localized: "启动时自动检查更新"), \.autoCheckUpdates, \.$autoCheckUpdates))
        section.add(FormCaptionRow(String(localized: "关闭后启动不再自动弹出更新提示，仍可手动检查更新")))
        form.add(section)
    }

    private func buildFooter() {
        let name = NSTextField.label(AppVersionInfo.name, font: .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .footnote).pointSize),
                                     color: .secondaryLabelColor)
        let version = NSTextField.label(AppVersionInfo.versionAndBuild,
                                        font: .monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize,
                                                                         weight: .regular),
                                        color: .tertiaryLabelColor)
        let stack = NSStackView(views: [name, version])
        stack.orientation = .vertical
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 24 - FormMetrics.sectionSpacing / 2, left: 0, bottom: 32 - FormMetrics.pageInsets.bottom, right: 0)
        stack.setAccessibilityElement(true)
        stack.setAccessibilityRole(.staticText)
        stack.setAccessibilityLabel(AppVersionInfo.accessibilityLabel)
        form.add(stack)
    }

    private func leading(_ view: NSView) -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let stack = NSStackView(views: [view, spacer])
        stack.alignment = .centerY
        return stack
    }
}

// MARK: - Slider rows

/// 背景色强度: label and percentage, the slider, then 50% … 150%.
private final class AmbientIntensityRow: FormRow {
    private let value = NSTextField.label(font: FormMetrics.bodyFont, color: .secondaryLabelColor)
    private let slider = NSSlider()
    private var bag = CancellableBag()

    init(settings: SettingsManager) {
        super.init(insets: FormMetrics.rowInsets)
        let range = SettingsManager.mainWindowAmbientBackgroundIntensityRange
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        // `step: 0.1`, without tick marks, as SwiftUI's slider; see `changed`.
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(changed)
        slider.setAccessibilityLabel(String(localized: "主界面渐变强度"))
        let title = NSTextField.label(String(localized: "主界面渐变强度"), font: FormMetrics.bodyFont)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [title, spacer, value])
        let low = NSTextField.label("50%", font: FormMetrics.captionFont, color: .secondaryLabelColor)
        let high = NSTextField.label("150%", font: FormMetrics.captionFont, color: .secondaryLabelColor)
        let spacer2 = NSView()
        spacer2.setContentHuggingPriority(.init(1), for: .horizontal)
        let scale = NSStackView(views: [low, spacer2, high])
        let stack = NSStackView(views: [header, slider, scale])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for view in [header, slider, scale] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        setContent(stack)
        settings.$mainWindowAmbientBackgroundIntensity
            .sinkDistinctOnMain { [weak self] intensity in
                self?.slider.doubleValue = intensity
                self?.value.stringValue = "\(Int((intensity * 100).rounded()))%"
                self?.slider.setAccessibilityValue("\(Int((intensity * 100).rounded()))%")
            }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func changed() {
        let stepped = (slider.doubleValue * 10).rounded() / 10
        SettingsManager.shared.mainWindowAmbientBackgroundIntensity = stepped
    }
}

/// 歌词字号 (#187): a slider over `lyricsFontScaleRange` with the
/// percentage, and a preview lyric line drawn at the scaled size.
final class LyricsFontScaleRow: FormRow {
    /// The now-playing page's active lyric line at scale 1.
    static let baseFontSize: CGFloat = 26
    private let value = NSTextField.label(font: FormMetrics.bodyFont, color: .secondaryLabelColor)
    private let slider = NSSlider()
    private let preview = NSTextField.label(String(localized: "这是一行歌词预览"), font: .systemFont(ofSize: 26, weight: .bold))
    private let previewBox = NSView()
    private var previewHeight: NSLayoutConstraint?
    private var bag = CancellableBag()

    init(settings: SettingsManager) {
        super.init(insets: FormMetrics.rowInsets)
        let range = SettingsManager.lyricsFontScaleRange
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(changed)
        slider.setAccessibilityLabel(String(localized: "歌词字号"))
        let title = NSTextField.label(String(localized: "歌词字号"), font: FormMetrics.bodyFont)
        let reset = NSButton(title: String(localized: "还原"), target: self, action: #selector(resetScale))
        reset.bezelStyle = .push
        reset.controlSize = .small
        reset.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let header = NSStackView(views: [title, spacer, value, reset])
        header.alignment = .centerY
        let small = NSTextField.label("A", font: .systemFont(ofSize: 10), color: .secondaryLabelColor)
        let large = NSTextField.label("A", font: .systemFont(ofSize: 16), color: .secondaryLabelColor)
        let sliderRow = NSStackView(views: [small, slider, large])
        sliderRow.alignment = .centerY
        sliderRow.spacing = 8
        preview.alignment = .center
        preview.lineBreakMode = .byTruncatingTail
        preview.setAccessibilityElement(false)
        previewBox.wantsLayer = true
        previewBox.layer?.cornerRadius = 8
        previewBox.layer?.cornerCurve = .continuous
        previewBox.translatesAutoresizingMaskIntoConstraints = false
        previewBox.addSubview(preview)
        let height = previewBox.heightAnchor.constraint(equalToConstant: 44)
        previewHeight = height
        NSLayoutConstraint.activate([
            preview.centerYAnchor.constraint(equalTo: previewBox.centerYAnchor),
            preview.leadingAnchor.constraint(greaterThanOrEqualTo: previewBox.leadingAnchor, constant: 10),
            preview.trailingAnchor.constraint(lessThanOrEqualTo: previewBox.trailingAnchor, constant: -10),
            preview.centerXAnchor.constraint(equalTo: previewBox.centerXAnchor),
            height,
        ])
        let stack = NSStackView(views: [header, sliderRow, previewBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for view in [header, sliderRow, previewBox] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        setContent(stack)
        updatePreviewColors()
        settings.$lyricsFontScale
            .sinkDistinctOnMain { [weak self] scale in self?.apply(scale) }
            .store(in: &bag)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func apply(_ scale: Double) {
        slider.doubleValue = scale
        let percent = "\(Int((scale * 100).rounded()))%"
        value.stringValue = percent
        slider.setAccessibilityValue(percent)
        let size = Self.baseFontSize * scale
        preview.font = .systemFont(ofSize: size, weight: .bold)
        previewHeight?.constant = ceil(size * 1.3) + 16
    }

    @objc private func changed() {
        SettingsManager.shared.setLyricsFontScaleFromSlider(slider.doubleValue)
    }

    @objc private func resetScale() {
        SettingsManager.shared.lyricsFontScale = 1
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePreviewColors()
    }

    private func updatePreviewColors() {
        previewBox.layer?.backgroundColor = previewBox.resolvedCGColor(.primary(0.05))
        preview.textColor = .labelColor
    }
}

@MainActor
private final class SidebarCustomizationViewController: NSViewController {
    private let form = FormScrollView()
    var category = 0
    private var switches: [(MacSidebarOption, FormSwitch)] = []
    private var bag = CancellableBag()

    override func loadView() {
        title = String(localized: "自定义侧边栏")
        view = form
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let settings = SettingsManager.shared
        let discover = FormSection(String(localized: "发现"))
        addOptions([.search, .explore, .fm], to: discover)
        form.add(discover)

        let mine = FormSection(String(localized: "我的"))
        addOptions([.likedSongs, .downloaded, .daily, .recents, .collections, .podcasts, .cloud], to: mine)
        form.add(mine)

        let playlists = FormSection(String(localized: "歌单"))
        addOptions([.createdPlaylists, .subscribedPlaylists], to: playlists)
        playlists.add(FormCaptionRow(String(localized: "“推荐”固定显示为默认首页；取消勾选后侧边栏会立即隐藏对应项目")))
        form.add(playlists)

        let actions = FormSection()
        let reset = NSButton(title: String(localized: "恢复默认显示"), target: self, action: #selector(resetAll))
        reset.bezelStyle = .push
        actions.add(FormControlRow(String(localized: "侧边栏项目"), accessory: reset))
        form.add(actions)

        settings.$hiddenSidebarItems
            .sinkDistinctOnMain { [weak self] hidden in self?.syncSwitches(hiddenItems: hidden) }
            .store(in: &bag)
    }

    private func addOptions(_ options: [MacSidebarOption], to section: FormSection) {
        let settings = SettingsManager.shared
        for option in options {
            let toggle = FormSwitch(accessibilityLabel: option.displayName)
            toggle.isOn = settings.isSidebarOptionVisible(option)
            toggle.onChange = { SettingsManager.shared.setSidebarOption(option, visible: $0) }
            switches.append((option, toggle))
            section.add(FormControlRow(option.displayName, accessory: toggle))
        }
    }

    private func syncSwitches(hiddenItems: Set<String>) {
        for (option, toggle) in switches {
            let visible = !hiddenItems.contains(option.rawValue)
            if toggle.isOn != visible { toggle.isOn = visible }
        }
    }

    @objc private func resetAll() {
        SettingsManager.shared.hiddenSidebarItems = []
    }
}
#endif
