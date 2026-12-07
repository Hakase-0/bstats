import Foundation
import AppKit

/// Checks for updates via GitHub releases API and can download + install them.
///
/// Setup: set `repoOwner` and `repoName` to your GitHub repo.
/// Releases must have a `.zip` asset containing `bstats.app`.
/// Tag names should be semver, optionally prefixed with "v" (e.g. "v2.4.0").
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    // ── Configure these to point at your GitHub repo ──
    var repoOwner: String = "OWNER"    // e.g. "brandont"
    var repoName: String  = "bstats"

    @Published var updateAvailable: Bool = false
    @Published var latestVersion: String?
    @Published var downloadURL: URL?
    @Published var releaseNotes: String?
    @Published var currentVersion: String = AppInfo.version
    @Published var isChecking: Bool = false
    @Published var isDownloading: Bool = false
    @Published var downloadProgress: Double = 0
    @Published var errorMessage: String?

    private var downloadTask: URLSessionDownloadTask?

    private init() {}

    // MARK: - Check

    func checkForUpdates() {
        guard !isChecking else { return }
        isChecking = true
        errorMessage = nil
        updateAvailable = false

        guard let url = URL(string: "https://api.github.com/repos/\(repoOwner)/\(repoName)/releases/latest") else {
            isChecking = false
            errorMessage = "Invalid repository URL"
            return
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github.v3+json", forHTTPHeaderField: "Accept")
        request.cachePolicy = .reloadIgnoringLocalCacheData

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isChecking = false

                if let error {
                    self.errorMessage = error.localizedDescription
                    return
                }

                guard let data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String else {
                    self.errorMessage = "Could not parse release info"
                    return
                }

                let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                self.latestVersion = version
                self.releaseNotes = json["body"] as? String

                // Find the .zip asset
                if let assets = json["assets"] as? [[String: Any]] {
                    for asset in assets {
                        if let name = asset["name"] as? String,
                           name.hasSuffix(".zip"),
                           let urlStr = asset["browser_download_url"] as? String,
                           let url = URL(string: urlStr) {
                            self.downloadURL = url
                            break
                        }
                    }
                }

                self.updateAvailable = version.compare(self.currentVersion, options: .numeric) == .orderedDescending
            }
        }.resume()
    }

    // MARK: - Download & Install

    /// Downloads the latest release .zip, extracts bstats.app, and replaces
    /// the current app in /Applications (or wherever it's running from).
    func downloadAndInstall() {
        guard let url = downloadURL else {
            errorMessage = "No download URL available"
            return
        }
        guard !isDownloading else { return }

        isDownloading = true
        downloadProgress = 0
        errorMessage = nil

        let session = URLSession(configuration: .default, delegate: DownloadDelegate(manager: self), delegateQueue: .main)
        downloadTask = session.downloadTask(with: url)
        downloadTask?.resume()
    }

    func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        isDownloading = false
        downloadProgress = 0
    }

    /// Called by the delegate when the download finishes.
    fileprivate func handleDownloadedFile(at tempURL: URL) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("bstats-update-\(UUID().uuidString)")

        do {
            // Unzip
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let unzipProcess = Process()
            unzipProcess.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            unzipProcess.arguments = ["-o", tempURL.path, "-d", tempDir.path]
            try unzipProcess.run()
            unzipProcess.waitUntilExit()

            guard unzipProcess.terminationStatus == 0 else {
                throw NSError(domain: "UpdateManager", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Failed to unzip update"])
            }

            // Find the .app inside
            let contents = try fm.contentsOfDirectory(atPath: tempDir.path)
            guard let appName = contents.first(where: { $0.hasSuffix(".app") }) else {
                throw NSError(domain: "UpdateManager", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "No .app found in update archive"])
            }

            let newAppURL = tempDir.appendingPathComponent(appName)

            // Determine where the current app is installed
            let currentAppURL = Bundle.main.bundleURL

            // Replace: move old to trash, move new into place
            let trashURL = fm.temporaryDirectory.appendingPathComponent("bstats-old-\(UUID().uuidString).app")
            try fm.moveItem(at: currentAppURL, to: trashURL)
            try fm.moveItem(at: newAppURL, to: currentAppURL)

            // Clean up
            try? fm.removeItem(at: tempDir)
            try? fm.removeItem(at: tempURL)

            // Relaunch
            relaunchApp(at: currentAppURL)

        } catch {
            DispatchQueue.main.async {
                self.errorMessage = "Install failed: \(error.localizedDescription)"
                self.isDownloading = false
            }
        }
    }

    private func relaunchApp(at url: URL) {
        // Use a shell script to wait for us to exit, then open the new app
        let script = """
        sleep 1
        open "\(url.path)"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        try? process.run()

        // Quit current app
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSApp.terminate(nil)
        }
    }
}

// MARK: - Download Delegate

private class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    weak var manager: UpdateManager?

    init(manager: UpdateManager) {
        self.manager = manager
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // Copy to a stable temp location before the system removes it
        let stable = FileManager.default.temporaryDirectory
            .appendingPathComponent("bstats-download-\(UUID().uuidString).zip")
        try? FileManager.default.copyItem(at: location, to: stable)
        manager?.handleDownloadedFile(at: stable)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        DispatchQueue.main.async {
            self.manager?.downloadProgress = progress
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            DispatchQueue.main.async {
                self.manager?.errorMessage = error.localizedDescription
                self.manager?.isDownloading = false
            }
        }
    }
}

/// The running app's version, from the bundle's Info.plist (stamped from the
/// release tag in CI).
enum AppInfo {
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
}
