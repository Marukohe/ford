import Foundation

/// Explanations for ssh diagnostics whose cause is specific to running under the Mac app. The diagnostics
/// themselves are always shown unchanged; hints are added beside them.
public enum SSHHints {
    public static func hints(for output: String) -> [String] {
        var hints: [String] = []
        let blocked = output.split(whereSeparator: \.isNewline).first { line in
            line.contains("Operation not permitted")
                && (line.contains("/Library/Containers/") || line.contains("/Library/Group Containers/"))
        }
        if let blocked {
            let path = quotedPath(in: String(blocked))
            hints.append("""
                macOS blocked ssh, started by the ford app, from reading another app's data\
                \(path.map { " (\($0))" } ?? ""). A terminal has its own permission for this, so the same host can \
                work there. If this is a public key from Secretive or another agent, copy it out of the container, \
                for example into ~/.ssh, and point IdentityFile in ~/.ssh/config at the copy. Or allow ford under \
                System Settings > Privacy & Security > Full Disk Access.
                """)
        }
        return hints
    }

    /// The first double-quoted absolute path, as in `Load key "/path": reason`.
    private static func quotedPath(in line: String) -> String? {
        let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
        return parts.count >= 3 && parts[1].hasPrefix("/") ? String(parts[1]) : nil
    }
}
