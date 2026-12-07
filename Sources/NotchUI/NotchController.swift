import AppKit
import Carbon.HIToolbox
import NotchCore
import Observation
import QuartzCore
import SwiftUI
import os

/// Settings owned by NotchUI.
public enum NotchSettings {
    /// Hovering the notch opens the panel (otherwise hover only swells it and a click opens).
    public static let openOnHover = SettingsKey("notch.openOnHover", default: true)
    /// ⌃⌥N toggles the panel.
    public static let hotkeyEnabled = SettingsKey("notch.hotkeyEnabled", default: true)
    /// The panel opens on the tab that was used last rather than on Home.
    public static let reopenLastPage = SettingsKey("notch.reopenLastPage", default: false)
    /// The tab used last (a module id), empty for Home. Written by the notch, not shown in Settings.
    public static let lastPage = SettingsKey("notch.lastPage", default: "")
    /// How the user arranged Home; `nil` until it is first edited, which keeps the default Home.
    public static let homeArrangement = SettingsKey<HomeArrangement?>("notch.homeArrangement", default: nil)
}

/// Owns the notch window: placement, click-through, hover/drag/drop detection, the hotkey and the expanded panel.
@MainActor
public final class NotchController: NotchControlling {
    private let allModules: [any NotchModule]
    /// Nudges from outside the modules (the update notice), shown and answered like a module's.
    private let otherNudgeSources: [any NudgeSource]
    private let services: AppServices
    private let settings: SettingsStore
    private let directories: AppDirectories
    private let debug: DebugOptions
    private let log = Log.logger("notch")

    let model: NotchViewModel
    private var machine = NotchStateMachine()
    /// What arranging Home has stored and how far the panel has moved for it.
    private var arranging = HomeSaving()
    /// An arrangement with a new grid (`nil` inside: none stored), not yet in the model: the next render sizes the panel
    /// for it and gives it to the model in the same transaction.
    private var pendingArrangement: HomeArrangement??
    private var metrics: ScreenMetrics = NotchController.placeholderMetrics
    private var running = false
    /// `--force-state` / `--demo`: user input does not change the state.
    private let pinned: Bool

    private var panel: NotchPanel?
    private var container: NotchContainerView?
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Menus and popovers of the panel's open now.
    private var openMenus = OpenMenus()
    private var buttonHeld = false
    private var timerTasks: [NotchTimer: Task<Void, Never>] = [:]
    /// Bumped whenever a timer is (re)scheduled or cancelled; a firing task whose token is stale does nothing.
    private var timerGenerations: [NotchTimer: Int] = [:]
    private let clock = ContinuousClock()
    private var expiryTask: Task<Void, Never>?
    private var nudgeExpiryTask: Task<Void, Never>?
    /// Shown by `--force-state nudge` and `--demo` when no module has a nudge. Made once, so its countdown runs.
    private let sampleNudge = Nudge.sample()
    private var demoTask: Task<Void, Never>?
    private var toggleKey: HotKey?
    private var frameMonitor: FrameRateMonitor?
    private var fullscreen = false
    /// What the current activity's text asks of the wings (`WingText.request(for:)`), before clamping.
    private var wingRequest = WingRequest.none
    /// Room before the nearest menu-bar status item right of the notch, re-measured on activity, app, Space and
    /// screen changes and every few seconds (status items come and go).
    private var statusRoom: CGFloat?
    private var statusTask: Task<Void, Never>?
    private var moduleSignature: [ModuleSignature] = []
    private var drag = DragTracking()
    /// A press on a bar whose activity carries files: a click or the start of a drag, not decided yet.
    private var press: BarPress?
    /// The pointer left the bar; a held activity is released at this instant (the leave delay).
    private var holdReleaseAt: NotchInstant?
    private var holdTask: Task<Void, Never>?
    /// Called once when the welcome card is answered.
    private var welcomeAnswered: (@MainActor () -> Void)?

    private struct ModuleSignature: Equatable { var id: ModuleID; var placement: PanelPlacement }

    private struct DragTracking {
        /// Drag pasteboard change count while the mouse was last up.
        var baseline = 0
        var baselineTakenAt = ContinuousClock.now
        /// The mouse went down in our own panel (e.g. dragging a shelf item out): not a drop candidate.
        var internalSource = false
        var active = false
        var preview: [DropItem]?
        var previewChangeCount = -1
        var optionKey = false
        var accepted = false
        var poll: Task<Void, Never>?
    }

    public init(
        modules: [any NotchModule], services: AppServices, settings: SettingsStore, directories: AppDirectories,
        debug: DebugOptions = DebugOptions(), nudgeSources: [any NudgeSource] = []
    ) {
        self.allModules = modules
        self.otherNudgeSources = nudgeSources
        self.services = services
        self.settings = settings
        self.directories = directories
        self.debug = debug
        self.pinned = debug.demo || debug.forceState.flatMap(NotchState.init(rawValue:)) != nil
        self.model = NotchViewModel(layout: NotchGeometry.layout(metrics: Self.placeholderMetrics, state: .closed))
    }

    // MARK: - Lifecycle

    public func start() {
        guard !running else { return }
        running = true
        if services.notch == nil { services.notch = self }
        machine.openOnHover = settings.get(NotchSettings.openOnHover)
        machine.remembersPage = settings.get(NotchSettings.reopenLastPage)
        let lastPage = settings.get(NotchSettings.lastPage)
        machine.rememberedPage = lastPage.isEmpty ? nil : ModuleID(lastPage)
        model.onSelectPage = { [weak self] page in self?.send(.selectPage(page)) }
        model.onOpenSettings = { [weak self] in
            guard let self else { return }
            self.services.openSettings?(nil)
            self.send(.collapse)
        }
        model.onEditHome = { [weak self] on in self?.send(on ? .beginEditing : .endEditing) }
        model.onWelcomeDone = { [weak self] in self?.send(.endWelcome) }
        model.onArrange = { [weak self] arrangement in self?.saveArrangement(arrangement) }
        model.onAddColumn = { [weak self] arrangement, leading in self?.growArrangement(arrangement, toLeading: leading) }
        // The module clears its nudge; observing `nudge` brings the notch back to rest.
        model.onNudgeAction = { [weak self] nudge in self?.nudgeOwner(nudge)?.performNudgeAction(nudge.id) }
        model.onNudgeDismiss = { [weak self] nudge in self?.nudgeOwner(nudge)?.dismissNudge(nudge.id) }

        let panel = NotchPanel()
        let container = NotchContainerView(frame: .zero)
        container.dropHandler = self
        let hosting = NotchHostingView(rootView: NotchRootView(model: model))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        container.addSubview(hosting)
        panel.contentView = container
        self.panel = panel
        self.container = container

        rebuildScreen()
        refreshModules()
        observeSettings()
        installMonitors()
        installObservers()
        refreshDragBaseline()
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.running else { return }
                self.measureStatusItems()
            }
        }

        panel.orderFrontRegardless()
        applyDebugOptions()
        prewarm()
        log.notice("started; notch \(self.model.layout.notchRect.debugDescription, privacy: .public)")
    }

    public func stop() {
        guard running else { return }
        running = false
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        for task in timerTasks.values { task.cancel() }
        timerTasks.removeAll()
        expiryTask?.cancel()
        nudgeExpiryTask?.cancel()
        demoTask?.cancel()
        statusTask?.cancel()
        holdTask?.cancel()
        press = nil
        drag.poll?.cancel()
        drag = DragTracking()
        toggleKey?.unregister(); toggleKey = nil
        frameMonitor?.stop(); frameMonitor = nil
        panel?.orderOut(nil)
        panel = nil
        container = nil
        if services.notch === self { services.notch = nil }
        machine = NotchStateMachine(openOnHover: machine.openOnHover, remembersPage: machine.remembersPage, rememberedPage: machine.rememberedPage)
    }

    private func prewarm() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, self.running else { return }
            self.model.warming = true
            try? await Task.sleep(for: .milliseconds(250))
            self.model.warming = false
        }
    }

    // MARK: - NotchControlling

    public func expand(page: ModuleID?) { send(.expand(page: page)) }
    public func collapse() { send(.collapse) }
    public func toggle() { send(.toggle) }

    /// Opens the panel on the welcome card, a moment after launch so the notch has settled, and calls `answered` once
    /// it is answered (its button, Escape, or the panel closing some other way). For a fresh install only.
    public func welcome(answered: @escaping @MainActor () -> Void) {
        welcomeAnswered = answered
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.running else { return }
            self.send(.beginWelcome)
        }
    }

    /// Opens the panel on Home in edit mode (the playground's `--edit-home`).
    public func editHome() {
        if machine.state != .expanded { send(.expand(page: nil)) }
        send(.selectPage(nil))
        send(.beginEditing)
    }

    /// Stores an edit of Home at once. Modules that are switched off keep their entries, off Home where their
    /// box would now overlap one.
    ///
    /// The model takes it at once, and a grid that changed size resizes the panel in the same pass: waiting for the
    /// settings observer let the editor draw the new grid for a moment in a panel still sized for the old one. That
    /// grid reaches the model inside the render (`pendingArrangement`), never just before it.
    ///
    /// While arranging, columns it added (by a "+" past an edge, or by "+" in the band making room) grow the panel to
    /// their side, `leading` or the trailing one, so the boxes already there stay where they are on screen.
    private func saveArrangement(_ arrangement: HomeArrangement, leading: Bool = false, render shouldRender: Bool = true) {
        let save = arranging.save(
            arrangement, over: settings.get(NotchSettings.homeArrangement), shown: model.arrangement,
            editing: machine.editing, leading: leading
        )
        settings.set(NotchSettings.homeArrangement, save.stored)
        let stored = settings.get(NotchSettings.homeArrangement)
        if save.regridded {
            // Given to the model by the render that sizes the panel for it: this one, or the caller's next (arranging
            // ending).
            pendingArrangement = stored
            if shouldRender { render(from: machine) }
        } else {
            model.arrangement = stored
        }
    }

    /// A column added while arranging: on the side it was added, so the panel grows that way and the boxes stay put.
    private func growArrangement(_ arrangement: HomeArrangement, toLeading: Bool) {
        saveArrangement(arrangement, leading: toLeading)
    }

    /// When arranging ends (Done, Escape or the panel closing): the columns and rows left empty are removed, so Home
    /// never keeps blank space it grew for, and the panel goes back under the notch's centre, in the same render.
    private func trimArrangement() {
        let stored = settings.get(NotchSettings.homeArrangement)
        if let trimmed = arranging.end(stored: stored, modules: PanelContent.homeModules(model.modules)) {
            saveArrangement(trimmed, render: false)
        }
    }

    /// The grid the expanded panel is sized for: Home's on Home, and on a tab the same wherever Home's is larger than
    /// the standard one (`HomeGrid.tabGrid(forHome:)`), so moving between Home and a tab never resizes the panel.
    private var panelGrid: HomeSize {
        let home = (pendingArrangement ?? model.arrangement)?.grid
        return machine.page == nil ? home ?? HomeGrid.standard : HomeGrid.tabGrid(forHome: home)
    }

    // MARK: - State

    private func send(_ event: NotchEvent) {
        let before = machine
        let effects = machine.send(event, now: clock.now)
        perform(effects)
        if before.rememberedPage != machine.rememberedPage {
            settings.set(NotchSettings.lastPage, machine.rememberedPage?.rawValue ?? "")
        }
        if !before.editing, machine.editing {
            arranging.begin(offset: PanelContent.homeOffset(model.modules, arrangement: model.arrangement))
        }
        if before.editing, !machine.editing { trimArrangement() }
        // The machine forgets an open menu as the panel collapses; so do the menus counted here.
        if before.state == .expanded, machine.state != .expanded { openMenus.reset() }
        if before.welcoming, !machine.welcoming, let answered = welcomeAnswered {
            welcomeAnswered = nil
            answered()
        }
        if before.visual != machine.visual { render(from: before) }
        updateHold(from: before)
    }

    /// Tracks the hold on an activity with files: pointer on the bar, the leave delay after it left, or our own drag.
    private func updateHold(from before: NotchStateMachine) {
        if machine.pointerInside, !before.pointerInside {
            holdReleaseAt = nil
            holdTask?.cancel()
        } else if !machine.pointerInside, before.pointerInside {
            let release = clock.now + NotchStateMachine.leaveDelay
            holdReleaseAt = release
            holdTask?.cancel()
            holdTask = Task { [weak self] in
                try? await Task.sleep(until: release, clock: .continuous)
                guard !Task.isCancelled else { return }
                self?.refreshActivity()
            }
        }
        if before.ownDragInFlight, !machine.ownDragInFlight { refreshActivity() }
    }

    private var holdingActivity: Bool {
        ActivityHold.isHolding(
            displayed: model.activity,
            pointerOnBar: machine.pointerInside && (machine.state == .activity || machine.state == .hover),
            ownDragInFlight: machine.ownDragInFlight, releaseAt: holdReleaseAt, now: clock.now
        )
    }

    private func perform(_ effects: [NotchEffect]) {
        for effect in effects {
            switch effect {
            case .schedule(let timer, let instant):
                timerTasks[timer]?.cancel()
                let generation = timerGenerations[timer, default: 0] &+ 1
                timerGenerations[timer] = generation
                timerTasks[timer] = Task { [weak self] in
                    try? await Task.sleep(until: instant, clock: .continuous)
                    guard !Task.isCancelled, let self, self.timerGenerations[timer] == generation else { return }
                    self.timerTasks[timer] = nil
                    self.send(.timer(timer))
                }
            case .cancel(let timer):
                timerGenerations[timer, default: 0] &+= 1
                timerTasks.removeValue(forKey: timer)?.cancel()
            case .hapticTick:
                Haptics.tick()
            }
        }
    }

    /// Lays the panel out for the machine's state, in one transaction with `alongside`: whatever else of the model the
    /// new layout is for.
    ///
    /// Nothing the new layout is sized for may change in the model just before it, outside the transaction. SwiftUI
    /// then applies that earlier change on its own as the layout is being set, while the layout still holds its old
    /// value, and the views it updates keep the old layout until the next render: the panel's outline or its content,
    /// whichever it reached, stayed at the old size or place while the rest moved on. A column added to Home showed it,
    /// with the grid cut off at both sides or shifted right until arranging ended.
    private func render(from before: NotchStateMachine, alongside changes: () -> Void = {}) {
        let layout = currentLayout()
        let animation = Self.animation(from: before.state, to: machine.state)
        let machine = machine
        let arrangement = pendingArrangement
        pendingArrangement = nil
        Motion.animate(animation) {
            changes()
            if let arrangement { model.arrangement = arrangement }
            model.state = machine.state
            model.page = machine.page
            model.dropTargeted = machine.dropTargeted
            model.hintVisible = HoverHint.isVisible(state: machine.state, openOnHover: machine.openOnHover)
            model.layout = layout
            model.editing = machine.editing
            model.welcoming = machine.welcoming
        }
        // Escape reaches the panel only while it is key: take key focus for editing and the welcome, hand it back after.
        let holding = machine.editing || machine.welcoming, held = before.editing || before.welcoming
        if holding, !held { panel?.makeKey() }
        if before.state == .expanded, machine.state != .expanded || (held && !holding) { relinquishKeyFocus() }
        // Level with the status items (`NotchPanel.level`), one made since could sit over the open panel.
        if machine.state == .expanded, before.state != .expanded { panel?.orderFrontRegardless() }
        updatePointer(NSEvent.mouseLocation)
    }

    private func currentLayout() -> NotchLayout {
        NotchGeometry.layout(
            metrics: metrics, state: machine.state, hasActivity: machine.hasActivity, wings: wingRequest,
            statusRoom: statusRoom, hoverHint: !machine.openOnHover, simulatedNotch: debug.simulateNotch, grid: panelGrid,
            arranging: machine.editing, offset: machine.editing ? arranging.offset : 0
        )
    }

    static func animation(from: NotchState, to: NotchState) -> Animation {
        switch to {
        case .expanded, .drop, .nudge: from.isOpen ? Motion.morph : Motion.open
        case .hover: Motion.open
        case .activity: from == .closed ? Motion.open : Motion.close
        case .closed: Motion.close
        }
    }

    // MARK: - Pointer, clicks, keys

    private func installMonitors() {
        let global: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: global, handler: { [weak self] event in
            let type = event.type
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.handleGlobal(type, at: location) }
        }) { monitors.append(m) }

        let local: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .keyDown]
        if let m = NSEvent.addLocalMonitorForEvents(matching: local, handler: { [weak self] event in
            let type = event.type
            let location = NSEvent.mouseLocation
            let inPanel = event.window != nil && event.window === self?.panel
            let keyCode = type == .keyDown ? Int(event.keyCode) : nil
            let consume = MainActor.assumeIsolated {
                if type == .leftMouseDragged, self?.pressBecomesDrag(at: location, event: event) == true { return true }
                return self?.handleLocal(type, at: location, inPanel: inPanel, keyCode: keyCode) ?? false
            }
            return consume ? nil : event
        }) { monitors.append(m) }
    }

    private func handleGlobal(_ type: NSEvent.EventType, at location: CGPoint) {
        switch type {
        case .mouseMoved:
            refreshDragBaselineIfIdle()
            updatePointer(location, moved: true)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            holdWhileButtonDown()
            if type == .leftMouseDown { beginMouseDown(fromPanel: false) }
            if !pinned, machine.state == .expanded, !model.layout.hits(location) { send(.clickOutside) }
        case .leftMouseDragged:
            updatePointer(location, moved: true)
            checkForDrag(at: location)
        default: break
        }
    }

    private func handleLocal(_ type: NSEvent.EventType, at location: CGPoint, inPanel: Bool, keyCode: Int?) -> Bool {
        switch type {
        case .mouseMoved, .leftMouseDragged:
            if type == .mouseMoved { refreshDragBaselineIfIdle() }
            updatePointer(location, moved: true)
        case .leftMouseDown, .rightMouseDown:
            holdWhileButtonDown()
            if type == .leftMouseDown { beginMouseDown(fromPanel: inPanel) }
            guard !pinned else { break }
            if inPanel, model.layout.hits(location) {
                guard type == .leftMouseDown else { break }
                let files = (machine.state == .activity || machine.state == .hover) ? (model.activity?.files ?? []) : []
                let press = BarPress(at: location, hasFiles: !files.isEmpty)
                if press.onPress == .click { send(.click) } else { self.press = press }
            } else if machine.state == .expanded {
                // A click in another window of this app (e.g. Settings).
                send(.clickOutside)
            }
        case .leftMouseUp:
            // Released without moving far enough to drag: the click that expands, as on any bar.
            if let press, press.onRelease == .click {
                self.press = nil
                send(.click)
            }
            press = nil
        case .keyDown:
            // Only when the panel itself is key (a module text field took focus): Esc is never taken from other apps.
            if keyCode == kVK_Escape, inPanel, machine.state == .expanded, !pinned {
                send(.escape)
                return true
            }
        default: break
        }
        return false
    }

    /// Starts dragging the activity's files once a press on the bar has moved past the threshold.
    private func pressBecomesDrag(at location: CGPoint, event: NSEvent) -> Bool {
        guard let press, press.onMove(to: location) == .drag else { return false }
        self.press = nil
        guard !pinned, machine.state == .activity || machine.state == .hover,
              let files = model.activity?.files, !files.isEmpty, let container,
              container.beginFileDrag(files, event: event) != nil
        else { return false }
        Haptics.tick()
        send(.ownDragBegan)
        return true
    }

    /// Makes the panel take mouse events exactly while the pointer is inside the interactive rect, and reports
    /// enter/exit to the state machine. `moved`: the pointer moved; otherwise the panel changed under it, and leaving
    /// that way waits for the pointer to move before the panel closes.
    private func updatePointer(_ location: CGPoint, moved: Bool = false) {
        guard let panel else { return }
        // A box dragged in Home's editor keeps the panel taking events past its edge until the button is up.
        let dragging = machine.editing && NSEvent.pressedMouseButtons & 1 != 0
        let inside = model.layout.hits(location) || (dragging && !panel.ignoresMouseEvents)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        guard !pinned else { return }
        switch NotchGeometry.pointerEvent(at: location, layout: model.layout, wasInside: machine.pointerInside) {
        case .pointerExited? where !moved: send(.pointerLeftByLayout)
        case let event?: send(event)
        case nil: if moved, !inside, machine.awaitingMove != nil { send(.pointerMoved) }
        }
    }

    /// A module text field may have made the panel key. Hand key focus back to the frontmost app's window
    /// (we never activated the app, so ordering the panel out and in again is enough).
    private func relinquishKeyFocus() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    // MARK: - Drag tracking

    /// A drag is in flight when the drag pasteboard changed since the mouse was last up. The baseline is taken at
    /// start, after each drag, and whenever the pointer moves with no button down (throttled), never from a
    /// mouse-down that might be handled after the drag already began.
    private func refreshDragBaseline() {
        drag.baseline = NSPasteboard(name: .drag).changeCount
        drag.baselineTakenAt = clock.now
    }

    private func refreshDragBaselineIfIdle() {
        guard !drag.active, clock.now - drag.baselineTakenAt > .milliseconds(250), NSEvent.pressedMouseButtons == 0 else { return }
        refreshDragBaseline()
    }

    /// A menu or popover began (`began`) or ended. One opened from the panel holds it open until it ends; any other
    /// (the status item's menu, Settings' pickers) is none of the panel's.
    private func menuChanged(_ menu: ObjectIdentifier?, began: Bool) {
        guard let menu else { return }
        let changed = began
            ? openMenus.began(menu, fromPanel: model.layout.hits(NSEvent.mouseLocation))
            : openMenus.ended(menu)
        if changed { send(.menuShown(openMenus.any)) }
    }

    /// A button went down: the panel does not close while it is held (a drag or a resize may take the pointer
    /// outside). Its release is read from the button state, since a drag session can swallow the mouse-up.
    private func holdWhileButtonDown() {
        guard !buttonHeld else { return }
        buttonHeld = true
        send(.mouseButton(held: true))
        Task { [weak self] in
            while NSEvent.pressedMouseButtons != 0 {
                try? await Task.sleep(for: .milliseconds(30))
            }
            guard let self else { return }
            self.buttonHeld = false
            self.send(.mouseButton(held: false))
        }
    }

    private func beginMouseDown(fromPanel: Bool) {
        drag.internalSource = fromPanel
        guard fromPanel else { return }
        // A drag out of our own panel (a shelf item) rewrites the drag pasteboard; rebase once the button is up again.
        Task { [weak self] in
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            self?.refreshDragBaseline()
        }
    }

    private func checkForDrag(at location: CGPoint) {
        guard !pinned, !drag.internalSource else { return }
        if !drag.active {
            guard NSPasteboard(name: .drag).changeCount != drag.baseline else { return }
            drag.active = true
            drag.preview = nil
            startDragPolling()
        }
        evaluateDrag(at: location)
    }

    /// Once a drag is known, poll the pointer and button: global drag events are not guaranteed for the whole session.
    private func startDragPolling() {
        drag.poll?.cancel()
        drag.poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                guard let self, !Task.isCancelled else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 {
                    self.finishDrag()
                    return
                }
                self.evaluateDrag(at: NSEvent.mouseLocation)
            }
        }
    }

    private func evaluateDrag(at location: CGPoint) {
        guard drag.active else { return }
        updatePointer(location, moved: true)
        let near = NotchGeometry.isNearForDrop(location, layout: model.layout)
        guard near else {
            if machine.state == .drop { send(.dragFar) }
            return
        }
        let accepted = dragAcceptance(NSPasteboard(name: .drag), option: NSEvent.modifierFlags.contains(.option))
        if accepted, machine.state != .drop {
            send(.dragNear)
        } else if !accepted, machine.state == .drop {
            send(.dragFar)
        }
    }

    /// Whether any enabled module would take the dragged content (cached per pasteboard generation and ⌥ state),
    /// updating the hint as a side effect.
    private func dragAcceptance(_ pasteboard: NSPasteboard, option: Bool) -> Bool {
        let count = pasteboard.changeCount
        if drag.preview != nil, drag.previewChangeCount == count, drag.optionKey == option { return drag.accepted }
        let preview = drag.previewChangeCount == count ? (drag.preview ?? DragPasteboard.preview(pasteboard)) : DragPasteboard.preview(pasteboard)
        let modules = enabledModules
        drag.preview = preview
        drag.previewChangeCount = count
        drag.optionKey = option
        drag.accepted = DropDecision.accepts(preview, optionKey: option, among: modules)
        if drag.accepted {
            let hint = DropRouter.hint(for: DropPayload(items: preview, optionKey: option), among: modules) ?? .fallback
            if hint != model.hint { Motion.animate(Motion.quick) { model.hint = hint } }
        }
        return drag.accepted
    }

    private func finishDrag() {
        drag.active = false
        drag.poll = nil
        drag.preview = nil
        refreshDragBaseline()
        send(.dragEnded)
    }

    /// Recomputed on every use: modules can be enabled or disabled at any time.
    private var enabledModules: [any NotchModule] {
        allModules.filter { CoreSettings.isEnabled($0.id, in: settings, fixtures: debug.fixtures) }
    }

    // MARK: - Modules and activities

    private func refreshModules() {
        let modules = enabledModules
        let arrangement = settings.get(NotchSettings.homeArrangement)
        let signature = modules.map { ModuleSignature(id: $0.id, placement: $0.placement) }
        if signature != moduleSignature || arrangement != model.arrangement {
            moduleSignature = signature
            let regridded = arrangement?.grid != model.arrangement?.grid
            if regridded {
                // A column or row added or removed: the panel grows or shrinks to the grid, in one transaction.
                pendingArrangement = arrangement
                render(from: machine, alongside: { model.modules = modules })
            } else {
                model.modules = modules
                model.arrangement = arrangement
            }
            // The open page's module was disabled or stopped being a page: fall back to Home.
            if machine.page != nil, PanelContent.pageModule(machine.page, in: modules) == nil {
                send(.selectPage(nil))
            }
            // The remembered page went the same way: the next opening is Home.
            if let remembered = machine.rememberedPage,
               PanelContent.pageModule(remembered, in: modules) == nil {
                machine.rememberedPage = nil
                settings.set(NotchSettings.lastPage, "")
            }
        }
        refreshActivity()
        refreshNudge()
        withObservationTracking {
            for module in allModules {
                _ = module.liveActivity
                _ = module.nudge
                _ = module.placement
            }
            for source in otherNudgeSources { _ = source.nudge }
            _ = settings.get(CoreSettings.disabledModules)
            _ = settings.get(CoreSettings.enabledModules)
            _ = settings.get(NotchSettings.homeArrangement)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.refreshModules()
            }
        }
    }

    private func refreshActivity() {
        let now = Date()
        let candidates = enabledModules.compactMap(\.liveActivity)
        let chosen = ActivityHold.select(
            candidates, now: now, fullscreen: fullscreen, displayed: model.activity, holding: holdingActivity
        )
        let request = chosen.map(WingText.request(for:)) ?? .none
        if chosen != model.activity || request != wingRequest {
            let textChanged = request != wingRequest
            wingRequest = request
            if textChanged { measureStatusItems(animate: false) }
            let layout = currentLayout()
            // Next track: each wing resizes on its own and the text cross-fades in one morph; glyphs ride the edges.
            Motion.animate(Motion.morph) {
                model.activity = chosen
                model.layout = layout
            }
            // The bar grew under, or shrank away from, a resting pointer.
            updatePointer(NSEvent.mouseLocation)
        }
        if !pinned { send(.activityChanged(chosen != nil)) }

        expiryTask?.cancel()
        if let next = candidates.compactMap(\.expiresAt).filter({ $0 > now }).min() {
            expiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow + 0.01))
                guard !Task.isCancelled else { return }
                self?.refreshActivity()
            }
        }
    }

    /// Picks the nudge on screen. Unlike most activities, nudges show over fullscreen apps too.
    private func refreshNudge() {
        let now = Date()
        let candidates = nudgeSources.compactMap(\.nudge)
        var chosen = NudgeArbiter.select(candidates, now: now)
        // `--force-state nudge` and `--demo` always have something to show.
        if chosen == nil, pinned, debug.demo || debug.forceState == NotchState.nudge.rawValue { chosen = sampleNudge }
        if chosen != model.nudge {
            let arrived = NudgeArrival.isNew(chosen, after: model.nudge)
            Motion.animate(Motion.morph) { model.nudge = chosen }
            if arrived, let chosen { announce(chosen) }
        }
        if !pinned { send(.nudgeChanged(chosen != nil)) }

        nudgeExpiryTask?.cancel()
        if let next = candidates.compactMap(\.expiresAt).filter({ $0 > now }).min() {
            nudgeExpiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow + 0.01))
                guard !Task.isCancelled else { return }
                self?.refreshNudge()
            }
        }
    }

    /// A new nudge: one tick, and VoiceOver reads it out even though focus is elsewhere.
    private func announce(_ nudge: Nudge) {
        Haptics.tick()
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: nudge.accessibilityLabel, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
    }

    /// The enabled modules, then the app's other sources.
    private var nudgeSources: [any NudgeSource] { Self.nudgeSources(modules: enabledModules, others: otherNudgeSources) }

    static func nudgeSources(modules: [any NotchModule], others: [any NudgeSource]) -> [any NudgeSource] {
        modules.map { $0 as any NudgeSource } + others
    }

    /// The source that published `nudge`, which is the one to answer it.
    private func nudgeOwner(_ nudge: Nudge) -> (any NudgeSource)? {
        Self.nudgeOwner(nudge, modules: enabledModules, others: otherNudgeSources)
    }

    /// An enabled module by its id, else the other source showing this very nudge.
    static func nudgeOwner(_ nudge: Nudge, modules: [any NotchModule], others: [any NudgeSource]) -> (any NudgeSource)? {
        if let module = modules.first(where: { $0.id == nudge.module }) { return module }
        return others.first { $0.nudge?.id == nudge.id }
    }

    /// Re-reads the status items right of the notch. Only matters while some wing text is asking for room.
    private func measureStatusItems(animate: Bool = true) {
        guard wingRequest.trailingTextWidth > 0 else { return }
        let room = StatusItems.trailingRoom(screen: metrics, notch: model.layout.notchRect)
        guard room != statusRoom else { return }
        statusRoom = room
        guard animate else { return }
        let layout = currentLayout()
        Motion.animate(Motion.morph) { model.layout = layout }
        updatePointer(NSEvent.mouseLocation)
    }

    private func refreshFullscreen() {
        let value = FullscreenDetector.current(screen: metrics)
        guard value != fullscreen else { return }
        fullscreen = value
        refreshActivity()
    }

    // MARK: - Settings

    private func observeSettings() {
        let openOnHover = settings.get(NotchSettings.openOnHover)
        let hotkeyEnabled = settings.get(NotchSettings.hotkeyEnabled)
        if openOnHover != machine.openOnHover { send(.setOpenOnHover(openOnHover)) }
        machine.remembersPage = settings.get(NotchSettings.reopenLastPage)
        if hotkeyEnabled, toggleKey == nil {
            toggleKey = HotKey(keyCode: kVK_ANSI_N, modifiers: HotKey.controlOption) { [weak self] in self?.send(.hotkey) }
            if toggleKey == nil { log.error("could not register ⌃⌥N") }
        } else if !hotkeyEnabled, let key = toggleKey {
            key.unregister()
            toggleKey = nil
        }
        withObservationTracking {
            _ = settings.get(NotchSettings.openOnHover)
            _ = settings.get(NotchSettings.hotkeyEnabled)
            _ = settings.get(NotchSettings.reopenLastPage)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.observeSettings()
            }
        }
    }

    // MARK: - Screens

    private func installObservers() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        func observe(_ c: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (NotchController) -> Void) {
            let token = c.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
            observers.append((c, token))
        }
        observe(center, NSApplication.didChangeScreenParametersNotification) { $0.rebuildScreen() }
        observe(workspace, NSWorkspace.didWakeNotification) { controller in
            Task { @MainActor [weak controller] in
                try? await Task.sleep(for: .milliseconds(600))
                controller?.rebuildScreen()
            }
        }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { controller in
            controller.refreshFullscreen()
            controller.measureStatusItems()
            // The menu bar settles after the space animation; look again once it has.
            Task { @MainActor [weak controller] in
                try? await Task.sleep(for: .milliseconds(800))
                controller?.refreshFullscreen()
                controller?.measureStatusItems()
            }
        }
        // A menu or popover of the panel's (the Show menu, a picker) sits outside the panel: it holds the panel open.
        func observeMenu(_ name: Notification.Name, began: Bool) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let menu = (note.object as AnyObject?).map(ObjectIdentifier.init)
                MainActor.assumeIsolated { self?.menuChanged(menu, began: began) }
            }
            observers.append((center, token))
        }
        observeMenu(NSMenu.didBeginTrackingNotification, began: true)
        observeMenu(NSMenu.didEndTrackingNotification, began: false)
        observeMenu(NSPopover.willShowNotification, began: true)
        observeMenu(NSPopover.didCloseNotification, began: false)
        // "Hide Others" can hide an accessory app; the notch must never disappear with it.
        observe(center, NSApplication.didHideNotification) { _ in NSApp.unhideWithoutActivation() }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { controller in
            controller.refreshFullscreen()
            controller.measureStatusItems()
        }
    }

    /// The built-in notched display, else the primary display (with a virtual notch).
    private static func notchScreen() -> NSScreen? {
        NSScreen.screens.first { ScreenMetrics(screen: $0).hasNotch } ?? NSScreen.screens.first
    }

    private func rebuildScreen() {
        guard running, let screen = Self.notchScreen() else { return }
        metrics = ScreenMetrics(screen: screen)
        let layout = currentLayout()
        panel?.setFrame(layout.windowFrame, display: true)
        container?.frame = CGRect(origin: .zero, size: layout.windowFrame.size)
        model.layout = layout
        refreshFullscreen()
        measureStatusItems()
        updatePointer(NSEvent.mouseLocation)
    }

    private static let placeholderMetrics = ScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
        safeTop: 0, auxLeft: nil, auxRight: nil
    )

    // MARK: - Debug options

    private func applyDebugOptions() {
        if debug.dumpMetrics { dumpMetrics() }
        if debug.fps, let container {
            let monitor = FrameRateMonitor(
                context: { [weak self] in self.map { "\($0.model.state.rawValue)\($0.model.page.map { " " + $0.rawValue } ?? "")" } ?? "" },
                report: { [weak self] text in self?.model.fpsText = text }
            )
            monitor.start(on: container)
            frameMonitor = monitor
        }
        if debug.demo {
            startDemo()
        } else if let forced = debug.forceState.flatMap(NotchState.init(rawValue:)) {
            force(forced, page: debug.page, targeted: false)
        } else if let name = debug.forceState {
            log.error("unknown --force-state \(name, privacy: .public)")
        }
    }

    private func force(_ state: NotchState, page: ModuleID?, targeted: Bool) {
        let before = machine
        if state == .drop {
            let sample = DropPayload(items: [.file(URL(fileURLWithPath: "/tmp/Sample.png"))])
            model.hint = DropRouter.hint(for: sample, among: enabledModules) ?? .fallback
        }
        machine = NotchStateMachine(
            state: state, page: page, hasActivity: model.activity != nil, hasNudge: model.nudge != nil,
            openOnHover: machine.openOnHover, dropTargeted: targeted,
            remembersPage: machine.remembersPage, rememberedPage: machine.rememberedPage
        )
        render(from: before)
    }

    private func startDemo() {
        let firstPage = PanelContent.pages(enabledModules).first?.id
        let steps: [(NotchState, ModuleID?, Bool)] = [
            (.closed, nil, false), (.activity, nil, false), (.hover, nil, false), (.nudge, nil, false), (.drop, nil, false),
            (.drop, nil, true),
            (.activity, nil, false), (.expanded, nil, false), (.expanded, firstPage, false), (.expanded, nil, false),
            (.activity, nil, false),
        ]
        demoTask = Task { [weak self] in
            var index = 0
            while !Task.isCancelled {
                guard let self else { return }
                let (state, page, targeted) = steps[index % steps.count]
                self.force(state, page: page, targeted: targeted)
                index += 1
                try? await Task.sleep(for: .seconds(1.6))
            }
        }
    }

    private func dumpMetrics() {
        func r(_ rect: CGRect) -> String {
            "(\(rect.minX), \(rect.minY), \(rect.width)×\(rect.height))"
        }
        var lines = ["metrics frame=\(r(metrics.frame)) visible=\(r(metrics.visibleFrame)) safeTop=\(metrics.safeTop) "
            + "hasNotch=\(metrics.hasNotch) menuBar=\(metrics.menuBarHeight) scale=\(metrics.scale) fps=\(metrics.maximumFramesPerSecond)"]
        let notch = metrics.effectiveNotchRect(simulated: debug.simulateNotch)
        lines.append("notch \(r(notch))\(debug.simulateNotch != nil || !metrics.hasNotch ? " (virtual)" : "")")
        for state in NotchState.allCases {
            let l = NotchGeometry.layout(metrics: metrics, state: state, hasActivity: true, simulatedNotch: debug.simulateNotch)
            lines.append("\(state.rawValue): window=\(r(l.windowFrame)) shape=\(r(l.shapeRect)) visible=\(r(l.visibleRect)) hit=\(l.hitRect.isNull ? "none" : r(l.hitRect)) radii=\(l.topRadius)/\(l.bottomRadius)")
        }
        print(lines.joined(separator: "\n"))
    }
}

// MARK: - Drops

extension NotchController: NotchDropHandling {
    func dragUpdated(at screenPoint: CGPoint, pasteboard: NSPasteboard) -> NSDragOperation {
        guard machine.state == .drop, !machine.ownDragInFlight else { return [] }
        let accepted = dragAcceptance(pasteboard, option: NSEvent.modifierFlags.contains(.option))
        let inside = accepted && model.layout.hits(screenPoint)
        send(inside ? .dropTargetEntered : .dropTargetExited)
        return inside ? .copy : []
    }

    func dragExited() { send(.dropTargetExited) }

    /// Also true just after a highlighted target gave up waiting, so a late drop still lands.
    func canAcceptDrop() -> Bool { machine.acceptsDrop(now: clock.now) && !machine.ownDragInFlight }

    /// Returns false (so the source keeps its content) unless some module actually takes something.
    func ownDragEnded(operation: NSDragOperation) {
        refreshDragBaseline()
        // Pointer events may not have reached us during the session: learn where the pointer ended up first.
        updatePointer(NSEvent.mouseLocation)
        send(.ownDragEnded(accepted: !operation.isEmpty))
    }

    func performDrop(_ pasteboard: NSPasteboard) -> Bool {
        guard machine.acceptsDrop(now: clock.now), !machine.ownDragInFlight else { return false }
        let option = NSEvent.modifierFlags.contains(.option)
        let contents = DragPasteboard.read(pasteboard)
        let modules = enabledModules
        if contents.promises.isEmpty {
            let items = DropItems.resolve(fileURLs: contents.fileURLs, imageData: contents.imageData, text: contents.text)
            guard DropDecision.accepts(items, optionKey: option, among: modules) else { return false }
            deliver(items, option: option, to: modules)
        } else {
            // Receive only promises whose types some module accepts, so nothing unwanted is written to Downloads.
            let wanted = DropDecision.acceptedPromises(contents.promises.map(\.fileTypes), optionKey: option, among: modules)
            guard !wanted.isEmpty else { return false }
            let receivers = wanted.map { contents.promises[$0] }
            let downloads = directories.downloads
            Task { [weak self] in
                let urls = await FilePromises.receive(receivers, into: downloads)
                self?.deliver(DropItems.resolve(fileURLs: urls, imageData: nil, text: nil), option: option, to: modules)
            }
        }
        drag.active = false
        drag.poll?.cancel()
        drag.poll = nil
        drag.preview = nil
        refreshDragBaseline()
        send(.dropped)
        return true
    }

    private func deliver(_ items: [DropItem], option: Bool, to modules: [any NotchModule]) {
        guard !items.isEmpty else { log.notice("drop had no readable items"); return }
        let routes = DropRouter.route(DropPayload(items: items, optionKey: option), among: modules)
        if routes.isEmpty { log.notice("no module accepted \(items.count) dropped item(s)") }
        for route in routes {
            guard let module = modules.first(where: { $0.id == route.module }) else { continue }
            Task { await module.handleDrop(route.payload) }
        }
    }
}

// MARK: - Frame-time overlay

/// Display-link driven frame pacing monitor for `--fps`. Shows the last half second on screen and prints every
/// half second that dropped frames (plus a heartbeat every 2 s) with the state that was showing.
@MainActor
final class FrameRateMonitor: NSObject {
    private var link: CADisplayLink?
    private var stats = FrameStats()
    private var windowStart: Double?
    private var windowFrames = 0
    private var droppedAtWindowStart = 0
    private var lastPrint: Double = 0
    private let context: () -> String
    private let report: (String) -> Void

    init(context: @escaping () -> String, report: @escaping (String) -> Void) {
        self.context = context
        self.report = report
    }

    func start(on view: NSView) {
        let link = view.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        stats.record(timestamp: link.timestamp, frameInterval: link.targetTimestamp - link.timestamp)
        windowFrames += 1
        guard let start = windowStart else { windowStart = link.timestamp; return }
        let elapsed = link.timestamp - start
        guard elapsed >= 0.5 else { return }
        let fps = Double(windowFrames - 1) / elapsed
        let dropped = stats.dropped - droppedAtWindowStart
        let text = String(format: "%.0f fps · worst %.1f ms · dropped %d (total %d)", fps, stats.worst * 1000, dropped, stats.dropped)
        report(text)
        if dropped > 0 || link.timestamp - lastPrint >= 2 {
            print("fps [\(context())] \(text)")
            lastPrint = link.timestamp
        }
        stats.resetWorst()
        droppedAtWindowStart = stats.dropped
        windowStart = link.timestamp
        windowFrames = 1
    }
}
