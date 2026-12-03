import AppKit
import FordKit
import SwiftUI

struct MenuContent: View {
    let model: AppModel
    let updater: Updater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            UpdateCard(updater: updater)

            if let issue = model.accessIssue {
                AccessCard(model: model, issue: issue)
            }

            if let error = model.listError {
                Banner(message: error)
            } else if let error = model.actionError {
                Banner(message: error) { model.actionError = nil }
            }

            if model.rules.isEmpty && model.otherSessions.isEmpty {
                emptyState
            } else if model.rules.count + model.otherSessions.count > Metrics.maxMenuRows {
                ScrollView { rows }
                    .scrollIndicators(.automatic)
                    .frame(height: Metrics.menuScrollHeight)
            } else {
                rows
            }

            footer
        }
        .padding(14)
        .frame(width: 380)
        .task { await model.recheckAccess() }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.rules.isEmpty {
                emptyState
            } else {
                let groups = model.groups
                ForEach(groups) { group in
                    let title = group.name ?? (groups.count == 1 ? "Rules" : "Ungrouped")
                    // A lone ungrouped list is already covered by the header's Open All and Close All.
                    section(title, batch: groups.count == 1 && group.name == nil ? nil : group.rules) {
                        ForEach(group.rules) { RuleRow(model: model, rule: $0) }
                    }
                }
            }
            if !model.otherSessions.isEmpty {
                section("Other Sessions") {
                    ForEach(model.otherSessions) { SessionRow(model: model, session: $0) }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.filled.connected.trianglepath.dotted")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 34, height: 34)
                .glassEffect(.regular.tint(.accentColor.opacity(0.2)), in: .circle)
            VStack(alignment: .leading, spacing: 1) {
                Text("ford").font(.headline)
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    if model.isBatchBusy(Self.allLabel) {
                        ProgressView().controlSize(.small).frame(width: 34, height: 34)
                    } else {
                        circleButton("play.fill", help: "Open all rules that are not running",
                                     disabled: !model.canOpenAny(model.rules)) {
                            await model.openAll(model.rules, label: Self.allLabel)
                        }
                        circleButton("stop.fill", help: "Close all sessions opened from rules",
                                     disabled: !model.canCloseAny(model.rules)) {
                            await model.closeAll(model.rules, label: Self.allLabel)
                        }
                    }
                    circleButton("arrow.clockwise", help: "Refresh session state", disabled: false) {
                        await model.refresh()
                    }
                }
            }
        }
    }

    private static let allLabel = "All rules"

    private func circleButton(
        _ symbol: String, help: String, disabled: Bool, action: @escaping () async -> Void
    ) -> some View {
        Button {
            Task { await action() }
        } label: {
            Image(systemName: symbol).frame(width: 16, height: 16)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .disabled(disabled)
        .help(help)
    }

    private var summary: String {
        let active = model.activeSessions.count
        var parts = ["\(active) active", "\(model.rules.count) \(model.rules.count == 1 ? "rule" : "rules")"]
        if let version = model.version { parts.append(version.replacingOccurrences(of: "ford ", with: "v")) }
        return parts.joined(separator: " · ")
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.left.arrow.right.circle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text("No rules yet").font(.headline)
            Text("Save a host and ports once, then switch the tunnel on from here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("New Rule") { showRules(newRule: true) }
                .buttonStyle(.glassProminent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .card()
    }

    /// Section with an uppercase title. With `batch`, the header shows an active count and group open/close
    /// buttons aligned over the rows' switch column.
    private func section(_ title: String, batch: [Rule]? = nil, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.6)
                    .lineLimit(1)
                if let batch {
                    let active = Rule.activeSessions(of: batch, in: model.sessions).count
                    Text("\(active)/\(batch.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    Spacer()
                    GroupActions(model: model, rules: batch, label: title)
                        .frame(width: Metrics.control, alignment: .trailing)
                }
            }
            .padding(.horizontal, 12)
            VStack(spacing: 6) { rows() }
        }
    }

    private var footer: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showRules(newRule: false)
                } label: {
                    Label("Manage Rules…", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.glass)
                if updater.isSupported {
                    Button {
                        Task { await updater.check(userInitiated: true) }
                    } label: {
                        if updater.phase == .checking {
                            ProgressView().controlSize(.mini).frame(width: 16, height: 16)
                        } else {
                            Image(systemName: "arrow.down.circle").frame(width: 16, height: 16)
                        }
                    }
                    .buttonStyle(.glass)
                    .disabled(updater.isBusy)
                    .help("Check for Updates")
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .buttonStyle(.glass)
                    .keyboardShortcut("q")
                    .help("Quit the menu bar app. Sessions keep running; close them here or with ford close.")
            }
        }
    }

    private func showRules(newRule: Bool) {
        if newRule { model.requestNewRule = true }
        openWindow(id: "rules")
        NSApp.activate()
    }
}

/// Compact open-all and close-all buttons for one group.
/// Update offer and progress, shown below the header only when there is something to say.
private struct UpdateCard: View {
    let updater: Updater
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch updater.phase {
        case .idle, .checking:
            EmptyView()
        case .upToDate:
            HStack(spacing: 8) {
                Label("ford \(updater.current ?? "") is up to date", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
                Spacer()
                dismissButton
            }
            .padding(10)
            .card()
        case .available(let release):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("ford \(release.version) is available", systemImage: "arrow.down.circle.fill")
                        .font(.callout.weight(.semibold))
                    Spacer()
                    dismissButton
                }
                Text("You have \(updater.current ?? "an older version"). ford restarts after updating; "
                    + "running sessions keep running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Update and Restart") { Task { await updater.install(release) } }
                        .buttonStyle(.glassProminent)
                    Button("Release Notes") { openURL(updater.releaseNotesURL(release)) }
                        .buttonStyle(.glass)
                }
                .controlSize(.small)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        case .installing(let message):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(.callout)
                Spacer()
            }
            .padding(10)
            .card()
        case .failed(let message):
            Banner(message: message) { updater.dismiss() }
        }
    }

    private var dismissButton: some View {
        Button { updater.dismiss() } label: { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Dismiss")
    }
}

private struct GroupActions: View {
    let model: AppModel
    let rules: [Rule]
    let label: String

    var body: some View {
        if model.isBatchBusy(label) {
            ProgressView().controlSize(.mini)
        } else {
            HStack(spacing: 10) {
                icon("play.circle.fill", enabled: model.canOpenAny(rules), help: "Open all rules in \(label)") {
                    await model.openAll(rules, label: label)
                }
                icon("stop.circle.fill", enabled: model.canCloseAny(rules), help: "Close all sessions in \(label)") {
                    await model.closeAll(rules, label: label)
                }
            }
        }
    }

    /// Borderless icon button; dimmed explicitly because a custom foreground style hides the default disabled look.
    private func icon(_ symbol: String, enabled: Bool, help: String, action: @escaping () async -> Void)
        -> some View
    {
        Button {
            Task { await action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .opacity(enabled ? 1 : 0.35)
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(help)
    }
}

/// Card shared by rule and session rows: status dot, title, details, and a fixed-width trailing control.
private struct RowCard<Details: View, Control: View>: View {
    let session: Session?
    let title: String
    let route: String
    @ViewBuilder let details: Details
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: Metrics.dotSpacing) {
                    StatusDot(session: session)
                    Text(title).font(.body.weight(.semibold)).lineLimit(1)
                    Text(route)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                VStack(alignment: .leading, spacing: 5) { details }
                    .padding(.leading, Metrics.textInset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control.frame(width: Metrics.control, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .card()
    }
}

private struct RuleRow: View {
    let model: AppModel
    let rule: Rule

    var body: some View {
        let session = model.session(for: rule)
        let active = session?.isActive == true
        RowCard(session: session, title: rule.name, route: routeLabel(host: rule.host, jump: rule.jump)) {
            PortChips(mappings: rule.mappings, socks: rule.socks, reverseSocks: rule.reverseSocks, bind: rule.bind)
            Text(StateStyle.detail(session))
                .font(.caption2)
                .foregroundStyle(session?.state == "failed" && !active ? .red : .secondary)
                .lineLimit(2)
            if let error = model.ruleErrors[rule.id] {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(3)
                    .textSelection(.enabled)
            }
            if let session, active, !session.matches(rule) {
                Label("Running with different settings", systemImage: "exclamationmark.circle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        } control: {
            if model.isBusy(rule) {
                ProgressView().controlSize(.small)
            } else {
                Toggle("Open \(rule.name)", isOn: Binding(
                    get: { active },
                    set: { on in
                        Task {
                            if on {
                                await model.open(rule)
                            } else if let session {
                                await model.close(session)
                            }
                        }
                    }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(session?.state == "closing")
            }
        }
    }
}

private struct SessionRow: View {
    let model: AppModel
    let session: Session

    var body: some View {
        RowCard(session: session, title: session.name ?? session.shortID,
                route: routeLabel(host: session.host, jump: session.jump)) {
            PortChips(mappings: session.mappings, socks: session.socks ?? [], reverseSocks: session.reverseSocks ?? [],
                      bind: session.bind)
            Text(StateStyle.detail(session)).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        } control: {
            if model.isBusy(session) {
                ProgressView().controlSize(.small)
            } else {
                Button("Close") { Task { await model.close(session) } }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(session.state == "closing")
            }
        }
    }
}
