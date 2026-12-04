import AppKit
import Foundation
import QuickLookUI
import SwiftUI

/// Which item Quick Look shows, and what Space and the pointer do to it. A pure value, so the rules are testable
/// without the panel.
nonisolated struct ShelfPreview: Equatable, Sendable {
    /// What the panel has to do after a change.
    enum Effect: Equatable, Sendable {
        case show(ShelfItem.ID)
        case close
        case none
    }

    /// The item under the pointer: the one Space opens.
    private(set) var hovered: ShelfItem.ID?
    /// The item the panel shows, `nil` while it is closed.
    private(set) var shown: ShelfItem.ID?

    /// The pointer entered (`inside`) or left an item. While the panel is up it follows the pointer to another item,
    /// as Finder's follows the selection; leaving an item keeps the preview.
    /// - Parameter visible: whether the panel is still up. It can close itself (Esc, its close button).
    mutating func hover(_ id: ShelfItem.ID, inside: Bool, visible: Bool) -> Effect {
        sync(visible)
        if inside { hovered = id } else if hovered == id { hovered = nil }
        guard inside, let shown, shown != id else { return .none }
        self.shown = id
        return .show(id)
    }

    /// The pointer is on no item any more, though no item saw it leave: the shelf went out of view.
    mutating func leave() { hovered = nil }

    /// Space: closes the panel when it is up, else opens the item under the pointer. `nil` when there is nothing to
    /// do, so the key goes on to whatever else wants it.
    mutating func space(visible: Bool) -> Effect? {
        sync(visible)
        if shown != nil {
            shown = nil
            return .close
        }
        guard let hovered else { return nil }
        shown = hovered
        return .show(hovered)
    }

    /// The list changed to `ids`: an item that is gone is no longer under the pointer, and its preview closes.
    mutating func keep(_ ids: Set<ShelfItem.ID>, visible: Bool) -> Effect {
        sync(visible)
        if let hovered, !ids.contains(hovered) { self.hovered = nil }
        guard let shown, !ids.contains(shown) else { return .none }
        self.shown = nil
        return .close
    }

    private mutating func sync(_ visible: Bool) {
        if !visible { shown = nil }
    }
}

/// Shows one file in Quick Look. Injected so tests and fixtures never open the panel.
@MainActor
public protocol ShelfPreviewing: AnyObject {
    /// Whether the panel is on screen.
    var isVisible: Bool { get }
    /// Opens the panel on `url`, or moves it there when it is already up.
    func show(_ url: URL)
    func close()
}

/// The system's Quick Look panel. It takes its items from the controller in the key window's responder chain,
/// which is `ShelfKeyView` while the pointer is on the shelf; this object is the data source and delegate that view
/// hands it.
@MainActor
public final class QuickLookPreviewer: NSObject, ShelfPreviewing {
    private var url: URL?

    override public init() { super.init() }

    public var isVisible: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    public func show(_ url: URL) {
        self.url = url
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    public func close() {
        guard isVisible else { return }
        QLPreviewPanel.shared().orderOut(nil)
    }
}

extension QuickLookPreviewer: @preconcurrency QLPreviewPanelDataSource {
    public func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }

    public func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        url as NSURL?
    }
}

extension QuickLookPreviewer: @preconcurrency QLPreviewPanelDelegate {
    /// Space closes the panel when the panel itself has the keyboard, as it does when the shelf has it.
    public func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, ShelfKeyView.isPlainSpace(event) else { return false }
        if !event.isARepeat { close() }
        return true
    }
}

/// Shows nothing: for fixtures, whose files do not exist.
@MainActor
final class NoPreview: ShelfPreviewing {
    var isVisible: Bool { false }
    func show(_ url: URL) {}
    func close() {}
}

/// Takes the keyboard while the pointer is on one of the shelf's items, so Space reaches the shelf, and is the
/// controller Quick Look looks for in the responder chain. The panel gives key focus back when it closes.
struct ShelfKeyAnchor: NSViewRepresentable {
    let module: ShelfModule
    /// Whether the pointer is on an item.
    let active: Bool

    func makeNSView(context: Context) -> ShelfKeyView {
        let view = ShelfKeyView()
        view.module = module
        return view
    }

    func updateNSView(_ view: ShelfKeyView, context: Context) {
        view.module = module
        if active { view.claimKeys() }
    }
}

final class ShelfKeyView: NSView {
    weak var module: ShelfModule?

    override var acceptsFirstResponder: Bool { true }

    /// Checked each on its own: Quick Look can take key from the panel while this view stays its first responder.
    func claimKeys() {
        guard let window else { return }
        if !window.isKeyWindow { window.makeKey() }
        if window.firstResponder !== self { window.makeFirstResponder(self) }
    }

    static func isPlainSpace(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control]).isEmpty && event.charactersIgnoringModifiers == " "
    }

    override func keyDown(with event: NSEvent) {
        if Self.isPlainSpace(event) {
            // Held down, Space would open and close the panel over and over.
            if event.isARepeat { return }
            if module?.toggleQuickLook() == true { return }
        }
        super.keyDown(with: event)
    }

    // Quick Look calls these on the main thread, from the responder chain; its header does not say so.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        MainActor.assumeIsolated { module != nil }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = module?.quickLookSource
            panel.delegate = module?.quickLookSource
        }
    }

    /// The header asks a controller to unset what it set when control ends, which happens when the notch closes and
    /// hands key focus back. With no data source the panel has nothing to show, so the preview closes with the notch.
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated {
            panel.dataSource = nil
            panel.delegate = nil
            panel.orderOut(nil)
        }
    }
}
