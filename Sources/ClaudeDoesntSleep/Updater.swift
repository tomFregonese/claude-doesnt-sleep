import AppKit
import DoesntSleepCore

/// In-app updates from this project's GitHub releases.
/// Checks once a day (and on demand). Installing downloads the release zip, checks it is this app,
/// swaps it in place of the running bundle and relaunches. Only GitHub sees the request; nothing is sent.
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle, checking, upToDate
        case available(Release.Available)
        case installing
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    var updateAvailable: Bool { if case .available = state { return true } else { return false } }
    let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    private var timer: Timer?

    func start() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }   // not when run from .build
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in self?.check() }
    }

    func check() {
        if case .installing = state { return }
        state = .checking
        var request = URLRequest(url: Release.listURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ClaudeDoesntSleep/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let data, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    self.state = .failed("Update check failed\(error.map { ": \($0.localizedDescription)" } ?? ".")")
                    return
                }
                if let found = Release.newest(in: data, current: self.currentVersion) {
                    self.state = .available(found)
                    log.notice("update available: \(found.version, privacy: .public)")
                } else {
                    self.state = .upToDate
                }
            }
        }.resume()
    }

    func install() {
        guard case .available(let release) = state else { return }
        state = .installing
        URLSession.shared.downloadTask(with: release.zipURL) { [weak self] file, response, error in
            let result: Result<Void, Error>
            if let file, (response as? HTTPURLResponse)?.statusCode == 200 {
                result = Result { try Self.swapIn(zip: file, expectedVersion: release.version) }
            } else {
                result = .failure(UpdateError("download failed\(error.map { ": \($0.localizedDescription)" } ?? "")"))
            }
            DispatchQueue.main.async {
                switch result {
                case .success:
                    log.notice("updated to \(release.version, privacy: .public)")
                    Controller.shared.exitForUpdate()
                case .failure(let e):
                    self?.state = .failed("Update failed: \(e.localizedDescription)")
                    log.error("update failed: \(e.localizedDescription, privacy: .public)")
                }
            }
        }.resume()
    }

    struct UpdateError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Unzips the release, checks it is this app at the expected version with an intact signature,
    /// then replaces the running bundle. Rolls back if the final move fails.
    private static func swapIn(zip: URL, expectedVersion: String) throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("ClaudeDoesntSleep-update-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        guard Shell.run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]).status == 0 else { throw UpdateError("could not unzip") }
        guard let newApp = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .first(where: { $0.pathExtension == "app" }),
              let info = Bundle(url: newApp)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == expectedVersion
        else { throw UpdateError("the download is not the expected app version") }
        guard Shell.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path]).status == 0 else {
            throw UpdateError("the downloaded app's signature is broken")
        }

        let current = Bundle.main.bundleURL
        let backup = work.appendingPathComponent("previous.app")
        try fm.moveItem(at: current, to: backup)
        do {
            try fm.moveItem(at: newApp, to: current)
        } catch {
            try? fm.moveItem(at: backup, to: current)
            throw UpdateError("could not replace the app (\(error.localizedDescription))")
        }
    }
}
