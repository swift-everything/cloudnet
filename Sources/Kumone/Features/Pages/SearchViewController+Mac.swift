#if os(macOS)
import AppKit
import Combine

/// The search page. With a query: the 综合/单曲/歌手/专辑/歌单 picker over
/// the results (综合: six songs and shelves of artists, albums and
/// playlists; the other tabs: the full list or a grid). Without one (the
/// sidebar's 搜索): search history, the 热搜 list unless hidden in Settings
/// (#101).
@MainActor
final class SearchViewController: NSViewController, NSCollectionViewDelegate, StackPageRevealing {
    private enum Section: Hashable {
        case tabs, best, songs, artists, albums, playlists, radios, state, history, hot
    }

    private enum Item: Hashable {
        case tabs
        case best(Int)
        case songs
        case artist(Int)
        case album(Int)
        case playlist(Int)
        case radio(Int)
        case loading, empty, history
        case hot(Int)
    }

    private enum Layout {
        static let inset = Theme.Layout.contentInset
        static let rowInset = Theme.Layout.contentInset - 10
        static let headerHeight: CGFloat = 26
        static let artistCardHeight: CGFloat = ArtistCardView.Metrics.search.height
    }

    private let model: SearchViewModel
    private let settings = SettingsManager.shared
    private let history = SearchHistoryStore.shared
    private let hotSearches = HotSearchStore.shared
    private var bag = CancellableBag()
    private var loads: [SearchViewModel.Tab: Task<Void, Never>] = [:]

    private let scrollView = NSScrollView()
    private let collectionView = ShelfCollectionView()
    private var dataSource: NSCollectionViewDiffableDataSource<Section, Item>!
    private var sections: [Section] = []
    /// The songs the 综合 tab shows (its first six results).
    private var shownSongs: [Track] = []
    private var artistsByID: [Int: ArtistSummary] = [:]
    private var albumsByID: [Int: AlbumSummary] = [:]
    private var playlistsByID: [Int: PlaylistSummary] = [:]
    private var radiosByID: [Int: PodcastRadio] = [:]
    private var lastLayoutWidth: CGFloat = 0
    /// The 单曲 tab: the shared track list.
    private var songList: TrackListController?
    private let songRows = TrackRowsSkeleton()
    private let noSongs = PageStateView(icon: "magnifyingglass", title: String(localized: "没有找到相关结果"))

    // Keep the same field editor alive across collection/table changes. The
    // field moves with the document and only categories pin on long results.
    private let searchHeader = FlippedPassthroughView()
    private let pinnedBackground = SearchHeaderBackground()
    private var lastClearance: CGFloat = 0
    var searchClearance: CGFloat { hasQuery ? 104 : 55 }
    private let searchField = CapsuleSearchField(width: 320)
    private lazy var suggestions = SearchSuggestionsController(field: searchField)
    private let categoryPicker = GlassSegmentedControl(
        titles: SearchViewModel.Tab.allCases.map(\.title),
        controlSize: {
            if #available(macOS 26.0, *) { return .extraLarge }
            return .large
        }()
    )
    private var didAutoFocusOnAppear = false

    init(query: String) {
        model = SearchViewModel(query: query)
        super.init(nibName: nil, bundle: nil)
        searchField.stringValue = query
        title = query.isEmpty ? String(localized: "搜索") : String(localized: "搜索：\(query)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit { loads.values.forEach { $0.cancel() } }

    private var hasQuery: Bool { !model.trimmedQuery.isEmpty }

    override func loadView() {
        let root = NSView()
        collectionView.collectionViewLayout = makeLayout()
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = false
        collectionView.delegate = self
        collectionView.register(SearchSongsItem.self, forItemWithIdentifier: SearchSongsItem.identifier)
        collectionView.register(CoverCardItem.self, forItemWithIdentifier: CoverCardItem.identifier)
        collectionView.register(CenteredCoverCardItem.self, forItemWithIdentifier: CenteredCoverCardItem.identifier)
        collectionView.register(ArtistCardItem.self, forItemWithIdentifier: ArtistCardItem.identifier)
        collectionView.register(SearchTabsItem.self, forItemWithIdentifier: SearchTabsItem.identifier)
        collectionView.register(SearchStateItem.self, forItemWithIdentifier: SearchStateItem.identifier)
        collectionView.register(SearchHistoryItem.self, forItemWithIdentifier: SearchHistoryItem.identifier)
        collectionView.register(HotSearchItemView.self, forItemWithIdentifier: HotSearchItemView.identifier)
        collectionView.register(SearchSectionHeaderView.self,
                                forSupplementaryViewOfKind: SearchSectionHeaderView.kind,
                                withIdentifier: SearchSectionHeaderView.identifier)

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        let clearance = Theme.Layout.playerChromeClearance + Theme.Layout.scrollBreathingMargin
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: clearance, right: 0)
        scrollView.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: -clearance, right: 0)
        root.addPinned(scrollView)

        searchHeader.wantsLayer = true
        searchHeader.layer?.masksToBounds = true
        pinnedBackground.blendingMode = .withinWindow
        pinnedBackground.material = .headerView
        pinnedBackground.state = .active
        pinnedBackground.isHidden = true
        root.addSubview(pinnedBackground)
        searchHeader.onScroll = { [weak self] event in self?.activeScroll.scrollWheel(with: event) }
        pinnedBackground.onScroll = searchHeader.onScroll
        searchHeader.addSubview(searchField)
        categoryPicker.target = self
        categoryPicker.action = #selector(categoryChanged)
        categoryPicker.setAccessibilityIdentifier("searchTabs")
        searchHeader.addSubview(categoryPicker)
        root.addSubview(searchHeader)

        let submit: (String) -> Void = { [weak self] text in self?.performSearch(text) }
        searchField.onSubmit = submit
        suggestions.onSearch = submit
        searchField.onClear = { [weak self] in self?.clearQuery() }

        view = root
        watchScrolling(scrollView)
        configureDataSource()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        coalescedChanges(of: model, history, hotSearches) { [weak self] in PageTransition.whenIdle(self) { self?.applySnapshot() } }
            .store(in: &bag)
        settings.$listDensity.dropFirst().receive(on: RunLoop.main).sinkOnMain { [weak self] _ in
            self?.collectionView.collectionViewLayout?.invalidateLayout()
        }.store(in: &bag)
        model.$tab.dropFirst().removeDuplicates()
            .sinkOnMain { [weak self] tab in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.categoryPicker.selectedSegment = tab.rawValue
                    self.scrollResultsToTop()
                    self.load(tab)
                }
            }
            .store(in: &bag)
        settings.$showHotSearch.dropFirst().removeDuplicates()
            .sinkOnMain { [weak self] show in
                DispatchQueue.main.async {
                    self?.applySnapshot()
                    if show { Task { await HotSearchStore.shared.loadIfNeeded() } }
                }
            }
            .store(in: &bag)
        applySnapshot()
        if hasQuery {
            load(model.tab)
        } else if settings.showHotSearch {
            Task { await hotSearches.loadIfNeeded() }
        }
    }

    #if DEBUG
    static weak var debugCurrent: SearchViewController?
    var debugSuggestions: SearchSuggestionsController { suggestions }
    func debugSelect(tab: Int) { SearchViewModel.Tab(rawValue: tab).map { model.tab = $0 } }
    func debugScroll(to y: CGFloat) {
        let scroll = activeScroll
        let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, maxY)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    #endif

    override func viewDidAppear() {
        super.viewDidAppear()
        #if DEBUG
        Self.debugCurrent = self
        #endif
        if !hasQuery, settings.showHotSearch, hotSearches.items.isEmpty {
            Task { await hotSearches.loadIfNeeded() }
        }
        if !didAutoFocusOnAppear {
            didAutoFocusOnAppear = true
            if !hasQuery {
                DispatchQueue.main.async { [weak self] in self?.focusSearchField() }
            }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        suggestions.dismiss()
    }

    func focusSearchField() {
        if isViewLoaded {
            scrollResultsToTop()
            layoutSearchHeader()
        }
        searchField.focus()
    }

    @objc private func categoryChanged() {
        guard let tab = SearchViewModel.Tab(rawValue: categoryPicker.selectedSegment) else { return }
        model.tab = tab
    }

    private func scrollResultsToTop() {
        let topY = -scrollView.contentInsets.top
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: topY))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        songList?.scrollToTop()
    }

    func performSearch(_ rawText: String) {
        suggestions.syncExternalText(rawText)
        SearchSubmission.submit(rawText) { [weak self] query in
            guard let self else { return }
            self.suggestions.syncExternalText(query)
            self.searchField.stringValue = query
            self.searchField.resignFocus()
            self.title = query.isEmpty ? String(localized: "搜索") : String(localized: "搜索：\(query)")
            let queryChanged = query != self.model.query
            if queryChanged {
                self.cancelLoads()
                self.model.setQuery(query)
            }
            self.scrollResultsToTop()
            self.applySnapshot()
            self.view.needsLayout = true
            if self.hasQuery,
               queryChanged || (!self.model.loadedTabs.contains(self.model.tab) && !self.model.isLoading) {
                self.load(self.model.tab)
            }
        }
    }

    private func clearQuery() {
        guard hasQuery else { return }
        cancelLoads()
        suggestions.syncExternalText("")
        model.setQuery("")
        title = String(localized: "搜索")
        scrollResultsToTop()
        applySnapshot()
        view.needsLayout = true
        if settings.showHotSearch {
            Task { await hotSearches.loadIfNeeded() }
        }
    }

    func pageWillReveal() {
        #if DEBUG
        Self.debugCurrent = self
        #endif
        if !hasQuery, settings.showHotSearch, hotSearches.items.isEmpty {
            Task { await hotSearches.loadIfNeeded() }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutSearchHeader()
        suggestions.repositionIfVisible()
        let width = scrollView.contentSize.width
        if abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            collectionView.collectionViewLayout?.invalidateLayout()
        }
    }

    private func watchScrolling(_ scroll: NSScrollView) {
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: scroll.contentView)
            .sinkOnMain { [weak self, weak scroll] _ in
                guard let self, let scroll, scroll === self.activeScroll else { return }
                self.layoutSearchHeader()
                let clip = scroll.contentView
                if scroll === self.scrollView, clip.bounds.minY > 0,
                   (scroll.documentView?.bounds.height ?? 0) - clip.bounds.maxY < 400 {
                    self.loadMore()
                }
                if self.searchField.isHidden {
                    if self.searchField.hasFocus { self.searchField.resignFocus() }
                    self.suggestions.dismiss()
                } else {
                    self.suggestions.repositionIfVisible()
                }
            }
            .store(in: &bag)
    }

    private var activeScroll: NSScrollView {
        if hasQuery, model.tab == .songs, let songList { return songList.scrollView }
        return scrollView
    }

    private func layoutSearchHeader() {
        let band = view.window.map { max(0, $0.frame.height - $0.contentLayoutRect.height) } ?? 40
        let scroll = activeScroll
        let offset = max(0, scroll.contentView.bounds.minY + scroll.contentInsets.top)
        let width = view.bounds.width
        let inner = max(0, width - 2 * Layout.inset)
        let top = Theme.Layout.pageTopPadding
        let fieldY = top - offset
        let pinned = hasQuery && fieldY + 36 <= 0
        let tabsY = max(top, fieldY + 53)
        let height = hasQuery ? tabsY + 42 : max(0, fieldY + 39)
        // The root is non-flipped. Its child uses top-left coordinates.
        searchHeader.frame = NSRect(x: 0, y: view.bounds.height - band - height, width: width, height: height)
        searchField.frame = NSRect(x: Layout.inset, y: fieldY, width: inner, height: 36)
        searchField.isHidden = fieldY + 36 <= 0
        categoryPicker.isHidden = !hasQuery
        // Extend the pin through the title band so scrolling rows cannot
        // appear again between the tabs and the top edge of the window.
        pinnedBackground.frame = NSRect(x: 0, y: searchHeader.frame.minY, width: width, height: height + band)
        pinnedBackground.isHidden = !pinned
        if hasQuery {
            let size = categoryPicker.intrinsicContentSize
            categoryPicker.frame = NSRect(x: Layout.inset, y: tabsY, width: min(inner, size.width), height: size.height)
        }
    }

    private func loadMore() {
        let tab = model.tab
        guard tab != .all else { return }
        Task { [weak model] in await model?.loadNextPage(tab) }
    }

    private func load(_ tab: SearchViewModel.Tab) {
        guard !model.loadingTabs.contains(tab), !model.loadedTabs.contains(tab) else { return }
        loads[tab] = Task { [weak model] in await model?.load(tab: tab) }
    }

    private func cancelLoads() {
        loads.values.forEach { $0.cancel() }
        loads.removeAll()
    }

    // MARK: Data source

    private func configureDataSource() {
        dataSource = NSCollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            [weak self] collectionView, indexPath, item in
            self?.makeItem(collectionView, indexPath: indexPath, item: item)
        }
        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            guard let self, kind == SearchSectionHeaderView.kind else { return nil }
            let header = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: SearchSectionHeaderView.identifier,
                                                              for: indexPath) as? SearchSectionHeaderView
            self.configureHeader(header, section: self.sections[safe: indexPath.section])
            return header
        }
    }

    private func makeItem(_ collectionView: NSCollectionView, indexPath: IndexPath, item: Item) -> NSCollectionViewItem? {
        switch item {
        case .tabs:
            let cell = collectionView.makeItem(withIdentifier: SearchTabsItem.identifier, for: indexPath) as? SearchTabsItem
            cell?.configure(selected: model.tab) { [weak self] tab in self?.model.tab = tab }
            return cell
        case .best:
            let cell = collectionView.makeItem(withIdentifier: SearchSongsItem.identifier, for: indexPath) as? SearchSongsItem
            cell?.configure(songs: model.bestSong.map { [$0] } ?? [], queue: model.songs)
            return cell
        case .songs:
            let cell = collectionView.makeItem(withIdentifier: SearchSongsItem.identifier, for: indexPath) as? SearchSongsItem
            cell?.configure(songs: shownSongs, queue: model.songs)
            return cell
        case .artist(let id):
            let cell = collectionView.makeItem(withIdentifier: ArtistCardItem.identifier, for: indexPath) as? ArtistCardItem
            if let artist = artistsByID[id] {
                cell?.configure(with: ArtistCardModel(artist), metrics: .search)
            }
            return cell
        case .album(let id):
            guard let album = albumsByID[id] else { return coverItem(collectionView, indexPath: indexPath, card: nil) }
            // `CoverCardBody` as the SwiftUI search showed it: no play button.
            return coverItem(collectionView, indexPath: indexPath,
                             card: .album(album, subtitle: album.artistName, idPrefix: "search-album"))
        case .playlist(let id):
            guard let playlist = playlistsByID[id] else { return coverItem(collectionView, indexPath: indexPath, card: nil) }
            var model = CoverCardModel.playlist(playlist, idPrefix: "search-playlist")
            model.play = nil
            return coverItem(collectionView, indexPath: indexPath, card: model)
        case .radio(let id):
            guard let radio = radiosByID[id] else { return coverItem(collectionView, indexPath: indexPath, card: nil) }
            var model = CoverCardModel.radio(radio, idPrefix: "search-radio")
            model.play = nil
            return coverItem(collectionView, indexPath: indexPath, card: model)
        case .loading, .empty:
            let cell = collectionView.makeItem(withIdentifier: SearchStateItem.identifier, for: indexPath) as? SearchStateItem
            cell?.configure(item == .loading ? .loading : .empty, tab: model.tab)
            return cell
        case .history:
            let cell = collectionView.makeItem(withIdentifier: SearchHistoryItem.identifier,
                                               for: indexPath) as? SearchHistoryItem
            cell?.configure(queries: history.queries, onSelect: { [weak self] query in
                self?.performSearch(query)
            }, onRemove: { [weak self] query in self?.history.remove(query) })
            return cell
        case .hot(let rank):
            let cell = collectionView.makeItem(withIdentifier: HotSearchItemView.identifier,
                                               for: indexPath) as? HotSearchItemView
            if let entry = hotSearches.items[safe: rank] {
                cell?.configure(rank: rank + 1, entry: entry) { [weak self] in
                    self?.performSearch(entry.word)
                }
            }
            return cell
        }
    }

    /// A browse cover card: a shelf item on 综合, centred in its grid column
    /// (`CardGrid`) on the albums / playlists / podcasts tabs.
    private func coverItem(_ collectionView: NSCollectionView, indexPath: IndexPath,
                           card: CoverCardModel?) -> NSCollectionViewItem? {
        if model.tab == .all {
            let cell = collectionView.makeItem(withIdentifier: CoverCardItem.identifier, for: indexPath) as? CoverCardItem
            if let card { cell?.configure(with: card, size: Theme.Layout.cardSize) }
            return cell
        }
        let cell = collectionView.makeItem(withIdentifier: CenteredCoverCardItem.identifier,
                                           for: indexPath) as? CenteredCoverCardItem
        if let card { cell?.configure(with: card, size: Theme.Layout.cardSize) }
        return cell
    }

    private func configureHeader(_ header: SearchSectionHeaderView?, section: Section?) {
        guard let header, let section else { return }
        switch section {
        case .best:
            header.configure(title: String(localized: "最佳匹配"), onPress: nil)
        case .songs:
            header.configure(title: String(localized: "单曲")) { [weak self] in self?.model.tab = .songs }
        case .artists:
            header.configure(title: String(localized: "歌手")) { [weak self] in self?.model.tab = .artists }
        case .albums:
            header.configure(title: String(localized: "专辑")) { [weak self] in self?.model.tab = .albums }
        case .playlists:
            header.configure(title: String(localized: "歌单")) { [weak self] in self?.model.tab = .playlists }
        case .radios:
            header.configure(title: String(localized: "播客")) { [weak self] in self?.model.tab = .radios }
        case .history:
            let clear = NSButton(title: String(localized: "清空"), target: nil, action: nil)
            clear.bezelStyle = .inline
            clear.isBordered = false
            clear.contentTintColor = .secondaryLabelColor
            clear.font = .systemFont(ofSize: 12)
            clear.onAction { [weak self] in self?.history.clear() }
            header.configure(title: String(localized: "搜索历史"), accessories: [clear], onPress: nil)
        case .hot:
            header.configure(title: String(localized: "热搜榜"), onPress: nil)
        default:
            header.configure(title: "", onPress: nil)
        }
    }

    private func updateSongList() {
        let showsList = hasQuery && model.tab == .songs
        let wasShowingList = (songList?.view.isHidden == false)
        if showsList {
            let list = songList ?? makeSongList()
            list.view.isHidden = false
            scrollView.isHidden = true
            let loading = model.loadingTabs.contains(.songs) || model.loadingTabs.contains(.all)
            let placeholder: NSView? = model.songs.isEmpty ? (loading ? songRows : noSongs) : nil
            list.setFooter(placeholder, insets: NSEdgeInsets(top: 8, left: Layout.inset, bottom: 0, right: Layout.inset))
            list.setTracks(model.songs)
        } else {
            songList?.view.isHidden = true
            scrollView.isHidden = false
        }
        if showsList != wasShowingList {
            view.superview?.superview?.needsLayout = true
            NotificationCenter.default.post(name: .pageScrollVisibilityDidChange, object: view)
        }
    }

    private func makeSongList() -> TrackListController {
        let list = TrackListController(style: .full)
        list.source = .none
        list.onNearEnd = { [weak self] in self?.loadMore() }
        addChild(list)
        list.view.frame = view.bounds
        list.view.autoresizingMask = [.width, .height]
        // Both result views must scroll behind the pinned tabs and their material.
        view.addSubview(list.view, positioned: .below, relativeTo: pinnedBackground)
        watchScrolling(list.scrollView)
        songList = list
        return list
    }

    private func applySnapshot() {
        updateSongList()
        if lastClearance != searchClearance {
            lastClearance = searchClearance
            NotificationCenter.default.post(name: .pageScrollVisibilityDidChange, object: view)
            scrollResultsToTop()
        }
        layoutSearchHeader()
        // While the 单曲 list stands in, the collection keeps its last state:
        // re-solving it hidden (one 36pt section) hung the compositional solver.
        if hasQuery && model.tab == .songs { return }
        // A clip scrolled past the end of the content it is about to get
        // (the results replaced while scrolled down) sent the compositional
        // solver into an endless loop; start such a reload from the top.
        let clip = scrollView.contentView
        if clip.bounds.minY > max(0, collectionView.frame.height - clip.bounds.height) + 1 {
            clip.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
            scrollView.reflectScrolledClipView(clip)
        }
        categoryPicker.selectedSegment = model.tab.rawValue
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        let tab = model.tab
        artistsByID = Dictionary(model.artists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        albumsByID = Dictionary(model.albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        playlistsByID = Dictionary(model.playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        radiosByID = Dictionary(model.radios.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func unique<T>(_ items: [T], id: (T) -> Int) -> [Int] {
            var seen: Set<Int> = []
            return items.map(id).filter { seen.insert($0).inserted }
        }

        if hasQuery {
            if model.isEmpty(tab) {
                let loading = model.loadingTabs.contains(tab) || model.loadingTabs.contains(.all)
                snapshot.appendSections([.state])
                snapshot.appendItems([loading ? .loading : .empty], toSection: .state)
            } else {
                switch tab {
                case .all:
                    let best = model.bestSong
                    if let best {
                        snapshot.appendSections([.best])
                        snapshot.appendItems([.best(best.id)], toSection: .best)
                    }
                    shownSongs = Array(model.songs.filter { $0.id != best?.id }.prefix(5))
                    if !shownSongs.isEmpty {
                        snapshot.appendSections([.songs])
                        snapshot.appendItems([.songs], toSection: .songs)
                    }
                    let artists = unique(Array(model.artists.prefix(8)), id: \.id).map(Item.artist)
                    if !artists.isEmpty {
                        snapshot.appendSections([.artists])
                        snapshot.appendItems(artists, toSection: .artists)
                    }
                    let albums = unique(Array(model.albums.prefix(8)), id: \.id).map(Item.album)
                    if !albums.isEmpty {
                        snapshot.appendSections([.albums])
                        snapshot.appendItems(albums, toSection: .albums)
                    }
                    let playlists = unique(Array(model.playlists.prefix(8)), id: \.id).map(Item.playlist)
                    if !playlists.isEmpty {
                        snapshot.appendSections([.playlists])
                        snapshot.appendItems(playlists, toSection: .playlists)
                    }
                    let radios = unique(Array(model.radios.prefix(8)), id: \.id).map(Item.radio)
                    if !radios.isEmpty {
                        snapshot.appendSections([.radios])
                        snapshot.appendItems(radios, toSection: .radios)
                    }
                case .songs:
                    // Shown by `songList`.
                    break
                case .artists:
                    snapshot.appendSections([.artists])
                    snapshot.appendItems(unique(model.artists, id: \.id).map(Item.artist), toSection: .artists)
                case .albums:
                    snapshot.appendSections([.albums])
                    snapshot.appendItems(unique(model.albums, id: \.id).map(Item.album), toSection: .albums)
                case .playlists:
                    snapshot.appendSections([.playlists])
                    snapshot.appendItems(unique(model.playlists, id: \.id).map(Item.playlist), toSection: .playlists)
                case .radios:
                    snapshot.appendSections([.radios])
                    snapshot.appendItems(unique(model.radios, id: \.id).map(Item.radio), toSection: .radios)
                }
            }
        } else {
            if !history.queries.isEmpty {
                snapshot.appendSections([.history])
                snapshot.appendItems([.history], toSection: .history)
            }
            if settings.showHotSearch {
                if !hotSearches.items.isEmpty {
                    snapshot.appendSections([.hot])
                    snapshot.appendItems(hotSearches.items.indices.map(Item.hot), toSection: .hot)
                } else if hotSearches.isLoading {
                    snapshot.appendSections([.state])
                    snapshot.appendItems([.loading], toSection: .state)
                }
            }
        }

        let sectionsChanged = snapshot.sectionIdentifiers != sections
        sections = snapshot.sectionIdentifiers
        let existing = Set(dataSource.snapshot().itemIdentifiers)
        // Rows are rebuilt from the dictionaries; reconfigure the ones kept.
        snapshot.reloadItems(snapshot.itemIdentifiers.filter {
            guard existing.contains($0) else { return false }
            if case .loading = $0 { return true }
            if case .history = $0 { return true }
            if case .tabs = $0 { return true }
            if case .hot = $0 { return true }
            if case .songs = $0 { return true }
            return false
        })
        dataSource.apply(snapshot, animatingDifferences: false)
        if sectionsChanged { collectionView.collectionViewLayout?.invalidateLayout() }
    }

    // MARK: Layout

    private func makeLayout() -> NSCollectionViewCompositionalLayout {
        let configuration = NSCollectionViewCompositionalLayoutConfiguration()
        configuration.interSectionSpacing = 20
        return NSCollectionViewCompositionalLayout(sectionProvider: { [weak self] index, environment in
            guard let self, let section = self.sections[safe: index] else { return nil }
            let width = environment.container.effectiveContentSize.width
            // Before the page has a real width, insets wider than it make the
            // compositional solver loop forever; lay out a placeholder.
            guard width > 160 else {
                return self.fullWidth(height: 1, insets: NSDirectionalEdgeInsets())
            }
            return self.layoutSection(section, width: width)
        }, configuration: configuration)
    }

    /// A section title. It follows the section's content insets, so `extraInset`
    /// only makes up for sections whose rows sit closer to the edge.
    private func header(extraInset: CGFloat = 0) -> NSCollectionLayoutBoundarySupplementaryItem {
        let item = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(Layout.headerHeight)),
            elementKind: SearchSectionHeaderView.kind, alignment: .top)
        item.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: extraInset, bottom: 0, trailing: extraInset)
        return item
    }

    private func layoutSection(_ section: Section, width: CGFloat) -> NSCollectionLayoutSection {
        let tab = model.tab
        switch section {
        case .tabs:
            return fullWidth(height: 24, insets: .init(top: 12, leading: Layout.inset, bottom: 0, trailing: Layout.inset))
        case .best, .songs:
            // One embedded song list; its rows keep the list's own inset.
            let section = fullWidth(height: SearchSongsItem.height(rows: section == .best ? 1 : shownSongs.count),
                                    insets: .init(top: 10, leading: 0, bottom: 0, trailing: 0))
            section.boundarySupplementaryItems = [header(extraInset: Layout.inset)]
            return section
        case .artists:
            return tab == .all
                ? shelf(itemWidth: 140, height: Layout.artistCardHeight)
                : grid(minWidth: 140, width: width, height: { _ in Layout.artistCardHeight })
        case .albums, .playlists, .radios:
            // Playlists carry no subtitle (`CoverCardBody` with a play count).
            let height = CoverCardView.height(titleLines: 2, hasSubtitle: section != .playlists)
            return tab == .all
                ? shelf(itemWidth: Theme.Layout.cardSize, height: CoverCardView.rowHeight(for: shelfCovers(section)) ?? height)
                : grid(minWidth: Theme.Layout.cardSize, width: width, height: { _ in height })
        case .state:
            return fullWidth(height: 300, insets: .init(top: 0, leading: Layout.inset, bottom: 0, trailing: Layout.inset))
        case .history:
            let height = SearchHistoryItem.height(for: history.queries, width: width - Layout.inset * 2)
            let section = fullWidth(height: height, insets: .init(top: 14, leading: Layout.inset, bottom: 0,
                                                                  trailing: Layout.inset))
            section.boundarySupplementaryItems = [header()]
            return section
        case .hot:
            let columns = width > 560 ? 2 : 1
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                                                                heightDimension: .absolute(HotSearchItemView.height)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(
                widthDimension: .fractionalWidth(1), heightDimension: .absolute(HotSearchItemView.height)),
                subitem: item, count: columns)
            group.interItemSpacing = .fixed(20)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = .init(top: 10, leading: Layout.inset - 10, bottom: 0, trailing: Layout.inset - 10)
            section.boundarySupplementaryItems = [header(extraInset: 10)]
            return section
        }
    }

    /// The 综合 shelf's cards as models, to size the shelf to their text.
    private func shelfCovers(_ section: Section) -> [CoverCardModel] {
        switch section {
        case .albums: return model.albums.prefix(8).map { .album($0, subtitle: $0.artistName) }
        case .playlists: return model.playlists.prefix(8).map { .playlist($0) }
        case .radios: return model.radios.prefix(8).map { .radio($0) }
        default: return []
        }
    }

    private func fullWidth(height: CGFloat, insets: NSDirectionalEdgeInsets) -> NSCollectionLayoutSection {
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = insets
        return section
    }

    /// A horizontal shelf reaching the column edges, resting at the content inset.
    private func shelf(itemWidth: CGFloat, height: CGFloat) -> NSCollectionLayoutSection {
        let size = NSCollectionLayoutSize(widthDimension: .absolute(itemWidth), heightDimension: .absolute(height))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
        let section = NSCollectionLayoutSection(group: group)
        section.orthogonalScrollingBehavior = .continuous
        section.interGroupSpacing = 16
        section.contentInsets = .init(top: Theme.Layout.sectionHeaderSpacing + 6, leading: Layout.inset, bottom: 6,
                                      trailing: Layout.inset)
        section.boundarySupplementaryItems = [header()]
        return section
    }

    /// `CardGrid`: adaptive columns from `minWidth` up to 40pt wider, 20pt apart.
    private func grid(minWidth: CGFloat, width: CGFloat, height: (CGFloat) -> CGFloat) -> NSCollectionLayoutSection {
        let available = max(minWidth, width - Layout.inset * 2)
        let spacing: CGFloat = 20
        let columns = max(1, Int((available + spacing) / (minWidth + spacing)))
        let itemWidth = min(minWidth + 40, floor((available - CGFloat(columns - 1) * spacing) / CGFloat(columns)))
        let itemHeight = height(itemWidth)
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(itemWidth),
                                                            heightDimension: .absolute(itemHeight)))
        let group = NSCollectionLayoutGroup.horizontal(layoutSize: .init(
            widthDimension: .fractionalWidth(1), heightDimension: .absolute(itemHeight)),
            subitem: item, count: columns)
        group.interItemSpacing = .fixed(spacing)
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 24
        section.contentInsets = .init(top: 0, leading: Layout.inset, bottom: 0,
                                      trailing: max(Layout.inset, width - Layout.inset - CGFloat(columns) * itemWidth
                                                        - CGFloat(columns - 1) * spacing))
        return section
    }
}

// MARK: - Page items

/// The picker as a collection item.
private final class SearchTabsItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("SearchTabsItem")
    private let bar = SearchTabsBar()

    override func loadView() { view = bar }

    func configure(selected: SearchViewModel.Tab, onSelect: @escaping (SearchViewModel.Tab) -> Void) {
        bar.configure(selected: selected, onSelect: onSelect)
    }
}

/// The 综合/单曲/歌手/专辑/歌单 segmented picker.
private final class SearchTabsBar: NSView {
    private let control = GlassSegmentedControl(titles: SearchViewModel.Tab.allCases.map(\.title))
    private var onSelect: ((SearchViewModel.Tab) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        control.target = self
        control.action = #selector(changed)
        control.setAccessibilityIdentifier("searchTabs")
        // As wide as its labels, at the leading edge.
        control.translatesAutoresizingMaskIntoConstraints = false
        addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            control.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 24) }

    func configure(selected: SearchViewModel.Tab, onSelect: @escaping (SearchViewModel.Tab) -> Void) {
        control.selectedSegment = selected.rawValue
        self.onSelect = onSelect
    }

    @objc private func changed() {
        guard let tab = SearchViewModel.Tab(rawValue: control.selectedSegment) else { return }
        onSelect?(tab)
    }
}

private final class SearchCoverSkeleton: FlippedView {
    private let artist: Bool
    init(artist: Bool) {
        self.artist = artist
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let side: CGFloat = artist ? 140 : Theme.Layout.cardSize
        let columns = max(1, Int((bounds.width + 20) / (side + 20)))
        let step = min(side + 60, floor((bounds.width + 20) / CGFloat(columns)))
        while subviews.count < 2 * columns {
            for radius in [artist ? side / 2 : Theme.Radius.standard, 4] {
                let block = SkeletonBlock(cornerRadius: radius)
                block.translatesAutoresizingMaskIntoConstraints = true
                addSubview(block)
            }
        }
        while subviews.count > 2 * columns { subviews.last?.removeFromSuperview() }
        for i in 0..<columns {
            let x = CGFloat(i) * step
            subviews[i*2].frame = CGRect(x: x, y: 10, width: side, height: side)
            subviews[i*2+1].frame = CGRect(x: x + (artist ? side*0.17 : 0), y: side+20,
                                           width: side*0.66, height: 12)
        }
    }
}

private final class SearchStateItem: NSCollectionViewItem {
    enum State { case loading, empty }
    static let identifier = NSUserInterfaceItemIdentifier("SearchStateItem")

    private var placeholder: NSView?
    private let icon = NSImageView()
    private let titleLabel = NSTextField.label(font: .systemFont(ofSize: 13, weight: .bold))
    private let stack = NSStackView()

    override func loadView() {
        let container = NSView()
        icon.contentTintColor = .tertiaryLabelColor
        titleLabel.alignment = .center
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.setViews([icon, titleLabel], in: .top)
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        view = container
    }

    func configure(_ state: State, tab: SearchViewModel.Tab) {
        placeholder?.removeFromSuperview()
        placeholder = nil
        switch state {
        case .loading:
            stack.isHidden = true
            let skeleton: NSView
            switch tab {
            case .artists: skeleton = SearchCoverSkeleton(artist: true)
            case .albums, .playlists, .radios: skeleton = SearchCoverSkeleton(artist: false)
            default: skeleton = TrackRowsSkeleton()
            }
            skeleton.frame = view.bounds
            skeleton.autoresizingMask = [.width, .height]
            view.addSubview(skeleton)
            placeholder = skeleton
        case .empty:
            stack.isHidden = false
            icon.image = NSImage.symbol("magnifyingglass", pointSize: 40)
            titleLabel.stringValue = String(localized: "没有找到相关结果")
            titleLabel.textColor = .labelColor
        }
    }
}

/// Search history as chips (`ChipButtonStyle`, unselected), wrapping onto
/// new lines; right-click removes one.
private final class SearchHistoryItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("SearchHistoryItem")
    static let chipHeight: CGFloat = 26
    static let spacing: CGFloat = 8

    private let container = FlippedView()
    private var chips: [ChipControl] = []
    private var onSelect: ((String) -> Void)?
    private var onRemove: ((String) -> Void)?

    override func loadView() { view = container }

    static func height(for queries: [String], width: CGFloat) -> CGFloat {
        let frames = layout(widths: queries.map(ChipControl.width(for:)), in: width)
        return max(chipHeight, frames.last.map { $0.maxY } ?? chipHeight)
    }

    private static func layout(widths: [CGFloat], in width: CGFloat) -> [NSRect] {
        var x: CGFloat = 0, y: CGFloat = 0
        return widths.map { chipWidth in
            let w = min(chipWidth, width)
            if x > 0, x + w > width {
                x = 0
                y += chipHeight + spacing
            }
            defer { x += w + spacing }
            return NSRect(x: x, y: y, width: w, height: chipHeight)
        }
    }

    func configure(queries: [String], onSelect: @escaping (String) -> Void, onRemove: @escaping (String) -> Void) {
        self.onSelect = onSelect
        self.onRemove = onRemove
        chips.forEach { $0.removeFromSuperview() }
        chips = queries.map { query in
            let chip = ChipControl(title: query)
            chip.onPress = { [weak self] in self?.onSelect?(query) }
            chip.menuProvider = { [weak self] in
                let menu = NSMenu()
                menu.addItem(ClosureMenuItem(title: String(localized: "删除")) { self?.onRemove?(query) })
                return menu
            }
            container.addSubview(chip)
            return chip
        }
        view.needsLayout = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let frames = Self.layout(widths: chips.map { ChipControl.width(for: $0.title) }, in: view.bounds.width)
        for (chip, frame) in zip(chips, frames) { chip.frame = frame }
    }
}

/// A capsule chip: 12pt medium text, primary 0.06 fill (0.1 hovered).
private final class ChipControl: PressableControl {
    let title: String
    var menuProvider: (() -> NSMenu)?
    private let label: NSTextField

    static func width(for title: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        // The label's cell needs a few points beyond the glyphs or it truncates.
        return ceil((title as NSString).size(withAttributes: [.font: font]).width) + 6 + 24
    }

    init(title: String) {
        self.title = title
        label = NSTextField.label(title, font: .systemFont(ofSize: 12, weight: .medium))
        super.init(frame: .zero)
        pressScale = 0.95
        pressedOpacity = 1
        layer?.cornerCurve = .continuous
        label.translatesAutoresizingMaskIntoConstraints = true
        label.alignment = .center
        addSubview(label)
        setAccessibilityLabel(title)
        updateFill()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let height = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 8, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 16),
                             height: height)
    }

    override func hoverDidChange() { updateFill() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    private func updateFill() {
        layer?.backgroundColor = resolvedCGColor(.primary(isHovering ? 0.1 : 0.06))
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

/// One 热搜 entry: rank (top three in the accent colour), the term, and the
/// service's line about it.
private final class HotSearchItemView: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("HotSearchItemView")
    static let height: CGFloat = 36

    private let control = PressableControl()
    private let rankLabel = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 15, weight: .semibold))
    private let wordLabel = NSTextField.label(font: .systemFont(ofSize: 13, weight: .medium))
    private let tagLabel = NSTextField.label(font: .systemFont(ofSize: 9, weight: .bold), color: NativeTheme.accent)
    private let detailLabel = NSTextField.label(font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    private var onPress: (() -> Void)?

    override func loadView() {
        control.pressScale = 1
        control.pressedOpacity = 0.7
        control.wantsLayer = true
        control.layer?.cornerRadius = Theme.Radius.standard
        control.layer?.cornerCurve = .continuous
        rankLabel.alignment = .center
        for label in [rankLabel, wordLabel, tagLabel, detailLabel] {
            control.addSubview(label)
        }
        NSLayoutConstraint.activate([
            rankLabel.leadingAnchor.constraint(equalTo: control.leadingAnchor, constant: 10),
            rankLabel.widthAnchor.constraint(equalToConstant: 24),
            rankLabel.centerYAnchor.constraint(equalTo: control.centerYAnchor),
            wordLabel.leadingAnchor.constraint(equalTo: rankLabel.trailingAnchor, constant: 10),
            tagLabel.leadingAnchor.constraint(equalTo: wordLabel.trailingAnchor, constant: 6),
            tagLabel.centerYAnchor.constraint(equalTo: wordLabel.centerYAnchor),
            tagLabel.trailingAnchor.constraint(lessThanOrEqualTo: control.trailingAnchor, constant: -10),
            detailLabel.leadingAnchor.constraint(equalTo: wordLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: control.trailingAnchor, constant: -10),
            wordLabel.topAnchor.constraint(equalTo: control.topAnchor, constant: 5),
            detailLabel.topAnchor.constraint(equalTo: wordLabel.bottomAnchor, constant: 1),
        ])
        wordLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.onPress = { [weak self] in self?.onPress?() }
        control.onHoverChange = { [weak self] hovering in
            guard let self else { return }
            self.control.layer?.backgroundColor = hovering ? self.control.resolvedCGColor(.primary(0.06))
                                                           : NSColor.clear.cgColor
        }
        view = control
    }

    func configure(rank: Int, entry: MusicAPI.HotSearch, onPress: @escaping () -> Void) {
        self.onPress = onPress
        rankLabel.stringValue = String(rank)
        rankLabel.textColor = rank <= 3 ? NativeTheme.accent : .tertiaryLabelColor
        wordLabel.stringValue = entry.word
        wordLabel.font = .systemFont(ofSize: 13, weight: rank <= 3 ? .semibold : .medium)
        tagLabel.stringValue = Self.tag(for: entry.iconType) ?? ""
        tagLabel.isHidden = tagLabel.stringValue.isEmpty
        detailLabel.stringValue = entry.detail ?? ""
        detailLabel.isHidden = entry.detail == nil
        control.setAccessibilityLabel(String(rank) + " " + entry.word)
        view.needsLayout = true
    }

    /// The service's markers that carry a word: 热 and 新, as its own list shows.
    private static func tag(for iconType: Int) -> String? {
        switch iconType {
        case 1: return "HOT"
        case 2, 5: return "NEW"
        case 4: return "UP"
        default: return nil
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // Without a detail line the term sits in the middle.
        if let top = control.constraints.first(where: { $0.firstItem === wordLabel && $0.firstAttribute == .top }) {
            top.constant = detailLabel.isHidden ? (Self.height - wordLabel.intrinsicContentSize.height) / 2 : 5
        }
    }
}

private extension NSButton {
    /// Runs `handler` on click (the button keeps it until it goes away).
    func onAction(_ handler: @escaping () -> Void) {
        let box = ActionBox(handler)
        target = box
        action = #selector(ActionBox.run)
        objc_setAssociatedObject(self, &ActionBox.key, box, .OBJC_ASSOCIATION_RETAIN)
    }
}

private final class ActionBox: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
}

private final class SearchHeaderBackground: NSVisualEffectView {
    var onScroll: ((NSEvent) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event)
    }
}

private final class FlippedPassthroughView: FlippedView {
    var onScroll: ((NSEvent) -> Void)?

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

#endif
