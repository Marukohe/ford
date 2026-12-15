import Darwin
import Foundation

/// Files ssh will read inside other apps' containers.
///
/// macOS protects each app's container (`~/Library/Containers/ID`, `~/Library/Group Containers/ID`) from other apps.
/// Access by ssh is attributed to the app that started it, so ssh launched by ford.app is refused even when the same
/// host works in a terminal that has the permission. This happens, for example, when `IdentityFile` names a Secretive
/// public key. The app checks these files before opening a rule so it can ask for access instead of failing in ssh.
/// It never edits the SSH configuration.
public enum ContainerAccess {
    /// `ssh -G` arguments for a host, or for a jump host written as `[user@]host[:port]`.
    public static func sshConfigArguments(host: String, isJump: Bool = false) -> [String] {
        guard isJump else { return ["-G", "--", host] }
        let parts = host.split(separator: ":", maxSplits: 1).map(String.init)
        return parts.count == 2 ? ["-G", "-p", parts[1], "--", parts[0]] : ["-G", "--", host]
    }

    /// Identity and certificate files from `ssh -G` output that live in another app's container.
    public static func protectedFiles(sshConfig: String, home: URL) -> [String] {
        var files: [String] = []
        for line in sshConfig.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, ["identityfile", "certificatefile"].contains(parts[0].lowercased()) else {
                continue
            }
            guard let path = expand(String(parts[1]), home: home), owner(of: path, home: home) != nil,
                  !files.contains(path)
            else { continue }
            files.append(path)
        }
        return files
    }

    /// The display name of the app whose container holds `path`, or `nil` outside containers.
    public static func owner(of path: String, home: URL) -> String? {
        for root in ["Library/Containers/", "Library/Group Containers/"] {
            let prefix = home.appending(path: root).path + "/"
            guard path.hasPrefix(prefix) else { continue }
            let id = path.dropFirst(prefix.count).split(separator: "/").first.map(String.init) ?? ""
            if id.isEmpty { return nil }
            if id.hasPrefix("com.maxgoedjen.Secretive") { return "Secretive" }
            if id.lowercased().contains("1password") { return "1Password" }
            return id
        }
        return nil
    }

    /// Opens `path` for reading, as ssh will. Missing files are fine (ssh skips them); a permission error is not.
    /// When macOS can ask the user, this call is what asks.
    public static func canRead(_ path: String) -> Bool {
        permits(path) ?? true
    }

    /// Whether this process has Full Disk Access, or `nil` when that cannot be told.
    ///
    /// macOS lets only processes with Full Disk Access open the system TCC database. The file is opened and closed,
    /// never read. A grant made while the app runs often takes effect only after the app reopens, which this shows.
    public static func hasFullDiskAccess() -> Bool? {
        permits("/Library/Application Support/com.apple.TCC/TCC.db")
    }

    /// `true` if `path` opens for reading, `false` on a permission error, `nil` for any other error.
    static func permits(_ path: String) -> Bool? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        if fd >= 0 {
            close(fd)
            return true
        }
        return errno == EPERM || errno == EACCES ? false : nil
    }

    /// A shell command the user can run in a terminal, which has its own access, to copy a public key into ~/.ssh.
    public static func copyCommand(for path: String) -> String {
        "cp '\(path.replacingOccurrences(of: "'", with: "'\\''"))' ~/.ssh/"
    }

    private static func expand(_ value: String, home: URL) -> String? {
        var path = value
        if path.hasPrefix("~/") {
            path = home.path + "/" + path.dropFirst(2)
        } else if path.hasPrefix("%d/") {
            path = home.path + "/" + path.dropFirst(3)
        }
        return path.hasPrefix("/") && !path.contains("%") ? path : nil
    }
}
