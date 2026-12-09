import NotchCore
import Observation
import SwiftUI

/// What the SwiftUI hierarchy renders. Mutated only by `NotchController`, inside `Motion.animate`.
@MainActor
@Observable
final class NotchViewModel {
    var state: NotchState = .closed
    var page: ModuleID?
    var dropTargeted = false
    /// `HoverHint.isVisible` for the current state and settings.
    var hintVisible = false
    var activity: LiveActivity?
    /// `NudgeArbiter`'s pick, shown while `state == .nudge`.
    var nudge: Nudge?
    var hint: DropHint = .fallback
    var layout: NotchLayout
    /// Enabled modules, in the order given to the controller.
    var modules: [any NotchModule] = []
    /// `NotchSettings.homeArrangement`: `nil` draws the default Home.
    var arrangement: HomeArrangement?
    /// Home is being arranged (`NotchStateMachine.editing`).
    var editing = false
    /// The welcome card shows in place of Home (`NotchStateMachine.welcoming`).
    var welcoming = false
    var fpsText: String?
    /// Briefly mounts the expanded panel and drop target invisibly at launch, so the first real open does not pay for
    /// building fonts, symbols and layers mid-animation.
    var warming = false

    @ObservationIgnored var onSelectPage: (ModuleID?) -> Void = { _ in }
    @ObservationIgnored var onOpenSettings: () -> Void = {}
    @ObservationIgnored var onEditHome: (Bool) -> Void = { _ in }
    @ObservationIgnored var onWelcomeDone: () -> Void = {}
    /// An edit of Home, already applied to `editable`: the controller stores it.
    @ObservationIgnored var onArrange: (HomeArrangement) -> Void = { _ in }
    /// A column added while arranging, and whether at the leading side: the panel grows to that side.
    @ObservationIgnored var onAddColumn: (HomeArrangement, Bool) -> Void = { _, _ in }
    @ObservationIgnored var onNudgeAction: (Nudge) -> Void = { _ in }
    @ObservationIgnored var onNudgeDismiss: (Nudge) -> Void = { _ in }

    init(layout: NotchLayout) { self.layout = layout }
}

struct NotchRootView: View {
    let model: NotchViewModel
    @Namespace private var heroNamespace

    var body: some View {
        let layout = model.layout
        NotchChrome(
            width: layout.shapeRect.width, height: layout.shapeRect.height, topRadius: layout.topRadius,
            bottomRadius: layout.bottomRadius, glass: layout.glassAmount, capHeight: layout.bandHeight
        ) {
            NotchContentView(model: model)
        }
        // Niche is an accessory app, almost never active, and its panel is seldom the key window. Drawn for an inactive
        // window, every native control greys out (a prominent button loses its colour) and reads as disabled. The panel
        // is always what is in front of the user, so its controls are drawn as active. The glass does not read this:
        // `NotchPanel.pinActiveAppearance` keeps it in its active look.
        .environment(\.controlActiveState, .key)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Niche")
        // A click on the nudge does not expand, so it gets no "Click to open" hint either.
        .accessibilityHint(
            model.state == .expanded || model.state == .nudge
                ? "" : HoverHint.text(hasFiles: !(model.activity?.files.isEmpty ?? true))
        )
        .opacity(layout.surfaceOpacity)
        .offset(x: layout.centerOffset)
        .frame(width: layout.windowFrame.width, height: layout.windowFrame.height, alignment: .top)
        .overlay(alignment: .bottom) {
            if let fps = model.fpsText {
                Text(fps)
                    .notchStyle(.numeric)
                    .padding(.horizontal, Tokens.Spacing.s)
                    .padding(.vertical, Tokens.Spacing.xs)
                    .background(Tokens.Colors.notchBlack.opacity(0.7), in: .capsule)
                    .padding(.bottom, Tokens.Spacing.xs)
            }
        }
        .environment(\.notchNamespace, heroNamespace)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
    }
}

/// The notch surface and the clipped content, with size, radii and glass interpolated together frame by frame,
/// so the outline, the glass and the content mask never drift apart mid-spring.
private struct NotchChrome<Content: View>: View, Animatable {
    var width: CGFloat
    var height: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat
    var glass: Double
    let capHeight: CGFloat
    let content: Content

    init(
        width: CGFloat, height: CGFloat, topRadius: CGFloat, bottomRadius: CGFloat, glass: Double, capHeight: CGFloat,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width; self.height = height; self.topRadius = topRadius; self.bottomRadius = bottomRadius
        self.glass = glass; self.capHeight = capHeight; self.content = content()
    }

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, Double>> {
        get { AnimatablePair(AnimatablePair(width, height), AnimatablePair(AnimatablePair(topRadius, bottomRadius), glass)) }
        set {
            width = newValue.first.first; height = newValue.first.second
            topRadius = newValue.second.first.first; bottomRadius = newValue.second.first.second
            glass = newValue.second.second
        }
    }

    var body: some View {
        let shape = NotchShape(topRadius: topRadius, bottomRadius: bottomRadius)
        ZStack(alignment: .top) {
            NotchSurface(shape: shape, capHeight: capHeight, glassAmount: glass)
                .frame(width: width, height: height)

            content
                .frame(width: width, height: height, alignment: .top)
                .clipShape(shape)
        }
        .frame(width: width, height: height, alignment: .top)
    }
}

private struct BlurFade: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        content.opacity(active ? 0 : 1).blur(radius: active ? 6 : 0)
    }
}

extension AnyTransition {
    /// Content of a state arriving or leaving: fade and un-blur, settling down from the band.
    static func notchContent(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .modifier(active: BlurFade(active: true), identity: BlurFade(active: false))
            .combined(with: .scale(scale: 0.96, anchor: .top))
    }
}

/// Each state's content has a fixed size (independent of the animating outline), so mid-spring frames only move and
/// mask it instead of laying it out again, and content that is leaving never reflows into a shrinking frame.
private struct NotchContentView: View {
    let model: NotchViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let layout = model.layout
        let notch = layout.notchRect.size
        ZStack(alignment: .top) {
            // Always mounted: its progress animates in the same transaction as the shape, so it grows, shrinks and
            // reverses with the swell spring instead of being inserted or removed.
            HoverHintView(
                progress: model.hintVisible ? 1 : 0, text: HoverHint.text(hasFiles: !(model.activity?.files.isEmpty ?? true))
            )
                .frame(width: notch.width + PanelLayout.hoverGrowth.width, height: PanelLayout.hoverGrowth.height)
                .padding(.top, layout.bandHeight)
                // Centred under the hardware notch, not under a bar made lopsided by unequal wings.
                .offset(x: layout.notchOffsetInShape)
                .allowsHitTesting(false)
            if model.state == .activity || model.state == .hover, let activity = model.activity {
                WingsView(activity: activity, notchWidth: notch.width, wings: layout.wings)
                    .frame(
                        width: NotchGeometry.bodyWidth(
                            model.state, notch: notch, hasActivity: true, wings: layout.wings, hoverHint: layout.hoverHint
                        ),
                        height: layout.bandHeight
                    )
                    .id(activity.id)
                    .transition(.notchContent(reduceMotion: reduceMotion))
            }
            if model.state == .nudge, let nudge = model.nudge {
                NudgeView(
                    nudge: nudge, bandHeight: layout.bandHeight,
                    onAction: { model.onNudgeAction(nudge) }, onDismiss: { model.onNudgeDismiss(nudge) }
                )
                // A different nudge replaces this one; a changed message on the same id updates in place.
                .id(nudge.id)
                .transition(.notchContent(reduceMotion: reduceMotion))
            }
            if model.state == .drop {
                DropTargetView(hint: model.hint, targeted: model.dropTargeted, bandHeight: layout.bandHeight)
                    .transition(.notchContent(reduceMotion: reduceMotion))
            }
            if model.warming && !model.state.isOpen {
                Group {
                    ExpandedView(
                        model: model, notchWidth: notch.width,
                        bodyWidth: NotchGeometry.bodyWidth(.expanded, notch: notch, hasActivity: true), bandHeight: layout.bandHeight,
                        grid: HomeGrid.standard
                    )
                    DropTargetView(hint: model.hint, targeted: false, bandHeight: layout.bandHeight)
                    NudgeView(nudge: model.nudge ?? .sample(), bandHeight: layout.bandHeight, onAction: {}, onDismiss: {})
                }
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .environment(\.notchNamespace, nil)
            }
            if model.state == .expanded {
                ExpandedView(
                    model: model, notchWidth: notch.width,
                    bodyWidth: NotchGeometry.bodyWidth(
                        .expanded, notch: notch, hasActivity: true, grid: layout.grid, arranging: layout.arranging
                    ),
                    bandHeight: layout.bandHeight, grid: layout.grid, arranging: layout.arranging,
                    notchOffset: layout.notchOffsetInShape
                )
                .transition(.notchContent(reduceMotion: reduceMotion))
            }
        }
    }
}

// MARK: - Wings

private struct WingsView: View {
    let activity: LiveActivity
    let notchWidth: CGFloat
    let wings: WingWidths

    var body: some View {
        HStack(spacing: 0) {
            // Left wing, outer edge inward: glyph, then the text running toward the notch.
            HStack(spacing: 0) {
                ActivityGlyphView(glyph: activity.leading)
                    .notchHero(activity.module)
                    .frame(width: PanelLayout.wingWidth)
                WingLine(text: wings.showsLeadingText ? activity.leadingText : nil, color: Tokens.Colors.textPrimary, alignment: .leading)
                    .padding(.trailing, WingText.innerInset)
            }
            .frame(width: wings.leading, alignment: .leading)

            Spacer(minLength: notchWidth)

            // Right wing, notch outward: the text, then the glyph at the outer edge.
            HStack(spacing: 0) {
                WingLine(text: wings.showsTrailingText ? activity.trailingText : nil, color: Tokens.Colors.textSecondary, alignment: .trailing)
                    .padding(.leading, WingText.innerInset)
                if let trailing = activity.trailing {
                    ActivityGlyphView(glyph: trailing).frame(width: PanelLayout.wingWidth)
                } else if wings.showsTrailingText {
                    Color.clear.frame(width: WingText.outerInset)
                } else {
                    Color.clear.frame(width: PanelLayout.wingWidth)
                }
            }
            .frame(width: wings.trailing, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activity.accessibilityLabel)
    }
}

/// "Click to open" below the notch, emerging from it as it swells.
private struct HoverHintView: View, Animatable {
    var progress: Double
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Text(text)
            .font(NotchTextStyle.wing.font)
            .foregroundStyle(Tokens.Colors.textSecondary)
            .lineLimit(1)
            .fixedSize()
            .scaleEffect(HoverHint.scale(progress: progress, reduceMotion: reduceMotion), anchor: .top)
            .opacity(progress)
            .accessibilityHidden(true)
    }
}

/// One line of wing text: never scaled, truncated with an ellipsis, cross-fading when it changes (next track).
private struct WingLine: View {
    let text: String?
    let color: Color
    let alignment: Alignment

    var body: some View {
        if let text, !text.isEmpty {
            Text(text)
                .font(NotchTextStyle.wing.font)
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
                .frame(maxWidth: .infinity, alignment: alignment)
        } else {
            Spacer(minLength: 0)
        }
    }
}

/// Renders every `ActivityGlyph` at wing size (about 18 pt).
struct ActivityGlyphView: View {
    let glyph: ActivityGlyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch glyph {
        case .symbol(let name, let tint, let pulse):
            Image(systemName: name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint.color)
                .symbolEffect(.pulse, options: .repeating, isActive: pulse && !reduceMotion)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18, height: 18)
        case .progress(let value):
            ProgressRing(progress: value, size: 16, lineWidth: 2.5)
        case .text(let text, let tint):
            Text(text)
                .font(NotchTextStyle.numeric.font)
                .foregroundStyle(tint.color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .contentTransition(.numericText())
                .padding(.horizontal, 3)
        case .countdown(let date):
            CountdownText(to: date).lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 3)
        case .image(let image):
            Image(decorative: image.cgImage, scale: 2)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.thumbnail, style: .continuous))
        case .equalizer(let playing):
            EqualizerBars(playing: playing)
        }
    }
}

// MARK: - Drop target

private struct DropTargetView: View {
    let hint: DropHint
    let targeted: Bool
    let bandHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: bandHeight)
            GlassCard(padding: Tokens.Spacing.m, highlighted: targeted) {
                HStack(spacing: Tokens.Spacing.m) {
                    Image(systemName: hint.symbol)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(targeted ? Tokens.Colors.accent : Tokens.Colors.textPrimary)
                        .symbolEffect(.bounce, value: targeted)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hint.title).notchStyle(.title).lineLimit(1)
                        if let subtitle = hint.subtitle { Text(subtitle).notchStyle(.caption).lineLimit(1) }
                    }
                    .contentTransition(.opacity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(EdgeInsets(top: Tokens.Spacing.xs, leading: Tokens.Spacing.m, bottom: Tokens.Spacing.m, trailing: Tokens.Spacing.m))
            .motionAppear(0)
        }
        .frame(width: PanelLayout.dropSize.width, height: bandHeight + PanelLayout.dropSize.height)
    }
}

// MARK: - Nudge

/// A module's `Nudge` below the band: symbol, title over message, countdown, the action and Dismiss, in one card
/// that keeps `PanelLayout.nudgeSize` whatever the text (lines truncate, the card never grows).
struct NudgeView: View {
    let nudge: Nudge
    let bandHeight: CGFloat
    let onAction: () -> Void
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The symbol column, matching the drop target's.
    static let symbolWidth: CGFloat = 32

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: bandHeight)
            GlassCard(padding: Tokens.Spacing.m) {
                HStack(spacing: Tokens.Spacing.m) {
                    Image(systemName: nudge.symbol)
                        .font(NotchTextStyle.display.font)
                        .imageScale(.large)
                        .foregroundStyle(Tokens.Colors.accent)
                        // Breathing asks for attention; turning round says something is under way.
                        .symbolEffect(.breathe, options: .repeating, isActive: !reduceMotion && !nudge.isWorking)
                        .symbolEffect(.rotate, options: .repeating, isActive: !reduceMotion && nudge.isWorking)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: Self.symbolWidth)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(nudge.title).notchStyle(.title).lineLimit(1).truncationMode(.tail)
                        Text(nudge.message).notchStyle(.caption).lineLimit(1).truncationMode(.tail)
                    }
                    .contentTransition(.opacity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(nudge.accessibilityLabel)
                    Spacer(minLength: 0)
                    if let countdown = nudge.countdown {
                        CountdownText(to: countdown).lineLimit(1).fixedSize()
                    }
                    if let actionTitle = nudge.actionTitle {
                        GlassButton(actionTitle, prominence: .accent, action: onAction).fixedSize()
                    }
                    GlassIconButton("xmark", label: "Dismiss", action: onDismiss)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(EdgeInsets(top: Tokens.Spacing.xs, leading: Tokens.Spacing.m, bottom: Tokens.Spacing.m, trailing: Tokens.Spacing.m))
        }
        .frame(width: PanelLayout.nudgeSize.width, height: bandHeight + PanelLayout.nudgeSize.height)
    }
}

// MARK: - Expanded panel

struct ExpandedView: View {
    let model: NotchViewModel
    let notchWidth: CGFloat
    let bodyWidth: CGFloat
    let bandHeight: CGFloat
    /// The Home grid the panel is sized for (`NotchLayout.grid`).
    let grid: HomeSize
    /// Home is being arranged: room around the grid for its "+" buttons (`NotchLayout.arranging`).
    var arranging = false
    /// How far right of the body's centre the notch is (`NotchLayout.notchOffsetInShape`).
    var notchOffset: CGFloat = 0

    var body: some View {
        let page = PanelLayout.pageSize(for: grid)
        let margins = arranging ? PanelLayout.arrangingMargins : .zero
        VStack(spacing: 0) {
            BandView(model: model, notchWidth: notchWidth, bodyWidth: bodyWidth, notchOffset: notchOffset)
                .frame(height: bandHeight)
            PageContainer(model: model, grid: grid, margins: margins)
                .frame(width: page.width + 2 * margins.width, height: page.height + margins.height)
                .padding(PanelLayout.contentInsets)
        }
        .frame(width: bodyWidth, height: bandHeight + PanelLayout.expandedSize(for: grid, arranging: arranging).height, alignment: .top)
    }
}

private struct BandView: View {
    let model: NotchViewModel
    let notchWidth: CGFloat
    let bodyWidth: CGFloat
    /// How far right of the body's centre the notch is: non-zero while the arranged panel sits off-centre.
    var notchOffset: CGFloat = 0
    @Namespace private var selection

    var body: some View {
        let side = max(0, (bodyWidth - notchWidth) / 2)
        let pages = PanelContent.pages(model.modules)
        // The trailing side holds Settings and, on Home, Arrange; the leading side Home, as many tabs as fit and "More".
        let split = BandLayout.leadingTabs(pages.count, leadingWidth: side - PanelLayout.contentInsets.leading)
        let leading = Array(pages.prefix(split.shown))
        let more = Array(pages.dropFirst(split.shown))
        if model.welcoming {
            welcoming(side: side)
        } else if model.editing {
            editing(leading: max(0, side + notchOffset), trailing: max(0, side - notchOffset))
        } else {
            browsing(side: side, pages: pages, leading: leading, more: more)
        }
    }

    /// While the welcome card shows: its title on the leading side, and nothing to choose until it is answered.
    private func welcoming(side: CGFloat) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: Tokens.Spacing.s) {
                // The app's own icon, the one time Niche introduces itself.
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                Text("Welcome to Niche")
                    .notchStyle(.title)
                    .lineLimit(1)
            }
            .padding(.leading, PanelLayout.contentInsets.leading + Tokens.Spacing.xs)
            .frame(width: side, alignment: .leading)
            .motionAppear(0)
            Spacer(minLength: 0)
        }
    }

    /// While Home is edited: the mode's name on the leading side; "+" and Done, both glass, on the trailing side. Done
    /// is the panel's one accent button.
    private func editing(leading: CGFloat, trailing: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text("Arrange Home")
                .notchStyle(.title)
                .lineLimit(1)
                .padding(.leading, PanelLayout.contentInsets.leading + Tokens.Spacing.xs)
                .frame(width: leading, alignment: .leading)
                .motionAppear(0)
            Color.clear.frame(width: notchWidth)
            // One container for the two glass controls side by side, as the system groups adjacent glass; the
            // spacing is under their gap, so they stay apart.
            GlassEffectContainer(spacing: BandLayout.spacing / 2) {
                HStack(spacing: BandLayout.spacing) {
                    AddWidgetMenu(model: model)
                        .motionAppear(1)
                    GlassButton("Done", prominence: .accent) { model.onEditHome(false) }
                        .fixedSize()
                        .motionAppear(2)
                }
            }
            .padding(.trailing, PanelLayout.contentInsets.trailing)
            .frame(width: trailing, alignment: .trailing)
        }
    }

    private func browsing(side: CGFloat, pages: [PageEntry], leading: [PageEntry], more: [PageEntry]) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: BandLayout.spacing) {
                BandButton(symbol: "house", label: "Home", selected: model.page == nil, selection: selection) {
                    model.onSelectPage(nil)
                }
                .motionAppear(0)
                tabs(leading, from: 1)
                if !more.isEmpty {
                    MoreTabsMenu(pages: more, model: model, selection: selection)
                        .motionAppear(leading.count + 1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, PanelLayout.contentInsets.leading)
            .frame(width: side)

            Color.clear.frame(width: notchWidth)

            HStack(spacing: BandLayout.spacing) {
                Spacer(minLength: 0)
                if model.page == nil {
                    BandButton(symbol: "rectangle.3.group", label: "Arrange Home", selected: false, selection: selection) {
                        model.onEditHome(true)
                    }
                    .motionAppear(pages.count + 1)
                }
                BandButton(symbol: "gearshape", label: "Niche Settings", selected: false, selection: selection) {
                    model.onOpenSettings()
                }
                .motionAppear(pages.count + 1)
            }
            .padding(.trailing, PanelLayout.contentInsets.trailing)
            .frame(width: side)
        }
    }

    private func tabs(_ pages: [PageEntry], from first: Int) -> some View {
        ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
            BandButton(symbol: page.symbol, label: page.title, selected: model.page == page.id, selection: selection) {
                model.onSelectPage(page.id)
            }
            .motionAppear(first + index)
        }
    }
}

/// The tabs that do not fit the band's leading side, in a native menu behind an ellipsis at its end. While one of them
/// is the page on screen, the ellipsis is the selected tab, and the menu ticks which.
private struct MoreTabsMenu: View {
    let pages: [PageEntry]
    let model: NotchViewModel
    let selection: Namespace.ID

    var body: some View {
        let selected = pages.contains { $0.id == model.page }
        GlassIconMenuButton("ellipsis", label: Self.title, kind: .plain, size: BandLayout.iconSize, tint: selected ? .primary : .secondary) {
            ForEach(pages) { page in
                Toggle(isOn: Binding(
                    get: { model.page == page.id },
                    set: { _ in AfterMenu.perform { model.onSelectPage(page.id) } }
                )) {
                    Label(page.title, systemImage: page.symbol)
                }
            }
        }
        .background {
            if selected {
                Circle().fill(Tokens.Colors.cardFill)
                    .overlay { Circle().strokeBorder(Tokens.Colors.cardStroke, lineWidth: 1) }
                    .matchedGeometryEffect(id: "band.selection", in: selection)
            }
        }
        .help(Self.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static let title = "More Tabs"
}

/// The band's "+" while arranging: a native menu of every feature not on Home, by its own symbol and name. A pick puts
/// it on Home, making room (`PanelContent.adding`). What cannot be added is decided before the menu opens, since a menu
/// closes on a pick: an item with no room even after making some is dimmed, and when none has room the menu says why.
private struct AddWidgetMenu: View {
    let model: NotchViewModel

    var body: some View {
        GlassIconMenuButton("plus", label: Self.title, size: BandLayout.iconSize) {
            let current = PanelContent.editable(model.modules, arrangement: model.arrangement)
            let choices = PanelContent.addChoices(model.modules, to: current)
            if choices.isEmpty {
                Text("Everything is on Home")
            } else {
                Section {
                    ForEach(choices) { choice in
                        Button {
                            guard let added = choice.added else { return }
                            Haptics.tick()
                            AfterMenu.perform { model.onArrange(added) }
                        } label: {
                            Label(choice.entry.title, systemImage: choice.entry.symbol)
                        }
                        .disabled(choice.added == nil)
                    }
                } header: {
                    if PanelContent.homeIsFull(choices) { Text("Home is full. Remove a widget to add another.") }
                }
            }
        }
    }

    static let title = "Add Widget"
}

/// Runs a native menu item's action once the menu is gone and the run loop is back in its default mode.
///
/// AppKit calls a picked item's action from inside the menu's tracking, while SwiftUI is still handling the press that
/// opened the menu. Deferred, a change that lays the panel out again starts an update of its own rather than one with
/// the menu's changes still pending in it, which SwiftUI would apply partway through (`NotchController.render`).
enum AfterMenu {
    static func perform(_ action: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { action() }
        }
    }
}

private struct BandButton: View {
    let symbol: String
    let label: String
    let selected: Bool
    let selection: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label(label, systemImage: symbol) }
            .buttonStyle(PlainIconButtonStyle(size: BandLayout.iconSize, tint: selected ? .primary : .secondary))
            .background {
                if selected {
                    Circle().fill(Tokens.Colors.cardFill)
                        .overlay { Circle().strokeBorder(Tokens.Colors.cardStroke, lineWidth: 1) }
                        .matchedGeometryEffect(id: "band.selection", in: selection)
                }
            }
            // The system's tooltip: the panel lets AppKit show it while Niche is not the active app (`NotchPanel`).
            .help(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PageContainer: View {
    let model: NotchViewModel
    let grid: HomeSize
    /// The room around the grid while arranging (zero otherwise), which the editor's "+" buttons live in.
    var margins: CGSize = .zero
    /// The arranging view is up, under Home or instead of it.
    ///
    /// A box going between two views as they cross-fade would only jump, and one fading into its twin dims and
    /// doubles its outline, so Home's own boxes do all the moving, on a view that stays put, and the two views trade
    /// places only when their boxes look the same in the same place. To arranging: the grid fades in under Home as its
    /// boxes go from filling the width to their cells and take arranging's resting look on the way (`ArrangedLook`),
    /// all in one movement; once they are there Home goes and arranging's boxes are simply there instead. Back: the
    /// reverse, Home's boxes there instead of arranging's and setting off at once, as the grid fades out.
    @State private var showsEditor = false
    /// Arranging is fading out under Home, still up so that it can leave its boxes out (`homeArrangingBoxesHidden`).
    @State private var editorLeaving = false
    /// Home is in view: alone, or over arranging while its boxes move. It stays up, unseen, while arranging is, so
    /// that it is there, at rest, the moment it is needed.
    @State private var showsHome = true
    /// Home's boxes fill its width, rather than sit in their cells looking as arranging's do (`homeFilled`).
    @State private var filled = true
    /// Counts the presses, so that a step waiting on an earlier one is dropped.
    @State private var run = 0
    /// The page whose view has finished arriving: until then its heroes go by ids of their own (`notchHeroArriving`).
    /// Only the glyph beside the notch flies into the panel; a box going to its tab shows no glyph flying between them.
    @State private var settledPage: ModuleID?
    @State private var settledOnce = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The notch's namespace for heroes, left out of Home while it is being arranged.
    @Environment(\.notchNamespace) private var namespace

    var body: some View {
        let page = PanelLayout.pageSize(for: grid)
        ZStack(alignment: .topLeading) {
            if model.welcoming {
                // Fixed content: today's page, centred in a page Home grew, never stretched to it.
                WelcomeView(onDone: model.onWelcomeDone)
                    .frame(width: PanelLayout.pageSize.width, height: PanelLayout.pageSize.height)
                    .frame(width: page.width, height: page.height)
                    .transition(.notchContent(reduceMotion: reduceMotion))
            } else if let module = PanelContent.pageModule(model.page, in: model.modules) {
                module.panelView()
                    .environment(\.tabGrid, grid)
                    .environment(\.notchHeroArriving, TabArrival.arriving(page: module.id, settled: settledPage, settledOnce: settledOnce))
                    .frame(width: page.width, height: page.height)
                    .motionAppear(1)
                    .id(module.id)
                    .transition(.notchContent(reduceMotion: reduceMotion))
            } else {
                // Home and its arranging in one container, which is what arrives and leaves with a tab. Centred on
                // each other: the arranging view has the same room on both sides, so the two grids coincide whichever
                // sets the width.
                ZStack(alignment: .top) {
                    if showsEditor {
                        HomeEditView(model: model, grid: grid, margins: margins)
                            .environment(\.homeArrangingBoxesHidden, showsHome)
                            // No hero while arranging: a widget's mark tied to its glyph beside the notch would trail
                            // its box as the box moves, rather than move with it.
                            .environment(\.notchNamespace, nil)
                            .opacity(editorLeaving ? 0 : 1)
                            .allowsHitTesting(model.editing)
                            .transition(.opacity)
                    }
                    HomeView(
                        modules: model.modules, arrangement: model.arrangement, grid: grid, onOpen: model.onSelectPage,
                        onArrange: { model.onEditHome(true) }, onOpenSettings: model.onOpenSettings
                    )
                    .environment(\.homeFilled, filled)
                    .environment(\.notchNamespace, model.editing ? nil : namespace)
                    // At once, whatever else the same update animates: arranging's boxes are exactly under Home's as
                    // they trade places, so nothing is seen to change.
                    .animation(nil) { $0.opacity(showsHome ? 1 : 0) }
                    .allowsHitTesting(showsHome && !model.editing)
                    .accessibilityHidden(!showsHome)
                }
                // Each view by its own page, so the one leaving keeps its ids while the one coming in has others.
                .environment(\.notchHeroArriving, TabArrival.arriving(page: nil, settled: settledPage, settledOnce: settledOnce))
                .transition(.notchContent(reduceMotion: reduceMotion))
            }
        }
        .onAppear {
            showsEditor = model.editing; showsHome = !model.editing; filled = !model.editing
            settledPage = model.page; settledOnce = true
        }
        .onChange(of: model.editing) { _, editing in arrange(editing) }
        .task(id: model.page) {
            // Settled once the tab's cross-fade is over; a later tab starts the wait again.
            guard model.page != settledPage else { return }
            try? await Task.sleep(for: .seconds(TabArrival.seconds))
            guard !Task.isCancelled else { return }
            settledPage = model.page
        }
        // The panel closing or opening settles the page it is on at once: closing, so the glyph flies back from a tab
        // switched to a moment before; opening, so it flies in, even within a moment of closing on another page.
        .onChange(of: model.state == .expanded) { settledPage = model.page }
    }

    /// To arranging and back (`showsEditor`). Each press is one movement on `Motion.morph`, the curve the panel makes
    /// and takes back the room around the grid with, so a quick second press turns everything back from wherever the
    /// first had got to. What a press leaves for later is dropped when another has come since (`run`).
    private func arrange(_ editing: Bool) {
        let morph = Motion.resolve(Motion.morph, reduceMotion: reduceMotion)
        run += 1
        let press = run
        // Either way Home has its boxes, still or back from arranging at once (its opacity is never animated): they
        // are the same boxes in the same place, so that is not seen.
        if editing {
            // One movement: the boxes go to their cells and take arranging's look as the grid fades in around them.
            // Home hands over when the spring is over and gone (`.removed`), not when it is logically complete: it is
            // then still some 1% past its end, 3 pt or so for one widget going from the whole width to a cell, which
            // would show as a twitch. Timed in a window, that is 0.33 to 0.54 s after the press, later the further
            // the boxes go; the boxes take no clicks until then.
            //
            // Arranging comes up in a transaction of its own, on the same curve, for its boxes to start in: a widget's
            // repeating effect (a working Claude session's pulse, a playing track's bars) is an animation that is
            // never removed, and one started in the handover's transaction kept the handover from ever coming, which
            // left every box unable to be moved or resized.
            withAnimation(morph) {
                showsEditor = true
                editorLeaving = false
            }
            withAnimation(morph, completionCriteria: .removed) {
                showsHome = true
                filled = false
            } completion: {
                // The boxes are in their cells, looking as arranging's own do: those are there instead.
                guard press == run else { return }
                showsHome = false
            }
        } else {
            withAnimation(morph, completionCriteria: .removed) {
                showsHome = true
                editorLeaving = true
                filled = true
            } completion: {
                guard press == run else { return }
                showsEditor = false
                editorLeaving = false
            }
        }
    }
}

/// When a view that came in with a tab has settled, for `PageContainer`.
enum TabArrival {
    /// How long a tab takes to come in, a little more than the panel's spring takes to come to rest.
    static let seconds = 0.6

    /// What the view showing `page` (`nil`: Home) names its heroes by while it is arriving, `nil` once it has settled
    /// and for the view that was settled, as it leaves. A panel that opens on a page has it settled at once
    /// (`settledOnce` false), so the glyph flies into it.
    static func arriving(page: ModuleID?, settled: ModuleID?, settledOnce: Bool) -> String? {
        guard settledOnce, page != settled else { return nil }
        return page?.rawValue ?? "home"
    }
}

struct HomeView: View {
    let modules: [any NotchModule]
    let arrangement: HomeArrangement?
    /// The grid the page is sized for: the arrangement's, unless the panel has not grown to it yet.
    var grid: HomeSize = HomeGrid.standard
    /// Selects a module's tab, which it always has: a double click on its box, anywhere its own controls do not take
    /// the click.
    var onOpen: (ModuleID) -> Void = { _ in }
    /// The empty Home's buttons.
    var onArrange: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    /// False on the way to arranging, while it is up, and until Home is back: the boxes are in their cells, looking as
    /// arranging draws them at rest (`ArrangedLook`).
    @Environment(\.homeFilled) private var filled

    var body: some View {
        ZStack(alignment: .topLeading) {
            let cards = PanelContent.drawnHome(modules, arrangement: arrangement, filled: filled)
            let anyBox = arrangement.map { !PanelContent.homeCards(modules, arrangement: $0, all: true).isEmpty } ?? !cards.isEmpty
            // Arranging has its own empty grid: the prompt goes as the boxes would.
            if !anyBox { empty.opacity(filled ? 1 : 0) }
            let editable = PanelContent.editable(modules, arrangement: arrangement)
            ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                box(card, index: index, resizable: PanelContent.resizable(card, in: editable))
            }
        }
        .frame(width: PanelLayout.pageSize(for: grid).width, height: PanelLayout.pageSize(for: grid).height, alignment: .topLeading)
    }

    private func box(_ card: HomeCard, index: Int, resizable: Bool) -> some View {
        let module = card.module, frame = card.frame
        return module.panelView()
            // Its size in cells, which picks its layout, and the room it is drawn in, wider where Home fills its width.
            .environment(\.homeBoxSize, card.box.size)
            .environment(\.homeBoxRoom, frame.size)
            .frame(width: frame.width, height: frame.height)
            .modifier(ArrangedLook(arranged: !filled, title: module.title, resizable: resizable))
            // Only a double click: a single one is the card's own, and is not held back waiting for a second.
            .contentShape(.rect)
            .onTapGesture(count: 2) { onOpen(module.id) }
            .accessibilityAction(named: "Open \(module.title)") { onOpen(module.id) }
            .motionAppear(index + 1)
            .offset(x: frame.minX, y: frame.minY)
    }

    /// Every feature that is on has a tab, so with any on, arranging is the way to fill Home; with none, Settings.
    private var empty: some View {
        let anyTab = !PanelContent.pages(modules).isEmpty
        return StatePrompt(
            symbol: "house", title: "Nothing on Home yet",
            message: anyTab ? "Widgets you add appear here." : "Turn on a feature in Niche Settings to add its widget.",
            action: anyTab
                ? StateAction("Arrange Home", perform: onArrange)
                : StateAction("Open Niche Settings", perform: onOpenSettings)
        )
    }
}

// MARK: - Welcome

/// The first launch's card, in place of Home: three tips, one line each, and the one button that answers it.
struct WelcomeView: View {
    let onDone: () -> Void

    /// The tips, in the order they are needed.
    static let tips: [(symbol: String, text: String)] = [
        ("cursorarrow.rays", "Hover over the notch or press ⌃⌥N to open Niche."),
        ("photo.on.rectangle.angled", "Drop images on the notch to convert them to WebP."),
        ("rectangle.3.group", "Arrange Home to choose its widgets."),
    ]

    var body: some View {
        VStack(spacing: Tokens.Spacing.m) {
            HStack(spacing: PanelLayout.gap) {
                ForEach(Array(Self.tips.enumerated()), id: \.offset) { index, tip in
                    GlassCard {
                        Image(systemName: tip.symbol)
                            .font(NotchTextStyle.display.font)
                            .foregroundStyle(Tokens.Colors.accent)
                            .frame(height: 28)
                            .accessibilityHidden(true)
                        Text(tip.text).notchStyle(.body).fixedSize(horizontal: false, vertical: true)
                    }
                    .motionAppear(index + 1)
                }
            }
            GlassButton("Continue", prominence: .accent, action: onDone)
                .fixedSize()
                .keyboardShortcut(.defaultAction)
                .motionAppear(Self.tips.count + 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome to Niche")
    }
}
