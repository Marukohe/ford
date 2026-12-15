import AppKit

enum Relaunch {
    /// Whether the app runs from a bundle that can be started again (not, for example, `swift run`).
    static var isSupported: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Starts a new instance of `app`, then quits this one. Sessions belong to their supervisors and keep running.
    static func start(_ app: URL = Bundle.main.bundleURL, onFailure: @escaping @MainActor (Error) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
            Task { @MainActor in
                if let error { onFailure(error) } else { NSApp.terminate(nil) }
            }
        }
    }
}
