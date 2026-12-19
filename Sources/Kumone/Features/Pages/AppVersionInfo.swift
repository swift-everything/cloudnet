import Foundation

/// The version footer of the Settings page.
enum AppVersionInfo {
    #if os(macOS)
    static let name = "cloudnet"
    #else
    static let name = "Kumone"
    #endif

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    static var build: String? {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    }

    /// "0.1.0 (2)": version, then build in brackets, both read from the bundle.
    static var versionAndBuild: String {
        guard let build, !build.isEmpty else { return version }
        return "\(version) (\(build))"
    }

    static var accessibilityLabel: String {
        if let build, !build.isEmpty {
            return "\(name), version \(version), build \(build)"
        }
        return "\(name), version \(version)"
    }
}
