import NotchCore
import SwiftUI

/// Which of the compact layouts a Home box gets.
enum DevServersBoxFit: Equatable, Sendable {
    /// 1×1: two lines.
    case small
    /// One row of Home, two cells or more: two columns of two lines.
    case strip
    /// Two rows: one column of lines down the box.
    case column

    init(_ size: HomeSize) {
        self = size.rows >= 2 ? .column : size.columns >= 2 ? .strip : .small
    }

    /// How many lines the box holds.
    var capacity: Int {
        switch self {
        case .small: 2
        case .strip: 4
        case .column: 6
        }
    }

    /// One server per line, in columns of `capacity / columns`.
    var columns: Int { self == .strip ? 2 : 1 }
}

/// The lines a compact box shows: the servers by port, one per line, as many as fit. Pure.
struct DevServersBoxLines: Equatable, Sendable {
    var servers: [DevServer]
    /// Every server listed, shown or not.
    var total: Int

    init(servers all: [DevServer], capacity: Int) {
        servers = Array(all.prefix(capacity)); total = all.count
    }

    /// The header's count: "4", or "2 of 4" when the rest are only on the tab.
    var countText: String { servers.count < total ? "\(servers.count) of \(total)" : "\(total)" }
}

/// What the box says in place of the lines; `nil` when it lists servers. Pure.
enum DevServersBoxMessage: Equatable, Sendable {
    case couldNotRead
    case none

    init?(phase: DevServersModule.Phase, isEmpty: Bool) {
        switch phase {
        case .failed where isEmpty: self = .couldNotRead
        case .listed where isEmpty: self = .none
        case .waiting, .listed, .failed: return nil
        }
    }

    var symbol: String { self == .none ? "server.rack" : "exclamationmark.triangle" }

    /// One line, short enough for a single cell.
    var title: String {
        switch self {
        case .couldNotRead: "Servers could not be read"
        case .none: "Start a dev server"
        }
    }
}

/// The module's view: the compact list in a Home box smaller than the whole grid, the page on its own tab or across
/// all of Home. Both keep the list fresh while they show.
struct DevServersPanel: View {
    let module: DevServersModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if let size, size != .full {
            DevServersBoxContent(phase: module.phase, servers: module.servers, fit: DevServersBoxFit(size), open: module.open)
                .onAppear { module.pageAppeared() }
                .onDisappear { module.pageDisappeared() }
        } else {
            DevServersPage(module: module, scrolls: scrolls)
        }
    }
}

/// The compact box drawn from the listing: the header with the count, then one server per line, as many as fit. A click on a line
/// opens it in the browser; copying and stopping stay on the tab.
struct DevServersBoxContent: View {
    let phase: DevServersModule.Phase
    let servers: [DevServer]
    let fit: DevServersBoxFit
    let open: (DevServer) -> Void

    var body: some View {
        let lines = DevServersBoxLines(servers: servers, capacity: fit.capacity)
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Dev servers", symbol: "server.rack") {
                if phase == .listed, !servers.isEmpty {
                    Text(lines.countText)
                        .notchStyle(.caption)
                        .contentTransition(.numericText(value: Double(servers.count)))
                        .accessibilityLabel(servers.count == 1 ? "1 listening" : "\(servers.count) listening")
                }
            }
            if let message = DevServersBoxMessage(phase: phase, isEmpty: servers.isEmpty) {
                EmptyState(symbol: message.symbol, title: message.title, compact: true)
                    .transition(.opacity)
            } else {
                columns(lines).transition(.opacity)
            }
        }
        .motion(Motion.morph, value: servers.map(\.id))
    }

    private func columns(_ lines: DevServersBoxLines) -> some View {
        let perColumn = fit.capacity / fit.columns
        return HStack(alignment: .top, spacing: Tokens.Spacing.s) {
            ForEach(0..<fit.columns, id: \.self) { column in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.servers.enumerated().dropFirst(column * perColumn).prefix(perColumn)), id: \.element.id) { index, server in
                        ServerLine(server: server) { open(server) }
                            .motionAppear(min(index, 6))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// One server: its port, its project (or process), and a mark when other devices can reach it.
private struct ServerLine: View {
    let server: DevServer
    let open: () -> Void

    /// The text's line; `RowButtonStyle` adds its padding around it.
    static let textHeight: CGFloat = 14
    static let portWidth: CGFloat = 44

    var body: some View {
        Button(action: open) {
            HStack(spacing: Tokens.Spacing.s) {
                Text(server.portText)
                    .notchStyle(.numeric)
                    .lineLimit(1)
                    .frame(width: Self.portWidth, alignment: .leading)
                Text(server.projectName ?? server.processName)
                    .notchStyle(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if server.reach.isExposed {
                    Image(systemName: "network")
                        .font(NotchTextStyle.caption.font)
                        .foregroundStyle(TintRole.warning.color)
                }
            }
            .frame(height: Self.textHeight)
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .help("Open \(server.address)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens it in the browser")
        .accessibilityAddTraits(.isButton)
    }

    private var accessibilityText: String {
        var parts = ["Port \(server.port)", server.projectName ?? server.processName]
        if server.reach.isExposed { parts.append("open to the network") }
        return parts.joined(separator: ", ")
    }
}
