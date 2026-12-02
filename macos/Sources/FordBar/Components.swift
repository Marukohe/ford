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
