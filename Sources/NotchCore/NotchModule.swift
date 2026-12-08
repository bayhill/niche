import Observation
import SwiftUI

/// Where a module's `panelView()` appears in the expanded panel.
public enum PanelPlacement: Sendable, Equatable {
    /// A card on the Home dashboard, in this slot until the user arranges Home, and a tab of its own (`tabOrder`).
    /// NotchUI sizes the card; the view must fill whatever frame it is given.
    case dashboard(DashboardSlot)
    /// A full-width page with its own icon in the top band, and no box on Home until the user puts it there. Lower
    /// `order` comes first.
    case page(order: Int)
    /// No panel UI (live activity and drops only).
    case hidden
}

/// Home's default layout: three columns; the leading column is split in two. Each slot is a box of `HomeGrid`
/// (`homeBox`); the user's own arrangement of Home, which NotchUI keeps, starts from these.
/// Approximate card sizes at the default panel size are in `PanelLayout`.
/// Assignment: Next meeting `leadingTop`, Claude sessions `leadingBottom`, Now Playing `center`, Convert `trailing`.
public enum DashboardSlot: Sendable, Equatable, CaseIterable {
    case leadingTop, leadingBottom, center, trailing
}

/// The contract every feature implements. One instance per module for the app's lifetime.
///
/// Conformers are `@MainActor @Observable final class`es. NotchUI observes `liveActivity` and whatever
/// `panelView()` reads, so plain stored properties are enough to drive the UI.
@MainActor
public protocol NotchModule: AnyObject, Observable {
    var id: ModuleID { get }
    /// Short human name ("Shelf"). Shown in tooltips and Settings.
    var title: String { get }
    /// SF Symbol for the page icon and Settings sidebar.
    var symbol: String { get }
    /// Permissions the module needs. The app shows these in onboarding; the module must not prompt on its own
    /// unless `ModuleContext.mayPrompt` is true.
    var requirements: [PermissionRequirement] { get }
    /// Where the module appears until the user arranges Home: a card in its slot as well as its tab, its tab alone, or
    /// nowhere (a module with no panel).
    var placement: PanelPlacement { get }
    /// Where its tab sits in the band, lowest first; ties keep module order. Default: a page's `order`, else last.
    var tabOrder: Int { get }
    /// The sizes the module's box can have on Home: every span from its smallest sizes up to the grid.
    /// `panelView()` reads the size it got from `\.homeBoxSize` and lays out by its shape (`HomeFit`), given the room.
    /// Default: from its own card's size up, or from the whole standard grid up for a page; none when hidden.
    var homeSizes: HomeSizes { get }
    /// Observed. Whether the module has anything to show in a Home box now. `false` leaves its cells empty (they stay
    /// its own); its tab shows whatever there is. Default `true`.
    var hasHomeContent: Bool { get }
    /// Observed. `nil` when there is nothing worth showing beside the notch.
    var liveActivity: LiveActivity? { get }
    /// Observed. A message that makes the notch grow on its own until the user answers it; `nil` almost always.
    var nudge: Nudge? { get }

    /// Begin work. Idempotent: a second call while running is a no-op. Must return quickly; long work goes in tasks.
    func start(_ context: ModuleContext) async
    /// Stop timers, monitors, child processes. Idempotent.
    func stop()

    /// The module's UI. Built only from the NotchCore design kit. Called often; keep it cheap.
    func panelView() -> AnyView

    /// Whether (and how much) this module wants a dragged item. Pure and fast: called during drag tracking.
    func dropAcceptance(for item: DropItem) -> DropAcceptance
    /// Text for the drop target while dragging the given items (already filtered to ones this module would receive).
    func dropHint(for items: [DropItem]) -> DropHint?
    /// Take ownership of dropped items. Only called with items this module accepted.
    func handleDrop(_ payload: DropPayload) async

    /// The user clicked the nudge's action button. The module does what the label says and clears the nudge.
    func performNudgeAction(_ id: Nudge.ID)
    /// The user dismissed the nudge. The module clears it and never publishes this id again.
    func dismissNudge(_ id: Nudge.ID)

    /// Settings pane content, or `nil` for none. Standard macOS `Form` controls bound to `SettingsStore`.
    func settingsView() -> AnyView?
    /// A note above the settings pane, or `nil` for none. Unlike the pane it stays usable while the module is off, so
    /// it can say what turning the module off left to do by hand, with a link to do it. Called whether or not the
    /// module has started, so it reads what it needs from `settings`.
    func settingsNotice(_ settings: SettingsStore) -> AnyView?
}

public extension NotchModule {
    var requirements: [PermissionRequirement] { [] }
    var tabOrder: Int {
        if case .page(let order) = placement { return order }
        return Int.max
    }
    var homeSizes: HomeSizes { placement.defaultHomeSizes }
    var hasHomeContent: Bool { true }
    var liveActivity: LiveActivity? { nil }
    var nudge: Nudge? { nil }
    func stop() {}
    func dropAcceptance(for item: DropItem) -> DropAcceptance { .reject }
    func dropHint(for items: [DropItem]) -> DropHint? { nil }
    func handleDrop(_ payload: DropPayload) async {}
    func performNudgeAction(_ id: Nudge.ID) {}
    func dismissNudge(_ id: Nudge.ID) {}
    func settingsView() -> AnyView? { nil }
    func settingsNotice(_ settings: SettingsStore) -> AnyView? { nil }
}
