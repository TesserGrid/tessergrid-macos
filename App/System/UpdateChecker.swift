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
    case cancelled
    case downloadTooLarge(Int64)
    case httpError(Int)
    case checksumMismatch
    case extractionFailed(String)
    case invalidAppBundle
    case invalidCodeSignature(String)
    case helperLaunchFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidDownloadURL:
            String(localized: "The update download URL is not from the official TesserGrid GitHub repository.", comment: "Update installer error")
        case .nonWritableLocation:
            String(localized: "Move TesserGrid.app into /Applications (or another writable folder) to enable one-click in-app updates.", comment: "Update installer error")
        case .cancelled:
            String(localized: "Update download cancelled.", comment: "Update installer error")
        case .downloadTooLarge(let limit):
            String(localized: "Update archive exceeds the maximum allowed size (\(UpdateChecker.formatByteCount(limit))).", comment: "Update installer error with byte limit")
        case .httpError(let code):
            String(localized: "Download failed with HTTP \(code).", comment: "Update installer HTTP status error")
        case .checksumMismatch:
            String(localized: "Downloaded update failed SHA-256 checksum verification. Please download manually from GitHub Releases.", comment: "Update installer checksum error")
        case .extractionFailed(let detail):
            String(localized: "Could not extract update archive: \(detail)", comment: "Update installer archive extraction error")
        case .invalidAppBundle:
            String(localized: "The downloaded archive did not contain a valid TesserGrid.app bundle.", comment: "Update installer invalid bundle error")
        case .invalidCodeSignature(let detail):
            String(localized: "The downloaded app failed code signature verification: \(detail)", comment: "Update installer code signature error")
        case .helperLaunchFailed(let detail):
            String(localized: "Could not launch the update installer helper: \(detail)", comment: "Update installer helper launch error")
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
    static let allowedReleasePagePrefix = "https://github.com/TesserGrid/tessergrid-macos/"
    /// Hard upper bound (100 MB) for downloaded release archives.
    static let maxDownloadBytes: Int64 = 100 * 1024 * 1024
    private static let lastAutoCheckTimestampKey = "com.tessergrid.lastAutomaticUpdateCheck"
    private static let autoCheckIntervalSeconds: TimeInterval = 24 * 60 * 60

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.tessergrid.app",
        category: "UpdateChecker"
    )

    private(set) var status: UpdateStatus = .idle {
        didSet {
            progressWindowController.update(status: status)
        }
    }
    private let currentVersionString: String
    private let urlSession: URLSession
    private let progressWindowController = UpdateProgressWindowController()
    private var activeDownloadCoordinator: UpdateDownloadCoordinator?
    private var activeDownloadID: UUID?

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

    /// Performs a silent background update check at most once per 24 hours when opt-in automatic updates are enabled.
    func checkAutomaticallyIfDue(enabled: Bool, userDefaults: UserDefaults = .standard) async {
        guard enabled, !isBusy else { return }
        let lastCheck = userDefaults.double(forKey: Self.lastAutoCheckTimestampKey)
        let now = Date().timeIntervalSince1970
        if lastCheck > 0 && (now - lastCheck) < Self.autoCheckIntervalSeconds {
            return
        }
        await checkForUpdates(presentAlert: false)
        switch status {
        case .upToDate, .available:
            userDefaults.set(Date().timeIntervalSince1970, forKey: Self.lastAutoCheckTimestampKey)
        case .failed:
            // Do not suppress retries for 24h or surface an unrequested error on transient offline startup.
            status = .idle
        default:
            break
        }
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
                status = .failed(String(localized: "Unexpected server response.", comment: "Update check error"))
                if presentAlert { showResultAlert() }
                return
            }
            guard (200...299).contains(http.statusCode) else {
                status = .failed(String(localized: "GitHub returned HTTP \(http.statusCode).", comment: "Update check HTTP error"))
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
        progressWindowController.show(
            initialStatus: status,
            onCancel: { [weak self] in
                self?.cancelActiveDownload()
            }
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TesserGrid-Update-\(UUID().uuidString)", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let zipURL = tempDir.appendingPathComponent("update.zip")
            try await downloadReleaseToFile(from: downloadURL, destinationURL: zipURL, release: targetRelease)
            status = .installing(targetRelease)

            let expectedBundleID = Bundle.main.bundleIdentifier ?? "com.tessergrid.app"
            let expectedSHA = targetRelease.expectedSHA256
            let extractedAppURL = try await Task.detached(priority: .userInitiated) {
                if let expectedSHA {
                    let actualSHA = try Self.sha256Hex(ofFileAt: zipURL)
                    guard actualSHA == expectedSHA else {
                        throw UpdateInstallError.checksumMismatch
                    }
                }
                return try Self.extractAndVerifyApp(
                    zipURL: zipURL,
                    in: tempDir,
                    expectedBundleID: expectedBundleID,
                    currentAppURL: currentAppURL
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
            // Fallback in case termination was cancelled by a modal sheet
            progressWindowController.close()
        } catch UpdateInstallError.cancelled {
            try? FileManager.default.removeItem(at: tempDir)
            progressWindowController.close()
            status = .available(targetRelease)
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

    func cancelActiveDownload() {
        activeDownloadID = nil
        activeDownloadCoordinator?.cancel()
        activeDownloadCoordinator = nil
    }

    // MARK: - Pure Helpers (Unit Tested)

    /// Pure parser/comparator exposed for unit testing.
    static func evaluateResponseData(_ data: Data, currentVersionString: String) -> UpdateStatus {
        guard let decoded = try? JSONDecoder().decode(GitHubLatestReleaseResponse.self, from: data),
              decoded.draft != true,
              let remoteVersion = SemanticVersion(string: decoded.tagName),
              let rawReleaseURL = URL(string: decoded.htmlUrl) else {
            return .failed(String(localized: "Could not parse release metadata from GitHub.", comment: "Update check JSON parse error"))
        }
        let url = isAllowedReleasePageURL(rawReleaseURL) ? rawReleaseURL : releasesPageURL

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
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com",
              !url.pathComponents.contains("..") else {
            return false
        }
        return url.standardized.absoluteString.hasPrefix(allowedDownloadPrefix)
    }

    static func isAllowedReleasePageURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com",
              !url.pathComponents.contains("..") else {
            return false
        }
        return url.standardized.absoluteString.hasPrefix(allowedReleasePagePrefix)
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

    nonisolated static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func sha256Hex(ofFileAt fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func formatByteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func progressMessage(for status: UpdateStatus) -> String {
        switch status {
        case .downloading(let release, let progress, let downloadedBytes, let totalBytes):
            if let totalBytes, totalBytes > 0 {
                let pct = Int(((progress ?? min(1.0, Double(downloadedBytes) / Double(totalBytes))) * 100).rounded())
                let downloaded = formatByteCount(downloadedBytes)
                let total = formatByteCount(totalBytes)
                return String(localized: "Downloading \(release.tagName)… \(downloaded) of \(total) (\(pct)%)", comment: "Update download progress with bytes and percentage")
            }
            if downloadedBytes > 0 {
                let downloaded = formatByteCount(downloadedBytes)
                return String(localized: "Downloading \(release.tagName)… \(downloaded)", comment: "Update download progress with bytes")
            }
            if let progress {
                let pct = Int((progress * 100).rounded())
                return String(localized: "Downloading \(release.tagName)… \(pct)%", comment: "Update download progress with percentage")
            }
            return String(localized: "Downloading \(release.tagName)…", comment: "Indeterminate update download progress")
        case .installing(let release):
            return String(localized: "Verifying & installing \(release.tagName)…", comment: "Update verification and installation progress")
        case .relaunching:
            return String(localized: "Relaunching TesserGrid…", comment: "Update relaunch progress")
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
    UPDATE_TMP="$4"
    BACKUP="${DST}.previous-$$"

    i=0
    while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 150 ]; do
      sleep 0.1
      i=$((i + 1))
    done

    if kill -0 "$PID" 2>/dev/null; then
      rm -rf "$UPDATE_TMP"
      exit 1
    fi

    rm -rf "$BACKUP"
    if [ -e "$DST" ]; then
      mv "$DST" "$BACKUP"
    fi
    if ! mv "$SRC" "$DST"; then
      if [ -e "$BACKUP" ]; then
        mv "$BACKUP" "$DST" || true
      fi
      rm -rf "$UPDATE_TMP"
      exit 1
    fi

    rm -rf "$BACKUP"
    xattr -dr com.apple.quarantine "$DST" 2>/dev/null || true
    rm -rf "$UPDATE_TMP"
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

    private func downloadReleaseToFile(
        from url: URL,
        destinationURL: URL,
        release: ReleaseInfo
    ) async throws {
        var request = URLRequest(url: url)
        request.timeoutInterval = 180
        request.setValue("TesserGrid/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        let fallbackTotalBytes = release.assetSizeBytes.map { Int64($0) }
        let downloadID = UUID()
        activeDownloadID = downloadID
        let coordinator = UpdateDownloadCoordinator(
            destinationURL: destinationURL,
            maxBytes: Self.maxDownloadBytes,
            fallbackTotalBytes: fallbackTotalBytes
        ) { [weak self] downloadedBytes, totalBytes in
            guard let self,
                  self.activeDownloadID == downloadID,
                  case .downloading = self.status else {
                return
            }
            let progress: Double? = (totalBytes.map { $0 > 0 ? min(1.0, Double(downloadedBytes) / Double($0)) : nil } ?? nil)
            self.status = .downloading(
                release,
                progress: progress,
                downloadedBytes: downloadedBytes,
                totalBytes: totalBytes
            )
        }
        activeDownloadCoordinator = coordinator
        defer {
            if activeDownloadID == downloadID {
                activeDownloadID = nil
            }
            if activeDownloadCoordinator === coordinator {
                activeDownloadCoordinator = nil
            }
        }
        try await coordinator.download(request: request)
    }

    private nonisolated static func extractAndVerifyApp(
        zipURL: URL,
        in tempDir: URL,
        expectedBundleID: String,
        currentAppURL: URL
    ) throws -> URL {
        let fm = FileManager.default
        let extractDir = tempDir.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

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

        if let currentTeamID = teamIdentifier(ofAppAt: currentAppURL) {
            let candidateTeamID = teamIdentifier(ofAppAt: candidateApp)
            guard candidateTeamID == currentTeamID else {
                throw UpdateInstallError.invalidCodeSignature(
                    String(localized: "Signing team identifier mismatch.", comment: "Update code signature team mismatch error")
                )
            }
        }

        return candidateApp
    }

    private nonisolated static func teamIdentifier(ofAppAt appURL: URL) -> String? {
        guard let result = try? runProcess(
            executable: "/usr/bin/codesign",
            arguments: ["-dvv", appURL.path]
        ), result.status == 0 else {
            return nil
        }
        for line in result.stderr.split(separator: "\n") {
            let prefix = "TeamIdentifier="
            if line.hasPrefix(prefix) {
                let value = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && value.lowercased() != "not set" {
                    return value
                }
            }
        }
        return nil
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
        // Drain stderr BEFORE waitUntilExit to prevent pipe buffer deadlocks
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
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
            alert.messageText = String(localized: "TesserGrid \(release.tagName) is Available", comment: "Update available alert title")
            if release.canInstallDirectly && canInstallInPlace {
                alert.informativeText = String(localized: "You're running v\(currentVersionString).\n\nClick Install & Relaunch to download, verify, and update TesserGrid automatically.", comment: "Update available alert body for direct install")
                alert.addButton(withTitle: String(localized: "Install & Relaunch", comment: "Update alert primary action"))
                alert.addButton(withTitle: String(localized: "Open Release Page", comment: "Update alert secondary action"))
                alert.addButton(withTitle: String(localized: "Later", comment: "Update alert dismiss button"))

                let response = alert.runModal()
                if response == .alertFirstButtonReturn {
                    Task { @MainActor [weak self] in
                        await self?.installUpdate(release, presentErrorAlert: true)
                    }
                } else if response == .alertSecondButtonReturn {
                    openReleasePage()
                }
            } else {
                alert.informativeText = String(localized: "You're running v\(currentVersionString).\n\nIf you installed via Homebrew, update with:\n\(Self.brewUpgradeCommand)", comment: "Update available alert body for Homebrew/manual install")
                alert.addButton(withTitle: String(localized: "Open Release Page", comment: "Update alert secondary action"))
                alert.addButton(withTitle: String(localized: "Copy brew Command", comment: "Update alert Homebrew copy action"))
                alert.addButton(withTitle: String(localized: "Later", comment: "Update alert dismiss button"))

                let response = alert.runModal()
                if response == .alertFirstButtonReturn {
                    openReleasePage()
                } else if response == .alertSecondButtonReturn {
                    copyBrewUpgradeCommand()
                }
            }

        case .upToDate(let current):
            alert.messageText = String(localized: "TesserGrid is Up to Date", comment: "Up-to-date alert title")
            alert.informativeText = String(localized: "You're running the latest version (v\(current)).", comment: "Up-to-date alert body")
            alert.addButton(withTitle: String(localized: "OK", comment: "Standard alert confirmation button"))
            alert.runModal()

        case .failed(let message):
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Could Not Check for Updates", comment: "Update check failed alert title")
            alert.informativeText = message
            alert.addButton(withTitle: String(localized: "OK", comment: "Standard alert confirmation button"))
            alert.runModal()

        case .idle, .checking, .downloading, .installing, .relaunching:
            break
        }
    }

    private func showInstallErrorAlert(_ message: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Could Not Install Update", comment: "Update installation failed alert title")
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "Open Release Page", comment: "Update alert secondary action"))
        alert.addButton(withTitle: String(localized: "OK", comment: "Standard alert confirmation button"))
        if alert.runModal() == .alertFirstButtonReturn {
            openReleasePage()
        }
    }
}

/// Background chunked download delegate enforcing HTTPS redirects, size caps, and throttled main-actor progress.
private final class UpdateDownloadCoordinator: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let maxBytes: Int64
    private let fallbackTotalBytes: Int64?
    private let onProgress: @MainActor (Int64, Int64?) -> Void

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var isCancelled = false
    private var lastReportedTime: CFTimeInterval = 0
    private var lastReportedBytes: Int64 = 0

    init(
        destinationURL: URL,
        maxBytes: Int64,
        fallbackTotalBytes: Int64?,
        onProgress: @escaping @MainActor (Int64, Int64?) -> Void
    ) {
        self.destinationURL = destinationURL
        self.maxBytes = maxBytes
        self.fallbackTotalBytes = fallbackTotalBytes
        self.onProgress = onProgress
    }

    func download(request: URLRequest) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            startDownload(request: request, continuation: cont)
        }
    }

    private func startDownload(request: URLRequest, continuation cont: CheckedContinuation<Void, Error>) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            cont.resume(throwing: UpdateInstallError.cancelled)
            return
        }
        self.continuation = cont
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        let urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let downloadTask = urlSession.downloadTask(with: request)
        self.session = urlSession
        self.task = downloadTask
        lock.unlock()
        downloadTask.resume()
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let activeTask = task
        let activeSession = session
        lock.unlock()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        finish(with: .failure(UpdateInstallError.cancelled))
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        task = nil
        lock.unlock()

        activeSession?.finishTasksAndInvalidate()
        switch result {
        case .success:
            cont?.resume()
        case .failure(let err):
            cont?.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard request.url?.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            task.cancel()
            finish(with: .failure(UpdateInstallError.invalidDownloadURL))
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes {
            downloadTask.cancel()
            finish(with: .failure(UpdateInstallError.downloadTooLarge(maxBytes)))
            return
        }

        let resolvedTotal: Int64? = totalBytesExpectedToWrite > 0
            ? totalBytesExpectedToWrite
            : fallbackTotalBytes
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let shouldReport = (now - lastReportedTime >= 0.05)
            || (totalBytesWritten - lastReportedBytes >= 65_536)
            || (resolvedTotal.map { totalBytesWritten >= $0 } ?? false)
        if shouldReport {
            lastReportedTime = now
            lastReportedBytes = totalBytesWritten
        }
        lock.unlock()

        guard shouldReport else { return }
        let callback = onProgress
        Task { @MainActor in
            callback(totalBytesWritten, resolvedTotal)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(UpdateInstallError.httpError(http.statusCode)))
            return
        }
        do {
            let fm = FileManager.default
            let attrs = try fm.attributesOfItem(atPath: location.path)
            if let fileSize = (attrs[.size] as? NSNumber)?.int64Value, fileSize > maxBytes {
                finish(with: .failure(UpdateInstallError.downloadTooLarge(maxBytes)))
                return
            }
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(with: .failure(UpdateInstallError.cancelled))
        } else {
            finish(with: .failure(error))
        }
    }
}

/// Decoupled observable state for the update progress popup (avoids retaining `UpdateChecker`).
@MainActor
@Observable
private final class UpdateProgressModel {
    var status: UpdateStatus = .idle
    var onCancel: (() -> Void)?
}

/// Floating native progress popup displayed during one-click Install & Relaunch updates.
@MainActor
private final class UpdateProgressWindowController {
    private var window: NSWindow?
    private let model = UpdateProgressModel()
    private var lastAnnouncedPhase: String = ""

    func show(initialStatus: UpdateStatus, onCancel: @escaping () -> Void) {
        model.status = initialStatus
        model.onCancel = onCancel
        lastAnnouncedPhase = ""
        announcePhaseIfNeeded(for: initialStatus)

        if let existing = window {
            NSApp.activate()
            existing.center()
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let hostingController = NSHostingController(rootView: UpdateProgressView(model: model))
        hostingController.sizingOptions = .intrinsicContentSize

        let panel = NSWindow(contentViewController: hostingController)
        panel.title = String(localized: "Updating TesserGrid", comment: "Update progress window title")
        panel.styleMask = [.titled]
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.center()

        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        self.window = panel
    }

    func update(status: UpdateStatus) {
        model.status = status
        announcePhaseIfNeeded(for: status)
    }

    func close() {
        model.onCancel = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
    }

    private func announcePhaseIfNeeded(for status: UpdateStatus) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        let phase: String
        switch status {
        case .downloading(let release, _, _, _):
            phase = String(localized: "Downloading TesserGrid \(release.tagName)", comment: "VoiceOver announcement when update download starts")
        case .installing(let release):
            phase = String(localized: "Verifying and installing TesserGrid \(release.tagName)", comment: "VoiceOver announcement when update installation starts")
        case .relaunching:
            phase = String(localized: "Relaunching TesserGrid", comment: "VoiceOver announcement when relaunching after update")
        default:
            return
        }
        guard phase != lastAnnouncedPhase else { return }
        lastAnnouncedPhase = phase
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: phase,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }
}

private struct UpdateProgressView: View {
    let model: UpdateProgressModel

    private var release: ReleaseInfo? {
        switch model.status {
        case .available(let info), .downloading(let info, _, _, _), .installing(let info), .relaunching(let info):
            info
        default:
            nil
        }
    }

    private var isDownloading: Bool {
        if case .downloading = model.status { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 14) {
            HStack(alignment: .center, spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headingText)
                            .font(.headline)
                        if let release {
                            Text("TesserGrid \(release.tagName)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    progressBarView

                    Text(UpdateChecker.progressMessage(for: model.status))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if isDownloading, let onCancel = model.onCancel {
                Button("Cancel") {
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
        }
        .padding(20)
        .frame(width: 396)
    }

    private var headingText: String {
        switch model.status {
        case .relaunching:
            String(localized: "Relaunching TesserGrid…", comment: "Update progress dialog heading")
        case .installing:
            String(localized: "Installing Update…", comment: "Update progress dialog heading")
        default:
            String(localized: "Updating TesserGrid…", comment: "Update progress dialog heading")
        }
    }

    @ViewBuilder
    private var progressBarView: some View {
        switch model.status {
        case .downloading(_, let progress, _, _):
            if let progress {
                let clamped = min(max(progress, 0), 1)
                ProgressView(value: clamped)
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Update download progress")
                    .accessibilityValue("\(Int((clamped * 100).rounded())) percent")
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Downloading update")
            }
        case .installing:
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel("Installing update")
        case .relaunching:
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel("Relaunching TesserGrid")
        default:
            ProgressView(value: 0)
                .progressViewStyle(.linear)
                .accessibilityLabel("Update progress")
        }
    }
}
