import FordKit
import SwiftUI

/// Shared measurements so rows in the menu and the rules window line up on the same columns.
enum Metrics {
    static let dot: CGFloat = 8
    static let dotSpacing: CGFloat = 10
    /// Leading inset for text under a row title, aligned with the title after its status dot.
    static let textInset: CGFloat = dot + dotSpacing
    /// Width of the trailing control column (switch, spinner, or button) in menu rows.
    static let control: CGFloat = 56
    static let cardRadius: CGFloat = 12
    /// Trailing accessory column on form text fields, reserved on every field so values share one right edge.
    static let fieldAccessory: CGFloat = 16
    /// Above this many rows the menu scrolls instead of growing past the screen.
    static let maxMenuRows = 6
    static let menuScrollHeight: CGFloat = 440
}

extension View {
    /// Content card: a quiet fill with a hairline edge. Glass is reserved for controls, not content.
    func card() -> some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
        return background(.fill.quinary, in: shape)
            .overlay(shape.strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
    }
}

/// Display vocabulary for ford lifecycle states. `running` only means the SSH process is alive.
enum StateStyle {
    static func color(_ session: Session?) -> Color {
        guard let session, session.isActive || session.state == "failed" else { return .secondary }
        switch session.state {
        case "running": return .green
        case "starting", "retrying", "closing": return .yellow
        case "failed": return .red
        case "unreachable": return .orange
        default: return .secondary
        }
    }

    static func title(_ session: Session?) -> String {
        guard let session else { return "Not running" }
        guard session.isActive else { return session.state == "failed" ? "Failed" : "Not running" }
        return session.state.prefix(1).uppercased() + session.state.dropFirst()
    }

    static func detail(_ session: Session?) -> String {
        guard let session else { return "Not opened" }
        guard session.isActive else {
            return session.state == "failed" ? (session.error ?? "Last session failed") : "Last session closed"
        }
        switch session.state {
        case "running": return "SSH process alive · forwarding \(session.forwarding)"
        case "retrying": return "Reconnecting · attempt \(session.retryCount ?? 0) of \(session.retry ?? 0)"
        case "unreachable": return "Supervisor not answering · state unknown"
        case "starting": return "Starting SSH"
        case "closing": return "Waiting for SSH to exit"
        default: return session.stateDetail
        }
    }

    static func isTransitional(_ session: Session?) -> Bool {
        ["starting", "retrying", "closing"].contains(session?.state ?? "")
    }
}

struct StatusDot: View {
    let session: Session?

    var body: some View {
        let color = StateStyle.color(session)
        Circle()
            .fill(color.gradient)
            .frame(width: Metrics.dot, height: Metrics.dot)
            .shadow(color: session?.isActive == true ? color.opacity(0.7) : .clear, radius: 3)
            .phaseAnimator([1.0, 0.35], trigger: StateStyle.isTransitional(session)) { dot, phase in
                dot.opacity(StateStyle.isTransitional(session) ? phase : 1)
            } animation: { _ in .easeInOut(duration: 0.8) }
            .accessibilityLabel(StateStyle.title(session))
    }
}

struct StateBadge: View {
    let session: Session?

    var body: some View {
        let color = StateStyle.color(session)
        HStack(spacing: 6) {
            StatusDot(session: session)
            Text(StateStyle.title(session))
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.25), lineWidth: 0.5))
    }
}

/// Port mappings rendered as compact chips; a non-loopback bind is flagged because it exposes listeners.
struct PortChips: View {
    let mappings: [PortMapping]
    let socks: [UInt16]
    let reverseSocks: [UInt16]
    let bind: String?

    var body: some View {
        FlowLayout(spacing: 4) {
            if let bind, bind != "127.0.0.1" {
                Chip(text: bind, systemImage: "network", tint: .orange)
                    .help("Listeners bind to \(bind), not only 127.0.0.1")
            }
            ForEach(mappings, id: \.local) { mapping in
                Chip(text: mapping.local == mapping.remote ? "\(mapping.local)" : "\(mapping.local) → \(mapping.remote)")
            }
            ForEach(socks, id: \.self) { Chip(text: "SOCKS \($0)") }
            ForEach(reverseSocks, id: \.self) { Chip(text: "Reverse SOCKS \($0)") }
        }
    }
}

struct Chip: View {
    let text: String
    var systemImage: String?
    var tint: Color?

    var body: some View {
        HStack(spacing: 3) {
            if let systemImage { Image(systemName: systemImage).imageScale(.small) }
            Text(text).monospacedDigit()
        }
        .font(.caption)
        .foregroundStyle(tint ?? .primary.opacity(0.8))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background((tint ?? .primary).opacity(0.08), in: Capsule())
    }
}

/// Left-to-right wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, point) in zip(subviews, arrange(width: bounds.width, subviews).points) {
            subview.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += line + spacing
                line = 0
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + line))
    }
}

/// Route text such as `bastion → devbox`.
func routeLabel(host: String, jump: String?) -> String {
    jump.map { "\($0) → \(host)" } ?? host
}

struct Banner: View {
    let message: String
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button(action: dismiss) { Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
            }
        }
        .padding(10)
        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

/// Asks for the access macOS refuses when ssh needs a file inside another app's container. macOS shows no dialog for
/// this to an app without a registered developer signature, so the card leads the user to Full Disk Access.
struct AccessCard: View {
    let model: AppModel
    let issue: AppModel.AccessIssue
    /// The menu shows a short form; the rule editor adds the alternative that needs no permission.
    var detailed = false
    @State private var copied = false

    var body: some View {
        if detailed {
            // The rule editor's form section already draws the card background.
            content.padding(.vertical, 4)
        } else {
            content.padding(12).frame(maxWidth: .infinity, alignment: .leading).card()
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label("Allow ford to read \(issue.owner) data", systemImage: "lock.shield.fill")
                    .font(.callout.weight(.semibold))
                Spacer()
                Button { model.dismissAccessIssue() } label: {
                    Image(systemName: "xmark").font(.caption2.weight(.bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Dismiss")
            }
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack { buttons }.controlSize(.small)
            if detailed {
                Divider()
                Text("Without this permission: copy the public key into ~/.ssh in Terminal, then point "
                    + "IdentityFile in ~/.ssh/config at the copy. Because this build of ford is not signed by a "
                    + "registered developer, macOS may ask for the permission again after an update.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(copied ? "Copied" : "Copy Terminal Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        issue.files.map(ContainerAccess.copyCommand(for:)).joined(separator: "\n"), forType: .string)
                    copied = true
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
    }

    private var canReopen: Bool { Relaunch.isSupported }

    private var explanation: String {
        let uses = "ssh for “\(issue.ruleName)” uses \(fileList), which macOS keeps private to \(issue.owner)."
        let reopen = canReopen ? "click Reopen ford" : "quit ford and open it again"
        switch issue.state {
        case .needsFullDiskAccess, .blocked:
            return uses + " Turn on ford in Full Disk Access: drag ford into the list or click +, then Try Again."
        case .refusedEarlier:
            return uses + " ford has Full Disk Access, but macOS still refuses because it recorded a refusal before "
                + "access was on. Reset Permissions clears ford's privacy settings, including that refusal; then "
                + "turn ford on in Full Disk Access again."
        case .resetDone:
            return "ford's privacy settings are reset. In Full Disk Access, remove ford with − if it is listed, add "
                + "it again with +, switch it on, then \(reopen). ford then opens “\(issue.ruleName)” again."
        }
    }

    private var warning: String? {
        if let error = issue.resetError { return "Reset failed: \(error)" }
        guard issue.retried else { return nil }
        switch issue.state {
        case .needsFullDiskAccess:
            return "Full Disk Access is not in effect for ford yet. Reopen ford. If it stays like this, remove ford "
                + "from the list with −, then add it again."
        case .refusedEarlier:
            return "Still refused. Reset Permissions, then allow ford again."
        case .blocked:
            return "Still blocked. Check that ford is switched on in Full Disk Access, then quit ford and open it again."
        case .resetDone:
            return nil
        }
    }

    @ViewBuilder private var buttons: some View {
        switch issue.state {
        case .needsFullDiskAccess where issue.retried && canReopen:
            Button("Reopen ford") { model.reopenForAccess() }.buttonStyle(.glassProminent)
            Button("Allow Access…", action: openSettings).buttonStyle(.glass)
        case .needsFullDiskAccess, .blocked:
            Button("Allow Access…", action: openSettings).buttonStyle(.glassProminent)
            Button("Try Again") { Task { await model.retryAccess() } }.buttonStyle(.glass)
        case .refusedEarlier:
            if canReopen {
                Button("Reset Permissions") { Task { await model.resetPermissions() } }.buttonStyle(.glassProminent)
            }
            Button("Try Again") { Task { await model.retryAccess() } }.buttonStyle(.glass)
        case .resetDone:
            Button("Allow Access…", action: openSettings).buttonStyle(.glass)
            if canReopen {
                Button("Reopen ford") { model.reopenForAccess() }.buttonStyle(.glassProminent)
            }
        }
    }

    private var fileList: String {
        issue.files.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
    }

    /// Opens Full Disk Access and shows ford in Finder, ready to drag into the list.
    private func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        }
    }
}
