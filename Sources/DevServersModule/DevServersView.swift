import NotchCore
import SwiftUI

/// The Dev servers page: a header, then the servers by port, two to a row on today's page, where six fit, and three
/// on one four columns wide; a taller page shows more rows, and the rest scroll.
struct DevServersPage: View {
    let module: DevServersModule
    /// `false` lays the rows out without a scroll view; only for off-screen snapshots, which cannot draw one.
    var scrolls = true
    @Environment(\.homeBoxSize) private var size
    @Environment(\.tabGrid) private var tabGrid
    /// The box as Home draws it, wider than its cells where Home fills its width.
    @Environment(\.homeBoxRoom) private var drawnRoom

    /// The narrowest a row gets before one fewer fits across: the port, a project's name and the actions.
    static let rowMinimumWidth: CGFloat = 260

    /// Rows side by side across a page `width` wide, at least one: two on today's page and in a 3×2 box, three on a
    /// page or in a box four columns wide.
    static func columns(forWidth width: CGFloat) -> Int {
        let room = width - 2 * CardRow<EmptyView>.margin
        return max(1, Int((room + Tokens.Spacing.s) / (rowMinimumWidth + Tokens.Spacing.s)))
    }

    var body: some View {
        let servers = module.servers
        let columns = Self.columns(forWidth: PanelLayout.roomSize(box: size, tabGrid: tabGrid, drawn: drawnRoom).width)
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            SectionHeader("Dev servers", symbol: "server.rack") {
                if module.phase == .listed, !servers.isEmpty {
                    Text(servers.count == 1 ? "1 listening" : "\(servers.count) listening")
                        .notchStyle(.caption)
                        .contentTransition(.numericText(value: Double(servers.count)))
                        .transition(.opacity)
                } else if DevServersMessage.isStale(phase: module.phase, isEmpty: servers.isEmpty) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(NotchTextStyle.caption.font)
                        .foregroundStyle(TintRole.warning.color)
                        .accessibilityLabel(DevServersMessage.staleText)
                        .transition(.opacity)
                }
            }

            ZStack {
                if module.phase == .waiting {
                    SpinnerRing().accessibilityLabel("Reading servers").transition(.opacity)
                } else if let message = DevServersMessage(phase: module.phase, isEmpty: servers.isEmpty) {
                    message.prompt(showsAll: module.showsAll).transition(.opacity)
                } else {
                    ServerGrid(module: module, servers: servers, columns: columns, scrolls: scrolls)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { module.pageAppeared() }
        .onDisappear { module.pageDisappeared() }
    }
}

/// `columns` columns of rows that scroll when they overflow.
private struct ServerGrid: View {
    let module: DevServersModule
    let servers: [DevServer]
    let columns: Int
    let scrolls: Bool

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Tokens.Spacing.s), count: columns)
        let grid = LazyVGrid(columns: columns, alignment: .leading, spacing: Tokens.Spacing.s) {
            ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                ServerRow(server: server, module: module)
                    .motionAppear(min(index, 6))
                    .transition(.asymmetric(insertion: .identity, removal: .scale(scale: 0.8).combined(with: .opacity)))
            }
        }
        // Room so the rows' outlines are not cut by the scroll bounds.
        .padding(CardRow<EmptyView>.margin)
        if scrolls {
            // To the panel's edges, which cut the rows.
            ScrollView(.vertical, showsIndicators: false) { grid }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .scrollsToEdges(.panel(spacing: Tokens.Spacing.s))
        } else {
            Color.clear.overlay(alignment: .topLeading) { grid.fixedSize(horizontal: false, vertical: true) }.clipped()
        }
    }
}

/// One server: the port, the project and the process, a mark when other devices can reach it, and its actions.
/// A click on the row opens it in the browser; its context menu also offers a QR code for a phone, when one can reach it.
struct ServerRow: View {
    let server: DevServer
    let module: DevServersModule
    @State private var showsCode = false

    static let actionSize: CGFloat = 20
    static let portWidth: CGFloat = 44

    var body: some View {
        let note = module.note?.server == server.id ? module.note?.kind : nil
        Button { module.open(server) } label: {
            GlassCard(padding: Tokens.Spacing.s, spacing: 0, highlighted: note == .copied, hoverable: true) {
                HStack(spacing: Tokens.Spacing.s) {
                    Text(server.portText)
                        .notchStyle(.numeric)
                        .lineLimit(1)
                        .frame(width: Self.portWidth, alignment: .leading)
                        .contentTransition(.numericText(value: Double(server.port)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(server.projectName ?? server.processName)
                            .notchStyle(.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        detail(note)
                    }
                    Spacer(minLength: 0)
                    // Room for the actions, which sit outside the button.
                    Color.clear.frame(width: 3 * Self.actionSize, height: 1)
                }
            }
        }
        .buttonStyle(CardPressStyle())
        .overlay(alignment: .trailing) { actions(note).padding(.trailing, Tokens.Spacing.s - 2) }
        .contextMenu { menu }
        .popover(isPresented: $showsCode, arrowEdge: .bottom) {
            if let url = module.networkURL(for: server) { NetworkCode(url: url) }
        }
        .motion(Motion.quick, value: note)
        .help("Open \(server.address)")
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens it in the browser")
    }

    @ViewBuilder private func detail(_ note: DevServersModule.RowNote?) -> some View {
        Group {
            switch note {
            case .copied:
                Label("Copied", systemImage: "checkmark").labelStyle(.titleAndIcon).notchStyle(.caption)
            case .confirmStop:
                Text("Click again to stop").font(NotchTextStyle.caption.font).foregroundStyle(TintRole.warning.color)
            case .stopping:
                Text("Stopping").notchStyle(.caption)
            case .stillRunning:
                Text("Still running").font(NotchTextStyle.caption.font).foregroundStyle(TintRole.warning.color)
            case .notStopped:
                Text("Not stopped").font(NotchTextStyle.caption.font).foregroundStyle(TintRole.warning.color)
            case nil:
                HStack(spacing: Tokens.Spacing.xs) {
                    Text(server.projectName == nil ? "pid \(server.pid)" : server.processName).notchStyle(.caption)
                    if server.reach.isExposed { NetworkMark(server: server) }
                }
            }
        }
        .lineLimit(1)
        .transition(.opacity)
    }

    @ViewBuilder private var menu: some View {
        Button("Open in Browser", systemImage: "arrow.up.right") { module.open(server) }
        Button("Copy Address", systemImage: "doc.on.doc") { module.copy(server) }
        if module.networkURL(for: server) != nil {
            Divider()
            Button("Show QR Code", systemImage: "qrcode") { showsCode = true }
        }
    }

    private func actions(_ note: DevServersModule.RowNote?) -> some View {
        HStack(spacing: 0) {
            GlassIconButton("arrow.up.right", label: "Open in Browser", kind: .plain, size: Self.actionSize, tint: .secondary) {
                module.open(server)
            }
            GlassIconButton("doc.on.doc", label: "Copy Address", kind: .plain, size: Self.actionSize, tint: .secondary) {
                module.copy(server)
            }
            Group {
                if note == .stopping {
                    SpinnerRing(size: 12).frame(width: Self.actionSize, height: Self.actionSize)
                } else {
                    let armed = note == .confirmStop
                    GlassIconButton(
                        armed ? "stop.circle.fill" : "stop.circle", label: armed ? "Click Again to Stop" : "Stop",
                        kind: .plain, size: Self.actionSize, tint: armed ? .warning : .secondary
                    ) { module.requestStop(server) }
                    .contentTransition(.symbolEffect(.replace))
                }
            }
            .transition(.opacity)
        }
    }

    private var accessibilityText: String {
        var parts = ["Port \(server.port)", server.projectName ?? server.processName]
        if server.projectName != nil { parts.append(server.processName) }
        if server.reach.isExposed { parts.append("open to the network") }
        return parts.joined(separator: ", ")
    }
}

/// "Network" in the warning tint: the port accepts connections from other devices, not just this Mac.
struct NetworkMark: View {
    let server: DevServer

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "network").imageScale(.small)
            Text("Network")
        }
        .font(NotchTextStyle.caption.font)
        .foregroundStyle(TintRole.warning.color)
        .fixedSize()
        .help(explanation)
    }

    private var explanation: String {
        if server.reach == .allInterfaces { return "Listens on all interfaces: other devices on the network can reach it" }
        return "Listens on \(server.exposedHost ?? "a network address"): other devices on that network can reach it"
    }
}

/// A QR code of the address a phone on the same network opens a server at, with the address under it.
private struct NetworkCode: View {
    let url: URL
    /// Drawn once per address, when the popover opens; SwiftUI may build this view again any number of times.
    @State private var drawn: (url: URL, code: CGImage?)?

    static let side: CGFloat = 132

    var body: some View {
        VStack(spacing: Tokens.Spacing.s) {
            if let drawn, drawn.url == url {
                if let code = drawn.code {
                    Image(decorative: code, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: Self.side, height: Self.side)
                        .clipShape(.rect(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))
                        .accessibilityLabel("QR code of \(url.absoluteString)")
                }
            } else {
                // Holds the code's place for the moment before it is drawn, so the popover does not change size.
                Color.clear.frame(width: Self.side, height: Self.side)
            }
            Text(url.absoluteString).notchStyle(.numeric).textSelection(.enabled)
            Text("Scan with a phone on the same network.").notchStyle(.caption)
        }
        .padding(Tokens.Spacing.m)
        // The kit's text styles are made for the dark panel; the popover is a window of its own.
        .preferredColorScheme(.dark)
        .task(id: url) { drawn = (url, QRCode.image(for: url.absoluteString)) }
    }
}

/// Settings pane: which listening processes the page lists.
struct DevServersSettings: View {
    let settings: SettingsStore

    var body: some View {
        Form {
            Section {
                Toggle("List every listening process", isOn: settings.binding(DevServersModule.showAllKey))
            } footer: {
                Text(
                    "Off: only servers started from a folder inside the home folder, leaving out apps and macOS "
                        + "services. On: every process of this user that listens on a TCP port. The list is read "
                        + "only while its tab or its widget shows. Stop asks the process to quit and never forces it."
                )
            }
        }
        .formStyle(.grouped)
    }
}
