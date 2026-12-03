import FordKit
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    private(set) var rules: [Rule] = []
    private(set) var sessions: [Session] = []
    private(set) var version: String?
    /// Set when `ford list` itself fails; sessions then show the last successful observation.
    private(set) var listError: String?
    var actionError: String?
    /// Set by the menu's New Rule button; the rules window consumes it and starts a new draft.
    var requestNewRule = false
    private(set) var busy: Set<String> = []
    /// Failure text from each rule's last open or close attempt, shown beside the rule.
    private(set) var ruleErrors: [UUID: String] = [:]
    /// Aliases from ~/.ssh/config, read-only. Refreshed whenever the rule editor appears.
    private(set) var sshHosts: [SSHHost] = []
    private(set) var sshConfigError: String?

    private let locatedCLI: FordCLI?
    private let store: RuleStore?

    /// ford with the environment the app was given; per-rule commands use `cli(for:)`.
    var cli: FordCLI? { locatedCLI }

    /// ford with the rule's SSH agent applied, so the supervisor and ssh inherit it.
    private func cli(for rule: Rule) -> FordCLI? {
        locatedCLI.map { located in
            FordCLI(executable: located.executable,
                    environment: rule.environment(base: ProcessInfo.processInfo.environment))
        }
    }

    /// The SSH_AUTH_SOCK macOS gave the app, used by rules without their own agent.
    var defaultAgentSocket: String? { ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] }

    private var storeError: String?
    private var poller: Task<Void, Never>?

    init() {
        locatedCLI = FordCLI.locate()
        do {
            let store = try RuleStore.standard()
            self.store = store
            do {
                rules = try store.load()
            } catch {
                // Keep the store unusable so a later save cannot overwrite rules that failed to load.
                storeError = "Cannot load \(store.url.path): \(error.localizedDescription)"
            }
        } catch {
            store = nil
            storeError = "Cannot locate the rules directory: \(error.localizedDescription)"
        }
        actionError = storeError
        migrateAppWideAgent()
        poller = Task { [weak self] in
            if let cli = self?.cli { self?.version = try? await cli.version() }
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Version 0.5.1 stored one agent for the whole app. Copy it to rules without an agent so they keep working,
    /// then forget it. If the rules cannot be saved, the setting stays for the next launch.
    private func migrateAppWideAgent() {
        let defaults = UserDefaults.standard
        let keys = ["sshAgentSocket", "sshAgentChosen"]
        guard storeError == nil else { return }
        if let socket = defaults.string(forKey: keys[0]), !socket.isEmpty {
            let updated = rules.map { rule in
                var rule = rule
                if rule.agent == nil { rule.agent = socket }
                return rule
            }
            do {
                if updated != rules { try persist(updated) }
            } catch {
                actionError = "Cannot move the SSH agent setting to rules: \(error.localizedDescription)"
                return
            }
        }
        keys.forEach(defaults.removeObject(forKey:))
    }

    func reloadSSHHosts() {
        let file = SSHConfig.userConfig()
        do {
            sshHosts = try SSHConfig.hosts(in: file)
            sshConfigError = nil
        } catch {
            sshConfigError = "Cannot read \(file.path): \(error.localizedDescription)"
        }
    }

    var activeSessions: [Session] { sessions.filter(\.isActive) }

    var groups: [RuleGroup] { RuleGroup.grouping(rules) }
    var groupNames: [String] { groups.compactMap(\.name) }

    /// Active sessions whose names do not belong to a saved rule, such as sessions opened in a terminal.
    var otherSessions: [Session] {
        let names = Set(rules.map(\.name))
        return activeSessions.filter { session in session.name.map { !names.contains($0) } ?? true }
    }

    func session(for rule: Rule) -> Session? { rule.session(in: sessions) }

    func refresh() async {
        guard let cli else {
            listError = "ford executable not found. Install ford or set FORD_BIN to its absolute path."
            return
        }
        do {
            sessions = try await cli.list()
            listError = nil
        } catch {
            listError = "ford list failed: \(error.localizedDescription)"
        }
    }

    func open(_ rule: Rule) async {
        actionError = nil
        _ = await launch(rule)
        await refresh()
    }

    func close(_ session: Session) async {
        actionError = nil
        _ = await shutdown(session)
        await refresh()
    }

    /// Opens each rule without an active session, one at a time, and summarizes failures. Running sessions are not
    /// restarted, even when their settings differ from the saved rule.
    func openAll(_ rules: [Rule], label: String) async {
        await batch(label, verb: "opened") {
            let pending = Rule.needingOpen(rules, sessions: self.sessions)
            var failed: [String] = []
            for rule in pending {
                if await !self.launch(rule) { failed.append(rule.name) }
            }
            return (pending.count, failed)
        }
    }

    /// Closes the active sessions of `rules`; ford confirms each SSH exit before reporting success.
    func closeAll(_ rules: [Rule], label: String) async {
        await batch(label, verb: "closed") {
            let active = Rule.activeSessions(of: rules, in: self.sessions)
            var failed: [String] = []
            for session in active {
                if await !self.shutdown(session) { failed.append(session.name ?? session.shortID) }
            }
            return (active.count, failed)
        }
    }

    func clearError(for rule: Rule) { ruleErrors[rule.id] = nil }

    func isBatchBusy(_ label: String) -> Bool { busy.contains("batch:\(label)") }

    func canOpenAny(_ rules: [Rule]) -> Bool { !Rule.needingOpen(rules, sessions: sessions).isEmpty }
    func canCloseAny(_ rules: [Rule]) -> Bool { !Rule.activeSessions(of: rules, in: sessions).isEmpty }

    private func batch(
        _ label: String, verb: String, _ work: () async -> (attempted: Int, failed: [String])
    ) async {
        let key = "batch:\(label)"
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        actionError = nil
        await refresh()
        let (attempted, failed) = await work()
        if !failed.isEmpty {
            actionError = "\(label): \(verb) \(attempted - failed.count) of \(attempted); failed: "
                + failed.joined(separator: ", ")
        }
        await refresh()
    }

    /// Runs `ford open` for one rule and records its outcome beside the rule.
    private func launch(_ rule: Rule) async -> Bool {
        guard let cli = cli(for: rule) else { return false }
        do {
            try rule.validate()
        } catch {
            ruleErrors[rule.id] = error.message
            return false
        }
        if let socket = rule.agent, !SSHAgent.isSocket(socket) {
            ruleErrors[rule.id] = "SSH agent socket not found: \(socket). Start the agent (for example Secretive) "
                + "or choose another agent in this rule."
            return false
        }
        let key = rule.id.uuidString
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            let result = try await cli.open(rule)
            ruleErrors[rule.id] = result.succeeded ? nil : Self.withHints(result.failureMessage)
            return result.succeeded
        } catch {
            ruleErrors[rule.id] = error.localizedDescription
            return false
        }
    }

    /// Runs `ford close` for one session; errors go beside its rule, or to the banner for other sessions.
    private func shutdown(_ session: Session) async -> Bool {
        guard let cli else { return false }
        busy.insert(session.id)
        defer { busy.remove(session.id) }
        let rule = rules.first { $0.name == session.name }
        var message: String?
        do {
            let result = try await cli.close(id: session.id)
            message = result.succeeded ? nil : result.failureMessage
        } catch {
            message = error.localizedDescription
        }
        if let rule {
            ruleErrors[rule.id] = message
        } else if let message {
            actionError = "\(session.name ?? session.shortID): \(message)"
        }
        return message == nil
    }

    /// ford's message unchanged, followed by explanations for app-specific causes.
    private static func withHints(_ message: String) -> String {
        ([message] + SSHHints.hints(for: message)).joined(separator: "\n\n")
    }

    func logs(for session: Session) async -> String {
        guard let cli else { return "" }
        do {
            let result = try await cli.logs(id: session.id)
            return result.succeeded ? result.stdout : result.failureMessage
        } catch {
            return error.localizedDescription
        }
    }

    func isBusy(_ rule: Rule) -> Bool {
        busy.contains(rule.id.uuidString) || session(for: rule).map { busy.contains($0.id) } ?? false
    }

    func isBusy(_ session: Session) -> Bool { busy.contains(session.id) }

    /// Inserts or replaces a rule after validation. Rule names must be unique because they identify sessions.
    func save(_ rule: Rule) throws {
        try rule.validate()
        if rules.contains(where: { $0.name == rule.name && $0.id != rule.id }) {
            throw RuleError("Another rule already uses the name \"\(rule.name)\".")
        }
        var updated = rules
        if let index = updated.firstIndex(where: { $0.id == rule.id }) {
            updated[index] = rule
        } else {
            updated.append(rule)
        }
        try persist(updated)
    }

    /// Deletes the saved rule only; a running session keeps running and appears under other sessions.
    func delete(_ rule: Rule) throws {
        try persist(rules.filter { $0.id != rule.id })
        ruleErrors[rule.id] = nil
    }

    private func persist(_ updated: [Rule]) throws {
        guard let store, storeError == nil else { throw CLIError(storeError ?? "Rules storage is unavailable.") }
        try store.save(updated)
        rules = updated
    }
}
