import Rune
import RuneMotion

/// Default height of the navigation bar before text scaling or safe-area padding.
public let navBarHeight: Float = 44

public struct NavigationPage<State> {
    fileprivate var key: String
    fileprivate var title: String
    fileprivate var content: El<State>
    fileprivate var backLabel: String?
    fileprivate var hideBackButton = false
    fileprivate var hideBar = false
    fileprivate var leading: [El<State>] = []
    fileprivate var trailing: [El<State>] = []
    fileprivate var barFill: Color?
    fileprivate var background: Color?
    fileprivate var initialFocus: String?
    fileprivate var focusReturn: String?

    public init(_ key: String, _ title: String, _ content: El<State>) {
        self.key = key
        self.title = title
        self.content = content
    }

    public init(key: String, title: String, content: El<State>) { self.init(key, title, content) }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func backLabel(_ label: String) -> Self { with { $0.backLabel = kitNonblank(label) } }
    public func hideBackButton(_ hide: Bool = true) -> Self { with { $0.hideBackButton = hide } }
    public func hideBar(_ hide: Bool = true) -> Self { with { $0.hideBar = hide } }
    public func leading(_ item: El<State>) -> Self { with { $0.leading.append(item) } }
    public func trailing(_ item: El<State>) -> Self { with { $0.trailing.append(item) } }
    public func barFill(_ color: Color) -> Self { with { $0.barFill = color } }
    public func background(_ color: Color) -> Self { with { $0.background = color } }
    /// Preferred descendant when this page becomes active after navigation.
    public func initialFocus(_ key: String) -> Self { with { $0.initialFocus = kitNonblank(key) } }
    /// Element to restore on the previous page when this page is popped.
    public func focusReturn(_ key: String) -> Self { with { $0.focusReturn = kitNonblank(key) } }
}

public enum NavigationSizing: Sendable, Hashable {
    case fill
    case fitContent
}

/// Build the active page, plus its transition partner only while animating.
/// Bind the stack for automatic back navigation, or supply an onBack handler
/// when the application owns route changes.
public struct NavigationStack<State, ID> {
    private let key: String
    private let stack: NavigationStackState<ID>
    private var sizing = NavigationSizing.fill
    private var insets: SIMD4<Float> = .zero
    private var padBottom = true
    private var reduced = false
    private var dir = Direction.ltr
    private var name: String?
    private var backTitle = "Back"
    private var barHeight: Float?
    private var edgeSwipe = true
    private var swipeEdge: SwipeEdge?
    private var pointerSwipe = false
    private var escapePops = true
    private var motion: Spring?
    private var render: ((ID) -> NavigationPage<State>)?
    private var actions = NavigationActions<State, ID>()

    public init(_ key: String, _ state: NavigationStackState<ID>) {
        self.key = key
        stack = state
    }

    public init(key: String, _ state: NavigationStackState<ID>) { self.init(key, state) }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    public func sizing(_ sizing: NavigationSizing) -> Self { with { $0.sizing = sizing } }
    /// Measure the active page only. Transition underlays and departing pages remain pinned.
    public func fitContent() -> Self { sizing(.fitContent) }

    public func withCx(_ cx: Cx<State>) -> Self { safeArea(cx.safeArea()).reducedMotion(cx.isReducedMotion()) }

    /// Insets follow CSS order, starting at the top and proceeding clockwise.
    public func safeArea(_ insets: [Float]) -> Self {
        with { builder in
            for index in 0..<4 {
                builder.insets[index] = index < insets.count && insets[index].isFinite ? max(0, insets[index]) : 0
            }
        }
    }

    public func padBottomSafeArea(_ pad: Bool) -> Self { with { $0.padBottom = pad } }
    public func reducedMotion(_ enabled: Bool = true) -> Self { with { $0.reduced = enabled } }
    public func direction(_ direction: Direction) -> Self { with { $0.dir = direction } }
    public func label(_ label: String) -> Self { with { $0.name = kitNonblank(label) } }
    public func defaultBackLabel(_ label: String) -> Self { with { $0.backTitle = kitNonblank(label) ?? $0.backTitle } }
    public func barHeight(_ points: Float) -> Self {
        points.isFinite && points > 0 ? with { $0.barHeight = points } : self
    }
    public func edgeSwipe(_ enabled: Bool) -> Self { with { $0.edgeSwipe = enabled } }
    public func swipeEdge(_ edge: SwipeEdge) -> Self { with { $0.swipeEdge = edge } }
    public func pointerEdgeSwipe(_ enabled: Bool = true) -> Self { with { $0.pointerSwipe = enabled } }
    public func escapePops(_ enabled: Bool) -> Self { with { $0.escapePops = enabled } }
    public func motion(_ spring: Spring) -> Self { with { $0.motion = spring } }
    public func page(_ render: @escaping (ID) -> NavigationPage<State>) -> Self { with { $0.render = render } }
    public func bind(_ path: WritableKeyPath<State, NavigationStackState<ID>>) -> Self { bindLens(.init(path)) }
    public func bindLens(_ lens: Headless.Lens<NavigationStackState<ID>>) -> Self { with { $0.actions.lens = lens } }
    public func onBack(_ action: @escaping (inout State, inout Tx) -> Void) -> Self { onBackHandler(TxHandler(action)) }
    public func onBackHandler(_ handler: TxHandler) -> Self { with { $0.actions.onBack = handler } }
    public func onPop(_ action: @escaping (inout State, ID, inout Tx) -> Void) -> Self {
        with { $0.actions.onPop = action }
    }

    /// Commit a push at the input timestamp and schedule the transition deadline.
    public static func push(_ state: inout NavigationStackState<ID>, id: ID, tx: inout Tx) {
        for case .wakeAt(_, let due) in state.pushAt(id, now: tx.clock) { tx.wakeAt(due) }
    }

    /// Pop the active page and schedule its transition deadline. At the root this returns nil.
    @discardableResult
    public static func pop(_ state: inout NavigationStackState<ID>, tx: inout Tx) -> ID? {
        var popped: ID?
        for effect in state.popAt(tx.clock) {
            switch effect {
            case let .popped(id): popped = id
            case let .wakeAt(_, due): tx.wakeAt(due)
            default: break
            }
        }
        return popped
    }

    public func build(_ kit: Kit) -> El<State> {
        let rtl = dir == .rtl
        let disableMotion = reduced || stack.reducedMotion
        let animation: Anim<Float> = disableMotion ? .instant : .spring(motion ?? kit.motion.disclosure)
        let config = stack.swipeConfig
        let slot = NavigationSlide.current(key)
        slot.sync(stack, rtl: rtl, reduced: disableMotion)
        let back = actions.back(slot, rtl: rtl, reduced: disableMotion)
        let drag = stack.canPop && (edgeSwipe || pointerSwipe)
            ? actions.dragHandler(slot, rtl: rtl, reduced: reduced, config: config) : nil
        let shadow = kit.shadowLayers(kit.elevation.floating)
        var layers: [El<State>] = []
        let activePage = page(for: stack.top)
        let focusSync = planFocusSync(slot, activePage)

        func active() -> El<State> {
            layer(kit, activePage, .active, showBack: stack.canPop, back: back)
        }
        func underlay(_ id: ID, showBack: Bool) -> El<State> {
            layer(kit, page(for: id), .underlay, showBack: showBack, back: nil)
                .inert().a11yHidden().liveOffset(slot.underlay.smoothWith(animation))
        }
        func scrim() -> El<State> {
            el().key("\(key)-scrim").pin(top: 0, right: 0, bottom: 0, left: 0)
                .bg(kit.c.black).liveOpacity(slot.opacity.smoothWith(animation)).inert().a11yHidden()
        }

        // The host can reduce motion independently of the app-owned phase.
        // Keep direct manipulation live while dropping transition-only layers.
        let phase = disableMotion && !stack.isSwiping ? .idle : stack.phase
        switch phase {
        case .idle:
            var front = active()
            if disableMotion { front = front.transition(.none) }
            layers.append(front.liveOffset(slot.top.binding))
        case let .pushing(from, _, _):
            layers.append(underlay(from, showBack: false))
            layers.append(scrim())
            var front = active().shadows(shadow)
            if !disableMotion, slot.width > 0 {
                let start = Transition.offset(x: rtl ? -slot.width : slot.width, y: 0)
                front = front.transition(.asymmetric(insertion: start, removal: .identity))
                    .transitionMotion(animation, animation)
            }
            layers.append(front.liveOffset(slot.top.smoothWith(animation)))
        case let .popping(removed, _, _, _, _):
            layers.append(active().liveOffset(slot.underlay.smoothWith(animation)))
            layers.append(scrim())
            let departing = layer(kit, page(for: removed), .departing, showBack: true, back: nil)
                .shadows(shadow).inert().a11yHidden().liveOffset(slot.top.smoothWith(animation))
            layers.append(departing)
        case .swiping, .cancellingSwipe:
            if let previous = stack.previous {
                layers.append(underlay(previous, showBack: stack.depth > 2))
                layers.append(scrim())
            }
            layers.append(active().shadows(shadow).liveOffset(slot.top.smoothWith(animation)))
        }
        if let focusSync { layers.append(focusSync) }
        if pointerSwipe, let drag {
            let width = config.edgeWidth + (rtl ? insets.y : insets.w)
            let strip: El<State> = el().pin(top: 0, right: rtl ? 0 : nil, bottom: 0, left: rtl ? nil : 0)
                .key("\(key)-edge-strip").w(max(1, width)).touchDragAxis(true).onDrag(drag).a11yHidden()
            layers.append(strip)
        }
        var root: El<State>
        switch sizing {
        case .fill:
            root = el().wFull().hFull()
        case .fitContent:
            root = col().wFull().shrink(1).bg(activePage.background ?? kit.c.page)
            if disableMotion { root = root.frameMotion(Anim<Float>.instant) }
            else if let motion { root = root.frameMotion(motion) }
        }
        root = root.key(key).role(.navigation).label(name ?? "Navigation").dir(dir)
            .minW(0).minH(0).clipSoft(0)
            .onLayoutAny { rect, tx in
                if rect.count >= 3, rect[2].isFinite, rect[2] > 0 { slot.width = rect[2] }
                tx.liveOnly()
            }
            .children(layers)
        if stack.canPop {
            if edgeSwipe, let drag {
                root = root.onEdgeDrag(swipeEdge ?? (rtl ? .right : .left), width: config.edgeWidth, drag)
            }
            if let back {
                if escapePops { root = root.onEscapeHandler(back) }
                root = root.onKey { state, event, tx in
                    guard decodeNavigationKey(event) == .back else { return false }
                    back.call(&state, &tx)
                    return true
                }
            }
        }
        return root
    }

    private enum LayerKind { case active, underlay, departing }

    private func page(for id: ID) -> NavigationPage<State> {
        render?(id) ?? NavigationPage("empty", "", el())
    }

    private func layer(
        _ kit: Kit, _ page: NavigationPage<State>, _ kind: LayerKind, showBack: Bool, back: TxHandler?
    ) -> El<State> {
        let prefix = switch kind {
        case .active: key
        case .underlay: "\(key)-underlay"
        case .departing: "\(key)-departing"
        }
        let inFlow = sizing == .fitContent && kind == .active
        var layer: El<State> = col().key("\(prefix)-page-\(page.key)").bg(page.background ?? kit.c.page)
        layer = inFlow ? layer.wFull().shrink(1).minW(0).minH(0)
            : layer.pin(top: 0, right: 0, bottom: 0, left: 0)
        if kind == .active { layer = layer.focusable(true).tabIndex(-1).keyboardFocusOnly() }
        if !page.hideBar {
            layer = layer.child(bar(kit, page, prefix: prefix, active: kind == .active, showBack: showBack, back: back))
        }
        var body: El<State> = col().key("\(prefix)-body").wFull().minH(0).pl(insets.w).pr(insets.y)
        body = inFlow ? body.shrink(1) : body.grow()
        if padBottom, insets.z > 0 { body = body.pb(insets.z) }
        return layer.child(body.child(page.content))
    }

    private func bar(
        _ kit: Kit, _ page: NavigationPage<State>, prefix: String, active: Bool,
        showBack: Bool, back: TxHandler?
    ) -> El<State> {
        var leading = page.leading
        if showBack, !page.hideBackButton {
            let icon = dir == .rtl ? KitIcons.chevronRightThin : KitIcons.chevronLeft
            var button = Button<State>(key: "\(prefix)-back", page.backLabel ?? backTitle)
                .variant(.ghost).controlSize(.large).icon(icon)
            if let back { button = button.onPress(back) }
            leading.insert(button.build(kit), at: 0)
        }

        var title: El<State> = text(page.title).key("\(prefix)-title")
            .font(kit.ty.uiMedium).color(kit.c.textBase).truncate()
        if active {
            title = title.role(.heading)
            if kitNonblank(page.title) != nil { title = title.focusable(true).tabIndex(-1).keyboardFocusOnly() }
        }
        let center: El<State> = row().key("\(prefix)-bar-center")
            .pin(top: 0, right: 0, bottom: 0, left: 0).center().px(88).child(title)
        let height = barHeight ?? (navBarHeight + kit.textSize(28) - 28)
        var band: El<State> = row().key("\(prefix)-bar-row").wFull().h(height)
            .pl(8 + insets.w).pr(8 + insets.y).gap(8).centerY()
            .child(center)
            .child(row().key("\(prefix)-bar-leading").gap(4).centerY().shrink(1).minW(0).children(leading))
            .child(row().key("\(prefix)-bar-spacer").grow().a11yHidden())
            .child(row().key("\(prefix)-bar-trailing").gap(4).centerY().children(page.trailing))
        if active {
            band = band.role(.toolbar)
            if let label = kitNonblank(page.title) { band = band.label(label) }
        }
        let hairline: El<State> = el().key("\(prefix)-bar-divider").wFull()
            .h(kit.dividerThickness()).bg(kit.c.borderMuted).a11yHidden()
        return col().key("\(prefix)-bar").wFull().pt(insets.x)
            .bg(page.barFill ?? kit.c.bgBase).child(band).child(hairline)
    }
}

private extension NavigationStack {
    /// Each page remembers the key to restore one level below it. A multi-pop
    /// returns to the first removed page’s opener, even if the pages above it
    /// supplied other keys.
    func planFocusSync(_ slot: NavigationSlide, _ page: NavigationPage<State>) -> El<State>? {
        let generation = stack.focusGeneration
        let depth = stack.depth
        let isPop = stack.lastDirection == .pop
        let removed = slot.focusReturns.count > depth ? slot.focusReturns[depth] : nil
        if slot.focusReturns.count > depth {
            slot.focusReturns.removeSubrange(depth...)
        } else if slot.focusReturns.count < depth {
            slot.focusReturns.append(contentsOf: repeatElement(nil, count: depth - slot.focusReturns.count))
        }
        slot.focusReturns[depth - 1] = page.focusReturn
        if !isPop || slot.pendingReturn?.generation != generation { slot.pendingReturn = nil }
        if isPop, let removed { slot.pendingReturn = (generation, removed) }

        // Rendering a stack for the first time must leave the app's focus alone.
        if slot.lastFocusGeneration == nil { slot.lastFocusGeneration = generation }
        guard slot.lastFocusGeneration != generation else { return nil }
        let title = kitNonblank(page.title)
        let scope = "\(key)-page-\(page.key)"
        var candidates: [String] = []
        func append(_ candidate: String?) {
            if let candidate, !candidates.contains(candidate) { candidates.append(candidate) }
        }
        if isPop { append(slot.pendingReturn?.key) }
        append(page.initialFocus)
        if !page.hideBar && title != nil { append("\(key)-title") }
        append(scope)

        let due = stack.due?.due
        // Resolve against the mounted page. Titles can share the same key
        // across routes, whereas a user-selected focus inside this page wins.
        return el().key("\(key)-focus-sync-\(generation)")
            .size(0, 0).pin(top: 0, right: nil, bottom: nil, left: 0)
            .transition(.none).inert().a11yHidden()
            .onMountHandler(.any { tx in
                guard slot.lastFocusGeneration != generation else { tx.liveOnly(); return }
                if let title { tx.announce(title, .polite) }
                if let due { tx.wakeAt(due) }
                let ring = slot.pendingRing ?? (tx.byKeys || tx.isFocusVisible)
                tx.focusMountedPage(scope, candidates: candidates, ring: ring)
                slot.lastFocusGeneration = generation
                slot.pendingReturn = nil
                slot.pendingRing = nil
                tx.liveOnly()
            })
    }
}
