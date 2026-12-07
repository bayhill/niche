import AppKit
import Foundation
import QuickLookUI
import SwiftUI

/// Which item Quick Look shows, and what a click, its menu item, Space and the pointer do to it. A pure value, so the
/// rules are testable without the panel.
nonisolated struct ShelfPreview: Equatable, Sendable {
    /// What the panel has to do after a change.
    enum Effect: Equatable, Sendable {
        case show(ShelfItem.ID)
        case close
        case none
    }

    /// The item under the pointer: the one Space opens while the shelf has the keyboard.
    private(set) var hovered: ShelfItem.ID?
    /// The item the panel shows, `nil` while it is closed.
    private(set) var shown: ShelfItem.ID?
    /// The item the panel was opened on or last clicked, `nil` while it is closed. Hover moves `shown` but not this,
    /// so a click on the item hover moved the panel to keeps it there rather than closing it.
    private(set) var chosen: ShelfItem.ID?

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

    /// Quick Look chosen from an item's menu: opens the panel on it, or moves the open panel there.
    mutating func open(_ id: ShelfItem.ID, visible: Bool) -> Effect {
        sync(visible)
        chosen = id
        guard shown != id else { return .none }
        shown = id
        return .show(id)
    }

    /// A click on an item: opens the panel on it or moves the open panel there; a second click on the item it was
    /// opened on or last clicked closes it. An item the panel only followed the pointer to counts as not clicked yet.
    mutating func click(_ id: ShelfItem.ID, visible: Bool) -> Effect {
        sync(visible)
        if chosen == id {
            close()
            return .close
        }
        chosen = id
        guard shown != id else { return .none }
        shown = id
        return .show(id)
    }

    /// Space, which reaches the shelf only while it has the keyboard: closes the panel when it is up, else opens the
    /// item under the pointer. `nil` when there is nothing to do, so the key goes on to whatever else wants it.
    mutating func space(visible: Bool) -> Effect? {
        sync(visible)
        if shown != nil {
            close()
            return .close
        }
        guard let hovered else { return nil }
        shown = hovered
        chosen = hovered
        return .show(hovered)
    }

    /// The list changed to `ids`: an item that is gone is no longer under the pointer, and its preview closes.
    mutating func keep(_ ids: Set<ShelfItem.ID>, visible: Bool) -> Effect {
        sync(visible)
        if let hovered, !ids.contains(hovered) { self.hovered = nil }
        guard let shown, !ids.contains(shown) else { return .none }
        close()
        return .close
    }

    /// The panel closed, whichever way: nothing is shown or chosen any more.
    mutating func close() {
        shown = nil
        chosen = nil
    }

    private mutating func sync(_ visible: Bool) {
        if !visible { close() }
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
/// which is `ShelfKeyView` while it holds the keyboard for Quick Look; this object is the data source and delegate
/// that view hands it.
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

/// The controller Quick Look looks for in the responder chain. It takes the keyboard only when Quick Look is chosen
/// from an item's menu, never on hover, so typing in another app is never caught by the notch; and it gives the
/// keyboard back when the panel closes, if it was the one that took it.
struct ShelfKeyAnchor: NSViewRepresentable {
    let module: ShelfModule

    func makeNSView(context: Context) -> ShelfKeyView {
        let view = ShelfKeyView()
        view.module = module
        module.keyAnchors.add(view)
        return view
    }

    func updateNSView(_ view: ShelfKeyView, context: Context) {
        view.module = module
        module.keyAnchors.add(view)
    }
}

final class ShelfKeyView: NSView {
    weak var module: ShelfModule?
    /// The window this view made key for Quick Look; only that one is given back, and only once. Editing and the
    /// welcome make it key for themselves and keep it.
    private weak var heldWindow: NSWindow?
    private var panelObserver: (any NSObjectProtocol)?

    override var acceptsFirstResponder: Bool { true }

    /// Becomes the window's first responder, making the window key first if it is not, so Quick Look finds this
    /// view as its controller and Space reaches it. Each checked on its own: Quick Look can take key from the window
    /// while this view stays its first responder.
    func claimKeys() {
        guard let window else { return }
        if !window.isKeyWindow {
            window.makeKey()
            if window.isKeyWindow {
                heldWindow = window
                watchPanel()
            }
        }
        if window.firstResponder !== self { window.makeFirstResponder(self) }
    }

    /// Gives the keyboard back to the app the user was in, if this view took it. The app was never activated, so
    /// ordering the window out and in again is enough (as the notch does after editing).
    /// While Quick Look itself has the keyboard this waits: the panel giving it up settles it (`panelGaveUpKey`).
    func releaseKeys() {
        guard let window = heldWindow else { return }
        if !window.isKeyWindow, Self.quickLookIsUp { return }
        heldWindow = nil
        guard window.isKeyWindow else { return }
        window.orderOut(nil)
        window.orderFrontRegardless()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Out of view (another tab, or the notch closed) with the keyboard still held: the preview closes, and the
        // keyboard goes back now, as nothing will be left to give it back later.
        guard window == nil, heldWindow != nil else { return }
        if Self.quickLookIsUp { QLPreviewPanel.shared().orderOut(nil) }
        releaseKeys()
        heldWindow = nil
    }

    static var quickLookIsUp: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    /// Esc, the panel's close button and Space in the panel close Quick Look without the shelf hearing of it, but
    /// the panel then gives up key. A moment later (the next key window is settled by then) the keyboard is given
    /// back if the notch has it again, and forgotten if another app has it.
    private func watchPanel() {
        guard panelObserver == nil, let panel = QLPreviewPanel.shared() else { return }
        panelObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.panelGaveUpKey() }
            }
        }
    }

    private func panelGaveUpKey() {
        guard let window = heldWindow else { return }
        if !window.isKeyWindow {
            heldWindow = nil  // another app has the keyboard: nothing to give back
        } else if !Self.quickLookIsUp {
            releaseKeys()
        }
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
