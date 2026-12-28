import AppKit
import CryptoKit
import Foundation
import GridCore
import Observation
import OSLog
import SwiftUI

/// Release metadata returned from the GitHub Releases API.
struct ReleaseInfo: Equatable, Sendable {
    let tagName: String
    let version: SemanticVersion
    let title: String
    let releaseURL: URL
    let downloadURL: URL?
    let expectedSHA256: String?
    let assetSizeBytes: Int?

    init(
        tagName: String,
        version: SemanticVersion,
        title: String,
        releaseURL: URL,
        downloadURL: URL? = nil,
        expectedSHA256: String? = nil,
        assetSizeBytes: Int? = nil
    ) {
        self.tagName = tagName
        self.version = version
        self.title = title
        self.releaseURL = releaseURL
        self.downloadURL = downloadURL
        self.expectedSHA256 = expectedSHA256
        self.assetSizeBytes = assetSizeBytes
    }

    var canInstallDirectly: Bool {
        downloadURL != nil
    }
}

/// Current state of an on-demand GitHub Releases update check or installation.
enum UpdateStatus: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case available(ReleaseInfo)
    case downloading(ReleaseInfo, progress: Double?, downloadedBytes: Int64 = 0, totalBytes: Int64? = nil)
    case installing(ReleaseInfo)
    case relaunching(ReleaseInfo)
    case failed(String)
}

private struct GitHubReleaseAsset: Decodable {
    let name: String
    let browserDownloadUrl: String
    let size: Int?
    let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadUrl = "browser_download_url"
        case size
        case digest
    }
}

private struct GitHubLatestReleaseResponse: Decodable {
    let tagName: String
    let name: String?
    let htmlUrl: String
    let draft: Bool?
    let prerelease: Bool?
    let assets: [GitHubReleaseAsset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case htmlUrl = "html_url"
        case draft
        case prerelease
        case assets
    }
}

private enum UpdateInstallError: LocalizedError {
    case invalidDownloadURL
    case nonWritableLocation
    case httpError(Int)
    case checksumMismatch
    case extractionFailed(String)
    case invalidAppBundle
    case invalidCodeSignature(String)
    case helperLaunchFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDownloadURL:
            "The update download URL is not from the official TesserGrid GitHub repository."
        case .nonWritableLocation:
            "Move TesserGrid.app into /Applications (or another writable folder) to enable one-click in-app updates."
        case .httpError(let code):
            "Download failed with HTTP \(code)."
        case .checksumMismatch:
            "Downloaded update failed SHA-256 checksum verification. Please download manually from GitHub Releases."
        case .extractionFailed(let detail):
            "Could not extract update archive: \(detail)"
        case .invalidAppBundle:
            "The downloaded archive did not contain a valid TesserGrid.app bundle."
        case .invalidCodeSignature(let detail):
            "The downloaded app failed code signature verification: \(detail)"
        case .helperLaunchFailed(let detail):
            "Could not launch the update installer helper: \(detail)"
        }
    }
}

/// Lightweight, privacy-respecting on-demand update checker and one-click installer querying GitHub Releases.
/// Never sends telemetry or phones home automatically without explicit user action.
@MainActor
@Observable
final class UpdateChecker {
    static let brewUpgradeCommand = "brew upgrade --cask tessergrid"
    static let releasesPageURL = URL(string: "https://github.com/TesserGrid/tessergrid-macos/releases")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/TesserGrid/tessergrid-macos/releases/latest")!
    static let allowedDownloadPrefix = "https://github.com/TesserGrid/tessergrid-macos/releases/download/"

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tessergrid.app",
        category: "UpdateChecker"
    )

    private(set) var status: UpdateStatus = .idle
    private let currentVersionString: String
    private let urlSession: URLSession
    private let progressWindowController = UpdateProgressWindowController()

    init(
        currentVersionString: String? = nil,
        urlSession: URLSession = .shared
    ) {
        self.currentVersionString = currentVersionString
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? "0.1.0"
        self.urlSession = urlSession
    }

    var isBusy: Bool {
        switch status {
        case .checking, .downloading, .installing, .relaunching:
            true
        case .idle, .upToDate, .available, .failed:
            false
        }
    }

    var availableRelease: ReleaseInfo? {
        switch status {
        case .available(let info), .downloading(let info, _, _, _), .installing(let info), .relaunching(let info):
            info
        case .idle, .checking, .upToDate, .failed:
            nil
        }
    }

    var canInstallInPlace: Bool {
        Self.isInstallableAppBundleURL(Bundle.main.bundleURL)
    }

    /// Queries the GitHub Releases API for the latest release and compares it with `currentVersionString`.
    func checkForUpdates(presentAlert: Bool = false) async {
        guard !isBusy else { return }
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

    /// Downloads, verifies (SHA-256 + bundle ID + code signature), swaps, and relaunches the app.
    func installUpdate(_ release: ReleaseInfo? = nil, presentErrorAlert: Bool = false) async {
        guard let targetRelease = release ?? availableRelease else { return }
        guard case .available = status else { return }

        guard let downloadURL = targetRelease.downloadURL,
              Self.isAllowedDownloadURL(downloadURL) else {
            status = .failed(UpdateInstallError.invalidDownloadURL.localizedDescription)
            if presentErrorAlert { showInstallErrorAlert(UpdateInstallError.invalidDownloadURL.localizedDescription) }
            return
        }

        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard Self.isInstallableAppBundleURL(currentAppURL) else {
            let message = UpdateInstallError.nonWritableLocation.localizedDescription
            status = .failed(message)
            if presentErrorAlert { showInstallErrorAlert(message) }
            return
        }

        let expectedTotalBytes = targetRelease.assetSizeBytes.map { Int64($0) }
        status = .downloading(targetRelease, progress: 0, downloadedBytes: 0, totalBytes: expectedTotalBytes)
        progressWindowController.show(checker: self)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TesserGrid-Update-\(UUID().uuidString)", isDirectory: true)

        do {
            let zipData = try await downloadReleaseData(from: downloadURL, release: targetRelease)
            status = .installing(targetRelease)

            if let expectedSHA = targetRelease.expectedSHA256 {
                let actualSHA = Self.sha256Hex(of: zipData)
                guard actualSHA == expectedSHA else {
                    throw UpdateInstallError.checksumMismatch
                }
            }

            let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.tessergrid.app"
            let extractedAppURL = try await Task.detached(priority: .userInitiated) {
                try Self.extractAndVerifyApp(
                    zipData: zipData,
                    in: tempDir,
                    expectedBundleID: expectedBundleID
                )
            }.value

            try Self.launchSwapAndRelaunchHelper(
                currentPID: ProcessInfo.processInfo.processIdentifier,
                extractedAppURL: extractedAppURL,
                targetAppURL: currentAppURL,
                tempDirURL: tempDir
            )

            status = .relaunching(targetRelease)
            Self.logger.info("Launched updater helper for \(targetRelease.tagName, privacy: .public); showing relaunching status before terminating.")
            try? await Task.sleep(for: .milliseconds(650))
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: tempDir)
            progressWindowController.close()
            let message = error.localizedDescription
            Self.logger.error("In-app update failed: \(message, privacy: .public)")
            status = .failed(message)
            if presentErrorAlert {
                showInstallErrorAlert(message)
            }
        }
    }

    // MARK: - Pure Helpers (Unit Tested)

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
            let assets = decoded.assets ?? []
            let zipAsset = assets.first(where: { $0.name.hasSuffix("-macos-universal.zip") })
                ?? assets.first(where: { $0.name.hasSuffix(".zip") })

            let candidateDownloadURL = zipAsset.flatMap { URL(string: $0.browserDownloadUrl) }
            let validatedDownloadURL = candidateDownloadURL.flatMap { isAllowedDownloadURL($0) ? $0 : nil }
            let sha256 = extractSHA256(from: zipAsset?.digest)

            let info = ReleaseInfo(
                tagName: decoded.tagName,
                version: remoteVersion,
                title: decoded.name?.isEmpty == false ? decoded.name! : "TesserGrid \(decoded.tagName)",
                releaseURL: url,
                downloadURL: validatedDownloadURL,
                expectedSHA256: sha256,
                assetSizeBytes: zipAsset?.size
            )
            return .available(info)
        }

        return .upToDate(currentVersion: currentVersion.description)
    }

    static func isAllowedDownloadURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.absoluteString.hasPrefix(allowedDownloadPrefix)
    }

    static func extractSHA256(from digest: String?) -> String? {
        guard let digest else { return nil }
        let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex: String
        if trimmed.lowercased().hasPrefix("sha256:") {
            hex = String(trimmed.dropFirst("sha256:".count)).lowercased()
        } else {
            hex = trimmed.lowercased()
        }
        guard hex.count == 64, hex.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else {
            return nil
        }
        return hex
    }

    static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func progressMessage(for status: UpdateStatus) -> String {
        switch status {
        case .downloading(let release, let progress, let downloadedBytes, let totalBytes):
            if let totalBytes, totalBytes > 0 {
                let pct = Int(((progress ?? min(1.0, Double(downloadedBytes) / Double(totalBytes))) * 100).rounded())
                return "Downloading \(release.tagName)… \(formatByteCount(downloadedBytes)) of \(formatByteCount(totalBytes)) (\(pct)%)"
            }
            if downloadedBytes > 0 {
                return "Downloading \(release.tagName)… \(formatByteCount(downloadedBytes))"
            }
            if let progress {
                return "Downloading \(release.tagName)… \(Int((progress * 100).rounded()))%"
            }
            return "Downloading \(release.tagName)…"
        case .installing(let release):
            return "Verifying & installing \(release.tagName)…"
        case .relaunching:
            return "Relaunching TesserGrid…"
        default:
            return ""
        }
    }

    static func isInstallableAppBundleURL(_ url: URL, fileManager: FileManager = .default) -> Bool {
        let standardized = url.standardizedFileURL
        guard standardized.pathExtension == "app" else { return false }
        let path = standardized.path
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") {
            return false
        }
        let parentDir = standardized.deletingLastPathComponent().path
        return fileManager.isWritableFile(atPath: parentDir)
    }

    /// Shell script executed via `/bin/sh -c <script> -- <pid> <srcApp> <dstApp> <tempDir>`.
    /// Arguments are passed positionally to prevent shell-quoting issues with special characters.
    nonisolated static let swapAndRelaunchScript = """
    set -eu
    PID="$1"
    SRC="$2"
    DST="$3"
    TMPDIR="$4"
    BACKUP="${DST}.previous-$$"

    i=0
    while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 150 ]; do
      sleep 0.1
      i=$((i + 1))
    done

    rm -rf "$BACKUP"
    if [ -e "$DST" ]; then
      mv "$DST" "$BACKUP"
    fi
    if ! mv "$SRC" "$DST"; then
      if [ -e "$BACKUP" ]; then
        mv "$BACKUP" "$DST" || true
      fi
      rm -rf "$TMPDIR"
      exit 1
    fi

    rm -rf "$BACKUP"
    xattr -dr com.apple.quarantine "$DST" 2>/dev/null || true
    rm -rf "$TMPDIR"
    open -n "$DST"
    """

    // MARK: - Actions

    func copyBrewUpgradeCommand() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(Self.brewUpgradeCommand, forType: .string)
    }

    func openReleasePage() {
        let url = availableRelease?.releaseURL ?? Self.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    // MARK: - Private Download, Verification & Helper Launch

    private func downloadReleaseData(from url: URL, release: ReleaseInfo) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        request.setValue("TesserGrid/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        let (bytes, response) = try await urlSession.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateInstallError.httpError(0)
        }
        guard (200...299).contains(http.statusCode) else {
            throw UpdateInstallError.httpError(http.statusCode)
        }

        let expectedBytes: Int64 = http.expectedContentLength > 0
            ? http.expectedContentLength
            : Int64(release.assetSizeBytes ?? 0)
        let totalBytes: Int64? = expectedBytes > 0 ? expectedBytes : nil

        var data = Data()
        if expectedBytes > 0 {
            data.reserveCapacity(Int(min(expectedBytes, Int64(Int.max))))
        }

        status = .downloading(release, progress: totalBytes != nil ? 0 : nil, downloadedBytes: 0, totalBytes: totalBytes)

        var lastReportedProgress: Double = 0
        var lastReportedBytes: Int64 = 0
        for try await byte in bytes {
            data.append(byte)
            let count = Int64(data.count)
            if let totalBytes, totalBytes > 0 {
                let progress = min(1.0, Double(count) / Double(totalBytes))
                if progress - lastReportedProgress >= 0.02 || count - lastReportedBytes >= 65_536 || count == totalBytes {
                    lastReportedProgress = progress
                    lastReportedBytes = count
                    status = .downloading(release, progress: progress, downloadedBytes: count, totalBytes: totalBytes)
                }
            } else if count - lastReportedBytes >= 65_536 {
                lastReportedBytes = count
                status = .downloading(release, progress: nil, downloadedBytes: count, totalBytes: nil)
            }
        }
        let finalCount = Int64(data.count)
        status = .downloading(
            release,
            progress: totalBytes != nil ? 1.0 : nil,
            downloadedBytes: finalCount,
            totalBytes: totalBytes ?? finalCount
        )
        return data
    }

    private nonisolated static func extractAndVerifyApp(
        zipData: Data,
        in tempDir: URL,
        expectedBundleID: String
    ) throws -> URL {
        let fm = FileManager.default
        let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
        let zipURL = tempDir.appendingPathComponent("update.zip")

        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        try zipData.write(to: zipURL, options: .atomic)

        let dittoResult = try runProcess(
            executable: "/usr/bin/ditto",
            arguments: ["-x", "-k", zipURL.path, extractDir.path]
        )
        guard dittoResult.status == 0 else {
            throw UpdateInstallError.extractionFailed(dittoResult.stderr.isEmpty ? "exit \(dittoResult.status)" : dittoResult.stderr)
        }

        let candidateApp: URL
        let directApp = extractDir.appendingPathComponent("TesserGrid.app")
        if fm.fileExists(atPath: directApp.path) {
            candidateApp = directApp
        } else if let found = try fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }) {
            candidateApp = found
        } else {
            throw UpdateInstallError.invalidAppBundle
        }

        guard let bundle = Bundle(url: candidateApp),
              bundle.bundleIdentifier == expectedBundleID else {
            throw UpdateInstallError.invalidAppBundle
        }

        let codesignResult = try runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", candidateApp.path]
        )
        guard codesignResult.status == 0 else {
            throw UpdateInstallError.invalidCodeSignature(
                codesignResult.stderr.isEmpty ? "exit \(codesignResult.status)" : codesignResult.stderr
            )
        }

        return candidateApp
    }

    private nonisolated static func launchSwapAndRelaunchHelper(
        currentPID: pid_t,
        extractedAppURL: URL,
        targetAppURL: URL,
        tempDirURL: URL
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            swapAndRelaunchScript,
            "--",
            String(currentPID),
            extractedAppURL.path,
            targetAppURL.path,
            tempDirURL.path
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw UpdateInstallError.helperLaunchFailed(error.localizedDescription)
        }
    }

    private nonisolated static func runProcess(
        executable: String,
        arguments: [String]
    ) throws -> (status: Int32, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderrPipe = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrText = String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, stderrText)
    }

    // MARK: - Alerts

    private func showResultAlert() {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .informational

        switch status {
        case .available(let release):
            alert.messageText = "TesserGrid \(release.tagName) is Available"
            if release.canInstallDirectly && canInstallInPlace {
                alert.informativeText = "You're running v\(currentVersionString).\n\nClick Install & Relaunch to download, verify, and update TesserGrid automatically."
                alert.addButton(withTitle: "Install & Relaunch")
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later")

                let response = alert.runModal()
                if response == .alertFirstButtonReturn {
                    Task { @MainActor [weak self] in
                        await self?.installUpdate(release, presentErrorAlert: true)
                    }
                } else if response == .alertSecondButtonReturn {
                    openReleasePage()
                }
            } else {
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

        case .idle, .checking, .downloading, .installing, .relaunching:
            break
        }
    }

    private func showInstallErrorAlert(_ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Could Not Install Update"
        alert.informativeText = message
        alert.addButton(withTitle: "Open Release Page")
        alert.addButton(withTitle: "OK")
        if alert.runModal() == .alertFirstButtonReturn {
            openReleasePage()
        }
    }
}

/// Floating native progress popup displayed during one-click Install & Relaunch updates.
@MainActor
private final class UpdateProgressWindowController {
    private var window: NSWindow?

    func show(checker: UpdateChecker) {
        let hostingView = NSHostingView(rootView: UpdateProgressView(checker: checker))
        if let existing = window {
            existing.contentView = hostingView
            NSApp.activate()
            existing.center()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 152),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        panel.title = "Updating TesserGrid"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.contentView = hostingView
        panel.center()

        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        self.window = panel
    }

    func close() {
        window?.orderOut(nil)
        window?.close()
        window = nil
    }
}

private struct UpdateProgressView: View {
    let checker: UpdateChecker

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headingText)
                        .font(.headline)
                    if let release = checker.availableRelease {
                        Text("TesserGrid \(release.tagName)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                progressBarView

                Text(UpdateChecker.progressMessage(for: checker.status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .frame(width: 390)
    }

    private var headingText: String {
        switch checker.status {
        case .relaunching:
            "Relaunching TesserGrid…"
        case .installing:
            "Installing Update…"
        default:
            "Updating TesserGrid…"
        }
    }

    @ViewBuilder
    private var progressBarView: some View {
        switch checker.status {
        case .downloading(_, let progress, _, _):
            if let progress {
                ProgressView(value: min(max(progress, 0), 1))
                    .progressViewStyle(.linear)
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
            }
        case .installing, .relaunching:
            ProgressView()
                .progressViewStyle(.linear)
        default:
            ProgressView(value: 0)
                .progressViewStyle(.linear)
        }
    }
}
