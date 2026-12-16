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

    /// Files ssh needs from another app's container that macOS does not let ford read. Shown as a permission request.
    struct AccessIssue: Equatable {
        let ruleID: UUID
        let ruleName: String
        let owner: String
        let files: [String]
        var state: AccessState
        /// Set when Try Again, or a reopen, finds the same problem.
        var retried = false
        /// Set when resetting ford's permissions failed.
        var resetError: String?
    }

    enum AccessState: Equatable {
        /// ford lacks Full Disk Access. The files were not opened, so macOS records no refusal for this attempt.
        case needsFullDiskAccess
        /// ford has Full Disk Access, yet the files stay blocked: macOS keeps a refusal recorded before the grant.
        case refusedEarlier
        /// ford reset its permissions and waits for the user to allow it again and reopen it. Nothing is opened.
        case resetDone
        /// Full Disk Access could not be checked, and the files are blocked.
        case blocked
    }

    private(set) var accessIssue: AccessIssue?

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
        let pendingRule = takeRuleToOpenAfterReopen()
        poller = Task { [weak self] in
            if let pendingRule { await self?.openAfterReopen(pendingRule) }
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
        let files = await containerFiles(for: rule)
        if let first = files.first, let state = await Self.accessState(files) {
            let owner = ContainerAccess.owner(of: first, home: Self.home) ?? "another app"
            accessIssue = AccessIssue(ruleID: rule.id, ruleName: rule.name, owner: owner, files: files, state: state)
            ruleErrors[rule.id] = "ford needs permission to read \(owner) data that ssh uses. See Allow Access."
            return false
        }
        if accessIssue?.ruleID == rule.id { accessIssue = nil }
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

    private static let home = FileManager.default.homeDirectoryForCurrentUser

    /// Container files named by the SSH configuration for the rule's host and jump host. They are not opened here.
    /// If `ssh -G` itself fails, nothing is reported here and ford shows ssh's own error.
    private func containerFiles(for rule: Rule) async -> [String] {
        let ssh = URL(fileURLWithPath: "/usr/bin/ssh")
        let environment = rule.environment(base: ProcessInfo.processInfo.environment)
        var queries = [ContainerAccess.sshConfigArguments(host: rule.host)]
        if let jump = rule.jump { queries.append(ContainerAccess.sshConfigArguments(host: jump, isJump: true)) }
        var files: [String] = []
        for arguments in queries {
            guard let result = try? await Subprocess.run(ssh, arguments, environment: environment, timeout: 10),
                  result.succeeded
            else { continue }
            for file in ContainerAccess.protectedFiles(sshConfig: result.stdout, home: Self.home)
            where !files.contains(file) {
                files.append(file)
            }
        }
        return files
    }

    /// Why ssh could not read `files`, or `nil` when it can.
    ///
    /// Without Full Disk Access the files are not opened: without a Developer ID signature macOS does not ask, so an attempt would
    /// only record a refusal, and a recorded refusal keeps blocking ford after Full Disk Access is switched on. Runs
    /// off the main thread.
    private nonisolated static func accessState(_ files: [String]) async -> AccessState? {
        await Task.detached { () -> AccessState? in
            switch ContainerAccess.hasFullDiskAccess() {
            case false: .needsFullDiskAccess
            case true: files.allSatisfy(ContainerAccess.canRead) ? nil : .refusedEarlier
            case nil: files.allSatisfy(ContainerAccess.canRead) ? nil : .blocked
            }
        }.value
    }

    /// Checks again, and opens the rule once ssh can read its files.
    func retryAccess() async {
        guard let issue = accessIssue, issue.state != .resetDone else { return }
        if let state = await Self.accessState(issue.files) {
            guard accessIssue?.ruleID == issue.ruleID else { return }
            accessIssue?.state = state
            accessIssue?.retried = true
        } else {
            accessIssue = nil
            if let rule = rules.first(where: { $0.id == issue.ruleID }) { await open(rule) }
        }
    }

    /// Clears macOS's privacy decisions for ford, including the recorded refusal. Full Disk Access must then be
    /// switched on again, and ford reopened.
    func resetPermissions() async {
        guard let issue = accessIssue, let bundleID = Bundle.main.bundleIdentifier else { return }
        let tccutil = URL(fileURLWithPath: "/usr/bin/tccutil")
        var failure: String?
        do {
            let result = try await Subprocess.run(tccutil, ["reset", "All", bundleID], timeout: 10)
            if !result.succeeded {
                let text = (result.stderr + result.stdout).trimmingCharacters(in: .whitespacesAndNewlines)
                failure = text.isEmpty ? "tccutil exited with status \(result.status)" : text
            }
        } catch {
            failure = error.localizedDescription
        }
        guard accessIssue?.ruleID == issue.ruleID else { return }
        if let failure {
            accessIssue?.resetError = failure
        } else {
            accessIssue?.state = .resetDone
            accessIssue?.retried = false
            accessIssue?.resetError = nil
        }
    }

    private static let reopenRuleKey = "openRuleAfterReopen"

    /// Quits and starts ford again so permission changes apply, then opens the rule once more.
    func reopenForAccess() {
        guard let issue = accessIssue else { return }
        UserDefaults.standard.set(issue.ruleID.uuidString, forKey: Self.reopenRuleKey)
        Relaunch.start { error in
            UserDefaults.standard.removeObject(forKey: Self.reopenRuleKey)
            self.actionError = "Could not reopen ford: \(error.localizedDescription) Quit ford and open it again."
        }
    }

    /// The rule a reopen for access left to retry. Read once, so a failure does not repeat on every launch.
    private func takeRuleToOpenAfterReopen() -> UUID? {
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: Self.reopenRuleKey) }
        return defaults.string(forKey: Self.reopenRuleKey).flatMap(UUID.init(uuidString:))
    }

    private func openAfterReopen(_ id: UUID) async {
        await refresh()
        guard let rule = rules.first(where: { $0.id == id }), session(for: rule) == nil else { return }
        await open(rule)
        if accessIssue?.ruleID == id { accessIssue?.retried = true }
    }

    /// Updates the request quietly, for example after access was granted while the menu was closed.
    func recheckAccess() async {
        guard let issue = accessIssue, issue.state != .resetDone else { return }
        let state = await Self.accessState(issue.files)
        guard accessIssue?.ruleID == issue.ruleID, accessIssue?.state != .resetDone else { return }
        if let state {
            accessIssue?.state = state
        } else {
            accessIssue = nil
            ruleErrors[issue.ruleID] = nil
        }
    }

    func dismissAccessIssue() { accessIssue = nil }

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
