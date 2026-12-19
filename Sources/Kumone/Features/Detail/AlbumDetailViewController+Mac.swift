#if os(macOS)
// The native album page (macOS), replacing `AlbumDetailView`: header with
// cover, type, title, artist link, 首 · 时长 · 日期, description, and 播放 /
// 下载全部 / 收藏 / 分享 (#160); numbered album tracks; 该歌手的其他专辑
// below. Offline (or after a failed load) with songs saved, the page shows
// those downloads instead (`DownloadedMusicViewController`).
import AppKit
import Combine

final class AlbumDetailViewController: NSViewController {
    @Published private(set) var coverImage: NSImage?
    private let model: AlbumPageModel
    private let condensed = GlassBackgroundView(shape: .capsule)
    private let smallCover = NSImageView()
    private let albumLabel = NSTextField.label(font: .systemFont(ofSize: 13, weight: .semibold))
    private var scrollToken: AnyCancellable?
    private let list = TrackListController(style: .albumTrack)
    private var savedPage: DownloadedMusicViewController?
    private var header: DetailHeaderView?
    private var subscribeButton: CapsuleButton?
    private var downloadControl: CollectionDownloadControl?
    private var headerKind: HeaderKind?
    private var shownTracks: [Track] = []
    private var shownOtherAlbums: [AlbumSummary]?

    private enum HeaderKind: Equatable {
        case loaded(subscribe: Bool)
        case loading
        case error(String)
        case none
    }

    init(albumID: Int) {
        model = AlbumPageModel(albumID: albumID)
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "专辑")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        addChild(list)
        list.view.frame = view.bounds
        list.view.autoresizingMask = [.width, .height]
        view.addSubview(list.view)
        condensed.isHidden = true
        condensed.contentView.addSubview(smallCover)
        condensed.contentView.addSubview(albumLabel)
        albumLabel.lineBreakMode = .byTruncatingTail
        smallCover.imageScaling = .scaleProportionallyUpOrDown
        smallCover.wantsLayer = true
        smallCover.layer?.cornerRadius = 5
        smallCover.layer?.masksToBounds = true
        view.addSubview(condensed)
        scrollToken = NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: list.scrollView.contentView)
            .sinkOnMain { [weak self] _ in self?.updateCompactHeader() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateCompactHeader()
    }

    private func updateCompactHeader() {
        guard let header, let album = model.album, savedPage == nil else { condensed.isHidden = true; return }
        let y = list.scrollView.contentView.bounds.minY + list.scrollView.contentInsets.top
        let side = max(1, header.cover.bounds.width)
        let progress = min(1, max(0, y / side))
        let inset = MacMotion.reduceMotion ? 0 : side * 0.5 * progress
        let scale = MacMotion.reduceMotion ? 1 : (1 - progress * 0.55)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var t = CATransform3DMakeTranslation(inset * 0.55, inset * 0.55, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        header.cover.layer?.transform = t
        CATransaction.commit()
        condensed.isHidden = progress <= 0.68
        guard !condensed.isHidden else { return }
        condensed.alphaValue = min(1, (progress - 0.68) / 0.32)
        albumLabel.stringValue = album.name
        smallCover.image = coverImage
        let width = max(72, min(view.bounds.width - 170, 350, ceil(albumLabel.textSize.width) + 62))
        condensed.frame = CGRect(x: floor((view.bounds.width-width)/2), y: view.bounds.height - 45, width: width, height: 36)
        smallCover.frame = CGRect(x: 7, y: 5, width: 26, height: 26)
        albumLabel.frame = CGRect(x: 41, y: 9, width: width-55, height: 18)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        list.source = .album(model.albumID)
        model.onChange = { [weak self] in PageTransition.whenIdle(self) { self?.refresh() } }
        refresh()
        // The model loads on its first network reading (connected, or offline
        // without saved songs).
    }

    private func refresh() {
        updateSavedPage()
        title = model.album?.name ?? String(localized: "专辑")
        list.context = model.playContext
        let kind: HeaderKind
        if model.album != nil {
            kind = .loaded(subscribe: AccountStore.shared.isLoggedIn)
        } else if model.isLoading {
            kind = .loading
        } else if let message = model.errorMessage {
            kind = .error(message)
        } else {
            kind = .none
        }
        if kind != headerKind {
            headerKind = kind
            header = nil
            coverImage = nil
            switch kind {
            case .loaded(let subscribe):
                list.setHeader(makeHeader(subscribe: subscribe), insets: NSEdgeInsets(top: Theme.Layout.pageTopPadding, left: 24, bottom: 20, right: 24))
            case .loading:
                list.setHeader(DetailHeaderSkeleton(), insets: NSEdgeInsets(top: Theme.Layout.pageTopPadding, left: 24, bottom: 20, right: 24))
            case .error(let message):
                list.setHeader(PageStateView.error(message) { [weak self] in self?.model.load() })
            case .none:
                list.setHeader(nil)
            }
        }
        updateHeader()
        updateCompactHeader()
        if model.tracks != shownTracks {
            shownTracks = model.tracks
            list.setTracks(model.tracks)
        }
        if model.otherAlbums != shownOtherAlbums {
            shownOtherAlbums = model.otherAlbums
            list.setFooter(model.otherAlbums.isEmpty ? nil : OtherAlbumsShelf(albums: model.otherAlbums),
                           insets: NSEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
        }
    }

    private func updateSavedPage() {
        if model.showsSavedCollection, savedPage == nil, let id = model.savedCollectionID {
            let page = DownloadedMusicViewController(collectionID: id)
            addChild(page)
            page.view.frame = view.bounds
            page.view.autoresizingMask = [.width, .height]
            view.addSubview(page.view)
            savedPage = page
            list.view.isHidden = true
            NotificationCenter.default.post(name: .pageScrollVisibilityDidChange, object: view)
        } else if !model.showsSavedCollection, let page = savedPage {
            page.view.removeFromSuperview()
            page.removeFromParent()
            savedPage = nil
            list.view.isHidden = false
            NotificationCenter.default.post(name: .pageScrollVisibilityDidChange, object: view)
        }
    }

    private func makeHeader(subscribe: Bool) -> DetailHeaderView {
        let header = DetailHeaderView()
        let play = GradientCapsuleButton(title: String(localized: "播放"), symbol: "play.fill")
        play.onPress = { [weak self] in self?.model.playAll() }
        header.actionRow.addArrangedSubview(play)
        let download = CollectionDownloadControl(owner: model.owner, name: "")
        header.actionRow.addArrangedSubview(download)
        downloadControl = download
        subscribeButton = nil
        if subscribe {
            let button = CapsuleButton(title: String(localized: "收藏"), symbol: "plus")
            button.onPress = { [weak self] in self?.model.toggleSubscribe() }
            header.actionRow.addArrangedSubview(button)
            subscribeButton = button
        }
        let share = CircleIconButton(symbol: "square.and.arrow.up", help: String(localized: "分享"))
        share.onPress = { [weak self, weak share] in share?.presentShare(self?.model.shareURL) }
        share.setAccessibilityIdentifier("album-share")
        header.actionRow.addArrangedSubview(share)
        header.cover.onImageChange = { [weak self] image in self?.coverImage = image; self?.smallCover.image = image }
        self.header = header
        return header
    }

    func setGradientActive(_ active: Bool) {
        // Keep the artist link distinct from warm artwork in both appearances.
        header?.setArtistColor(active ? .dynamic(
            light: .sRGB(red: 0.53, green: 0.04, blue: 0.13),
            dark: .sRGB(red: 1.0, green: 0.75, blue: 0.76)
        ) : NativeTheme.accent)
    }

    private func updateHeader() {
        guard let header, let album = model.album else { return }
        header.kickerLabel.stringValue = model.kicker.uppercased()
        header.titleLabel.stringValue = album.name
        header.cover.url = album.picUrl?.resizedImageURL(512)
        header.setArtist(name: album.artist?.name) { [id = album.artist?.id] in
            if let id { AppRouter.shared.open(.artist(id)) }
        }
        header.metaLabel.stringValue = model.metaLine
        header.setDescription(album.description)
        subscribeButton?.set(title: model.isSubscribed ? String(localized: "已收藏") : String(localized: "收藏"),
                             symbol: model.isSubscribed ? "checkmark" : "plus")
        if let downloadControl {
            downloadControl.model.name = album.name
            if downloadControl.model.tracks != model.tracks { downloadControl.model.tracks = model.tracks }
        }
    }
}

/// 该歌手的其他专辑: a section title and a horizontal row of cover cards.
private final class OtherAlbumsShelf: NSView {
    init(albums: [AlbumSummary]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField.label(String(localized: "该歌手的其他专辑"), font: .systemFont(ofSize: 17, weight: .semibold))
        let row = NSStackView()
        row.spacing = 16
        row.alignment = .top
        row.edgeInsets = NSEdgeInsets(top: 6, left: Theme.Layout.contentInset, bottom: 10, right: Theme.Layout.contentInset)
        for album in albums {
            let card = AlbumShelfCard(coverURL: album.picUrl?.resizedImageURL(384), title: album.name,
                                 subtitle: Formatters.date(fromMS: album.publishTime))
            card.onPress = { AppRouter.shared.open(.album(album.id)) }
            row.addArrangedSubview(card)
        }
        // No scroller (the SwiftUI `showsIndicators: false`); vertical wheel
        // gestures go on to the page.
        let scroll = HorizontalScrollView()
        let document = FlippedView()
        document.addSubview(row)
        row.frame.origin = .zero
        let size = row.fittingSize
        row.frame.size = size
        document.frame = NSRect(origin: .zero, size: size)
        scroll.documentView = document
        for view in [title, scroll] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.Layout.contentInset),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 14),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: size.height),
            bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// `CoverCardBody` in an `interactiveCard` button: 160pt cover with a hairline,
/// two-line title, one-line subtitle; grows 2% with a shadow on hover.
private final class AlbumShelfCard: PressableControl {
    private let cover = ArtworkImageView(cornerRadius: Theme.Radius.standard)

    init(coverURL: URL?, title: String, subtitle: String?) {
        super.init(frame: .zero)
        pressScale = 0.98
        pressedOpacity = 1
        cover.url = coverURL
        cover.borderOpacity = 0.08
        let titleLabel = NSTextField.label(title, font: .systemFont(ofSize: 13, weight: .medium), lines: 2)
        titleLabel.cell?.wraps = true
        titleLabel.preferredMaxLayoutWidth = Theme.Layout.cardSize
        let stack = NSStackView(views: [cover, titleLabel])
        if let subtitle, !subtitle.isEmpty {
            stack.addArrangedSubview(NSTextField.label(subtitle, font: .systemFont(ofSize: 11), color: .secondaryLabelColor))
        }
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        cover.fixedSize(Theme.Layout.cardSize, Theme.Layout.cardSize)
        addPinned(stack)
        widthAnchor.constraint(equalToConstant: Theme.Layout.cardSize).isActive = true
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hoverDidChange() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(MacMotion.reduceMotion ? 0 : 0.25)
        applyScaleTransform(isHovering ? 1.02 : 1)
        CATransaction.commit()
        setLiftShadow(isHovering, opacity: 0.15, radius: 6, y: 4, duration: MacMotion.reduceMotion ? 0 : 0.25)
    }
}
#endif
