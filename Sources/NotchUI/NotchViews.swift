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
                        .symbolEffect(.breathe, options: .repeating, isActive: !reduceMotion)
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
                // Over the page, so an icon's hover label can hang below the band.
                .zIndex(1)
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
    @State private var tooltips = BandTooltips()

    var body: some View {
        let side = max(0, (bodyWidth - notchWidth) / 2)
        let pages = PanelContent.pages(model.modules)
        // The trailing side holds Settings and, on Home, Edit; the leading side Home and as many tabs as fit.
        let leadingCount = BandLayout.leadingTabs(pages.count, leadingWidth: side - PanelLayout.contentInsets.leading)
        let leading = Array(pages.prefix(leadingCount))
        let trailing = Array(pages.dropFirst(leadingCount))
        if model.welcoming {
            welcoming(side: side)
        } else if model.editing {
            editing(leading: max(0, side + notchOffset), trailing: max(0, side - notchOffset))
        } else {
            browsing(side: side, pages: pages, leading: leading, trailing: trailing)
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

    private func browsing(side: CGFloat, pages: [PageEntry], leading: [PageEntry], trailing: [PageEntry]) -> some View {
        let tooltips = tooltips
        return HStack(spacing: 0) {
            HStack(spacing: BandLayout.spacing) {
                BandButton(symbol: "house", label: "Home", selected: model.page == nil, selection: selection, tooltipEdge: .leading) {
                    model.onSelectPage(nil)
                }
                .motionAppear(0)
                tabs(leading, from: 1)
                Spacer(minLength: 0)
            }
            .padding(.leading, PanelLayout.contentInsets.leading)
            .frame(width: side)

            Color.clear.frame(width: notchWidth)

            HStack(spacing: BandLayout.spacing) {
                Spacer(minLength: 0)
                tabs(trailing, from: leading.count + 1)
                // The panel's own buttons stand apart from the tabs.
                if !trailing.isEmpty { Color.clear.frame(width: BandLayout.groupGap) }
                if model.page == nil {
                    BandButton(symbol: "rectangle.3.group", label: "Arrange Home", selected: false, selection: selection) {
                        model.onEditHome(true)
                    }
                    .motionAppear(pages.count + 1)
                }
                BandButton(
                    symbol: "gearshape", label: "Niche Settings", selected: false, selection: selection, tooltipEdge: .trailing
                ) {
                    model.onOpenSettings()
                }
                .motionAppear(pages.count + 1)
            }
            .padding(.trailing, PanelLayout.contentInsets.trailing)
            .frame(width: side)
        }
        .environment(tooltips)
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
    /// Which edge of the button its tooltip lines up with: the outermost buttons keep theirs inside the panel.
    var tooltipEdge: HorizontalAlignment = .center
    let action: () -> Void
    @Environment(BandTooltips.self) private var tooltips

    var body: some View {
        Button {
            tooltips.dismiss()
            action()
        } label: {
            Label(label, systemImage: symbol)
        }
        .buttonStyle(PlainIconButtonStyle(size: BandLayout.iconSize, tint: selected ? .primary : .secondary))
        .background {
            if selected {
                Circle().fill(Tokens.Colors.cardFill)
                    .overlay { Circle().strokeBorder(Tokens.Colors.cardStroke, lineWidth: 1) }
                    .matchedGeometryEffect(id: "band.selection", in: selection)
            }
        }
        .onHover { inside in tooltips.hover(label, inside: inside) }
        // Below the button, hanging over the page rather than the icons beside it.
        .overlay(alignment: Alignment(horizontal: tooltipEdge, vertical: .top)) {
            if tooltips.shown == label {
                BandTooltip(text: label)
                    .offset(y: BandLayout.iconSize + BandTooltip.gap)
                    .transition(.opacity)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The band's tooltips, drawn by Niche because the system's never show here: the panel does not take focus from the
/// app in front, and AppKit shows tooltips only in the active app. They behave as the system's do: the first appears
/// after a rest of a second, the next at once while one has just been showing, and a click puts it away.
@MainActor @Observable
final class BandTooltips {
    /// The label of the button whose tooltip shows.
    private(set) var shown: String?
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// Until when the next tooltip shows without the rest, as the system's do while moving along a toolbar.
    @ObservationIgnored private var warmUntil = Date.distantPast

    /// How long the pointer rests before the first tooltip shows.
    private let rest: Duration
    static let warmth: TimeInterval = 0.6

    init(rest: Duration = .seconds(1)) { self.rest = rest }

    func hover(_ label: String, inside: Bool) {
        pending?.cancel()
        if inside {
            if Date() < warmUntil {
                shown = label
                return
            }
            let rest = rest
            pending = Task { [weak self] in
                try? await Task.sleep(for: rest)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { self?.shown = label }
            }
        } else if shown == label {
            shown = nil
            warmUntil = Date().addingTimeInterval(Self.warmth)
        }
    }

    func dismiss() {
        pending?.cancel()
        shown = nil
        warmUntil = .distantPast
    }
}

/// The system tooltip's look: its font, a small rounded box of the dark appearance's tooltip grey with a hairline
/// edge, and a soft shadow.
private struct BandTooltip: View {
    let text: String
    nonisolated static let gap: CGFloat = 8

    var body: some View {
        Text(text)
            .font(Font(NSFont.toolTipsFont(ofSize: 0)))
            .foregroundStyle(Color(white: 0.92))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(white: 0.19), in: .rect(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color(white: 1, opacity: 0.14), lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct PageContainer: View {
    let model: NotchViewModel
    let grid: HomeSize
    /// The room around the grid while arranging (zero otherwise), which the editor's "+" buttons live in.
    var margins: CGSize = .zero
    /// Home is back from being arranged: its boxes are already in view, so they do not arrive again one by one.
    @State private var settlesFromArranging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    .frame(width: page.width, height: page.height)
                    .motionAppear(1)
                    .id(module.id)
                    .transition(.notchContent(reduceMotion: reduceMotion))
            } else {
                // Home and its arranging cross-fade inside one container, around boxes that stay put; the container
                // is what arrives and leaves with a tab. Centred on each other: the arranging view has the same room
                // on both sides, so the two grids coincide whichever sets the width.
                ZStack(alignment: .top) {
                    if model.editing {
                        HomeEditView(model: model, grid: grid, margins: margins)
                            .transition(ArrangeTransition())
                    } else {
                        HomeView(
                            modules: model.modules, arrangement: model.arrangement, grid: grid,
                            arrives: !settlesFromArranging, onOpen: model.onSelectPage,
                            onArrange: { model.onEditHome(true) }, onOpenSettings: model.onOpenSettings
                        )
                        .transition(.opacity)
                    }
                }
                .transition(.notchContent(reduceMotion: reduceMotion))
            }
        }
        .onChange(of: model.editing) { _, editing in if editing { settlesFromArranging = true } }
        .onChange(of: model.page) { settlesFromArranging = false }
    }
}

struct HomeView: View {
    let modules: [any NotchModule]
    let arrangement: HomeArrangement?
    /// The grid the page is sized for: the arrangement's, unless the panel has not grown to it yet.
    var grid: HomeSize = HomeGrid.standard
    /// The boxes arrive one by one (`motionAppear`); false when Home only fades back in from being arranged.
    var arrives = true
    /// Selects a module's tab, which it always has: a double click on its box, anywhere its own controls do not take
    /// the click.
    var onOpen: (ModuleID) -> Void = { _ in }
    /// The empty Home's buttons.
    var onArrange: () -> Void = {}
    var onOpenSettings: () -> Void = {}

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let arrangement {
                arranged(
                    PanelContent.homeCards(modules, arrangement: arrangement),
                    anyBox: !PanelContent.homeCards(modules, arrangement: arrangement, all: true).isEmpty
                )
            } else {
                standard(PanelContent.dashboard(modules))
            }
        }
        .frame(width: PanelLayout.pageSize(for: grid).width, height: PanelLayout.pageSize(for: grid).height, alignment: .topLeading)
    }

    /// Today's Home: the cards in their slots, missing columns closed up and centred.
    @ViewBuilder private func standard(_ cards: [DashboardCard]) -> some View {
        let frames = DashboardLayout.frames(for: Set(cards.map(\.slot)))
        if cards.isEmpty { empty }
        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
            if let frame = frames[card.slot] {
                box(card.module, size: card.slot.homeBox.size, frame: frame, index: index)
            }
        }
    }

    /// The user's Home: each box where it was put; cells of a module with nothing to show stay empty.
    @ViewBuilder private func arranged(_ cards: [HomeCard], anyBox: Bool) -> some View {
        if !anyBox { empty }
        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
            box(card.module, size: card.box.size, frame: card.frame, index: index)
        }
    }

    private func box(_ module: any NotchModule, size: HomeSize, frame: CGRect, index: Int) -> some View {
        module.panelView()
            .environment(\.homeBoxSize, size)
            .frame(width: frame.width, height: frame.height)
            // Only a double click: a single one is the card's own, and is not held back waiting for a second.
            .contentShape(.rect)
            .onTapGesture(count: 2) { onOpen(module.id) }
            .accessibilityAction(named: "Open \(module.title)") { onOpen(module.id) }
            .modifier(Arrival(index: index + 1, arrives: arrives))
            .offset(x: frame.minX, y: frame.minY)
    }

    /// `motionAppear`, or nothing when the box is already in view.
    private struct Arrival: ViewModifier {
        let index: Int
        let arrives: Bool
        func body(content: Content) -> some View {
            if arrives { content.motionAppear(index) } else { content }
        }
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
