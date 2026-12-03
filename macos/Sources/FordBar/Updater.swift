import AppKit
import FordKit
import Observation

/// Checks GitHub releases for a newer app and installs it in place, then relaunches.
@MainActor
@Observable
final class Updater {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(AppRelease)
        case installing(String)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    /// The running app's version, or `nil` when it does not run from a bundle (for example `swift run`).
    let current: String?
    private let installed: URL?
    private let updater = AppUpdater()
    private var scheduler: Task<Void, Never>?

    var isSupported: Bool { current != nil && installed != nil }
    var isBusy: Bool {
        switch phase {
        case .checking, .installing: true
        default: false
        }
    }

    init(bundle: Bundle = .main) {
        let url = bundle.bundleURL
        installed = url.pathExtension == "app" ? url : nil
        current = installed == nil ? nil : bundle.infoDictionary?["CFBundleShortVersionString"] as? String
        guard isSupported else { return }
        // A quiet daily check; failures are only reported for checks the user asks for.
        scheduler = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            while !Task.isCancelled {
                await self?.check(userInitiated: false)
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
            }
        }
    }

    func check(userInitiated: Bool) async {
        guard let current, !isBusy else { return }
        if case .available = phase, !userInitiated { return }
        phase = .checking
        do {
            let release = try await updater.latest()
            if AppUpdater.isNewer(release.version, than: current) {
                phase = .available(release)
            } else {
                phase = userInitiated ? .upToDate : .idle
            }
        } catch {
            phase = userInitiated ? .failed("Cannot check for updates: \(error.localizedDescription)") : .idle
        }
    }

    func install(_ release: AppRelease) async {
        guard let installed, !isBusy else { return }
        let work = FileManager.default.temporaryDirectory.appending(path: "ford-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            try FileManager.default.createDirectory(
                at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            phase = .installing("Downloading ford \(release.version)…")
            let image = try await updater.download(release, into: work)
            phase = .installing("Installing ford \(release.version)…")
            try await updater.install(diskImage: image, release: release, replacing: installed, work: work)
        } catch {
            phase = .failed("Update failed; ford was not changed. \(error.localizedDescription)")
            return
        }
        phase = .installing("Restarting ford…")
        relaunch(installed, version: release.version)
    }

    func releaseNotesURL(_ release: AppRelease) -> URL { updater.releaseNotesURL(release) }

    func dismiss() {
        if !isBusy { phase = .idle }
    }

    /// Starts the new app, then quits this one. Sessions belong to their supervisors and keep running.
    private func relaunch(_ app: URL, version: String) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error {
                    self.phase = .failed("ford \(version) is installed but did not start: "
                        + "\(error.localizedDescription) Quit ford and open it again.")
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }
}
