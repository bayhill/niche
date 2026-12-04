import NotchCore
import SwiftUI

/// How a Home box lays its servers out: one column of lines, or two side by side in a box two cells wide or wider
/// (wider still gives the lines more room, not more columns), as many lines down as its rows hold. Pure.
struct DevServersBoxLayout: Equatable, Sendable {
    let fit: HomeFit
    let rows: Int

    init(_ size: HomeSize) { fit = HomeFit(size); rows = size.rows }

    /// Two columns of lines in a box two cells wide or wider, else one.
    var columns: Int { fit == .strip || fit == .large ? 2 : 1 }

    /// One-line servers per column: two in a row of Home, and four more for each row past it (each row adds a cell
    /// and a gap, 97 pt, which holds four 22 pt lines).
    var linesPerColumn: Int { 4 * rows - 2 }

    /// Two-line servers per column: none in one row, three in two, six in three.
    var detailedPerColumn: Int { 3 * (rows - 1) }

    /// How many servers the box holds, one line each.
    var capacity: Int { linesPerColumn * columns }

    /// Whether each server gets a second line with its process and reach: in a box two rows or taller, while every
    /// server listed fits so, so a short list fills the box instead of leaving it half empty.
    func isDetailed(total: Int) -> Bool { detailedPerColumn > 0 && total <= detailedPerColumn * columns }

    /// Servers per column for a list of `total`: the detailed count while they are detailed, else one-line ones.
    func perColumn(total: Int) -> Int { isDetailed(total: total) ? detailedPerColumn : linesPerColumn }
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

/// What the page or a box says in place of the servers; `nil` when it lists them. The same words in both. Pure.
enum DevServersMessage: Equatable, Sendable {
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

    /// Whether the servers on show are the last listing kept after a later one failed, so the header marks them.
    static func isStale(phase: DevServersModule.Phase, isEmpty: Bool) -> Bool { phase == .failed && !isEmpty }

    /// The stale mark's tooltip and spoken label.
    static let staleText = "Can't read servers. These may be out of date."

    /// The next step, else the state; short enough for a single cell.
    var title: String {
        switch self {
        case .couldNotRead: "Can't read servers"
        case .none: "Start a dev server"
        }
    }

    /// What shows here, short enough for two lines in one column. `StatePrompt` leaves it out in a box one row high.
    func message(showsAll: Bool) -> String {
        switch self {
        case .couldNotRead: "Niche will try again shortly."
        case .none:
            showsAll
                ? "Every process listening on a TCP port shows here."
                : "Servers run from your home folder show here."
        }
    }

    /// No button: the list is read again every few seconds while it shows.
    @MainActor func prompt(showsAll: Bool) -> StatePrompt {
        StatePrompt(symbol: symbol, title: title, message: message(showsAll: showsAll))
    }
}

/// The module's view: the compact list in a Home box smaller than the page, the page on its own tab or in a box at
/// least 3×2. Both keep the list fresh while they show.
struct DevServersPanel: View {
    let module: DevServersModule
    /// `false` for snapshots: a scroll view draws nothing off-screen.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size

    var body: some View {
        if let size, HomeFit(size, fullIsPage: true) != .page {
            DevServersBoxContent(
                phase: module.phase, servers: module.servers, layout: DevServersBoxLayout(size), showsAll: module.showsAll,
                open: module.open
            )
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
    let layout: DevServersBoxLayout
    let showsAll: Bool
    let open: (DevServer) -> Void

    var body: some View {
        let lines = DevServersBoxLines(servers: servers, capacity: layout.capacity)
        GlassCard(spacing: Tokens.Spacing.xs) {
            SectionHeader("Dev servers", symbol: "server.rack") {
                if phase == .listed, !servers.isEmpty {
                    Text(lines.countText)
                        .notchStyle(.caption)
                        .contentTransition(.numericText(value: Double(servers.count)))
                        .accessibilityLabel(servers.count == 1 ? "1 listening" : "\(servers.count) listening")
                } else if DevServersMessage.isStale(phase: phase, isEmpty: servers.isEmpty) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(NotchTextStyle.caption.font)
                        .foregroundStyle(TintRole.warning.color)
                        .accessibilityLabel(DevServersMessage.staleText)
                }
            }
            if let message = DevServersMessage(phase: phase, isEmpty: servers.isEmpty) {
                message.prompt(showsAll: showsAll).transition(.opacity)
            } else {
                columns(lines).transition(.opacity)
            }
        }
        .motion(Motion.morph, value: servers.map(\.id))
    }

    private func columns(_ lines: DevServersBoxLines) -> some View {
        let perColumn = layout.perColumn(total: lines.total)
        let detailed = layout.isDetailed(total: lines.total)
        return HStack(alignment: .top, spacing: Tokens.Spacing.s) {
            ForEach(0..<layout.columns, id: \.self) { column in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.servers.enumerated().dropFirst(column * perColumn).prefix(perColumn)), id: \.element.id) { index, server in
                        ServerLine(server: server, detailed: detailed) { open(server) }
                            .motionAppear(min(index, 6))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        // The lines' hover fill runs into the card's margin, so the ports line up with the header.
        .rowBleed()
    }
}

/// One server: its port, its project (or process), and a mark when other devices can reach it; detailed, a second
/// line with the process and "Network".
private struct ServerLine: View {
    let server: DevServer
    var detailed = false
    let open: () -> Void

    /// The text's line; `RowButtonStyle` adds its padding around it.
    static let textHeight: CGFloat = 14
    static let portWidth: CGFloat = 44

    var body: some View {
        Button(action: open) {
            Group {
                if detailed {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Spacing.s) {
                        port
                        VStack(alignment: .leading, spacing: 1) {
                            name
                            HStack(spacing: Tokens.Spacing.xs) {
                                Text(server.projectName == nil ? "pid \(server.pid)" : server.processName)
                                    .notchStyle(.caption)
                                    .lineLimit(1)
                                if server.reach.isExposed { NetworkMark(server: server) }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    HStack(spacing: Tokens.Spacing.s) {
                        port
                        name
                        Spacer(minLength: 0)
                        if server.reach.isExposed {
                            Image(systemName: "network")
                                .font(NotchTextStyle.caption.font)
                                .foregroundStyle(TintRole.warning.color)
                        }
                    }
                    .frame(height: Self.textHeight)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .help("Open \(server.address)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens it in the browser")
        .accessibilityAddTraits(.isButton)
    }

    private var port: some View {
        Text(server.portText)
            .notchStyle(.numeric)
            .lineLimit(1)
            .frame(width: Self.portWidth, alignment: .leading)
    }

    private var name: some View {
        Text(server.projectName ?? server.processName)
            .notchStyle(.body)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var accessibilityText: String {
        var parts = ["Port \(server.port)", server.projectName ?? server.processName]
        if server.reach.isExposed { parts.append("open to the network") }
        return parts.joined(separator: ", ")
    }
}
