import CryptoKit
import Darwin
import Foundation

/// The Mac app disk image listed in a release's SHA256SUMS.
public struct AppRelease: Equatable, Sendable {
    public let version: String
    public let diskImage: String
    public let sha256: String

    public init(version: String, diskImage: String, sha256: String) {
        self.version = version
        self.diskImage = diskImage
        self.sha256 = sha256
    }

    public var tag: String { "v\(version)" }
}

public struct UpdateError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Updates the installed app from the repository's GitHub releases.
///
/// It reads the same `SHA256SUMS` as the CLI installer through GitHub's stable "latest" download URL, so no GitHub API
/// call or token is involved. The disk image must match its checksum, which is fetched over HTTPS from the same
/// release: this detects corrupt or mismatched downloads, but it is not a publisher signature. The new app is checked
/// (bundle identifier, versions of the app and its bundled ford, code signature) before it replaces the installed app
/// in one atomic swap, so a failure at any earlier step leaves the installed app unchanged.
public struct AppUpdater: Sendable {
    public static let bundleIdentifier = "dev.ford.menubar"
    public static let defaultRepository = URL(string: "https://github.com/Marukohe/ford")!

    public let repository: URL

    public init(repository: URL = Self.defaultRepository) {
        self.repository = repository
    }

    public var manifestURL: URL { repository.appending(path: "releases/latest/download/SHA256SUMS") }

    public func diskImageURL(_ release: AppRelease) -> URL {
        repository.appending(path: "releases/download/\(release.tag)/\(release.diskImage)")
    }

    public func releaseNotesURL(_ release: AppRelease) -> URL {
        repository.appending(path: "releases/tag/\(release.tag)")
    }

    /// The Mac app in the latest published release. Prereleases are never "latest" on GitHub.
    public func latest() async throws -> AppRelease {
        let (data, response) = try await URLSession.shared.data(from: manifestURL)
        try Self.check(response, manifestURL)
        guard data.count <= 64 * 1024 else { throw UpdateError("The release checksum file is unexpectedly large.") }
        return try Self.parse(manifest: String(decoding: data, as: UTF8.self))
    }

    /// Downloads the disk image into `directory` and verifies it against the release checksum.
    public func download(_ release: AppRelease, into directory: URL) async throws -> URL {
        let url = diskImageURL(release)
        let (temporary, response) = try await URLSession.shared.download(from: url)
        try Self.check(response, url)
        let destination = directory.appending(path: release.diskImage)
        try FileManager.default.moveItem(at: temporary, to: destination)
        let digest = try Self.sha256(of: destination)
        guard digest == release.sha256 else {
            throw UpdateError("Checksum mismatch for \(release.diskImage): expected \(release.sha256), got \(digest).")
        }
        return destination
    }

    /// Replaces the app at `installed` with the one in `diskImage`, using `work` for the mount point.
    /// The previous app is removed after the swap; running sessions are not affected.
    public func install(diskImage: URL, release: AppRelease, replacing installed: URL, work: URL) async throws {
        try Self.checkInstallLocation(installed)
        let mount = work.appending(path: "mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        try await Self.tool("hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path,
                                        diskImage.path], timeout: 180)
        // Staged beside the installed app so the swap stays within one directory and volume.
        let staged = installed.deletingLastPathComponent().appending(path: ".ford-update-\(UUID().uuidString).app")
        do {
            try await Self.tool("ditto", [mount.appending(path: "ford.app").path, staged.path], timeout: 180)
            await Self.detach(mount)
            try await Self.validate(app: staged, version: release.version)
            try Self.swap(staged, installed)
        } catch {
            await Self.detach(mount)
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        // `staged` now holds the previous app.
        try? FileManager.default.removeItem(at: staged)
    }

    // MARK: - Steps

    public static func parse(manifest: String) throws(UpdateError) -> AppRelease {
        var found: [AppRelease] = []
        for line in manifest.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            guard fields.count == 2 else { continue }
            var name = Substring(fields[1])
            if name.hasPrefix("*") { name = name.dropFirst() }
            guard let version = version(fromDiskImage: String(name)) else { continue }
            let hash = String(fields[0])
            guard hash.count == 64, hash.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
                throw UpdateError("The release checksum for \(name) is malformed.")
            }
            found.append(AppRelease(version: version, diskImage: String(name), sha256: hash))
        }
        guard found.count == 1 else {
            throw UpdateError(found.isEmpty
                ? "The latest release has no Mac app disk image."
                : "The latest release lists more than one Mac app disk image.")
        }
        return found[0]
    }

    /// `0.5.2` from `ford-v0.5.2-macos-arm64.dmg`.
    static func version(fromDiskImage name: String) -> String? {
        let prefix = "ford-v", suffix = "-macos-arm64.dmg"
        guard name.hasPrefix(prefix), name.hasSuffix(suffix), name.count > prefix.count + suffix.count else {
            return nil
        }
        let version = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        return core(version) == nil ? nil : version
    }

    /// True when `candidate` is a later version than `current`. A release is later than its own prereleases.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let new = core(candidate), let old = core(current) else { return false }
        if new != old { return old.lexicographicallyPrecedes(new) }
        return !candidate.contains("-") && current.contains("-")
    }

    private static func core(_ version: String) -> [Int]? {
        let main = version.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let parts = main.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        return numbers.count == 3 ? numbers : nil
    }

    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The installed app must be a writable bundle outside App Translocation and read-only volumes.
    public static func checkInstallLocation(_ installed: URL) throws(UpdateError) {
        guard installed.pathExtension == "app" else {
            throw UpdateError("ford is not running from an app bundle, so it cannot update itself.")
        }
        if installed.path.contains("/AppTranslocation/") {
            throw UpdateError("macOS is running ford from a temporary location. Move ford.app to Applications, "
                + "open it from there, and update again.")
        }
        let parent = installed.deletingLastPathComponent()
        guard access(parent.path, W_OK) == 0, access(installed.path, W_OK) == 0 else {
            throw UpdateError("You cannot replace \(installed.path) (\(String(cString: strerror(errno)))). "
                + "Download the disk image from the releases page instead.")
        }
    }

    /// Checks that `app` is ford at `version` with an intact signature before it is installed.
    public static func validate(app: URL, version: String) async throws {
        let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) as? [String: Any]
        guard let info, info["CFBundleIdentifier"] as? String == bundleIdentifier else {
            throw UpdateError("The downloaded app is not ford.")
        }
        guard info["CFBundleShortVersionString"] as? String == version else {
            throw UpdateError("The downloaded app does not report version \(version).")
        }
        let executable = app.appending(path: "Contents/MacOS/FordBar").path
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw UpdateError("The downloaded app has no executable.")
        }
        let cli = try await Subprocess.run(app.appending(path: "Contents/MacOS/ford"), ["--version"], timeout: 15)
        guard cli.succeeded, cli.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "ford \(version)" else {
            throw UpdateError("The downloaded app's ford does not report version \(version).")
        }
        try await tool("codesign", ["--verify", "--deep", "--strict", app.path], timeout: 60)
    }

    /// Atomically exchanges the staged and installed bundles, so either the old or the new app is in place.
    static func swap(_ staged: URL, _ installed: URL) throws(UpdateError) {
        guard renamex_np(staged.path, installed.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateError("Cannot replace \(installed.path): \(String(cString: strerror(errno))).")
        }
    }

    private static func detach(_ mount: URL) async {
        let result = try? await tool("hdiutil", ["detach", mount.path], timeout: 60)
        if result == nil { _ = try? await tool("hdiutil", ["detach", "-force", mount.path], timeout: 60) }
    }

    @discardableResult
    private static func tool(_ name: String, _ arguments: [String], timeout: TimeInterval) async throws -> String {
        let result = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/\(name)"), arguments, timeout: timeout)
        guard result.succeeded else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UpdateError("\(name) failed with status \(result.status)\(detail.isEmpty ? "" : ": \(detail)")")
        }
        return result.stdout
    }

    private static func check(_ response: URLResponse, _ url: URL) throws(UpdateError) {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw UpdateError("GitHub returned HTTP \(http.statusCode) for \(url.absoluteString).")
        }
    }
}
