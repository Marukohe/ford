import Darwin
import Foundation

/// SSH agent selection for sessions opened by the app.
///
/// Apps launched from Finder inherit launchd's environment, not the login shell's, so an `SSH_AUTH_SOCK` exported
/// in `~/.zshrc` (as Secretive's setup does) is not seen. Each rule may name an agent socket, which is passed to ford
/// as `SSH_AUTH_SOCK`; ssh then uses it unless `IdentityAgent` in the SSH configuration overrides it. Keys stay in the
/// agent; rules store only the socket path.
public enum SSHAgent {
    public struct Known: Hashable, Identifiable, Sendable {
        public let name: String
        public let path: String
        public var id: String { path }

        public init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    /// Well-known agent socket locations, in display order, whether or not the agent is running.
    public static func known(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Known] {
        [
            Known(name: "Secretive",
                  path: home.appending(path:
                      "Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/socket.ssh").path),
            Known(name: "1Password",
                  path: home.appending(path: "Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock").path),
        ]
    }

    /// Well-known agent sockets that currently exist, in display order.
    public static func detected(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Known] {
        known(home: home).filter { isSocket($0.path) }
    }

    /// A socket path a rule may store: absolute, without control characters. Existence is checked on open.
    public static func isValidPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path.utf8.count <= 1024
            && !path.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// Expands a leading `~/` so users can type paths the way Secretive's instructions show them.
    public static func expand(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))).path : path
    }

    /// True when `path` names an existing Unix domain socket (symbolic links are followed, as ssh does).
    public static func isSocket(_ path: String) -> Bool {
        var info = stat()
        return path.hasPrefix("/") && stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK
    }

    /// The environment for ford: `base` with `SSH_AUTH_SOCK` replaced when a socket is chosen, unchanged otherwise.
    public static func environment(base: [String: String], socket: String?) -> [String: String] {
        guard let socket, !socket.isEmpty else { return base }
        var environment = base
        environment["SSH_AUTH_SOCK"] = socket
        return environment
    }
}
