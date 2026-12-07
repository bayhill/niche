import AppKit
import NotchCore
import SwiftUI

/// Renders a SwiftUI view to a PNG off-screen, so a module's panel view can be inspected without putting
/// a window on the user's display. Liquid Glass does not render off-screen (glass controls lose their backing);
/// layout, type, colour and cards do.
@MainActor
public enum ViewSnapshot {
    /// Whether the tests that draw for a person to look at run: the size sheets, and the Home editor in a real window.
    /// Off unless `NICHE_SNAPSHOTS` is set, as in `NICHE_SNAPSHOTS=1 swift test`. They hold the main actor while they
    /// draw, and on a machine without a GPU (CI's) long enough that the suite's wall-clock tests run out of time.
    public nonisolated static var enabled: Bool { ProcessInfo.processInfo.environment["NICHE_SNAPSHOTS"] != nil }

    /// Renders `view` at `size` points on a dark backdrop that approximates the expanded panel.
    public static func png(of view: some View, size: CGSize, scale: CGFloat = 2) -> Data? {
        let content = view
            .frame(width: size.width, height: size.height)
            .padding(12)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12))
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        guard let cg = renderer.cgImage else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }

    /// Renders and writes the PNG; returns the URL written.
    @discardableResult
    public static func write(_ view: some View, size: CGSize, to url: URL, scale: CGFloat = 2) throws -> URL {
        guard let data = png(of: view, size: size, scale: scale) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// Renders a module's `panelView()` as a box of `size` on Home, or with `size` `nil` at the size its placement
    /// gets by default: its card's box, or on its own tab today's page, `PanelLayout.pageSize` (the standard `tabGrid`).
    @discardableResult
    public static func write(module: any NotchModule, size: HomeSize? = nil, to url: URL) throws -> URL {
        let boxSize = size ?? module.placement.defaultHomeBox?.size
        let frame = boxSize.map(PanelLayout.boxSize(for:)) ?? PanelLayout.pageSize
        return try write(module.panelView().environment(\.homeBoxSize, boxSize), size: frame, to: url)
    }

    /// The spans a sheet shows: the seven named ones, which reach every shape (`HomeFit`) within the standard
    /// grid's width. Not every span: the sheet would hold the main actor long enough to trip the suite's wall-clock
    /// tests.
    public static let sheetSizes: [HomeSize] = [.small, .tall, .wide, .tower, .large, .banner, .full]

    /// One sheet with the module's `panelView()` at the sheet's spans and on its own tab, each labelled, for checking
    /// how its view lays out at each.
    @discardableResult
    public static func writeSizes(module: any NotchModule, to url: URL) throws -> URL {
        try writeSizes(allowed: module.homeSizes, to: url) { module.panelView() }
    }

    /// The same sheet for any view standing in for a module's panel (a page built with `scrolls: false`, since a
    /// scroll view draws nothing off-screen). `view` is called once per box and reads `\.homeBoxSize` like a panel.
    @discardableResult
    public static func writeSizes(allowed: HomeSizes, to url: URL, view: @escaping () -> AnyView) throws -> URL {
        let page = PanelLayout.pageSize
        let sheet = VStack(alignment: .leading, spacing: 18) {
            ForEach(sheetSizes, id: \.self) { size in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(size.description)\(allowed.allows(size) ? " · allowed" : "")").notchStyle(.label)
                    view()
                        .environment(\.homeBoxSize, size)
                        .frame(width: PanelLayout.boxSize(for: size).width, height: PanelLayout.boxSize(for: size).height)
                        .clipped()
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Own tab").notchStyle(.label)
                view().frame(width: page.width, height: page.height).clipped()
            }
        }
        let height = sheetSizes.reduce(CGFloat(0)) { $0 + PanelLayout.boxSize(for: $1).height + 34 } + page.height + 34
        // At 1×: eleven of these at 2× hold the main actor long enough to trip the suite's wall-clock tests.
        return try write(
            sheet.frame(maxHeight: .infinity, alignment: .top), size: CGSize(width: page.width, height: height), to: url, scale: 1
        )
    }
}
