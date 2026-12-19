#if os(macOS)
// 推荐 — the native macOS home page: feature cards (signed in), then shelves
// of recommended and radar playlists, toplists, new albums and artists.
// Content comes from the shared `HomeViewModel`; a login or logout reloads
// it in place.
import AppKit
import Combine

@MainActor
final class HomeViewController: NSViewController {
    private let model = HomeViewModel.shared
    private let account = AccountStore.shared
    private var bag = CancellableBag()
    private var loadTask: Task<Void, Never>?
    private var lastLoggedIn: Bool?
    private var recentAccountID: Int?
    private var recentTask: Task<Void, Never>?

    private let page = PageScrollView(spacing: 24,
        bottomInset: Theme.Layout.sectionSpacing + PageMetrics.playerClearance + Theme.Layout.contentInset - 8)
    private var loadingView: NSView?
    private var errorView: NSView?

    var onExplore: (() -> Void)?
    private lazy var featureRow = FeatureCardRow { [weak self] in self?.onExplore?() }
    private let recentShelf = ShelfView(title: String(localized: "最近播放"),
                                        seeAll: { AppRouter.shared.open(.recents) },
                                        rowHeight: Theme.Layout.coverShelfHeight)
    private let playlistsShelf = ShelfView(title: String(localized: "推荐歌单"), rowHeight: Theme.Layout.coverShelfHeight)
    private let radarShelf = ShelfView(title: String(localized: "雷达歌单"), rowHeight: Theme.Layout.coverShelfHeight)
    private let toplistsShelf = ShelfView(title: String(localized: "排行榜"), rowHeight: Theme.Layout.coverShelfHeight)
    private let albumsShelf = ShelfView(title: String(localized: "新专辑"), rowHeight: Theme.Layout.coverShelfHeight,
                                        verticalPadding: 0)
    private let artistsShelf = ShelfView(title: String(localized: "推荐歌手"), rowHeight: Theme.Layout.artistShelfHeight)

    override func loadView() {
        view = FlippedView()
        title = String(localized: "主页")
        page.translatesAutoresizingMaskIntoConstraints = false
        view.addPinned(page)
        let heading = MusicPageTypography.heading(title ?? "")
        page.addSection(heading)
        page.stack.setCustomSpacing(14, after: heading)
        for shelf in [recentShelf, playlistsShelf, radarShelf, toplistsShelf, albumsShelf] {
            shelf.fitsCardsToWidth = true
        }
        for section in [featureRow, recentShelf, albumsShelf, playlistsShelf, radarShelf, toplistsShelf, artistsShelf] as [NSView] {
            page.addSection(section)
            section.isHidden = true
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        coalescedChanges(of: model) { [weak self] in PageTransition.whenIdle(self) { self?.render() } }.store(in: &bag)
        // Login, logout and account switches rebuild the page (#hot reload).
        coalescedChanges(of: account) { [weak self] in self?.accountChanged() }.store(in: &bag)
        render()
        accountChanged()
    }

    deinit {
        loadTask?.cancel()
        recentTask?.cancel()
    }

    private func updateRecents() {
        let id = account.isLoggedIn ? account.profile?.userId : nil
        guard id != recentAccountID else { return }
        recentAccountID = id
        recentTask?.cancel()
        recentShelf.isHidden = true
        recentShelf.setCovers([])
        guard let id else { return }
        recentTask = Task { [weak self] in
            guard let plays = try? await MusicAPI.recentSongs(limit: 60),
                  !Task.isCancelled, let self, self.recentAccountID == id else { return }
            var seen = Set<Int>()
            let cards = plays.compactMap { recent -> CoverCardModel? in
                let album = recent.song.album
                guard album.id > 0, seen.insert(album.id).inserted else { return nil }
                return CoverCardModel(id: "recent-\(album.id)", coverURL: album.picUrl?.resizedImageURL(384),
                                      title: album.name, subtitle: recent.song.artistNames, titleLines: 1,
                                      destination: .album(album.id), play: .album(id: album.id, name: album.name))
            }
            self.recentShelf.setCovers(Array(cards.prefix(12)))
            self.recentShelf.isHidden = cards.isEmpty
        }
    }

    private func accountChanged() {
        updateRecents()
        let loggedIn = account.isLoggedIn
        featureRow.update(loggedIn: loggedIn, dailyCover: model.dailyFirstCover)
        guard loggedIn != lastLoggedIn else { return }
        lastLoggedIn = loggedIn
        load()
    }

    private func load() {
        loadTask?.cancel()
        let loggedIn = account.isLoggedIn
        loadTask = Task { [weak self] in await self?.model.load(loggedIn: loggedIn) }
    }

    private func reload() {
        loadTask?.cancel()
        let loggedIn = account.isLoggedIn
        loadTask = Task { [weak self] in await self?.model.reload(loggedIn: loggedIn) }
    }

    // MARK: Rendering

    private func render() {
        switch model.state {
        case .idle, .loading:
            showLoading()
        case .error(let message):
            showError(message)
        case .loaded:
            showLoaded()
        }
    }

    private func showLoading() {
        errorView?.removeFromSuperview()
        errorView = nil
        page.isHidden = true
        guard loadingView == nil else { return }
        let loading = HomeSkeletonView()
        loading.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(loading)
        NSLayoutConstraint.activate([
            loading.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            loading.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            loading.topAnchor.constraint(equalTo: view.topAnchor),
        ])
        loadingView = loading
    }

    private func showError(_ message: String) {
        loadingView?.removeFromSuperview()
        loadingView = nil
        page.isHidden = true
        errorView?.removeFromSuperview()
        let error = StateMessageView(.error(message: message) { [weak self] in self?.reload() })
        error.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(error)
        NSLayoutConstraint.activate([
            error.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            error.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            error.topAnchor.constraint(equalTo: view.topAnchor),
            error.heightAnchor.constraint(greaterThanOrEqualToConstant: 400),
            error.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
        ])
        errorView = error
    }

    private func showLoaded() {
        loadingView?.removeFromSuperview()
        loadingView = nil
        errorView?.removeFromSuperview()
        errorView = nil
        page.isHidden = false

        let lines = Theme.Layout.shelfTitleLineLimit
        featureRow.update(loggedIn: account.isLoggedIn, dailyCover: model.dailyFirstCover)

        let playlists = model.recommendPlaylists.prefix(12).map {
            CoverCardModel.playlist($0, showsPlayCount: false, titleLines: lines, idPrefix: "home-rec")
        }
        playlistsShelf.setCovers(Array(playlists))
        playlistsShelf.isHidden = playlists.isEmpty

        let radars = model.radarPlaylists.map { radar in
            CoverCardModel(id: "radar-\(radar.id)", coverURL: radar.coverURL?.resizedImageURL(384),
                           title: radar.title, subtitle: radar.subtitle, titleLines: lines,
                           destination: .radarPlaylist(radar.id), play: .playlist(radar.id))
        }
        radarShelf.setCovers(radars)
        radarShelf.isHidden = radars.isEmpty

        toplistsShelf.setCovers(model.toplists.map(CoverCardModel.toplist))
        toplistsShelf.isHidden = model.toplists.isEmpty

        albumsShelf.setCovers(model.newAlbums.map {
            CoverCardModel.album($0, subtitle: $0.artistName, playable: true, titleLines: lines, idPrefix: "home-album")
        })
        albumsShelf.isHidden = model.newAlbums.isEmpty

        artistsShelf.setArtists(model.topArtists.map(ArtistCardModel.init))
        artistsShelf.isHidden = model.topArtists.isEmpty
    }
}

// MARK: - Feature cards

/// Keep the three personal destinations aligned to the shelf edges.
private final class FeatureCardRow: FlippedView {
    private let cards = [FeatureCardView(), FeatureCardView(), FeatureCardView()]

    init(showMore: @escaping () -> Void) {
        super.init(frame: .zero)
        let heading = SectionHeaderView(title: String(localized: "为你推荐"), action: showMore)
        let row = NSStackView(views: cards)
        row.distribution = .fillEqually
        row.spacing = 16
        row.alignment = .centerY
        let aspect = row.heightAnchor.constraint(equalTo: row.widthAnchor, multiplier: 0.23)
        aspect.priority = NSLayoutConstraint.Priority(999)
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 168),
            row.heightAnchor.constraint(lessThanOrEqualToConstant: 212),
            aspect,
        ])
        for card in cards {
            card.heightAnchor.constraint(equalTo: row.heightAnchor).isActive = true
            card.onPress = { [weak card] in
                guard let kind = card?.model?.kind else { return }
                CardActions.open(kind)
            }
        }
        let inset = Theme.Layout.contentInset
        for view in [heading, row] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset).isActive = true
            view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset).isActive = true
        }
        NSLayoutConstraint.activate([
            heading.topAnchor.constraint(equalTo: topAnchor),
            row.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(loggedIn: Bool, dailyCover: String?) {
        isHidden = !loggedIn
        let home = HomeViewModel.shared
        let radio = home.radarPlaylists.first?.coverURL ?? home.newAlbums.first?.picUrl
        let liked = AccountStore.shared.likedSongsPlaylist?.coverURL ?? home.radarPlaylists.last?.coverURL
        let models = [
            FeatureCardModel(kind: .daily, coverURL: dailyCover?.resizedImageURL(640)),
            FeatureCardModel(kind: .fm, coverURL: radio?.resizedImageURL(640)),
            FeatureCardModel(kind: .heartbeat, coverURL: liked?.resizedImageURL(640)),
        ]
        for (card, model) in zip(cards, models) where card.model != model {
            card.configure(with: model)
        }
    }
}

// MARK: - Loading skeleton

/// Three feature placeholders and two placeholder shelves.
private final class HomeSkeletonView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.Layout.sectionSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        let features = NSStackView(views: (0..<3).map { _ in
            ShimmerView(width: FeatureCardModel.size.width, height: FeatureCardModel.size.height,
                        cornerRadius: Theme.Radius.large)
        })
        features.spacing = 16
        stack.addArrangedSubview(features)
        for _ in 0..<2 {
            let shelf = SkeletonShelfView()
            stack.addArrangedSubview(shelf)
            shelf.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let inset = Theme.Layout.contentInset
        addPinned(stack, insets: NSEdgeInsets(top: 40 + Theme.Layout.pageTopPadding, left: inset, bottom: inset, right: inset))
        wantsLayer = true
        layer?.masksToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// Use the same card count and spacing as the loaded shelf.
private final class SkeletonShelfView: FlippedView {
    private let titleBar = ShimmerView(cornerRadius: 4)
    private var cards: [(cover: ShimmerView, line1: ShimmerView, line2: ShimmerView)] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(titleBar)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 20 + Theme.Layout.sectionHeaderSpacing
            + Theme.Layout.coverShelfHeight).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        titleBar.frame = NSRect(x: 0, y: 0, width: 120, height: 20)
        let count = max(1, Int(((bounds.width + 16) / (Theme.Layout.cardSize + 16)).rounded()))
        let size = max(1, floor((bounds.width + 16) / CGFloat(count) - 16))
        while cards.count < count {
            let card = (ShimmerView(), ShimmerView(cornerRadius: 4), ShimmerView(cornerRadius: 4))
            addSubview(card.0)
            addSubview(card.1)
            addSubview(card.2)
            cards.append(card)
        }
        while cards.count > count {
            let card = cards.removeLast()
            [card.cover, card.line1, card.line2].forEach { $0.removeFromSuperview() }
        }
        var x: CGFloat = 0
        let top = 20 + Theme.Layout.sectionHeaderSpacing
        for card in cards {
            card.cover.frame = NSRect(x: x, y: top, width: size, height: size)
            card.line1.frame = NSRect(x: x, y: top + size + 8, width: size * 0.8, height: 12)
            card.line2.frame = NSRect(x: x, y: top + size + 8 + 12 + 8, width: size * 0.5, height: 10)
            x += size + 16
        }
    }
}
#endif
