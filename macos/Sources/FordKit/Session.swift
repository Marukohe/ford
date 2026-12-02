import Foundation

/// A session as reported by `ford list --json`. Only fields the app displays are decoded; unknown fields are ignored
/// so newer ford releases remain readable.
public struct Session: Decodable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String?
    public let host: String
    public let jump: String?
    public let retry: UInt32?
    public let retryCount: UInt32?
    public let retryAt: UInt64?
    public let mappings: [PortMapping]
    public let bind: String?
    public let socks: [UInt16]?
    public let reverseSocks: [UInt16]?
    public let state: String
    public let createdAt: UInt64
    public let error: String?
    public let cleanupComplete: Bool
    public let forwarding: String
    public let target: String

    public var isTerminal: Bool { (state == "closed" || state == "failed") && cleanupComplete }
    public var isActive: Bool { !isTerminal }
    public var shortID: String { String(id.prefix(12)) }

    /// Human description of the lifecycle state. `running` means only that the SSH process is alive.
    public var stateDetail: String {
        switch state {
        case "running": "running (SSH process alive; forwarding \(forwarding))"
        case "retrying": "retrying (attempt \(retryCount ?? 0) of \(retry ?? 0); no SSH process)"
        case "unreachable": "unreachable (supervisor did not answer; live state unknown)"
        default: state
        }
    }

    public var mappingSummary: String {
        let prefix = bind.map { $0 == "127.0.0.1" ? "" : "\($0) " } ?? ""
        let parts = mappings.map(\.argument) + (socks ?? []).map { "socks:\($0)" }
            + (reverseSocks ?? []).map { "reverse-socks:\($0)" }
        return prefix + parts.joined(separator: " ")
    }

    /// Whether this session was opened with exactly the configuration of `rule`.
    public func matches(_ rule: Rule) -> Bool {
        name == rule.name && host == rule.host && jump == rule.jump && mappings == rule.mappings
            && (socks ?? []) == rule.socks && (reverseSocks ?? []) == rule.reverseSocks
            && (bind ?? "127.0.0.1") == (rule.bind ?? "127.0.0.1") && (retry ?? 0) == (rule.retry ?? 0)
    }

    public static func decodeList(_ data: Data) throws -> [Session] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode([Session].self, from: data)
    }
}

public extension Rule {
    /// The session to display for this rule: an active session with the rule's name if one exists, otherwise the most
    /// recent completed one. Active session names are unique, so at most one active session can match.
    func session(in sessions: [Session]) -> Session? {
        let named = sessions.filter { $0.name == name }
        return named.first(where: \.isActive) ?? named.max(by: { $0.createdAt < $1.createdAt })
    }
}
