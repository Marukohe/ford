import Foundation

/// A concrete `Host` alias from the user's SSH configuration. Details are for display only; ford passes the alias to
/// ssh, which resolves the real settings itself.
public struct SSHHost: Hashable, Identifiable, Sendable {
    public let alias: String
    public let hostName: String?
    public let user: String?
    public let port: String?

    public var id: String { alias }

    /// Such as `deploy@10.0.0.5:2222`, or `nil` when the block sets none of these.
    public var detail: String? {
        guard hostName != nil || user != nil || port != nil else { return nil }
        return (user.map { "\($0)@" } ?? "") + (hostName ?? alias) + (port.map { ":\($0)" } ?? "")
    }
}

/// Read-only reader for `Host` aliases in an OpenSSH client configuration. It follows `Include`, skips wildcard and
/// negated patterns, and never writes or interprets anything else. It is not a full ssh_config evaluator: `Match`
/// conditions and token expansion are ignored, so `ssh -G` remains the authority on effective settings.
public enum SSHConfig {
    /// `~/.ssh/config`
    public static func userConfig(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appending(path: ".ssh/config")
    }

    /// Aliases in file order, de-duplicated; a missing file yields an empty list. Aliases that ford would reject
    /// (for example, ones beginning with `-`) are omitted.
    public static func hosts(in file: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws
        -> [SSHHost]
    {
        var reader = Reader(sshDirectory: home.appending(path: ".ssh"), home: home)
        try reader.read(file, depth: 0, required: false)
        reader.finishBlock()
        return reader.hosts
    }

    private struct Block {
        var aliases: [String]
        var hostName: String?
        var user: String?
        var port: String?
    }

    private struct Reader {
        let sshDirectory: URL
        let home: URL
        var hosts: [SSHHost] = []
        var seen: Set<String> = []
        var visited: Set<String> = []
        var block: Block?

        mutating func read(_ file: URL, depth: Int, required: Bool) throws {
            guard depth <= 16 else { return }
            let path = file.standardizedFileURL.resolvingSymlinksInPath().path
            guard visited.insert(path).inserted else { return }
            let text: String
            do {
                text = try String(contentsOf: file, encoding: .utf8)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile && !required {
                return
            }
            for line in text.split(whereSeparator: \.isNewline) {
                let words = Self.words(String(line))
                guard let keyword = words.first?.lowercased() else { continue }
                let values = Array(words.dropFirst())
                switch keyword {
                case "host":
                    finishBlock()
                    let aliases = values.filter { alias in
                        !alias.contains(where: { "*?!".contains($0) }) && Rule.isValidHost(alias)
                    }
                    block = Block(aliases: aliases)
                case "match":
                    finishBlock()
                case "include":
                    for pattern in values {
                        for path in expand(pattern) {
                            try read(URL(fileURLWithPath: path), depth: depth + 1, required: false)
                        }
                    }
                case "hostname" where block?.hostName == nil: block?.hostName = values.first
                case "user" where block?.user == nil: block?.user = values.first
                case "port" where block?.port == nil: block?.port = values.first
                default: break
                }
            }
        }

        /// Publishes the current block. ssh uses the first value it obtains, so earlier aliases keep their details.
        mutating func finishBlock() {
            guard let current = block else { return }
            block = nil
            for alias in current.aliases where seen.insert(alias).inserted {
                hosts.append(SSHHost(alias: alias, hostName: current.hostName, user: current.user, port: current.port))
            }
        }

        /// Resolves an Include pattern: `~` is the home directory and relative paths are under `~/.ssh`.
        private func expand(_ pattern: String) -> [String] {
            let absolute: String
            if pattern == "~" || pattern.hasPrefix("~/") {
                absolute = home.path + pattern.dropFirst()
            } else if pattern.hasPrefix("/") {
                absolute = pattern
            } else {
                absolute = sshDirectory.appending(path: pattern).path
            }
            var result = glob_t()
            defer { globfree(&result) }
            guard glob(absolute, 0, nil, &result) == 0 else { return [] }
            return (0..<Int(result.gl_pathc)).compactMap { index in
                result.gl_pathv[index].map { String(cString: $0) }
            }
        }

        /// Splits `Keyword value`, `Keyword=value`, and double-quoted arguments; `#` starts a comment.
        static func words(_ line: String) -> [String] {
            var words: [String] = []
            var current = ""
            var quoted = false
            var started = false
            for character in line {
                if character == "\"" {
                    quoted.toggle()
                    started = true
                } else if !quoted && character == "#" && current.isEmpty && !started {
                    break
                } else if !quoted && (character.isWhitespace || (character == "=" && Self.separatesKeyword(words, started))) {
                    if started { words.append(current) }
                    current = ""
                    started = false
                } else {
                    current.append(character)
                    started = true
                }
            }
            if started { words.append(current) }
            return words
        }

        /// `=` may separate the keyword from its value (`Port=22`, `Port = 22`) but is literal inside a value.
        private static func separatesKeyword(_ words: [String], _ started: Bool) -> Bool {
            words.isEmpty || (words.count == 1 && !started)
        }
    }
}
