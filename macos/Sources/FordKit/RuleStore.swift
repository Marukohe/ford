import Foundation

/// Persists desktop rules as JSON. Rules are templates only; live session state always comes from `ford list`.
public struct RuleStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// `~/Library/Application Support/ford/rules.json`
    public static func standard() throws -> RuleStore {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return RuleStore(url: support.appending(path: "ford/rules.json"))
    }

    public func load() throws -> [Rule] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let file = try JSONDecoder().decode(RuleFile.self, from: Data(contentsOf: url))
        guard file.schema == RuleFile.currentSchema else {
            throw CLIError("Unsupported rules file schema \(file.schema) in \(url.path)")
        }
        return file.rules
    }

    /// Writes a private file atomically (temporary file plus rename) so readers never see partial JSON.
    public func save(_ rules: [Rule]) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(RuleFile(schema: RuleFile.currentSchema, rules: rules))
        let temporary = directory.appending(path: ".rules.\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(
            atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw CLIError("Cannot write \(temporary.path)") }
        do {
            if rename(temporary.path, url.path) != 0 {
                throw CLIError("Cannot replace \(url.path): \(String(cString: strerror(errno)))")
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}

private struct RuleFile: Codable {
    static let currentSchema = 1
    let schema: Int
    let rules: [Rule]
}
