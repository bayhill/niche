/// The menus and popovers of the panel's own that are open now, which hold the panel open (`NotchEvent.menuShown`).
/// Every menu and popover in the app posts the same notifications, the status item's menu and Settings' pickers
/// included; only one opened from the panel is counted, and each by its identity, so an end with no begin, or a
/// second end, changes nothing.
struct OpenMenus: Equatable {
    private var open: Set<ObjectIdentifier> = []

    var any: Bool { !open.isEmpty }

    /// A menu or popover (`id`) began; `fromPanel`: the pointer was on the panel as it opened. Whether `any` changed.
    mutating func began(_ id: ObjectIdentifier, fromPanel: Bool) -> Bool {
        guard fromPanel else { return false }
        let was = any
        open.insert(id)
        return was != any
    }

    /// The panel collapsed: no menu of its own holds it any more, whether or not its end came. An end that never
    /// arrives (a begin AppKit posted with no end) would otherwise hold every later opening of the panel for good.
    mutating func reset() { open.removeAll() }

    /// A menu or popover (`id`) ended. Whether `any` changed.
    mutating func ended(_ id: ObjectIdentifier) -> Bool {
        let was = any
        open.remove(id)
        return was != any
    }
}
