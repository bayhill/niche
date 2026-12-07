import AppKit
import SwiftUI

/// Borderless, non-activating, click-through-by-default panel that sits over the menu bar.
@MainActor
final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        level = Self.level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = true
        // Stay up when the app is hidden ("Hide Others"); the controller also unhides on didHide.
        canHide = false
        // Niche is an accessory app and almost never active; without this, AppKit shows no tooltip (`.help`) in it.
        allowsToolTipsWhenApplicationIsInactive = true
        Self.pinActiveAppearance
    }

    /// The panel's glass is always drawn as in a key window, whether or not the panel holds the keyboard.
    ///
    /// SwiftUI's glass has two looks: in a key window it refracts at its edges and carries a highlight; otherwise it is
    /// flatter and darker. It takes the look from the private `EnvironmentValues.windowAppearsActive`, which
    /// `NSHostingView` fills from the window's private `_hasActiveAppearance`, not from `isKeyWindow`, `appearsActive`
    /// or `controlActiveState`, none of which change it. The panel takes the keyboard only while Home is arranged or
    /// a module needs typing, so without this the whole panel changed colour on Arrange and back on Done.
    ///
    /// The answer is added to `NotchPanel` alone, at runtime, because the selector is private. It decides only how the
    /// window is drawn: keys are routed by `hasKeyAppearance` and the real key window, which stay as they are. Should a
    /// later macOS stop asking, the colour change returns and nothing else breaks.
    private static let pinActiveAppearance: Void = {
        let answer: @convention(block) (AnyObject) -> Bool = { _ in true }
        class_addMethod(NotchPanel.self, NSSelectorFromString("_hasActiveAppearance"), imp_implementationWithBlock(answer), "c@:")
    }()

    /// One above the menu bar, level with the status items, and below the window that reveals a full-screen app's
    /// title bar. On a notched display a full-screen app keeps an invisible "mouse detection" window at
    /// `.mainMenu + 2` over the menu-bar row, grown over the title bar while that is down; its tracking area shows
    /// and hides the title bar. A panel above it that takes the pointer there makes the app miss the pointer
    /// leaving, as it still finds it inside, and the title bar stays down. Below it, the app's tracking is never cut.
    /// A status item made later could sit over the open panel at this level, so the controller brings the panel to
    /// the front each time it opens.
    static let level: NSWindow.Level = .mainMenu + 1

    // Key only for text input inside a module (becomesKeyOnlyIfNeeded); never main.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    // Allow the frame to cover the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Clicks in a non-key panel go straight to SwiftUI.
final class NotchHostingView: NSHostingView<NotchRootView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
protocol NotchDropHandling: AnyObject {
    func dragUpdated(at screenPoint: CGPoint, pasteboard: NSPasteboard) -> NSDragOperation
    func dragExited()
    func canAcceptDrop() -> Bool
    func performDrop(_ pasteboard: NSPasteboard) -> Bool
    /// The drag of the activity's files out of the bar ended (`operation` empty: cancelled or refused).
    func ownDragEnded(operation: NSDragOperation)
}

/// The panel's content view: hosts SwiftUI, is the drag destination for the whole panel and the drag source for
/// the activity's files.
@MainActor
final class NotchContainerView: NSView, NSDraggingSource {
    weak var dropHandler: NotchDropHandling?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(DragPasteboard.registeredTypes)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func screenPoint(_ info: any NSDraggingInfo) -> CGPoint {
        window?.convertPoint(toScreen: info.draggingLocation) ?? info.draggingLocation
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropHandler?.dragUpdated(at: screenPoint(sender), pasteboard: sender.draggingPasteboard) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropHandler?.dragUpdated(at: screenPoint(sender), pasteboard: sender.draggingPasteboard) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { dropHandler?.dragExited() }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropHandler?.canAcceptDrop() ?? false
    }

    /// Starts dragging `files` out of the bar from `event` (a mouse-dragged event), one item per file in a pile.
    func beginFileDrag(_ files: [URL], event: NSEvent) -> NSDraggingSession? {
        guard !files.isEmpty else { return nil }
        let origin = convert(event.locationInWindow, from: nil)
        let side: CGFloat = 40
        let items = files.enumerated().map { index, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let image = (NSImage(contentsOf: url) ?? NSWorkspace.shared.icon(forFile: url.path)).copy() as? NSImage ?? NSImage()
            image.size = NSSize(width: side, height: side)
            let offset = CGFloat(min(index, 4)) * 3
            item.setDraggingFrame(NSRect(x: origin.x - side / 2 + offset, y: origin.y - side / 2 - offset, width: side, height: side), contents: image)
            return item
        }
        let session = beginDraggingSession(with: items, event: event, source: self)
        session.draggingFormation = .pile
        session.animatesToStartingPositionsOnCancelOrFail = true
        return session
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dropHandler?.ownDragEnded(operation: operation)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropHandler?.performDrop(sender.draggingPasteboard) ?? false
    }
}
