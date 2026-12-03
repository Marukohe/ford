import FordKit
import SwiftUI

struct SettingsView: View {
    let model: AppModel
    @State private var choice = Choice.system
    @State private var customPath = ""

    private enum Choice: Hashable {
        case system
        case detected(String)
        case custom
    }

    var body: some View {
        Form {
            Section {
                Picker("Agent", selection: $choice) {
                    Text("macOS default").tag(Choice.system)
                    ForEach(model.detectedAgents) { agent in
                        Text(agent.name).tag(Choice.detected(agent.path))
                    }
                    Text("Custom socket").tag(Choice.custom)
                }
                if choice == .custom {
                    LabeledContent("Socket path") {
                        TextField("Socket path", text: $customPath,
                                  prompt: Text("~/Library/…/socket.ssh"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .onSubmit(apply)
                    }
                }
                LabeledContent("SSH_AUTH_SOCK") {
                    Text(effectivePath ?? "not set")
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 320, alignment: .trailing)
                        .help(effectivePath ?? "")
                }
                LabeledContent("Status") { status }
            } header: {
                Text("SSH Agent")
            } footer: {
                Text("""
                    Apps opened from Finder do not read ~/.zshrc. If your terminal exports SSH_AUTH_SOCK, for example \
                    for Secretive, choose the same agent here so ssh can use those keys and the agent can ask for \
                    Touch ID. IdentityAgent in ~/.ssh/config still takes precedence. Applies to sessions opened \
                    after the change; running sessions keep their agent.
                    """)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear(perform: load)
        .onChange(of: choice) { _, _ in apply() }
    }

    /// The socket ford will receive: the chosen one, or the one macOS gave the app.
    private var effectivePath: String? {
        model.agentSocket ?? ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"]
    }

    @ViewBuilder private var status: some View {
        if choice == .custom && customPath.trimmingCharacters(in: .whitespaces).isEmpty {
            Text("Enter a socket path").foregroundStyle(.secondary)
        } else if let path = effectivePath, SSHAgent.isSocket(path) {
            Label("Socket found", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Label("No socket at this path", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func load() {
        model.reloadAgents()
        guard let socket = model.agentSocket else {
            choice = .system
            return
        }
        if model.detectedAgents.contains(where: { $0.path == socket }) {
            choice = .detected(socket)
        } else {
            choice = .custom
            customPath = socket
        }
    }

    private func apply() {
        switch choice {
        case .system: model.chooseAgent(nil)
        case .detected(let path): model.chooseAgent(path)
        case .custom:
            let path = customPath.trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { model.chooseAgent(path) }
        }
    }
}
