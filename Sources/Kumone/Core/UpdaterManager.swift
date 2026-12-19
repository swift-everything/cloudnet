#if os(macOS)
import Combine
import Foundation
import Sparkle

/// Wraps Sparkle's standard updater so the app menu can observe its state.
@MainActor
final class UpdaterManager: ObservableObject {
    static let shared = UpdaterManager()

    @Published private(set) var canCheckForUpdates = false

    static let isConfigured: Bool = {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String else { return false }
        return !key.isEmpty && feed.hasPrefix("https://")
    }()

    private let controller: SPUStandardUpdaterController?

    private init() {
        guard Self.isConfigured else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .assign(to: &$canCheckForUpdates)
        controller.updater.automaticallyChecksForUpdates = SettingsManager.shared.autoCheckUpdates
    }

    /// Toggle Sparkle's scheduled update checks (#42).
    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
#endif
