import Combine
import Foundation

/// Shares the current track artwork and palette between app surfaces.
@MainActor
final class NowPlayingArtworkStore: ObservableObject {
    typealias ImageLoader = (URL, @escaping ImageCache.CachedImageHandler) async -> PlatformImage?

    @Published private(set) var colors: ArtworkColors = .fallback
    @Published private(set) var artwork: PlatformImage?
    @Published private(set) var trackID: Int?
    #if os(macOS)
    /// One palette shared by the page column and the integrated sidebar.
    @Published private(set) var gradientColors: ArtworkColors?
    #endif

    private struct Request: Equatable {
        let trackID: Int
        let artworkURL: String
        let imageURL: URL
    }

    private let imageLoader: ImageLoader
    private var request: Request?
    private var loadTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()
    private var artworkURL: String?
    private var artworkIsNeeded = false
    #if os(macOS)
    private var preload: Task<Void, Never>?
    private var upcoming: [URL: (PlatformImage, ArtworkColors?)] = [:]

    func clearUpcoming() {
        preload?.cancel()
        upcoming.removeAll()
    }

    private func prefetch(_ player: PlayerService) {
        preload?.cancel()
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled, !KumonePaths.isOfflineUITest else {
            clearUpcoming()
            return
        }
        let next = PlaybackQueuePlan.next(queue: player.activeQueue, currentIndex: player.currentIndex,
                                          inserted: player.playNextList, fm: player.fmUpcoming, isFM: player.isFMMode,
                                          repeatAll: false, limit: 3)
        let urls = next.compactMap { $0.track.album.picUrl?.resizedImageURL(768) }
        upcoming = upcoming.filter { urls.contains($0.key) }
        preload = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            for url in urls {
                guard !Task.isCancelled, self != nil else { return }
                if self?.upcoming[url] != nil { continue }
                guard let image = await ImageCache.shared.image(for: url), !Task.isCancelled else { continue }
                self?.upcoming[url] = (image, ArtworkPalette.album(from: image))
            }
        }
    }
    #endif

    init(
        player: PlayerService?,
        imageLoader: @escaping ImageLoader = { url, onCachedImage in
            await ImageCache.shared.image(for: url, onCachedImage: onCachedImage)
        }
    ) {
        self.imageLoader = imageLoader

        guard let player else { return }
        #if os(macOS)
        Publishers.MergeMany([
            player.$currentTrack.map { _ in () }.eraseToAnyPublisher(),
            player.$playNextList.map { _ in () }.eraseToAnyPublisher(),
            player.$autoMixQueue.map { _ in () }.eraseToAnyPublisher(),
            player.$queue.map { _ in () }.eraseToAnyPublisher(),
            player.$shuffledQueue.map { _ in () }.eraseToAnyPublisher(),
            player.$fmUpcoming.map { _ in () }.eraseToAnyPublisher(),
            player.$queueOrder.map { _ in () }.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).map { _ in () }.eraseToAnyPublisher()
        ]).debounce(for: .milliseconds(80), scheduler: RunLoop.main)
            .sink { [weak self, weak player] _ in if let player { self?.prefetch(player) } }
            .store(in: &cancellables)
        #endif
        player.$currentTrack
            .sink { [weak self] track in
                self?.update(trackID: track?.id, artworkURL: track?.album.picUrl)
            }
            .store(in: &cancellables)
    }

    convenience init() {
        self.init(player: PlayerService.shared)
    }

    /// The one store the native shells share (main window, now playing).
    static let shared = NowPlayingArtworkStore()

    func update(trackID: Int?, artworkURL: String?) {
        guard self.trackID != trackID || self.artworkURL != artworkURL else { return }

        cancelArtworkLoad()
        self.trackID = trackID
        self.artworkURL = artworkURL
        loadArtworkForCurrentTrack()
    }

    func setArtworkNeeded(_ artworkIsNeeded: Bool) {
        guard self.artworkIsNeeded != artworkIsNeeded else { return }
        self.artworkIsNeeded = artworkIsNeeded

        if artworkIsNeeded {
            loadArtworkForCurrentTrack()
        } else {
            cancelArtworkLoad()
            publishArtwork(nil)
        }
    }

    private func loadArtworkForCurrentTrack() {
        guard artworkIsNeeded, let trackID,
              let artworkURL,
              let imageURL = artworkURL.resizedImageURL(768) else {
            publishArtwork(nil)
            return
        }

        #if os(macOS)
        if let prepared = upcoming.removeValue(forKey: imageURL) {
            artwork = prepared.0
            colors = ArtworkPalette.extract(from: prepared.0, cacheKey: artworkURL)
            gradientColors = prepared.1
            return
        }
        #endif
        // Clear the player artwork immediately. Keep the previous gradient
        // until the new cover arrives so a cache hit never flashes white.
        artwork = nil
        colors = .fallback
        let request = Request(
            trackID: trackID,
            artworkURL: artworkURL,
            imageURL: imageURL
        )
        self.request = request
        let imageLoader = imageLoader
        loadTask = Task { [weak self] in
            let image = await imageLoader(request.imageURL) { [weak self] preview in
                guard !Task.isCancelled, let self, self.request == request else { return }
                self.publishArtwork(preview)
            }
            guard !Task.isCancelled,
                  let self,
                  self.request == request else {
                return
            }

            self.loadTask = nil
            // Keep a usable preview if the full-size request failed.
            if let image {
                if self.artwork !== image { self.publishArtwork(image) }
            } else if self.artwork == nil { self.publishArtwork(nil) }
        }
    }

    private func publishArtwork(_ image: PlatformImage?) {
        artwork = image
        if let image, let artworkURL {
            colors = ArtworkPalette.extract(from: image, cacheKey: artworkURL)
        } else {
            colors = .fallback
        }
        #if os(macOS)
        // A full-size cover can have different colours from its cached preview.
        gradientColors = image.flatMap { ArtworkPalette.album(from: $0) }
        #endif
    }

    private func cancelArtworkLoad() {
        loadTask?.cancel()
        loadTask = nil
        request = nil
    }
}
