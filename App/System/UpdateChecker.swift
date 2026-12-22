import AppKit
import Foundation
import GridCore
import Observation
import OSLog

/// Release metadata returned from the GitHub Releases API.
struct ReleaseInfo: Equatable, Sendable {
    let tagName: String
    let version: SemanticVersion
    let title: String
    let releaseURL: URL
}

/// Current state of an on-demand GitHub Releases update check.
enum UpdateStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case available(ReleaseInfo)
    case failed(String)
}

private struct GitHubLatestReleaseResponse: Decodable {
    let tagName: String
    let name: String?
    let htmlUrl: String
    let draft: Bool?
    let prerelease: Bool?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlUrl = "html_url"
        case draft
        case prerelease
    }
}

/// Lightweight, privacy-respecting on-demand update checker querying GitHub Releases.
/// Never sends telemetry or phones home automatically without explicit user action.
@MainActor
@Observable
final class UpdateChecker {
    static let brewUpgradeCommand = "brew upgrade --cask tessergrid"
    static let releasesPageURL = URL(string: "https://github.com/TesserGrid/tessergrid-macos/releases")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/TesserGrid/tessergrid-macos/releases/latest")!

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tessergrid.app",
        category: "UpdateChecker"
    )

    private(set) var status: UpdateStatus = .idle
    private let currentVersionString: String
    private let urlSession: URLSession

    init(
        currentVersionString: String? = nil,
        urlSession: URLSession = .shared
    ) {
        self.currentVersionString = currentVersionString
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? "0.1.0"
        self.urlSession = urlSession
    }

    var availableRelease: ReleaseInfo? {
        if case .available(let info) = status {
            return info
        }
        return nil
    }

    /// Queries the GitHub Releases API for the latest release and compares it with `currentVersionString`.
    func checkForUpdates(presentAlert: Bool = false) async {
        guard status != .checking else { return }
        status = .checking

        var request = URLRequest(url: Self.latestReleaseAPIURL)
        request.timeoutInterval = 10
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TesserGrid/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                status = .failed("Unexpected server response.")
                if presentAlert { showResultAlert() }
                return
            }
            guard (200...299).contains(http.statusCode) else {
                status = .failed("GitHub returned HTTP \(http.statusCode).")
                if presentAlert { showResultAlert() }
                return
            }

            status = Self.evaluateResponseData(data, currentVersionString: currentVersionString)
        } catch {
            Self.logger.warning("Update check failed: \(error.localizedDescription, privacy: .public)")
            status = .failed(error.localizedDescription)
        }

        if presentAlert {
            showResultAlert()
        }
    }

    /// Pure parser/comparator exposed for unit testing.
    static func evaluateResponseData(_ data: Data, currentVersionString: String) -> UpdateStatus {
        guard let decoded = try? JSONDecoder().decode(GitHubLatestReleaseResponse.self, from: data),
              decoded.draft != true,
              let remoteVersion = SemanticVersion(string: decoded.tagName),
              let url = URL(string: decoded.htmlUrl) else {
            return .failed("Could not parse release metadata from GitHub.")
        }

        let currentVersion = SemanticVersion(string: currentVersionString) ?? SemanticVersion(major: 0, minor: 1, patch: 0)
        if remoteVersion > currentVersion {
            let info = ReleaseInfo(
                tagName: decoded.tagName,
                version: remoteVersion,
                title: decoded.name?.isEmpty == false ? decoded.name! : "TesserGrid \(decoded.tagName)",
                releaseURL: url
            )
            return .available(info)
        }

        return .upToDate(currentVersion: currentVersion.description)
    }

    func copyBrewUpgradeCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Self.brewUpgradeCommand, forType: .string)
    }

    func openReleasePage() {
        let url = availableRelease?.releaseURL ?? Self.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    private func showResultAlert() {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .informational

        switch status {
        case .available(let release):
            alert.messageText = "TesserGrid \(release.tagName) is Available"
            alert.informativeText = "You're running v\(currentVersionString).\n\nIf you installed via Homebrew, update with:\n\(Self.brewUpgradeCommand)"
            alert.addButton(withTitle: "Open Release Page")
            alert.addButton(withTitle: "Copy brew Command")
            alert.addButton(withTitle: "Later")

            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                openReleasePage()
            } else if response == .alertSecondButtonReturn {
                copyBrewUpgradeCommand()
            }

        case .upToDate(let current):
            alert.messageText = "TesserGrid is Up to Date"
            alert.informativeText = "You're running the latest version (v\(current))."
            alert.addButton(withTitle: "OK")
            alert.runModal()

        case .failed(let message):
            alert.alertStyle = .warning
            alert.messageText = "Could Not Check for Updates"
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.runModal()

        case .idle, .checking:
            break
        }
    }
}
