import AppKit
import FordKit
import SwiftUI

struct RulesView: View {
    let model: AppModel
    @State private var selection: UUID?
    @State private var creating = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                let groups = model.groups
                ForEach(groups) { group in
                    let title = group.name ?? (groups.count == 1 ? "Rules" : "Ungrouped")
                    Section {
                        ForEach(group.rules) { rule in
                            SidebarRow(rule: rule, session: model.session(for: rule)).tag(rule.id)
                        }
                    } header: {
                        SidebarGroupHeader(model: model, title: title, rules: group.rules)
                    }
                }
            }
            .overlay {
                if model.rules.isEmpty && !creating {
                    Text("No rules").foregroundStyle(.secondary)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230)
            .toolbar {
                ToolbarItem {
                    Button(action: startNewRule) { Label("New Rule", systemImage: "plus") }
                        .help("New rule")
                }
            }
        } detail: {
            if creating {
                RuleEditor(model: model, original: nil) { saved in
                    creating = false
                    selection = saved?.id
                }
            } else if let rule = model.rules.first(where: { $0.id == selection }) {
                RuleEditor(model: model, original: rule) { saved in selection = saved?.id }
                    .id(rule)
            } else {
                ContentUnavailableView {
                    Label("No Rule Selected", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text("Select a rule, or create one to forward ports through SSH.")
                } actions: {
                    Button("New Rule", action: startNewRule).buttonStyle(.glassProminent)
                }
            }
        }
        .onChange(of: selection) { _, value in
            if value != nil { creating = false }
        }
        .onAppear(perform: consumeNewRuleRequest)
        .onChange(of: model.requestNewRule) { _, _ in consumeNewRuleRequest() }
    }

    private func startNewRule() {
        selection = nil
        creating = true
    }

    private func consumeNewRuleRequest() {
        guard model.requestNewRule else { return }
        model.requestNewRule = false
        startNewRule()
    }
}

private struct SidebarGroupHeader: View {
    let model: AppModel
    let title: String
    let rules: [Rule]

    var body: some View {
        HStack {
            Text(title).lineLimit(1)
            Spacer()
            if model.isBatchBusy(title) {
                ProgressView().controlSize(.mini)
            } else {
                Menu {
                    Button("Open All in \(title)", systemImage: "play.fill") {
                        Task { await model.openAll(rules, label: title) }
                    }
                    .disabled(!model.canOpenAny(rules))
                    Button("Close All in \(title)", systemImage: "stop.fill") {
                        Task { await model.closeAll(rules, label: title) }
                    }
                    .disabled(!model.canCloseAny(rules))
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Open or close every rule in \(title)")
            }
        }
    }
}

private struct SidebarRow: View {
    let rule: Rule
    let session: Session?

    var body: some View {
        HStack(spacing: Metrics.dotSpacing) {
            StatusDot(session: session)
            VStack(alignment: .leading, spacing: 1) {
                Text(rule.name).fontWeight(.medium).lineLimit(1)
                Text(routeLabel(host: rule.host, jump: rule.jump))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.vertical, 3)
    }
}

/// Which SSH agent a rule uses. Known agents are matched by socket path; any other path is custom.
private enum AgentChoice: Hashable {
    case inherit
    case known(String)
    case custom
}

/// Editable text form of a rule. Kept as text so partially typed values survive until Save validates them.
private struct Draft: Equatable {
    var name = ""
    var host = ""
    var jump = ""
    var ports = ""
    var socks = ""
    var reverseSocks = ""
    var bind = ""
    var retryEnabled = false
    var retry = 10
    var group = ""
    var agent = AgentChoice.inherit
    var agentPath = ""

    init() {}

    init(_ rule: Rule) {
        name = rule.name
        host = rule.host
        jump = rule.jump ?? ""
        ports = RuleText.format(rule.mappings)
        socks = RuleText.format(rule.socks)
        reverseSocks = RuleText.format(rule.reverseSocks)
        bind = rule.bind ?? ""
        retryEnabled = (rule.retry ?? 0) > 0
        retry = rule.retry.map(Int.init).flatMap { $0 > 0 ? $0 : nil } ?? 10
        group = rule.group ?? ""
        if let socket = rule.agent {
            agent = SSHAgent.known().contains { $0.path == socket } ? .known(socket) : .custom
            agentPath = agent == .custom ? socket : ""
        }
    }

    func rule(id: UUID) throws(RuleError) -> Rule {
        func optional(_ value: String) -> String? {
            let text = value.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        return Rule(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces),
            host: host.trimmingCharacters(in: .whitespaces),
            jump: optional(jump),
            mappings: try RuleText.mappings(ports),
            socks: try RuleText.ports(socks),
            reverseSocks: try RuleText.ports(reverseSocks),
            bind: optional(bind),
            retry: retryEnabled ? UInt32(retry) : nil,
            group: optional(group),
            agent: agentSocket
        )
    }

    /// The socket the rule will store; `nil` keeps the app's default agent.
    var agentSocket: String? {
        switch agent {
        case .inherit: nil
        case .known(let path): path
        case .custom:
            agentPath.trimmingCharacters(in: .whitespaces).isEmpty
                ? nil : SSHAgent.expand(agentPath.trimmingCharacters(in: .whitespaces))
        }
    }
}

private struct RuleEditor: View {
    let model: AppModel
    let original: Rule?
    /// Called with the saved rule, or `nil` after deletion or cancellation.
    let done: (Rule?) -> Void

    @State private var draft = Draft()
    @State private var error: String?
    @State private var logs: String?
    @State private var confirmingDelete = false

    private var isDirty: Bool { original.map { draft != Draft($0) } ?? true }

    var body: some View {
        Form {
            Section { summary }

            if let original, let issue = model.accessIssue, issue.ruleID == original.id {
                Section { AccessCard(model: model, issue: issue, detailed: true) }
            }

            Section {
                FormField(title: "Session name", text: $draft.name, prompt: "web")
                HostField(title: "SSH host", text: $draft.host, prompt: "devbox or user@example.com",
                          model: model, onPick: suggestName)
                HostField(title: "Jump host", text: $draft.jump, prompt: "Optional", model: model, allowsNone: true)
                PickerField(title: "Group", text: $draft.group, prompt: "Optional",
                            help: "Choose an existing group, or type a new one") {
                    Button("None") { draft.group = "" }.disabled(draft.group.isEmpty)
                    if !model.groupNames.isEmpty {
                        Divider()
                        ForEach(model.groupNames, id: \.self) { name in
                            Button {
                                draft.group = name
                            } label: {
                                if name == draft.group { Image(systemName: "checkmark") }
                                Text(name)
                            }
                        }
                    }
                }
                AgentField(choice: $draft.agent, defaultSocket: model.defaultAgentSocket)
                if draft.agent == .custom {
                    FormField(title: "Agent socket", text: $draft.agentPath, prompt: "/path/to/agent.sock")
                }
            } header: {
                Text("Connection")
            } footer: {
                agentFooter
            }

            Section {
                FormField(title: "Port mappings", text: $draft.ports, prompt: "3000 8080:80")
                FormField(title: "Local SOCKS", text: $draft.socks, prompt: "Optional")
                FormField(title: "Reverse SOCKS", text: $draft.reverseSocks, prompt: "Optional")
                FormField(title: "Bind address", text: $draft.bind, prompt: "127.0.0.1")
            } header: {
                Text("Forwarding")
            } footer: {
                Text("Use PORT, LOCAL:REMOTE, or LOCAL:HOST:REMOTE. Without HOST the target is 127.0.0.1 on the SSH "
                    + "host; HOST, such as 192.168.50.20, is reached from the SSH host. Listeners bind to 127.0.0.1 "
                    + "unless you enter another IPv4 address; 0.0.0.0 exposes them to your network.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Reconnect") {
                Toggle("Retry when SSH exits", isOn: $draft.retryEnabled.animation())
                if draft.retryEnabled {
                    LabeledContent("Retry limit") {
                        Stepper(value: $draft.retry, in: 1...100) {
                            Text("\(draft.retry)").monospacedDigit()
                        }
                    }
                }
            }

            if let original, let session = model.session(for: original) {
                SessionSection(model: model, rule: original, session: session, logs: $logs)
            }

            if let error {
                Section { Banner(message: error) { self.error = nil } }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(original?.name ?? "New Rule")
        .toolbar { toolbar }
        .onAppear {
            if let original { draft = Draft(original) }
            model.reloadSSHHosts()
        }
        .confirmationDialog("Delete “\(original?.name ?? "")”?", isPresented: $confirmingDelete) {
            Button("Delete Rule", role: .destructive, action: delete)
        } message: {
            Text("Only the saved rule is removed. A running session keeps running until you close it.")
        }
        .sheet(isPresented: Binding(get: { logs != nil }, set: { if !$0 { logs = nil } })) {
            LogsSheet(title: original?.name ?? "Session", text: logs ?? "") { logs = nil }
        }
    }

    /// Top card: identity, current state, and the primary open/close action.
    private var summary: some View {
        let session = original.flatMap { model.session(for: $0) }
        let active = session?.isActive == true
        return HStack(spacing: 14) {
            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.tint(.accentColor.opacity(0.2)), in: .circle)
            VStack(alignment: .leading, spacing: 3) {
                Text(draft.name.isEmpty ? "New Rule" : draft.name)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Text(draft.host.isEmpty ? "Choose an SSH host" :
                        routeLabel(host: draft.host, jump: draft.jump.isEmpty ? nil : draft.jump))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if let original {
                StateBadge(session: session)
                if model.isBusy(original) {
                    ProgressView().controlSize(.small).frame(width: 72)
                } else if let session, active {
                    Button("Close") { Task { await model.close(session) } }
                        .buttonStyle(.glass)
                        .disabled(session.state == "closing")
                        .frame(width: 72)
                } else {
                    Button("Open") { Task { await model.open(original) } }
                        .buttonStyle(.glassProminent)
                        .disabled(isDirty)
                        .help(isDirty ? "Save changes before opening" : "Open this rule as a ford session")
                        .frame(width: 72)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if original != nil {
            ToolbarItem {
                Button { confirmingDelete = true } label: { Label("Delete", systemImage: "trash") }
                    .help("Delete the saved rule. A running session is not closed.")
            }
        } else {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { done(nil) }
            }
        }
        ToolbarSpacer(.fixed)
        ToolbarItem(placement: .confirmationAction) {
            Button("Save", action: save)
                .buttonStyle(.glassProminent)
                .keyboardShortcut("s")
                .disabled(!isDirty)
        }
    }

    /// Fills an empty session name from the picked alias, keeping only characters ford accepts in names.
    /// Explains the agent choice, and warns when the chosen socket does not exist right now.
    @ViewBuilder private var agentFooter: some View {
        if let socket = draft.agentSocket, !SSHAgent.isSocket(socket) {
            Label("No agent socket at \(socket). Start the agent before opening this rule.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        } else {
            Text("Choose the agent that holds this host's key, such as Secretive. Apps opened from Finder do not "
                + "read ~/.zshrc, so Default is the agent macOS provides. IdentityAgent in ~/.ssh/config takes "
                + "precedence. Running sessions keep the agent they were opened with.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func suggestName(_ host: SSHHost) {
        guard draft.name.isEmpty else { return }
        let name = String(host.alias.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" }
            .prefix(64))
        if Rule.isValidName(name), !model.rules.contains(where: { $0.name == name }) { draft.name = name }
    }

    private func save() {
        do {
            let rule = try draft.rule(id: original?.id ?? UUID())
            try model.save(rule)
            error = nil
            done(rule)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() {
        guard let original else { return }
        do {
            try model.delete(original)
            done(nil)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Text field with a menu of aliases from ~/.ssh/config. Typing any host remains possible.
private struct HostField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let model: AppModel
    var allowsNone = false
    var onPick: (SSHHost) -> Void = { _ in }

    var body: some View {
        PickerField(title: title, text: $text, prompt: prompt, help: "Choose a host from ~/.ssh/config") {
            if allowsNone {
                Button("None") { text = "" }.disabled(text.isEmpty)
                Divider()
            }
            Section("~/.ssh/config") {
                if let error = model.sshConfigError {
                    Text(error)
                } else if model.sshHosts.isEmpty {
                    Text("No Host aliases found")
                }
                ForEach(model.sshHosts) { host in
                    Button {
                        text = host.alias
                        onPick(host)
                    } label: {
                        if host.alias == text { Image(systemName: "checkmark") }
                        Text(host.alias)
                        if let detail = host.detail { Text(detail) }
                    }
                }
            }
            Divider()
            Button("Reload SSH Config") { model.reloadSSHHosts() }
        }
    }
}

/// The rule's SSH agent, shown as a value with a menu in the shared accessory column.
private struct AgentField: View {
    @Binding var choice: AgentChoice
    let defaultSocket: String?

    var body: some View {
        let agents = SSHAgent.known()
        LabeledContent("SSH agent") {
            HStack(spacing: 6) {
                Text(title(agents))
                    .foregroundStyle(choice == .inherit ? .secondary : .primary)
                    .help(help(agents))
                Menu {
                    item("Default", .inherit)
                    Divider()
                    ForEach(agents) { agent in
                        item(SSHAgent.isSocket(agent.path) ? agent.name : "\(agent.name) (not running)",
                             .known(agent.path))
                    }
                    Divider()
                    item("Custom Socket…", .custom)
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .frame(width: Metrics.fieldAccessory)
                .help("Choose the SSH agent for this rule")
            }
        }
    }

    private func item(_ title: String, _ value: AgentChoice) -> some View {
        Button {
            choice = value
        } label: {
            if choice == value { Image(systemName: "checkmark") }
            Text(title)
        }
    }

    private func title(_ agents: [SSHAgent.Known]) -> String {
        switch choice {
        case .inherit: "Default"
        case .known(let path): agents.first { $0.path == path }?.name ?? path
        case .custom: "Custom socket"
        }
    }

    private func help(_ agents: [SSHAgent.Known]) -> String {
        switch choice {
        case .inherit: "SSH_AUTH_SOCK from macOS: \(defaultSocket ?? "not set")"
        case .known(let path): path
        case .custom: "A socket path you enter below"
        }
    }
}

/// Labeled text field with a trailing suggestion menu in the shared accessory column.
private struct PickerField<Items: View>: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let help: String
    @ViewBuilder let items: Items

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: $text, prompt: Text(prompt))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                Menu {
                    items
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .menuIndicator(.hidden)
                .frame(width: Metrics.fieldAccessory)
                .help(help)
            }
        }
    }
}

/// Labeled text field with an empty accessory column, matching `HostField`'s value edge.
private struct FormField: View {
    let title: String
    @Binding var text: String
    let prompt: String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: $text, prompt: Text(prompt))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                Color.clear.frame(width: Metrics.fieldAccessory, height: 1)
            }
        }
    }
}

private struct SessionSection: View {
    let model: AppModel
    let rule: Rule
    let session: Session
    @Binding var logs: String?

    var body: some View {
        Section {
            LabeledContent("State") {
                Text(StateStyle.detail(session))
                    .foregroundStyle(session.state == "failed" ? .red : .secondary)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
            LabeledContent("Session ID") {
                Text(session.id)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            LabeledContent("Target", value: session.target)
            if session.isActive && !session.matches(rule) {
                Label("This session was opened with different settings. Close and reopen it to apply the rule.",
                      systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if let message = model.ruleErrors[rule.id] {
                Banner(message: message) { model.clearError(for: rule) }
            }
        } header: {
            HStack {
                Text(session.isActive ? "Session" : "Last Session")
                Spacer()
                Button("Show Logs") { Task { logs = await model.logs(for: session) } }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
    }
}

private struct LogsSheet: View {
    let title: String
    let text: String
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SSH Diagnostics").font(.headline)
                    Text(title).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .buttonStyle(.glass)
                .disabled(text.isEmpty)
            }
            ForEach(SSHHints.hints(for: text), id: \.self) { hint in
                Label(hint, systemImage: "lightbulb")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                Text(text.isEmpty ? "No log output." : text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .defaultScrollAnchor(.bottom)
            .card()
            HStack {
                Spacer()
                Button("Done", action: dismiss)
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 680, height: 460)
    }
}
