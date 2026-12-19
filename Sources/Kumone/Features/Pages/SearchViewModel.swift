import Combine
import Foundation

/// One query's results, a tab at a time: 综合 loads a few of every kind,
/// the other tabs load their own kind in full. Shared by the native search
/// pages on both platforms.
@MainActor
final class SearchViewModel: ObservableObject {
    enum Tab: Int, CaseIterable, Hashable {
        case all, songs, artists, albums, playlists, radios

        var title: String {
            switch self {
            case .all: return String(localized: "综合")
            case .songs: return String(localized: "单曲")
            case .artists: return String(localized: "歌手")
            case .albums: return String(localized: "专辑")
            case .playlists: return String(localized: "歌单")
            case .radios: return String(localized: "播客")
            }
        }
    }

    private(set) var query: String
    @Published var tab: Tab = .all
    @Published private(set) var songs: [Track] = []
    @Published private(set) var artists: [ArtistSummary] = []
    @Published private(set) var albums: [AlbumSummary] = []
    @Published private(set) var playlists: [PlaylistSummary] = []
    /// Podcasts (#133).
    @Published private(set) var radios: [PodcastRadio] = []
    @Published private(set) var loadedTabs: Set<Tab> = []
    @Published private(set) var loadingTabs: Set<Tab> = []
    /// Bumped on every query change so responses to an older query are dropped.
    private var generation = 0
    private var offsets: [Tab: Int] = [:]
    private var paging: Set<Tab> = []
    private static let kinds: [Tab: MusicAPI.SearchType] = [
        .songs: .songs, .artists: .artists, .albums: .albums, .playlists: .playlists, .radios: .radios
    ]

    var bestSong: Track? {
        let exact = songs.first { $0.name.localizedCaseInsensitiveCompare(trimmedQuery) == .orderedSame }
        return exact ?? songs.first
    }
    private let client: MusicClient

    var isLoading: Bool { !loadingTabs.isEmpty }
    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(query: String, client: MusicClient = .shared) {
        self.query = query
        self.client = client
    }

    func setQuery(_ newQuery: String) {
        guard newQuery != query else { return }
        query = newQuery
        generation &+= 1
        offsets.removeAll()
        paging.removeAll()
        loadedTabs.removeAll()
        loadingTabs.removeAll()
        songs = []
        artists = []
        albums = []
        playlists = []
        radios = []
    }

    /// Whether the tab shows nothing yet (what a spinner or the empty state replaces).
    func isEmpty(_ tab: Tab) -> Bool {
        switch tab {
        case .all: return songs.isEmpty && artists.isEmpty && albums.isEmpty && playlists.isEmpty && radios.isEmpty
        case .songs: return songs.isEmpty
        case .artists: return artists.isEmpty
        case .albums: return albums.isEmpty
        case .playlists: return playlists.isEmpty
        case .radios: return radios.isEmpty
        }
    }

    func load(tab: Tab) async {
        let trimmed = trimmedQuery
        guard !trimmed.isEmpty, !Task.isCancelled else { return }
        guard !loadedTabs.contains(tab), !loadingTabs.contains(tab) else { return }
        let requestGeneration = generation
        loadedTabs.insert(tab)
        loadingTabs.insert(tab)
        defer {
            if generation == requestGeneration { loadingTabs.remove(tab) }
        }

        if tab == .all {
            // Deliver each category independently. Full tabs always win over previews.
            await withTaskGroup(of: (Tab, MusicAPI.SearchResult?).self) { group in
                for kind in Tab.allCases where kind != .all {
                    guard let type = Self.kinds[kind] else { continue }
                    group.addTask(priority: kind == .songs ? .userInitiated : .medium) { [client] in
                        let page = try? await MusicAPI.search(trimmed, type: type, limit: kind == .songs ? 12 : 10, using: client)
                        return (kind, page)
                    }
                }
                for await (kind, result) in group {
                    guard generation == requestGeneration else { group.cancelAll(); return }
                    guard let result else { loadedTabs.remove(.all); continue }
                    if !loadedTabs.contains(kind) || isEmpty(kind) {
                        apply(result, to: kind, offset: 0, limit: nil)
                    }
                }
            }
        } else if let type = Self.kinds[tab] {
            let limit = tab == .songs ? 100 : 50
            let result = try? await MusicAPI.search(trimmed, type: type, limit: limit, using: client)
            guard generation == requestGeneration else { return }
            guard let result else { loadedTabs.remove(tab); return }
            apply(result, to: tab, offset: 0, limit: limit)
        }
    }

    func loadNextPage(_ kind: Tab) async {
        guard let offset = offsets[kind], let type = Self.kinds[kind],
              !loadingTabs.contains(kind), paging.insert(kind).inserted else { return }
        let ticket = generation
        defer { if generation == ticket { paging.remove(kind) } }
        let limit = kind == .songs ? 100 : 50
        guard let page = try? await MusicAPI.search(trimmedQuery, type: type, limit: limit,
                                                   offset: offset, using: client),
              generation == ticket, offsets[kind] == offset else { return }
        apply(page, to: kind, offset: offset, limit: limit)
    }

    private func apply(_ page: MusicAPI.SearchResult, to kind: Tab, offset: Int, limit: Int?) {
        func merged<T>(_ old: [T], _ new: [T]?, _ count: Int?, _ id: KeyPath<T, Int>) -> [T] {
            let base = offset == 0 ? [] : old
            var ids = Set(base.map { $0[keyPath: id] })
            let raw = new ?? []
            let added = raw.filter { ids.insert($0[keyPath: id]).inserted }
            if let limit {
                let next = offset + raw.count
                offsets[kind] = !added.isEmpty && (count.map { next < $0 } ?? (raw.count == limit)) ? next : nil
            }
            return base + added
        }
        switch kind {
        case .songs: songs = merged(songs, page.songs, page.songCount, \.id)
        case .artists: artists = merged(artists, page.artists, page.artistCount, \.id)
        case .albums: albums = merged(albums, page.albums, page.albumCount, \.id)
        case .playlists: playlists = merged(playlists, page.playlists, page.playlistCount, \.id)
        case .radios: radios = merged(radios, page.djRadios, page.djRadiosCount, \.id)
        case .all: break
        }
    }

    /// Whether a song result can play (offline copies and unblocked sources
    /// count), as the track lists decide.
    func playability(of track: Track) -> TrackPlayability {
        if DownloadManager.shared.offlineTracksByID[track.id] != nil { return .playable }
        if SettingsManager.shared.canResolveUnblockedTracks { return .playable }
        let account = AccountStore.shared
        return track.playability(privilege: nil, isLoggedIn: account.isLoggedIn, vipType: account.vipType)
    }

    /// Plays `track` in the context of the song results, skipping songs that
    /// cannot play (as the track lists do).
    func play(_ track: Track) {
        let playable = songs.filter { playability(of: $0) == .playable }
        guard !playable.isEmpty else { return }
        PlayerService.shared.play(tracks: playable, source: .none, startAt: track)
    }
}

/// The queries searched before, most recent first, kept across launches.
@MainActor
final class SearchHistoryStore: ObservableObject {
    static let shared = SearchHistoryStore()
    static let limit = 20

    @Published private(set) var queries: [String]

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "search.history") {
        self.defaults = defaults
        self.key = key
        queries = defaults.stringArray(forKey: key) ?? []
    }

    /// Moves `query` to the front (case-insensitively unique).
    func record(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100 else { return }
        var updated = queries.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        if updated.count > Self.limit { updated.removeLast(updated.count - Self.limit) }
        store(updated)
    }

    func remove(_ query: String) {
        store(queries.filter { $0 != query })
    }

    func clear() { store([]) }

    private func store(_ updated: [String]) {
        guard updated != queries else { return }
        queries = updated
        defaults.set(updated, forKey: key)
    }
}

/// The 热搜 list, fetched once per launch and again after a failure.
@MainActor
final class HotSearchStore: ObservableObject {
    static let shared = HotSearchStore()

    @Published private(set) var items: [MusicAPI.HotSearch] = []
    @Published private(set) var isLoading = false
    private var loadedAt: Date?

    /// Loads the list unless a recent one is shown, retrying once on transient failure.
    func loadIfNeeded() async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 600, !items.isEmpty { return }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        for attempt in 0..<2 {
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }
            }
            if let list = try? await MusicAPI.hotSearches(), !list.isEmpty {
                items = Array(list.prefix(20))
                loadedAt = Date()
                return
            }
        }
    }
}

/// What submitting the search field does on either platform: a pasted link
/// opens what it names (#160); anything else is remembered and searched.
@MainActor
enum SearchSubmission {
    /// Returns the trimmed query to search, or nil when the text was a link
    /// (opened instead) or blank.
    @discardableResult
    static func submit(_ text: String, openSearch: (String) -> Void) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if MusicLinkOpener.containsLink(trimmed) {
            MusicLinkOpener.open(text: trimmed)
            return nil
        }
        SearchHistoryStore.shared.record(trimmed)
        openSearch(trimmed)
        return trimmed
    }
}

extension Track {
    /// Cloud uploads and local tracks have no public comment thread.
    var hasPublicComments: Bool { id > 0 && !isCloud }
}
