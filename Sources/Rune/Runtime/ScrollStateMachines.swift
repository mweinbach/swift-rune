import Foundation
import RuneMotion

// MARK: - Scroll Axis & Pixel Grid Helpers (`rune_motion::snap::grid`, `types.rs::AxisScroll`)

/// Direction flow and horizontal axis scroll helpers (`el::Flow`, `types.rs::AxisScroll`).
public enum ScrollAxisHelper: Sendable {
    public enum Flow: Sendable, Equatable, Hashable {
        case ltr
        case rtl
    }

    /// Horizontal scroll state (`types.rs::AxisScroll`).
    public struct AxisScroll: Sendable, Equatable {
        public var offset: Double
        public var v: Float
        public var max: Double
        public var glide: Float?
        public var aim: Double
        public var flow: Flow

        public init(
            offset: Double = 0.0,
            v: Float = 0.0,
            max: Double = 0.0,
            glide: Float? = nil,
            aim: Double = 0.0,
            flow: Flow = .ltr
        ) {
            self.offset = offset
            self.v = v
            self.max = max
            self.glide = glide
            self.aim = aim
            self.flow = flow
        }

        /// How far left the content draws, in points.
        public var shift: Double {
            switch flow {
            case .ltr: return offset
            case .rtl: return -offset
            }
        }

        /// `delta` points of physical movement (positive moving content right) as a change of `offset`.
        public func toward(_ delta: Double) -> Double {
            switch flow {
            case .ltr: return -delta
            case .rtl: return delta
            }
        }
    }

    /// Rounds `value` points to the 1/64 device-pixel grid at `scale` device pixels per point.
    @inlinable
    public static func grid(_ value: Float, scale: Float) -> Float {
        Snap.grid(value, scale: scale)
    }

    /// Clamps retarget velocity so a critically-damped glide redirected nearer mid-flight
    /// stops cleanly at `to` without overshooting (`offset.rs::retarget_v`).
    @inlinable
    public static func retargetV(spring: Spring, offset: Double, v: Float, to: Double) -> Float {
        let d = Float(offset - to)
        let most = spring.omega * abs(d)
        if v * d < 0 && abs(v) > most {
            return -(d >= 0 ? Float(1) : Float(-1)) * most
        }
        return v
    }
}

// MARK: - Drawn Offset Hold (`crates/rune/src/runtime/scroll/drawn.rs`)

/// Where a scroll viewport drew its content's vertical offset last frame, and the hold that
/// keeps a pinned end's pixel through a sub-pixel reversal (`drawn.rs::PixelHold`).
public enum PixelHold: Sendable, Equatable {
    case unseen
    case stepping(drawn: Double, dir: Int8, pinned: Bool)
    case holding(drawn: Double, dir: Int8)

    public static let `default`: PixelHold = .unseen

    // Existing Float callers can still use the original initializers and projection.
    @_disfavoredOverload
    public static func stepping(drawn: Float, dir: Int8, pinned: Bool) -> Self {
        .stepping(drawn: Double(drawn), dir: dir, pinned: pinned)
    }

    @_disfavoredOverload
    public static func holding(drawn: Float, dir: Int8) -> Self {
        .holding(drawn: Double(drawn), dir: dir)
    }

    public var y: Float { Float(y64) }

    public var y64: Double {
        switch self {
        case .unseen: 0
        case .stepping(let drawn, _, _), .holding(let drawn, _): drawn
        }
    }

    /// Keep Float grid idempotence in ordinary ranges and full precision beyond 2²⁴ quanta.
    internal static func grid(_ value: Double, _ scale: Float) -> Double {
        let q = 64 * Double(scale)
        guard value.isFinite, q.isFinite, q > 0 else { return value }
        let units = (value * q).rounded()
        if abs(units) < 16_777_216 { return Double(Float(units) / (64 * scale)) }
        return units.isFinite ? units / q : value
    }

    public func draw(exact: Float, offset: Float, pinned: Bool, scale: Float) -> (Float, PixelHold) {
        let (value, state) = draw(exact64: Double(exact), offset64: Double(offset), pinned: pinned, scale: scale)
        return (Float(value), state)
    }

    /// A reversal below 1/64 device pixel only holds a step taken while pinned.
    /// Even a held step always lands on the viewport's layout offset.
    public func draw(exact64 exact: Double, offset64 offset: Double, pinned: Bool, scale: Float) -> (Double, PixelHold) {
        let rounded = Self.grid(exact, scale)
        let (drawn, dir, steppedPinned): (Double, Int8, Bool)
        switch self {
        case .unseen: (drawn, dir, steppedPinned) = (0, 0, false)
        case .stepping(let value, let direction, let pin): (drawn, dir, steppedPinned) = (value, direction, pin)
        case .holding(let value, let direction): (drawn, dir, steppedPinned) = (value, direction, true)
        }
        let step: Int8 = rounded > drawn ? 1 : (rounded < drawn ? -1 : 0)
        if pinned, steppedPinned, rounded != Self.grid(offset, scale), Int(step) == -Int(dir),
           abs((exact - drawn) * Double(scale)) < 1.0 / 64 {
            return (drawn, .holding(drawn: drawn, dir: dir))
        }
        return (rounded, .stepping(drawn: rounded, dir: rounded == drawn ? dir : step,
                                    pinned: rounded == drawn ? steppedPinned : pinned))
    }
}

// MARK: - Reflow Snap Phase (`crates/rune/src/runtime/scroll/drawn.rs`, commit `af40644a8`)

/// Snapshot of a scroll viewport's last paint used to detect synchronous commit reflow (`drawn.rs::SnapAnchor`).
public struct SnapAnchor: Sendable, Equatable {
    public var commitGen: UInt64
    public var drawn: Float {
        get { Float(drawn64) }
        set { drawn64 = Double(newValue) }
    }
    public var pinned: Bool
    public var tailNode: NodeId?
    public var tailY: Float {
        get { Float(tailTop) }
        set { tailTop = Double(newValue); tailBottom = tailTop }
    }

    internal var drawn64: Double
    internal var exact: Double
    internal var tailTop: Double
    internal var tailBottom: Double
    internal var rows: [ScrollRowEdges] = []
    internal var rowsShift: Double = 0
    internal var hasBaseline: Bool
    internal var quantization: Double = 0
    internal var integerShift: Int64 = 0

    internal var edges: ScrollRowEdges? {
        get { tailNode.map { ScrollRowEdges(id: $0, top: tailTop, bottom: tailBottom) } }
        set {
            tailNode = newValue?.id
            tailTop = newValue?.top ?? 0
            tailBottom = newValue?.bottom ?? 0
        }
    }
    public var settled: Bool
    public var virtualBefore: Float

    public init(
        commitGen: UInt64,
        drawn: Float,
        pinned: Bool,
        tail: (NodeId, Float)?,
        settled: Bool,
        virtualBefore: Float
    ) {
        self.commitGen = commitGen
        self.drawn64 = Double(drawn)
        self.exact = Double(drawn)
        self.pinned = pinned
        self.tailNode = tail?.0
        self.tailTop = Double(tail?.1 ?? 0)
        self.tailBottom = self.tailTop
        self.settled = settled
        self.hasBaseline = settled
        self.virtualBefore = virtualBefore
    }

    public var tail: (NodeId, Float)? {
        get { tailNode.map { ($0, tailY) } }
        set {
            tailNode = newValue?.0
            tailY = newValue?.1 ?? 0
        }
    }
}

/// Events driving `SnapPhase` (`drawn.rs::SnapEvent`).
public enum SnapEvent: Sendable {
    /// Content above an anchored reader shifted `delta` points and scroll offset moved by the same
    /// amount to keep the anchor stationary on screen.
    case anchorShift(Double)
    /// A scroll viewport is painting on a frame that needs fresh layout sampling.
    case paint(
        commitGen: UInt64,
        drawn: Float,
        pinned: Bool,
        tail: (NodeId, Float)?,
        tailSettled: Bool,
        virtualBefore: Float,
        scale: Float
    )
    /// A pure scroll / animation frame with unchanged `commitGen`, `pinned`, and `scale`.
    case still(drawn: Float)
    /// The viewport was concealed.
    case concealed
}

/// Explicit state machine tracking the vertical device-pixel phase in `[-0.5, 0.5)` (quantized
/// onto the 1/64 px grid) absorbed from synchronous reflow and virtual-window shifts above
/// stationary rows (`drawn.rs::SnapPhase`, commit `af40644a8`).
public enum SnapPhase: Sendable, Equatable {
    case unseen
    case active(
        scale: Float,
        phasePx: Double,
        pendingShift: Double,
        anchor: SnapAnchor?
    )

    public static let `default`: SnapPhase = .unseen

    /// Whether this paint frame needs a subtree sample (`scroll_snap_sample`). Pure scroll and
    /// animation frames with unchanged `commitGen`, `pinned`, and `scale` skip the walk.
    public func needsSample(commitGen: UInt64, pinned: Bool, scale: Float) -> Bool {
        switch self {
        case .unseen:
            return true
        case let .active(s, _, pendingShift, anchor):
            if s != scale || pendingShift != 0.0 { return true }
            guard let a = anchor else { return true }
            return a.commitGen != commitGen || a.pinned != pinned || !a.settled
        }
    }

    /// Advances the state machine and returns the current vertical device-pixel phase.
    @discardableResult
    public mutating func step(_ event: SnapEvent) -> Float {
        switch event {
        case .concealed:
            self = .unseen
        case .anchorShift(let delta):
            if delta != 0, delta.isFinite, case let .active(scale, phase, pending, saved) = self {
                var anchor = saved
                anchor?.drawn64 += delta
                anchor?.exact += delta
                if anchor?.tailNode != nil {
                    anchor?.tailTop += delta
                    anchor?.tailBottom += delta
                }
                if anchor?.rows.isEmpty == false { anchor?.rowsShift += delta }
                self = .active(scale: scale, phasePx: phase, pendingShift: pending + delta, anchor: anchor)
            }
        case .still(let drawn):
            noteStill(drawn: Double(drawn), exact: Double(drawn))
        case let .paint(commit, drawn, pinned, tail, settled, before, scale):
            // The public single-edge API can describe an explicit keep shift
            // with an unchanged tail. The pending shift already compensates
            // that movement. Do not infer a second reflow from the synthetic
            // bottom edge used by this adapter.
            if let tail, case let .active(s, phase, pending, saved) = self, var anchor = saved,
               pending != 0, anchor.tailNode == tail.0,
               Float(anchor.tailTop - pending) == tail.1, Float(anchor.drawn64) == drawn {
                anchor.tailY = tail.1
                self = .active(scale: s, phasePx: phase, pendingShift: pending, anchor: anchor)
            }
            var scratch = ScrollPhaseScratch()
            let row = tail.map {
                ScrollRowSample(edges: ScrollRowEdges(id: $0.0, top: Double($0.1), bottom: Double($0.1)),
                                settled: settled, heightSettled: settled)
            }
            let sample = ScrollPhaseSample(tail: row, virtualBefore: before)
            return paint(commit: commit, drawn: Double(drawn), exact: Double(drawn), pinned: pinned,
                         sample: sample, tracksShift: drawn > 0, scale: scale, scratch: &scratch).rigid
        }
        return currentPhase
    }
}

internal extension Runtime {
    /// Records an anchor-preserving vertical offset delta on `viewport` so its `SnapPhase` absorbs
    /// the fractional pixel phase without jumping stationary rows (`af40644a8`).
    func noteSnapPhaseAnchorShift(viewport: String, delta: Double) {
        guard delta != 0.0, delta.isFinite else { return }
        var phase = snapPhases[viewport] ?? .unseen
        _ = phase.step(.anchorShift(delta))
        snapPhases[viewport] = phase
    }

    /// Resets `SnapPhase` for a concealed scroll viewport (`af40644a8`).
    func concealSnapPhase(viewport: String) {
        snapPhases.removeValue(forKey: viewport)
        slice2State.pixelHolds.removeValue(forKey: viewport)
    }

    /// Sample in unprojected content coordinates. A stack's presentation can be
    /// between two layout states while the reader remains pinned at its end.
    private func scrollSnapSample(
        for index: Int, pinned: Bool, scratch: inout ScrollPhaseScratch
    ) -> ScrollPhaseSample {
        scratch.rows.removeAll(keepingCapacity: true)
        guard flatNodes.indices.contains(index) else { return ScrollPhaseSample() }
        let viewport = flatNodes[index]
        func live(_ i: Int, parent: Int) -> Bool {
            let node = flatNodes[i]
            return node.parentIndex == parent && node.key != "__v_top_spacer" && node.key != "__v_bot_spacer"
                && !scene.isExiting(node.nodeId) && scene.hasNode(node.nodeId)
        }
        func firstChildren(_ parent: Int) -> (first: Int?, single: Bool) {
            var first: Int?
            var i = parent + 1
            while i < flatNodes.count, let p = flatNodes[i].parentIndex, p >= parent {
                if live(i, parent: parent) {
                    if first != nil { return (first, false) }
                    first = i
                }
                i += 1
            }
            return (first, first != nil)
        }
        let stack = layoutObservers.bottomChildren[index]?.first {
            flatNodes[$0].el.growthSpec != nil && live($0, parent: index)
        }
        var container = stack ?? index
        while flatNodes[container].el.growthSpec == nil {
            let children = firstChildren(container)
            guard children.single, let first = children.first, firstChildren(first).first != nil else { break }
            container = first
        }

        var base = wideScrollLayouts[viewport.path]?.origin ?? 0
        var branch = container
        var current = container
        while current != index {
            let parent = flatNodes[current]
            base += Double(parent.localRect.top) - Double(parent.growthRowProjectionY)
            branch = current
            guard let next = parent.parentIndex else { break }
            current = next
        }
        var ancestorShift = 0.0
        var ancestorsSettled = true
        func row(_ i: Int) -> ScrollRowSample {
            let node = flatNodes[i]
            let height = node.committedLayoutTarget.height
            let currentHeight = growthRows[(node.el.foldGlideSpec == nil ? "growth:" : "fold:") + node.path]?.track.h
            let heightSettled = currentHeight.map { abs($0 - height) <= 1e-4 } ?? true
            let shift = growthSnapOffsetY(for: node)
            let top = base + Double(node.localRect.top) - Double(node.growthRowProjectionY)
            return ScrollRowSample(
                edges: ScrollRowEdges(id: node.nodeId, top: top, bottom: top + Double(height)),
                settled: ancestorsSettled && abs(shift) <= 1e-4 && heightSettled,
                heightSettled: heightSettled, shift: ancestorShift + Double(shift)
            )
        }
        func lastChild(_ parent: Int, record: Bool) -> Int? {
            var last: Int?
            var i = parent + 1
            while i < flatNodes.count, let p = flatNodes[i].parentIndex, p >= parent {
                if live(i, parent: parent) {
                    if record { scratch.rows.append(row(i)) }
                    last = i
                }
                i += 1
            }
            return last
        }

        var last = lastChild(container, record: pinned)
        var tail = pinned ? scratch.rows.last : last.map(row)
        // A fold can wrap a second stack whose tail is already stationary
        // while the enclosing row is still opening. Include both translations
        // on the commit frame so that the nested row keeps its original grid.
        if !growthStacks.isEmpty && (flatNodes[container].el.growthSpec == nil || growthStacks.count > 1) {
            while var probe = last, let entry = tail {
                guard !flatNodes[probe].el.layout.scrollAxes.contains(.vertical) else { break }
                base = entry.edges.top
                ancestorShift = entry.shift
                ancestorsSettled = entry.settled
                var nested: Int?
                for _ in 0..<8 {
                    guard let child = lastChild(probe, record: false) else { break }
                    let node = flatNodes[child]
                    if node.el.layout.scrollAxes.contains(.vertical) { break }
                    let sample = row(child)
                    base = sample.edges.top
                    ancestorShift = sample.shift
                    ancestorsSettled = sample.settled
                    if node.el.growthSpec != nil && growthStacks[node.path] != nil {
                        nested = child
                        break
                    }
                    probe = child
                }
                guard let nested, let child = lastChild(nested, record: pinned) else { break }
                last = child
                tail = pinned ? scratch.rows.last : row(child)
            }
        }
        // A sibling extending past this wrapper can independently control the
        // bottom offset. In that case never subtract the wrapper's row slide.
        var controls = true
        if branch != index {
            func end(_ i: Int) -> Double {
                let node = flatNodes[i]
                let trailing = growthStacks[node.path]?.trailingSpace ?? 0
                return Double(node.targetRect.top - viewport.targetRect.top) + Double(node.targetRect.height - trailing)
            }
            let bottom = end(branch)
            var i = index + 1
            while i < flatNodes.count, let p = flatNodes[i].parentIndex, p >= index {
                if i != branch, live(i, parent: index), end(i) > bottom + 0.5 { controls = false; break }
                i += 1
            }
        }
        return ScrollPhaseSample(tail: tail, controlsScroll: controls)
    }

    /// Preview the child's pixel-grid position without advancing its hold.
    /// Both capture bounds and actual paint must use the same sample.
    func childScrollSample(path: String, extraY: Float, scale: Float)
        -> (offset: Double, exact: Double, pinned: Bool, drawn: Double, next: PixelHold) {
        let offset = preciseScrollOffset(path: path).y
        let exact = offset + Double(extraY)
        let pinned = wasPinnedToBottom.contains(path)
        let hold = slice2State.pixelHolds[path] ?? .unseen
        let (drawn, next) = hold.draw(exact64: exact, offset64: offset, pinned: pinned, scale: scale)
        return (offset, exact, pinned, drawn, next)
    }

    /// Swift's scene already includes the projected Float scroll displacement.
    /// Preserve its low bits here, then restore them only in the paint calculation.
    func inheritScroll(
        _ node: borrowing FlatNode, extraY: Float, scale: Float, snap: inout PixelSnap.Inherit,
        stepGlide: Bool = true
    ) {
        var drawnY: Double?
        defer {
            if stepGlide { stepNodeRigidGlide(node, scale: scale, snap: &snap, drawnY: drawnY) }
        }
        if stickySnap.tracking && node.el.layout.scrollAxes.contains(.vertical) {
            stickySnap.recordViewport(node.index, snap)
        }
        let virtual = node.virtualWindowSnapOriginY
        if virtual != 0 {
            snap.grow(virtual)
            snap.shiftPhase(by: -Double(virtual) * Double(scale))
        }
        snap.scroll(0, by: -node.scrollShift.x)
        guard node.el.layout.scrollAxes.contains(.vertical) else {
            snap.scroll(1, by: -(node.scrollShift.y + extraY))
            return
        }
        let path = node.path
        let origin = wideScrollLayouts[path]?.origin ?? 0
        let (offset, exact, pinned, drawn, next) = childScrollSample(path: path, extraY: extraY, scale: scale)
        slice2State.pixelHolds[path] = next
        drawnY = drawn

        var phase = snapPhases[path] ?? .unseen
        let commit = layoutCommitGen
        let value: SnapPhase.Value
        if phase.needsSample(commitGen: commit, pinned: pinned, scale: scale) {
            let sample = scrollSnapSample(for: node.index, pinned: pinned, scratch: &scrollPhaseScratch)
            let slack = slice2State.scrollSlacks[path]?.height ?? 0
            value = phase.paint(commit: commit, drawn: drawn, exact: exact, pinned: pinned,
                                sample: sample, tracksShift: drawn > 0 && exact > 0 && offset > 0 && slack == 0,
                                scale: scale, scratch: &scrollPhaseScratch)
        } else {
            phase.noteStill(drawn: drawn, exact: exact)
            value = phase.current
        }
        snapPhases[path] = phase
        let projected = drawn - origin
        snap.inScroll = true
        snap.scrollError += Double(node.scrollShift.y) + Double(extraY) - projected
        snap.scrollWide(by: -projected)
        snap.combinePhase(value)
        if origin != 0 { snap.shiftPhase(by: -origin * Double(scale)) }
    }
}

// MARK: - Instant Scroll Hover Hold (`crates/rune/src/runtime/scroll/nudge.rs`)

/// A viewport's instant-scroll hover hold (`nudge.rs::Nudge`).
public struct ScrollNudge: Sendable, Equatable {
    /// How long an instant scroll holds hover: two frames at 60 Hz.
    public static let nudgeHold: Double = 2.0 / 60.0
    /// During a continuous wheel gesture, hovering a newly scrolled item
    /// waits for 100 ms of stillness. The old item still leaves immediately.
    public static let handHold: Double = 0.1
    private static let slack: Double = 1e-6

    /// Where the hold stands (`nudge.rs::Hold`).
    public enum Hold: Sendable, Equatable {
        /// Nothing holds hover.
        case free
        /// An instant scroll landed, and hover holds until this clock time, as `attempt`.
        case held(attempt: AttemptToken, due: Double)
    }

    /// Input events for `ScrollNudge.step` (`nudge.rs::Event`).
    public enum Event: Sendable, Equatable {
        /// An app's instant scroll landed at this clock time.
        case arm(now: Double)
        /// A frame at `now`, carrying the `attempt` its arm asked for.
        case due(attempt: AttemptToken, now: Double)
    }

    /// Output effects from `ScrollNudge.step` (`nudge.rs::Effect`).
    public enum Effect: Sendable, Equatable {
        /// Wake at this clock time, when the hold is due.
        case wakeAt(Double)
    }

    public var seq: Seq
    public var state: Hold

    public init(seq: Seq = Seq(), state: Hold = .free) {
        self.seq = seq
        self.state = state
    }

    @discardableResult
    public static func step(seq: inout Seq, state: inout Hold, event: Event) -> Effects<Effect> {
        step(seq: &seq, state: &state, event: event, hold: nudgeHold)
    }

    private static func step(seq: inout Seq, state: inout Hold, event: Event, hold: Double) -> Effects<Effect> {
        switch event {
        case .arm(let now):
            let attempt = seq.nextAttempt()
            let due = now + hold
            state = .held(attempt: attempt, due: due)
            return .one(.wakeAt(due))
        case .due(let attempt, let now):
            if case .held(let armed, let due) = state, armed == attempt, due <= now + slack {
                state = .free
            }
            return .none
        }
    }

    /// An instant scroll landed at `now`: hover holds, and this returns the wake request.
    @discardableResult
    public mutating func arm(now: Double) -> Effects<Effect> {
        Self.step(seq: &seq, state: &state, event: .arm(now: now))
    }

    @discardableResult
    public mutating func armFor(_ now: Double, hold: Double) -> Effects<Effect> {
        Self.step(seq: &seq, state: &state, event: .arm(now: now), hold: hold)
    }

    /// A frame at `now`: a hold that came due ends.
    public mutating func tick(now: Double) {
        if case .held(let attempt, _) = state {
            _ = Self.step(seq: &seq, state: &state, event: .due(attempt: attempt, now: now))
        }
    }

    /// Hover holds at `now`.
    public func holdAt(now: Double) -> Bool {
        if case .held(_, let due) = state {
            return now + Self.slack < due
        }
        return false
    }

    /// The clock time a pending hold ends.
    public func due() -> Double? {
        if case .held(_, let due) = state {
            return due
        }
        return nil
    }
}

// MARK: - Scroll Mode & Hand Latches (`crates/rune/src/runtime/scroll/mode.rs`, `types.rs::GlideTo`)

/// Where a scroll glide goes (`types.rs::GlideTo`).
public enum GlideTo: Sendable, Equatable {
    /// The content's bottom, as it moves (`Tx::scroll_to_bottom`).
    case bottom
    /// An offset an app or a reveal asked for (`Tx::scroll_to`), while the content reaches it.
    case offset(Double)
    /// The end a growth stack shrinks to under a reader who scrolled up (`ease_to_shrunk_end`).
    case shrunkEnd(Double)

    /// The offset it heads for, `nil` for the bottom.
    public var offset: Double? {
        switch self {
        case .bottom:
            return nil
        case .offset(let to), .shrunkEnd(let to):
            return to
        }
    }
}

/// The hand latches a mode carries from frame to frame (`mode.rs::Hand`).
public struct ScrollHand: Sendable, Equatable {
    /// A hand (wheel, keys, drag, touch) or an app's instant jump moved the offset since the last step.
    public var direct: Bool
    /// It moved in the last step: a hand, its momentum or a glide.
    public var scrolling: Bool
    /// A hand or an app's instant jump moved it since `El::onScrollOffset` was last told.
    public var byHand: Bool
    /// Highest-priority movement since the last observer delivery.
    public var source: ScrollSource
    /// A hand scrolled while the growth stack moved: no shrink glide until it settles.
    public var shrinkCut: Bool
    /// The growth stack's layout end while its rows still move.
    public var laid: Double?

    public init(
        direct: Bool = false,
        scrolling: Bool = false,
        byHand: Bool = false,
        source: ScrollSource = .none,
        shrinkCut: Bool = false,
        laid: Double? = nil
    ) {
        self.direct = direct
        self.scrolling = scrolling
        self.byHand = byHand
        self.source = source
        self.shrinkCut = shrinkCut
        self.laid = laid
    }
}

/// What moves a viewport's vertical offset, one motion at a time, with its hand latches (`mode.rs::ScrollMode`).
public enum ScrollMode: Sendable, Equatable {
    /// At rest where a hand, an app or a glide left it.
    case rest(ScrollHand)
    /// A stick-to-bottom viewport following its content's end.
    case pinned(ScrollHand)
    /// Coasting from a fling, keys or wheel momentum at `v` points a second, decaying.
    case momentum(v: Float, hand: ScrollHand)
    /// Gliding on a spring at `v` points a second.
    case glide(v: Float, to: GlideTo, hand: ScrollHand)

    public enum Event: Sendable, Equatable {
        case moved
        case source(ScrollSource)
        case hold
        case coast(moving: Bool, source: ScrollSource = .none)
        case still
        case growth(moving: Bool)
        case step(xV: Float)
        case laid(Double?)
        case take
        case halt
        case rest
        case pin
        case unpin
    }

    public enum Effect: Sendable, Equatable {
        case tell(byHand: Bool, source: ScrollSource)

        /// Compatibility with the original hand-only event.
        public static var tell: Self { .tell(byHand: true, source: .none) }
    }

    // Task-local write counter for deterministic parity testing without cross-task races.
    internal final class WriteCounterBox: @unchecked Sendable {
        var count: Int = 0
    }

    @TaskLocal
    private static var writeCounter: WriteCounterBox? = nil

    internal static func withWriteCounting<T>(_ operation: () -> T) -> T {
        let box = WriteCounterBox()
        return $writeCounter.withValue(box, operation: operation)
    }

    internal static func takeWriteCount() -> Int {
        guard let box = writeCounter else { return 0 }
        let out = box.count
        box.count = 0
        return out
    }

    private static func noteWrite() {
        writeCounter?.count += 1
    }

    public static var `default`: ScrollMode { .rest(ScrollHand()) }

    /// At rest, with no hand data.
    public static func rest() -> ScrollMode { .rest(ScrollHand()) }

    /// Following its content's end, with no hand data.
    public static func following() -> ScrollMode { .pinned(ScrollHand()) }

    /// The hand latches this mode carries.
    public var hand: ScrollHand {
        get {
            switch self {
            case .rest(let hand), .pinned(let hand),
                 .momentum(_, let hand), .glide(_, _, let hand):
                return hand
            }
        }
        set {
            switch self {
            case .rest:
                self = .rest(newValue)
            case .pinned:
                self = .pinned(newValue)
            case .momentum(let v, _):
                self = .momentum(v: v, hand: newValue)
            case .glide(let v, let to, _):
                self = .glide(v: v, to: to, hand: newValue)
            }
        }
    }

    /// The same mode at rest, keeping the hand's latches.
    public func toRest() -> ScrollMode {
        Self.noteWrite()
        return .rest(hand)
    }

    /// The same mode following its bottom, keeping the hand's latches.
    public func toPinned() -> ScrollMode {
        Self.noteWrite()
        return .pinned(hand)
    }

    /// The same mode coasting at `v`, keeping the hand's latches.
    public func toMomentum(_ v: Float) -> ScrollMode {
        Self.noteWrite()
        return .momentum(v: v, hand: hand)
    }

    /// The same mode gliding at `v` toward `to`, keeping the hand's latches.
    public func toGlide(_ v: Float, to: GlideTo) -> ScrollMode {
        Self.noteWrite()
        return .glide(v: v, to: to, hand: hand)
    }

    /// Its momentum (points a second), 0 unless coasting.
    public func coast() -> Float {
        if case .momentum(let v, _) = self {
            return v
        }
        return 0.0
    }

    /// It follows its content's bottom.
    public func pinned() -> Bool {
        if case .pinned = self {
            return true
        }
        return false
    }

    /// The running glide's speed (points a second), while one runs.
    public func glide() -> Float? {
        if case .glide(let v, _, _) = self {
            return v
        }
        return nil
    }

    /// Folds `event` into `mode`, returning what the caller should carry out.
    @discardableResult
    public static func step(_ mode: inout ScrollMode, _ event: Event) -> Effects<Effect> {
        switch event {
        case .moved:
            mode.hand.direct = true
        case .source(let source):
            mode.hand.source = mode.hand.source.merged(with: source)
        case .hold:
            mode.hand.scrolling = true
            mode.hand.byHand = true
        case .coast(let moving, let source):
            mode.hand.source = mode.hand.source.merged(with: source)
            mode.hand.scrolling = moving
            mode.hand.byHand = mode.hand.byHand || moving
            mode.hand.direct = false
        case .still:
            mode.hand.scrolling = false
        case .growth(let moving):
            let c = mode.coast()
            mode.hand.shrinkCut = moving && (mode.hand.shrinkCut || mode.hand.direct || abs(c) > 1.0)
        case .step(let xV):
            let c = mode.coast()
            let scrolling = mode.hand.direct || abs(c) > 1.0 || abs(xV) > 1.0
            mode.hand.scrolling = scrolling
            mode.hand.byHand = mode.hand.byHand || scrolling
            mode.hand.direct = false
        case .laid(let laid):
            mode.hand.laid = laid
        case .take:
            let byHand = mode.hand.byHand
            let source = mode.hand.source
            mode.hand.byHand = false
            mode.hand.source = .none
            return byHand || source != .none ? .one(.tell(byHand: byHand, source: source)) : .none
        case .halt:
            if !mode.pinned() {
                mode = mode.toRest()
            }
        case .pin:
            if !mode.pinned() {
                mode = mode.toPinned()
            }
        case .unpin:
            if mode.pinned() {
                mode = mode.toRest()
            }
        case .rest:
            mode = mode.toRest()
        }
        return .none
    }
}

// MARK: - Horizontal Wheel Lock & Delta (`crates/rune/src/runtime/scroll/x.rs`)

extension MouseScrollDelta {
    public static func lineDelta(_ x: Float, _ y: Float) -> Self {
        .line(x: x, y: y)
    }

    public static func pixelDelta(x: Double, y: Double) -> Self {
        .pixel(x: Float(x), y: Float(y))
    }
}

public func wheelDelta(_ delta: MouseScrollDelta, scale: Float, shift: Bool) -> (Float, Float) {
    WheelDistance.wheelDelta(delta, scale: scale, shift: shift, linePoints: WheelDistance.linePoints)
}

// MARK: - Touch Scrolling State Machine (`crates/rune/src/runtime/scroll/touch.rs`)

/// What a touch holds: the viewport its finger went down on, one it pans, or one it let go
/// that is still settling (`touch.rs::TouchScroll`).
public enum TouchScroll: Sendable, Equatable {
    case held(id: NodeId, origin: Double, horizontal: Bool)
    case dragging(id: NodeId, origin: Double, horizontal: Bool)
    case coasting(id: NodeId, horizontal: Bool)

    public var id: NodeId {
        switch self {
        case .held(let id, _, _), .dragging(let id, _, _), .coasting(let id, _):
            return id
        }
    }

    public var horizontal: Bool {
        switch self {
        case .held(_, _, let horizontal), .dragging(_, _, let horizontal), .coasting(_, let horizontal):
            return horizontal
        }
    }

    public var origin: Double? {
        switch self {
        case .held(_, let origin, _), .dragging(_, let origin, _):
            return origin
        case .coasting:
            return nil
        }
    }

    public var coasting: Bool {
        if case .coasting = self {
            return true
        }
        return false
    }
}

/// What happens to a touch's pan (`touch.rs::TouchEvent`).
public enum TouchEvent: Sendable, Equatable {
    case down(across: (NodeId, Double)?, vertical: (NodeId, Double)?)
    case pan(horizontal: Bool, across: (NodeId, Double)?, vertical: (NodeId, Double)?)
    case up(id: NodeId?, velocity: Float)
    case move(id: NodeId, d: Float)
    case tick(id: NodeId, horizontal: Bool, overflow: Double, dt: Float)
    case settled(moving: Bool)
    /// A correction to content before the current anchor keeps the same
    /// content beneath the finger for subsequent absolute pan samples.
    case anchorShift(id: NodeId, horizontal: Bool, delta: Double)

    public static func == (lhs: TouchEvent, rhs: TouchEvent) -> Bool {
        switch (lhs, rhs) {
        case (.down(let la, let lv), .down(let ra, let rv)):
            return la?.0 == ra?.0 && la?.1 == ra?.1 && lv?.0 == rv?.0 && lv?.1 == rv?.1
        case (.pan(let lh, let la, let lv), .pan(let rh, let ra, let rv)):
            return lh == rh && la?.0 == ra?.0 && la?.1 == ra?.1 && lv?.0 == rv?.0 && lv?.1 == rv?.1
        case (.up(let li, let lv), .up(let ri, let rv)):
            return li == ri && lv == rv
        case (.move(let li, let ld), .move(let ri, let rd)):
            return li == ri && ld == rd
        case (.tick(let li, let lh, let lo, let ldt), .tick(let ri, let rh, let ro, let rdt)):
            return li == ri && lh == rh && lo == ro && ldt == rdt
        case (.settled(let lm), .settled(let rm)):
            return lm == rm
        case (.anchorShift(let li, let lh, let ld), .anchorShift(let ri, let rh, let rd)):
            return li == ri && lh == rh && ld == rd
        default:
            return false
        }
    }
}

/// What carrying out a touch transition does to the scroll viewports (`touch.rs::TouchEffect`).
public enum TouchEffect: Sendable, Equatable {
    case halt(NodeId)
    case stopAcross(NodeId)
    case fling(id: NodeId, horizontal: Bool, velocity: Float)
    case pan(id: NodeId, origin: Double, horizontal: Bool, d: Float)
    case hold(id: NodeId, horizontal: Bool, overflow: Double)
    case coast(id: NodeId, horizontal: Bool, overflow: Double, dt: Float)
}

/// Only an active contact has an absolute origin to rebase. A released
/// viewport can still be outside its extent until its edge return settles.
public enum TouchHold: Sendable, Equatable {
    case none, active, coasting
}

extension TouchScroll {
    public static func holdFor(_ state: TouchScroll?, id: NodeId, horizontal: Bool) -> TouchHold {
        guard let state, state.id == id, state.horizontal == horizontal else { return .none }
        return state.coasting ? .coasting : .active
    }
}

/// Pure transition & edge-return math for touch scrolling (`touch.rs::step`, `touch.rs::rebound`).
public enum TouchScrollMachine: Sendable {
    @discardableResult
    public static func step(_ state: inout TouchScroll?, _ event: TouchEvent) -> Effects<TouchEffect> {
        switch (state, event) {
        case (let current, .down(let across, let vertical)):
            let caught: Bool
            if let t = current, let (id, _) = across, t.horizontal && t.id == id {
                caught = true
            } else {
                caught = false
            }
            if caught {
                state = across.map { .held(id: $0.0, origin: $0.1, horizontal: true) }
            } else if let (id, at) = vertical {
                state = .held(id: id, origin: at, horizontal: false)
            }
            var effects = Effects<TouchEffect>.none
            if let (id, _) = across {
                effects.push(.stopAcross(id))
            }
            if let (id, _) = vertical {
                effects.push(.halt(id))
            }
            return effects

        case (_, .pan(horizontal: true, across: .some((let id, let at)), vertical: _)):
            state = .dragging(id: id, origin: at, horizontal: true)
            return .none

        case (.some(let t), .pan(horizontal: _, across: _, vertical: .some((let id, let at)))):
            let origin = t.horizontal ? at : (t.origin ?? at)
            state = .dragging(id: id, origin: origin, horizontal: false)
            return .none

        case (.some(let t), .pan) where t.horizontal:
            state = .coasting(id: t.id, horizontal: true)
            return .none

        case (_, .pan):
            return .none

        case (.some(let t), .up(let id, let velocity)):
            state = .coasting(id: t.id, horizontal: t.horizontal)
            if t.id == id {
                return .one(.fling(id: t.id, horizontal: t.horizontal, velocity: velocity))
            } else {
                return .none
            }

        case (.some(.dragging(let held, let origin, let horizontal)), .move(let id, let d)) where held == id:
            return .one(.pan(id: id, origin: origin, horizontal: horizontal, d: d))

        case (.some(let t), .tick(let id, let horizontal, let overflow, let dt))
            where t.id == id && t.horizontal == horizontal:
            if t.coasting {
                return .one(.coast(id: id, horizontal: horizontal, overflow: overflow, dt: dt))
            } else {
                return .one(.hold(id: id, horizontal: horizontal, overflow: overflow))
            }

        case (.held(let owner, let origin, let axis), .anchorShift(let id, let horizontal, let delta))
            where id == owner && horizontal == axis && delta.isFinite:
            state = .held(id: id, origin: origin + delta, horizontal: horizontal)
            return .none

        case (.dragging(let owner, let origin, let axis), .anchorShift(let id, let horizontal, let delta))
            where id == owner && horizontal == axis && delta.isFinite:
            state = .dragging(id: id, origin: origin + delta, horizontal: horizontal)
            return .none

        case (.some(let t), .settled(moving: false)) where t.coasting:
            state = nil
            return .none

        default:
            return .none
        }
    }

    /// Maps a raw pan coordinate to its visual offset. Keep the constants in
    /// sync with the inverse used when a held viewport changes bounds.
    public static func rubberBand(_ to: Double, max: Double) -> Double {
        let edge = min(Swift.max(0, to), Swift.max(0, max))
        let pull = (to - edge) * TrackpadMomentum.rubberCoeff
        return edge + pull / (1 + abs(pull) / TrackpadMomentum.rubberDim)
    }

    /// A critically damped edge return, integrated exactly for variable frame times (`touch.rs::rebound`).
    public static func rebound(offset: Double, velocity: Float, target: Double, dt: Float) -> (Double, Float) {
        let dt64 = Double(dt)
        let displacement = offset - target
        let b = Double(velocity) + 14.0 * displacement
        let decay = exp(-14.0 * dt64)
        return (
            target + (displacement + b * dt64) * decay,
            Float((Double(velocity) - 14.0 * b * dt64) * decay)
        )
    }
}

// MARK: - Scroll Offset Watcher (`crates/rune/src/runtime/scroll/watch.rs`)

/// Scroll watcher state machine (`watch.rs::Watch`, `watch.rs::step`, `@TaskLocal` state).
public enum ScrollWatch: Sendable {
    /// A movement's source is consumed once. Clearing it on the next idle
    /// frame must not notify the listener again or overwrite its snapshot.
    internal static func sameGeometry(_ previous: ScrollPos?, _ current: ScrollPos) -> Bool {
        guard var previous else { return false }
        previous.source = current.source
        return previous == current
    }

    internal static func moved(from previous: SIMD2<Double>?, to at: ScrollPos) -> Bool {
        guard let old = previous else { return false }
        return abs(old.x - at.offset64.x) > 0.01 || abs(old.y - at.offset64.y) > 0.01
    }

    /// Runs `operation` with task-local `scrollWatchState()` bound to `(scrolled, instant, now)`.
    public static func withState<T>(
        scrolled: Bool,
        instant: Bool,
        now: Double,
        operation: () throws -> T
    ) rethrows -> T {
        try ScrollWatchTLS.$current.withValue(
            ScrollWatchState(active: true, scrolled: scrolled, instant: instant, now: now),
            operation: operation
        )
    }

    /// Identity-tracked callback wrapper analogous to `Rc<dyn Fn(ScrollPos)>`.
    public final class Handler: @unchecked Sendable {
        public let call: (ScrollPos) -> Void

        public init(_ call: @escaping (ScrollPos) -> Void = { _ in }) {
            self.call = call
        }
    }

    /// What a viewport's `El.onScrollOffset` has been told, and which of its handlers heard it (`watch.rs::Watch`).
    public struct Watch: Sendable {
        public var told: ScrollPos?
        public weak var handler: Handler?

        public init(told: ScrollPos? = nil, handler: Handler? = nil) {
            self.told = told
            self.handler = handler
        }
    }

    public enum Event: Sendable {
        case seen(at: ScrollPos, handler: Handler?, byHand: Bool)
    }

    public enum Effect: Sendable, Equatable {
        case tell(at: ScrollPos, scrolled: Bool)
    }

    /// Calls the handler when where the viewport stands changed, or when it is a new one that
    /// has not heard it (`watch.rs::step`).
    @discardableResult
    public static func step(_ watch: inout Watch, _ event: Event) -> Effects<Effect> {
        switch event {
        case .seen(let at, let f, let byHand):
            guard let f else { return .none }
            let prev = watch.told
            let changed = !sameGeometry(prev, at)
            let newHandler = watch.handler !== f
            if newHandler {
                watch.handler = f
            }
            if !changed && !newHandler {
                return .none
            }
            watch.told = at
            let scrolled = byHand && moved(from: prev?.offset64, to: at)
            return .one(.tell(at: at, scrolled: scrolled))
        }
    }
}

// MARK: - Bottom Slack State Machine (`crates/rune/src/runtime/scroll/bottom.rs`)

/// Whether the slack waits under the rows or closes on the growth spring (`bottom.rs::SlackPhase`).
public enum SlackPhase: Sendable, Equatable {
    /// Held while the stack grows, and for `slackWait` after a row last grew (`grewAt`).
    case held(grewAt: Double)
    /// Closing. Previously saved fractional time is consumed on the next frame.
    case closing(acc: Float)

    public static let `default`: SlackPhase = .held(grewAt: 0.0)
    /// Done closing without the stack growing again: the wait is already over.
    public static let waited: SlackPhase = .held(grewAt: -.infinity)
}

/// Room a pinned viewport gains at its bottom (`bottom.rs::Slack`).
public struct ScrollSlack: Sendable, Equatable {
    /// A glide starts at most this many viewports above the bottom.
    public static let glideReach: Double = 2.0
    /// Within this many points of the bottom a viewport counts as showing it.
    public static let atBottom: Double = 1.0
    /// Slack starts closing once its stack has stopped growing for this long (seconds).
    public static let slackWait: Double = 0.12

    public var track: GrowTrack
    public var phase: SlackPhase
    public var stepped: Bool
    public var edges: SIMD2<Float>?
    public var window: (Float, Float)
    public var follow: Bool

    public init(
        track: GrowTrack = GrowTrack(),
        phase: SlackPhase = .default,
        stepped: Bool = false,
        edges: SIMD2<Float>? = nil,
        window: (Float, Float) = (0.0, 0.0),
        follow: Bool = false
    ) {
        self.track = track
        self.phase = phase
        self.stepped = stepped
        self.edges = edges
        self.window = window
        self.follow = follow
    }

    public static func == (lhs: ScrollSlack, rhs: ScrollSlack) -> Bool {
        lhs.track == rhs.track
            && lhs.phase == rhs.phase
            && lhs.stepped == rhs.stepped
            && lhs.edges == rhs.edges
            && lhs.window.0 == rhs.window.0
            && lhs.window.1 == rhs.window.1
            && lhs.follow == rhs.follow
    }

    public var height: Float { track.h }

    public var moving: Bool {
        if case .closing = phase, height != 0 { return true }
        return stepped
    }

    /// Animation time of the next transition out of a stationary hold.
    public var holdWakeAt: Double? {
        guard case .held(let grewAt) = phase, height > 0, grewAt.isFinite else { return nil }
        return grewAt + Self.slackWait
    }

    /// No slack, in a window of this size.
    public static func landed(window: (Float, Float)) -> ScrollSlack {
        ScrollSlack(window: window)
    }

    /// Transfer slack into a scroll offset without changing the painted position.
    /// What extends past the available content stays as unstepped space.
    mutating func fold(into offset: Double, maximum: Double) -> Double {
        let h = Double(height)
        guard h != 0 else { return offset }
        let to = h > 0 ? max(offset, min(offset + h, maximum)) : min(maximum, max(0, offset + h))
        guard to != offset else { return offset }
        let left = Float(offset + h - to)
        if abs(left) <= 1.0 / 128.0 {
            track = GrowTrack()
            phase = .waited
        } else {
            track.h = left
            track.v = 0
            track.age = 0
        }
        stepped = false
        return to
    }

    mutating func cancelNegative() -> Float {
        guard height < 0 else { return 0 }
        let h = height
        track = GrowTrack()
        phase = .waited
        stepped = false
        return h
    }

    /// Pinned growth uses newly freed room before creating positive slack.
    /// When a dock borrows room from the viewport, settled rows glide up.
    mutating func stepEdges(_ next: SIMD2<Float>, held: Bool, short: Float, limit: Float, offset: Float,
                            grown: Float, growing: Bool, now: Double) {
        let old = height
        var delta: Float = 0
        if let edges, !follow {
            let bounded = short > 0.5 || next.y < edges.y
            let b0 = bounded ? min(edges.y, limit) : edges.y
            let b1 = bounded ? min(next.y, limit) : next.y
            let d = b1 >= b0
                ? max(0, b1 - b0 - max(0, next.x - edges.x))
                : min(0, b1 - b0 - min(0, next.x - edges.x))
            if held || d < 0 { delta = d }
        }
        let room: Float
        if delta >= 0 {
            let base = old + delta
            room = base > 0 ? max(0, base - grown) : base
        } else {
            room = (old > 0 ? max(0, old - grown) : old) + delta
        }
        track.h = max(-max(0, offset), room)
        if (old < 0 && height > 0) || (old > 0 && height < 0) {
            track.v = 0
            track.age = 0
            if old < 0 { phase = growing ? .held(grewAt: now) : .waited }
        }
        edges = next
    }

    /// Held positive space closes after growth rests. Borrowed space closes immediately.
    public mutating func settle(growing: Bool, now: Double, dt: Float, spec: GrowthSpec) {
        if abs(height) <= 1.0 / 128.0 {
            track = GrowTrack()
            if case .closing = phase { phase = .waited }
            return
        }
        if height < 0 {
            if case .held = phase {
                phase = .closing(acc: 0)
                track.age = 0
                track.v = 0
            }
        } else {
            if growing {
                phase = .held(grewAt: now)
                track.v = 0
            }
            if case .held(let grewAt) = phase, now + 1e-6 >= grewAt + Self.slackWait {
                phase = .closing(acc: 0)
                track.age = 0
                track.v = 0
            }
        }
        if case .closing(let acc) = phase {
            var edge = spec.edge
            edge.maskMax = 0
            edge.floor = 0
            for step in GrowthSteps(duration: acc + dt) {
                track.step(by: step, spring: spec.spring, edge: edge, carryingTail: false)
            }
            if track.moving {
                phase = .closing(acc: 0)
            } else {
                track = GrowTrack()
                phase = .waited
            }
        }
    }
}
