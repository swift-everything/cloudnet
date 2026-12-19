#if os(macOS)
// 精选 — the native macOS explore page: category chips over an adaptive
// grid of playlists (paged as it scrolls), or of toplist cards for 排行榜.
// State lives in the shared `ExploreViewModel`, so the category and loaded
// pages survive sidebar switches.
import AppKit
import Combine

@MainActor
final class ExploreViewController: NSViewController, NSCollectionViewDelegate {
    private enum Item: Hashable {
        case playlist(CoverCardModel)
        case toplist(ToplistItem)
    }

    private let model = ExploreViewModel.shared
    private var bag = CancellableBag()
    private var scrollView: NSScrollView!
    private var collectionView: NSCollectionView!
    private var dataSource: NSCollectionViewDiffableDataSource<Int, Item>!
    private let layout = CardGridLayout(itemHeight: CoverCardView.height(titleLines: 2, hasSubtitle: false))
    private let chips = ChipBar(items: ExploreViewModel.categories.map { ($0, NSLocalizedString($0, comment: "Explore category")) })
    private let header = FlippedView()
    private let footer = ExploreFooterView()
    private var showsToplists = false

    private let showcase = FeaturedMusicView()
    private var featuredTask: Task<Void, Never>?
    private var headerHeight: CGFloat {
        showcase.height(for: scrollView.contentSize.width) + chips.fittingSize.height + 20
    }

    deinit { featuredTask?.cancel() }

    override func viewDidLayout() {
        super.viewDidLayout()
        resizeHeader()
    }

    private func resizeHeader() {
        let height = headerHeight
        if abs(layout.headerReferenceSize.height - height) > 0.5 {
            layout.headerReferenceSize = NSSize(width: 1, height: height)
        }
    }

    override func loadView() {
        view = FlippedView()
        title = String(localized: "精选")
        (scrollView, collectionView) = CardGridPage.makeCollectionView(layout: layout)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addPinned(scrollView)
        collectionView.delegate = self
        collectionView.register(CenteredCoverCardItem.self, forItemWithIdentifier: CenteredCoverCardItem.identifier)
        collectionView.register(ToplistCardItem.self, forItemWithIdentifier: ToplistCardItem.identifier)
        collectionView.register(ContainerSupplementaryView.self,
                                forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
                                withIdentifier: ContainerSupplementaryView.headerIdentifier)
        collectionView.register(ContainerSupplementaryView.self,
                                forSupplementaryViewOfKind: NSCollectionView.elementKindSectionFooter,
                                withIdentifier: ContainerSupplementaryView.footerIdentifier)

        chips.translatesAutoresizingMaskIntoConstraints = false
        showcase.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(showcase)
        header.addSubview(chips)
        NSLayoutConstraint.activate([
            chips.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            chips.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            showcase.topAnchor.constraint(equalTo: header.topAnchor),
            showcase.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            showcase.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            showcase.bottomAnchor.constraint(equalTo: chips.topAnchor),
            chips.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -20),
        ])
        chips.onSelect = { [weak self] category in self?.model.select(category) }
        footer.onAppear = { [weak self] in self?.loadMoreIfNeeded() }

        layout.headerReferenceSize = NSSize(width: 1, height: headerHeight)
        layout.footerReferenceSize = NSSize(width: 1, height: footer.height(isLoading: false))

        dataSource = NSCollectionViewDiffableDataSource<Int, Item>(collectionView: collectionView) {
            collectionView, indexPath, item in
            switch item {
            case .playlist(let card):
                let cell = collectionView.makeItem(withIdentifier: CenteredCoverCardItem.identifier, for: indexPath)
                (cell as? CenteredCoverCardItem)?.configure(with: card, size: Theme.Layout.cardSize)
                return cell
            case .toplist(let toplist):
                let cell = collectionView.makeItem(withIdentifier: ToplistCardItem.identifier, for: indexPath)
                (cell as? ToplistCardItem)?.card.configure(with: toplist)
                return cell
            }
        }
        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            guard let self else { return nil }
            let isHeader = kind == NSCollectionView.elementKindSectionHeader
            let view = collectionView.makeSupplementaryView(
                ofKind: kind,
                withIdentifier: isHeader ? ContainerSupplementaryView.headerIdentifier : ContainerSupplementaryView.footerIdentifier,
                for: indexPath) as? ContainerSupplementaryView
            view?.host(isHeader ? self.header : self.footer)
            return view
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        coalescedChanges(of: model) { [weak self] in PageTransition.whenIdle(self) { self?.render() } }.store(in: &bag)
        render()
        featuredTask = Task { [weak self] in
            let cached = HomeViewModel.shared.newAlbums
            async let chart = try? MusicAPI.playlistDetail(id: FeaturedMusicView.chartID, limit: 6)
            async let weekly = try? MusicAPI.highQualityPlaylists(limit: 4)
            let albums = cached.isEmpty ? (try? await MusicAPI.newAlbums(limit: 4)) ?? [] : cached
            let (ranking, picks) = await (chart, weekly)
            guard !Task.isCancelled, let self else { return }
            self.showcase.populate(albums: albums, ranking: ranking, playlists: picks?.playlists ?? [])
            self.resizeHeader()
        }
        if model.playlists.isEmpty, model.toplists.isEmpty {
            Task { [weak self] in await self?.model.loadMore() }
        }
    }

    private func render() {
        chips.setSelection(model.selectedCategory)
        let toplists = model.selectedCategory == "排行榜"
        if toplists != showsToplists {
            showsToplists = toplists
            if toplists {
                layout.minColumnWidth = 300
                layout.maxColumnWidth = 420
                layout.itemHeight = ToplistCardView.height
                layout.minimumLineSpacing = 20
            } else {
                layout.minColumnWidth = Theme.Layout.cardSize
                layout.maxColumnWidth = Theme.Layout.cardSize + 40
                layout.itemHeight = CoverCardView.height(titleLines: 2, hasSubtitle: false)
                layout.minimumLineSpacing = 24
            }
        }
        var snapshot = NSDiffableDataSourceSnapshot<Int, Item>()
        snapshot.appendSections([0])
        if toplists {
            snapshot.appendItems(model.toplists.map(Item.toplist))
        } else {
            snapshot.appendItems(model.playlists.map {
                .playlist(CoverCardModel.playlist($0, idPrefix: "explore"))
            })
        }
        let isLoading = model.isLoading && !toplists
        footer.setLoading(isLoading)
        let footerHeight = footer.height(isLoading: isLoading)
        if layout.footerReferenceSize.height != footerHeight {
            layout.footerReferenceSize = NSSize(width: 1, height: footerHeight)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
        // A short page (or a fresh category) may already show its end.
        DispatchQueue.main.async { [weak self] in self?.loadMoreIfNeeded() }
    }

    private func loadMoreIfNeeded() {
        guard !showsToplists, model.hasMore, !model.isLoading, !model.playlists.isEmpty else { return }
        let visible = scrollView.documentVisibleRect
        guard visible.maxY >= collectionView.bounds.height - 400 else { return }
        Task { [weak self] in await self?.model.loadMore() }
    }

    func collectionView(_ collectionView: NSCollectionView, willDisplay item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        if indexPath.item >= dataSource.snapshot().numberOfItems - 8 { loadMoreIfNeeded() }
    }
}

/// The spinner while a page loads, and the player-bar clearance.
private final class ExploreFooterView: FlippedView {
    var onAppear: (() -> Void)?
    private let spinner = NSProgressIndicator()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func height(isLoading: Bool) -> CGFloat {
        (isLoading ? 20 + 16 + 20 : 1) + 20 + PageMetrics.playerClearance
    }

    func setLoading(_ loading: Bool) {
        if loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onAppear?() }
    }

    override func layout() {
        super.layout()
        spinner.frame = NSRect(x: (bounds.width - 16) / 2, y: 20, width: 16, height: 16)
    }
}

/// The shelves share the grid's scrolling document and reuse its card actions.
private final class FeaturedMusicView: FlippedView {
    static let chartID = 3_778_678
    private let heading = NSTextField.label(String(localized: "精选"), font: MusicPageTypography.title)
    private let albumTitle = NSTextField.label(String(localized: "新专辑"), font: SectionHeaderView.titleFont)
    private let chartTitle = NSTextField.label(String(localized: "热门歌曲"), font: SectionHeaderView.titleFont)
    private let weeklyTitle = NSTextField.label(String(localized: "本周推荐"), font: SectionHeaderView.titleFont)
    private let categoryTitle = NSTextField.label(String(localized: "歌单分类"), font: SectionHeaderView.titleFont)
    private var albums: [CoverCardView] = []
    private var playlists: [CoverCardView] = []
    private var songs: [FeaturedSongButton] = []
    private var cardSide: CGFloat = 0
    private let gap: CGFloat = 16

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for label in [heading, albumTitle, chartTitle, weeklyTitle, categoryTitle] {
            label.translatesAutoresizingMaskIntoConstraints = true
            addSubview(label)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func populate(albums: [AlbumSummary], ranking: MusicAPI.PlaylistDetailResponse?, playlists: [PlaylistSummary]) {
        func card(_ model: CoverCardModel) -> CoverCardView {
            let view = CoverCardView()
            view.configure(with: model)
            addSubview(view)
            return view
        }
        self.albums = albums.prefix(4).map {
            card(.album($0, subtitle: $0.artistName, playable: true, titleLines: 1, idPrefix: "featured-album"))
        }
        self.playlists = playlists.prefix(4).map {
            card(.playlist($0, showsPlayCount: false, titleLines: 2, idPrefix: "featured-weekly"))
        }
        let tracks = Array((ranking?.playlist.tracks ?? []).prefix(6))
        let privileges = Dictionary((ranking?.privileges ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        songs = tracks.enumerated().map { index, track in
            let row = FeaturedSongButton(track: track, rank: index + 1)
            row.onPress = {
                let state = DownloadManager.shared.trackState(for: track.id)
                let queue = TrackPlayabilityResolver.playable(tracks, privileges: privileges)
                TrackActions.play(track, needsNetwork: state.needsNetwork,
                                  isPlayable: queue.contains { $0.id == track.id }) {
                    PlayerService.shared.play(tracks: queue, source: .playlist(FeaturedMusicView.chartID), startAt: track)
                }
            }
            addSubview(row)
            return row
        }
        cardSide = 0
        needsLayout = true
    }

    private func side(for width: CGFloat) -> CGFloat {
        max(1, floor((width - 2 * Theme.Layout.contentInset - 3 * gap) / 4))
    }

    private var sectionHeight: CGFloat { SectionHeaderView.height + 12 }
    private var songRows: Int { (songs.count + 1) / 2 }
    private var titleHeight: CGFloat { Theme.Layout.pageTopPadding + 54 }

    func height(for width: CGFloat) -> CGFloat {
        let side = side(for: width)
        var h = titleHeight + sectionHeight
        if !albums.isEmpty {
            h += sectionHeight + CoverCardView.height(size: side, titleLines: 1, hasSubtitle: true) + 24
        }
        if !songs.isEmpty { h += sectionHeight + CGFloat(songRows) * 56 + 24 }
        if !playlists.isEmpty {
            h += sectionHeight + CoverCardView.height(size: side, titleLines: 2, hasSubtitle: false) + 24
        }
        return h
    }

    override func layout() {
        super.layout()
        let inset = Theme.Layout.contentInset
        let width = max(0, bounds.width - inset * 2)
        let side = side(for: bounds.width)
        heading.frame = NSRect(x: inset, y: Theme.Layout.pageTopPadding, width: width, height: 38)
        var y = titleHeight
        func section(_ label: NSTextField) {
            label.frame = NSRect(x: inset, y: y, width: width, height: SectionHeaderView.height)
            y += sectionHeight
        }
        func shelf(_ label: NSTextField, _ cards: [CoverCardView], subtitles: Bool) {
            label.isHidden = cards.isEmpty
            guard !cards.isEmpty else { return }
            section(label)
            let h = CoverCardView.height(size: side, titleLines: subtitles ? 1 : 2, hasSubtitle: subtitles)
            for (index, card) in cards.enumerated() {
                if side != cardSide, let model = card.model { card.configure(with: model, size: side) }
                card.frame = NSRect(x: inset + CGFloat(index) * (side + gap), y: y, width: side, height: h)
            }
            y += h + 24
        }
        shelf(albumTitle, albums, subtitles: true)
        chartTitle.isHidden = songs.isEmpty
        if !songs.isEmpty {
            section(chartTitle)
            let columnWidth = max(0, floor((width - 28) / 2))
            for (index, row) in songs.enumerated() {
                row.frame = NSRect(x: inset + CGFloat(index / songRows) * (columnWidth + 28),
                                   y: y + CGFloat(index % songRows) * 56, width: columnWidth, height: 56)
            }
            y += CGFloat(songRows) * 56 + 24
        }
        shelf(weeklyTitle, playlists, subtitles: false)
        section(categoryTitle)
        cardSide = side
    }
}

private final class FeaturedSongButton: PressableControl {
    private let rankLabel = NSTextField.label(font: .systemFont(ofSize: 13, weight: .semibold))
    private let cover = ArtworkImageView(cornerRadius: 5)
    private let song = NSTextField.label(font: .systemFont(ofSize: 13, weight: .medium))
    private let artist = NSTextField.label(font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
    private let time = NSTextField.label(font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                         color: .secondaryLabelColor)
    private let separator = NSBox()

    init(track: Track, rank: Int) {
        super.init(frame: .zero)
        pressScale = 1
        layer?.cornerRadius = 7
        rankLabel.stringValue = String(rank)
        rankLabel.alignment = .center
        cover.url = track.album.picUrl?.resizedImageURL(128)
        song.stringValue = track.name
        artist.stringValue = track.artistNames
        time.stringValue = Formatters.duration(track.duration)
        time.alignment = .right
        separator.boxType = .separator
        for view in [rankLabel, cover, song, artist, time, separator] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        setAccessibilityLabel("\(rank), \(track.name), \(track.artistNames)")
        onHoverChange = { [weak self] active in
            self?.layer?.backgroundColor = active ? NSColor.labelColor.withAlphaComponent(0.055).cgColor : nil
            self?.rankLabel.textColor = active ? NativeTheme.accent : .labelColor
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - 124)
        rankLabel.frame = NSRect(x: 0, y: 19, width: 26, height: 18)
        cover.frame = NSRect(x: 30, y: 7, width: 42, height: 42)
        song.frame = NSRect(x: 82, y: 10, width: width, height: 18)
        artist.frame = NSRect(x: 82, y: 30, width: width, height: 16)
        time.frame = NSRect(x: bounds.width - 40, y: 20, width: 36, height: 16)
        separator.frame = NSRect(x: 82, y: 55, width: max(0, bounds.width - 82), height: 1)
    }
}
#endif
