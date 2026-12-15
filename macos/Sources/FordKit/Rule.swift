import Foundation

/// One fixed forward: local listener port to `targetHost:remote`, connected from the SSH host. Without a target host
/// that is `127.0.0.1` on the SSH host itself.
public struct PortMapping: Codable, Hashable, Sendable {
    public var local: UInt16
    public var targetHost: String?
    public var remote: UInt16

    public init(local: UInt16, targetHost: String? = nil, remote: UInt16) {
        self.local = local
        self.targetHost = targetHost
        self.remote = remote
    }

    /// The `ford` argument form: `PORT` when both sides match, `LOCAL:REMOTE`, or `LOCAL:HOST:REMOTE`.
    public var argument: String {
        if let targetHost { return "\(local):\(targetHost):\(remote)" }
        return local == remote ? "\(local)" : "\(local):\(remote)"
    }

    /// Mirrors ford: a hostname or IPv4 address of letters, digits, '.', '-', and '_', not starting with '-' or '.'.
    public static func isValidTarget(_ host: String) -> Bool {
        !host.isEmpty && host.utf8.count <= 253 && !host.hasPrefix("-") && !host.hasPrefix(".")
            && host.unicodeScalars.allSatisfy {
                $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0) || "-._".unicodeScalars.contains($0))
            }
    }
}

/// A saved desktop rule. Opening it runs `ford open` with the same fields; ford remains the authority on validation
/// and lifecycle. The session name links the rule to live sessions reported by `ford list`.
public struct Rule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var jump: String?
    public var mappings: [PortMapping]
    public var socks: [UInt16]
    public var reverseSocks: [UInt16]
    /// IPv4 bind address for local listeners; `nil` means ford's default `127.0.0.1`.
    public var bind: String?
    /// Retry limit passed as `--retry=N`; `nil` disables retrying.
    public var retry: UInt32?
    /// Optional desktop grouping for batch open/close. App-only; unrelated to `ford group` files.
    public var group: String?
    /// SSH agent socket passed to ford as `SSH_AUTH_SOCK`; `nil` keeps the agent macOS gives the app.
    public var agent: String?

    public init(
        id: UUID = UUID(), name: String, host: String, jump: String? = nil, mappings: [PortMapping] = [],
        socks: [UInt16] = [], reverseSocks: [UInt16] = [], bind: String? = nil, retry: UInt32? = nil,
        group: String? = nil, agent: String? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.jump = jump
        self.mappings = mappings
        self.socks = socks
        self.reverseSocks = reverseSocks
        self.bind = bind
        self.retry = retry
        self.group = group
        self.agent = agent
    }

    /// Arguments for `ford`, using the explicit `open` form so hosts named like subcommands stay unambiguous.
    public var openArguments: [String] {
        var args = ["open", host] + mappings.map(\.argument)
        for port in socks { args += ["--socks", "\(port)"] }
        for port in reverseSocks { args += ["--reverse-socks", "\(port)"] }
        args += ["--name", name]
        if let jump { args += ["--jump", jump] }
        if let bind { args += ["--bind", bind] }
        if let retry { args.append("--retry=\(retry)") }
        return args
    }

    /// Mirrors ford's input rules so the editor can reject obvious mistakes before launching anything.
    /// ford validates again when the rule is opened.
    public func validate() throws(RuleError) {
        guard Self.isValidName(name) else {
            throw RuleError("Name must contain 1 to 64 ASCII letters, digits, hyphens, or underscores.")
        }
        guard Self.isValidHost(host) else {
            throw RuleError("Host must be an SSH alias, hostname, IPv4 address, or user@host.")
        }
        if let jump, !Self.isValidJump(jump) {
            throw RuleError("Jump host must be an SSH alias, hostname, IPv4 address, or user@host[:port].")
        }
        if let target = mappings.compactMap(\.targetHost).first(where: { !PortMapping.isValidTarget($0) }) {
            throw RuleError("Invalid target host \"\(target)\"; use a hostname or IPv4 address.")
        }
        if mappings.isEmpty && socks.isEmpty && reverseSocks.isEmpty {
            throw RuleError("Add at least one port mapping or SOCKS port.")
        }
        let ports = mappings.flatMap { [$0.local, $0.remote] } + socks + reverseSocks
        if ports.contains(0) { throw RuleError("Ports must be in 1...65535.") }
        let locals = mappings.map(\.local) + socks
        if Set(locals).count != locals.count { throw RuleError("Local ports must be unique.") }
        if Set(reverseSocks).count != reverseSocks.count { throw RuleError("Reverse SOCKS ports must be unique.") }
        if let bind {
            guard Self.isIPv4(bind) else { throw RuleError("Bind address must be an IPv4 address.") }
            if locals.isEmpty { throw RuleError("A bind address requires a port mapping or local SOCKS port.") }
        }
        if let retry, retry > 100 { throw RuleError("Retry limit must be in 0...100.") }
        if let group, !Self.isValidGroup(group) {
            throw RuleError("Group must be 1 to 64 characters without leading or trailing spaces or control characters.")
        }
        if let agent, !SSHAgent.isValidPath(agent) {
            throw RuleError("SSH agent socket must be an absolute path without control characters.")
        }
    }

    /// The environment for this rule's ford commands: `base` with the rule's agent socket, if any.
    public func environment(base: [String: String]) -> [String: String] {
        SSHAgent.environment(base: base, socket: agent)
    }

    public static func isValidGroup(_ group: String) -> Bool {
        !group.isEmpty && group.count <= 64 && group == group.trimmingCharacters(in: .whitespaces)
            && !group.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    public static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 64
            && name.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isAlphabetic || isDigit($0) || "-_".unicodeScalars.contains($0)) }
    }

    public static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, !host.hasPrefix("-"), !host.hasPrefix("@"), !host.hasSuffix("@") else { return false }
        guard host.split(separator: "@", omittingEmptySubsequences: false).count <= 2 else { return false }
        return host.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || isDigit($0) || "-._@".unicodeScalars.contains($0))
        }
    }

    public static func isValidJump(_ jump: String) -> Bool {
        let parts = jump.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let host = String(parts[0])
        guard isValidHost(host), !(host.split(separator: "@").last?.hasPrefix("-") ?? false) else { return false }
        if parts.count == 2 {
            guard let port = UInt16(parts[1]), port > 0, parts[1].allSatisfy(\.isASCII) else { return false }
        }
        return true
    }

    public static func isIPv4(_ value: String) -> Bool {
        let octets = value.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { octet in
            !octet.isEmpty && octet.count <= 3 && octet.allSatisfy { $0.isASCII && $0.isNumber }
                && (octet.count == 1 || octet.first != "0") && Int(octet)! <= 255
        }
    }

    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { ("0"..."9").contains(scalar) }
}

public struct RuleError: Error, Equatable, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Parses the editor's whitespace- or comma-separated text fields.
public enum RuleText {
    public static func mappings(_ text: String) throws(RuleError) -> [PortMapping] {
        try tokens(text).map { token throws(RuleError) in
            let sides = token.split(separator: ":", omittingEmptySubsequences: false)
            guard sides.count <= 3 else {
                throw RuleError("Invalid mapping \"\(token)\"; use PORT, LOCAL:REMOTE, or LOCAL:HOST:REMOTE.")
            }
            let local = try port(String(sides[0]))
            let remote = sides.count >= 2 ? try port(String(sides[sides.count - 1])) : local
            guard sides.count == 3 else { return PortMapping(local: local, remote: remote) }
            let host = String(sides[1])
            guard PortMapping.isValidTarget(host) else {
                throw RuleError("Invalid target host \"\(host)\"; use a hostname or IPv4 address.")
            }
            return PortMapping(local: local, targetHost: host, remote: remote)
        }
    }

    public static func ports(_ text: String) throws(RuleError) -> [UInt16] {
        try tokens(text).map { token throws(RuleError) in try port(token) }
    }

    public static func format(_ mappings: [PortMapping]) -> String { mappings.map(\.argument).joined(separator: " ") }
    public static func format(_ ports: [UInt16]) -> String { ports.map(String.init).joined(separator: " ") }

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    private static func port(_ text: String) throws(RuleError) -> UInt16 {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }), let value = UInt16(text), value > 0 else {
            throw RuleError("Invalid port \"\(text)\"; ports must be decimal integers in 1...65535.")
        }
        return value
    }
}

/// Rules sharing a group label, in display order.
public struct RuleGroup: Identifiable, Sendable {
    /// `nil` for rules without a group.
    public let name: String?
    public let rules: [Rule]

    public var id: String { name.map { "group:\($0)" } ?? "ungrouped" }

    /// Groups sorted by name with ungrouped rules last; rules keep their saved order within a group.
    public static func grouping(_ rules: [Rule]) -> [RuleGroup] {
        var order: [String?] = []
        var members: [String?: [Rule]] = [:]
        for rule in rules {
            if members[rule.group] == nil { order.append(rule.group) }
            members[rule.group, default: []].append(rule)
        }
        let named = order.compactMap { $0 }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let keys: [String?] = named + (members[nil] == nil ? [] : [nil])
        return keys.map { RuleGroup(name: $0, rules: members[$0] ?? []) }
    }
}

public extension Rule {
    /// Rules a batch open should launch: those without an active session. Active sessions, including ones opened
    /// with different settings, are left alone rather than restarted.
    static func needingOpen(_ rules: [Rule], sessions: [Session]) -> [Rule] {
        rules.filter { $0.session(in: sessions)?.isActive != true }
    }

    /// Active sessions belonging to `rules`, for a batch close.
    static func activeSessions(of rules: [Rule], in sessions: [Session]) -> [Session] {
        rules.compactMap { rule in rule.session(in: sessions).flatMap { $0.isActive ? $0 : nil } }
    }
}
