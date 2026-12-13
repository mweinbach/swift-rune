import Foundation
import RuneMotion

// MARK: - Scroll Spec, Fade & Callbacks (`crates/rune/src/el/scroll.rs`)

/// Vertical scroll viewport configuration (`El::scroll`).
public struct ScrollSpec: Sendable, Hashable {
    public var stickBottom: Bool

    public init(stickBottom: Bool = false) {
        self.stickBottom = stickBottom
    }

    public static let `default` = ScrollSpec(stickBottom: false)

    /// Vertical scroll viewport that starts and stays pinned to its bottom (`ScrollSpec::stick_bottom`).
    public static func stickBottom() -> ScrollSpec {
        ScrollSpec(stickBottom: true)
    }
}

/// Interior stop `(t, alpha)` for `ScrollFade.stops(...)` (`crates/rune/src/el/scroll.rs`).
public struct ScrollFadeStop: Sendable, Hashable, Codable {
    public var t: Float
    public var alpha: Float

    public init(_ t: Float, _ alpha: Float) {
        self.t = t.clamped(to: 0...1)
        self.alpha = alpha.clamped(to: 0...1)
    }
}

/// How the end edge (bottom or right) fades when customized via `ScrollFade.withEnd`.
public struct ScrollFadeEnd: Sendable, Hashable {
    public var width: Float
    public var linear: Bool
    public var fullAt: Float
    public var stops: [ScrollFadeStop]?
    public var blur: Float

    public init(width: Float, linear: Bool = false, fullAt: Float = 0, stops: [ScrollFadeStop]? = nil, blur: Float = 0) {
        self.width = min(65504, max(0, width))
        self.linear = linear
        self.fullAt = fullAt
        self.stops = stops
        self.blur = blur.isFinite ? min(64, max(0, blur)) : 0
    }
}

/// Internal style bits for `ScrollFade`.
public struct ScrollFadeStyle: Sendable, Hashable {
    public var feather: Bool
    public var linear: Bool
    public var belowSticky: Bool
    public var endOnly: Bool
    public var fullAt: Float
    public var stops: [ScrollFadeStop]?
    public var blur: Float
    public var end: ScrollFadeEnd?

    public init(
        feather: Bool = false,
        linear: Bool = false,
        belowSticky: Bool = false,
        endOnly: Bool = false,
        fullAt: Float = 0,
        stops: [ScrollFadeStop]? = nil,
        end: ScrollFadeEnd? = nil,
        blur: Float = 0
    ) {
        self.feather = feather
        self.linear = linear
        self.belowSticky = belowSticky
        self.endOnly = endOnly
        self.fullAt = fullAt
        self.stops = stops
        self.blur = blur.isFinite ? min(64, max(0, blur)) : 0
        self.end = end
    }

    public static let smooth = ScrollFadeStyle()

    public var hasBlur: Bool { blur > 0 || (end?.blur ?? 0) > 0 }

    public func edge(width: Float, end isEnd: Bool) -> (ScrollFadeStyle, Float) {
        if isEnd, let e = end {
            var next = self
            next.linear = e.linear
            next.fullAt = e.fullAt
            next.stops = e.stops
            next.blur = e.blur
            next.end = nil
            return (next, e.width)
        }
        return (self, width)
    }
}

/// How a scroll viewport's edges fade with the content hidden under them (`El.scrollFade`).
public struct ScrollFade: Sendable, Hashable {
    public var width: Float
    public var style: ScrollFadeStyle

    public init(width: Float, style: ScrollFadeStyle = .smooth) {
        self.width = min(65504, max(0, width))
        self.style = style
    }

    public static func strength(_ width: Float) -> ScrollFade {
        ScrollFade(width: max(0, width), style: .smooth)
    }

    public static func feather(_ maxWidth: Float) -> ScrollFade {
        ScrollFade(width: max(0, maxWidth), style: ScrollFadeStyle(feather: true, linear: true))
    }

    public func fullAt(_ points: Float) -> ScrollFade {
        var copy = self
        copy.style.fullAt = max(0.01, points)
        return copy
    }

    public func endOnly() -> ScrollFade {
        var copy = self
        copy.style.endOnly = true
        return copy
    }

    public func linear() -> ScrollFade {
        var copy = self
        copy.style.linear = true
        copy.style.stops = nil
        return copy
    }

    /// Piecewise-linear fade ramp defined by up to 3 interior `(t, alpha)` stops (`ScrollFade::stops`).
    public func stops(_ stops: [(Float, Float)]) -> ScrollFade {
        var copy = self
        var curve: [ScrollFadeStop] = []
        for (t, a) in stops where t.isFinite && a.isFinite {
            curve.append(ScrollFadeStop(t, a))
            if curve.count == 3 { break }
        }
        curve.sort { a, b in a.t == b.t ? a.alpha < b.alpha : a.t < b.t }
        // Opacity must never decrease inward. Inverting the curve to start
        // a partial ramp and packing the shader stops use this same ordering.
        var alpha: Float = 0
        for i in curve.indices {
            alpha = max(alpha, curve[i].alpha)
            curve[i].alpha = alpha
        }
        while curve.count < 3 { curve.append(ScrollFadeStop(1, 1)) }
        copy.style.linear = false
        copy.style.stops = curve
        return copy
    }

    /// Progressively blur content toward the viewport edge. The peak standard
    /// deviation is in points. Reduced transparency retains just the alpha fade.
    public func blur(_ sigma: Float) -> ScrollFade {
        var copy = self
        copy.style.blur = sigma.isFinite ? min(64, max(0, sigma)) : 0
        return copy
    }

    public func belowSticky() -> ScrollFade {
        var copy = self
        copy.style.belowSticky = true
        return copy
    }

    public func withEnd(_ end: ScrollFade) -> ScrollFade {
        var copy = self
        copy.style.end = ScrollFadeEnd(
            width: end.width,
            linear: end.style.linear,
            fullAt: end.style.fullAt,
            stops: end.style.stops,
            blur: end.style.blur
        )
        return copy
    }
}

/// Scroll viewport metrics passed to `El.onScrollOffset` (`el/layout_watch.rs::ScrollPos`).
public struct ScrollPos: Sendable, Equatable {
    /// Document coordinates remain exact when adjacent rows are less than a
    /// Float unit apart. The original projections stay source-compatible.
    public var offset64: SIMD2<Double>
    public var max64: SIMD2<Double>
    public var offset: Vec2 {
        get { Vec2(Float(offset64.x), Float(offset64.y)) }
        set { offset64 = SIMD2(Double(newValue.x), Double(newValue.y)) }
    }
    public var max: Vec2 {
        get { Vec2(Float(max64.x), Float(max64.y)) }
        set { max64 = SIMD2(Double(newValue.x), Double(newValue.y)) }
    }
    public var viewport: Vec2
    public var drawn: Vec2
    public var direction: TextBaseDirection
    public var source: ScrollSource

    public init(
        offset: Vec2 = .zero,
        max: Vec2 = .zero,
        viewport: Vec2 = .zero,
        drawn: Vec2 = .zero,
        direction: TextBaseDirection = .ltr,
        source: ScrollSource = .none
    ) {
        offset64 = SIMD2(Double(offset.x), Double(offset.y))
        max64 = SIMD2(Double(max.x), Double(max.y))
        self.viewport = viewport
        self.drawn = drawn
        self.direction = direction
        self.source = source
    }
}

// MARK: - Sticky Element Config (`crates/rune/src/el/sticky.rs`)

internal struct StickyConfig: Sendable, Hashable {
    var vertical: StickyEdge?
    var horizontal: StickyEdge?
    /// The primary edge remains vertical on two-axis sticky corners.
    var edge: StickyEdge? { vertical ?? horizontal }
    var tail: Bool = false
    var shadows: [Shadow] = []
    var fade: (lead: Float, span: Float)? = nil
    var reveal: Float? = nil

    static func == (lhs: StickyConfig, rhs: StickyConfig) -> Bool {
        lhs.vertical == rhs.vertical
            && lhs.horizontal == rhs.horizontal
            && lhs.tail == rhs.tail
            && lhs.shadows == rhs.shadows
            && lhs.fade?.lead == rhs.fade?.lead
            && lhs.fade?.span == rhs.fade?.span
            && lhs.reveal == rhs.reveal
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(vertical)
        hasher.combine(horizontal)
        hasher.combine(tail)
        hasher.combine(shadows)
        hasher.combine(fade?.lead)
        hasher.combine(fade?.span)
        hasher.combine(reveal)
    }
}

// MARK: - Growth Spec & Fold Glide (`crates/rune/src/growth.rs`)

/// Growth stack configuration (`El.growth`).
public struct GrowthSpec: Sendable, Hashable {
    public var spring: Spring
    public var edge: StreamEdge

    public init(spring: Spring = GrowthCaps.growthSpring, edge: StreamEdge = .feather) {
        self.spring = spring
        self.edge = edge
    }

    public static let `default` = GrowthSpec()
}

// MARK: - Index-Built Virtual Row Source (`crates/rune/src/el/virtual_rows.rs`)

// A projection retains both the geometry and the exact immutable root that authored it.
final class VirtualRowLayout<State> {
    let children: MemoLayoutChildren<State>
    let owner: AnyObject

    init(children: MemoLayoutChildren<State>, owner: AnyObject) {
        self.children = children
        self.owner = owner
    }
}

/// A virtual row returned by its builder. Only a memo that owns the entire element can
/// certify its root across builds. An ordinary El may have new root modifiers each time.
package struct VirtualRowContent<State> {
    package let element: El<State>
    let owner: AnyObject?
    let layoutProjection: VirtualRowLayout<State>?

    package init(_ element: El<State>) {
        self.element = element
        owner = nil
        layoutProjection = nil
    }

    init(memoized element: El<State>, owner: AnyObject, layoutProjection: VirtualRowLayout<State>? = nil) {
        self.element = element
        self.owner = owner
        self.layoutProjection = layoutProjection
    }
}

internal final class VirtualRowSource<State> {
    let count: Int
    let byteExactKeys: Bool
    let keySource: VirtualRowKeySource<State>
    func key(_ state: State, _ index: Int) -> String { keySource.raw(state, index) }
    let buildContent: (State, Int) -> VirtualRowContent<State>
    let providedIDs: ProvidedScopeIDs?
    /// Shared by all enclosing memo entries. A row source created while
    /// verifying a memo must never contribute to its live observations.
    let deferredReads: DeferredMemoReads?

    convenience init(
        count: Int,
        byteExactKeys: Bool = false,
        deferredReads: DeferredMemoReads? = .capture(),
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) {
        self.init(count: count, byteExactKeys: byteExactKeys, deferredReads: deferredReads, key: key,
                  buildContent: { VirtualRowContent(build($0, $1)) })
    }

    convenience init(count: Int, byteExactKeys: Bool, deferredReads: DeferredMemoReads? = .capture(), key: @escaping (State, Int) -> String,
                     buildContent: @escaping (State, Int) -> VirtualRowContent<State>) {
        self.init(count: count, byteExactKeys: byteExactKeys, deferredReads: deferredReads,
                  keySource: .value(key), buildContent: buildContent)
    }

    init(count: Int, byteExactKeys: Bool, deferredReads: DeferredMemoReads? = .capture(),
         keySource: VirtualRowKeySource<State>, buildContent: @escaping (State, Int) -> VirtualRowContent<State>) {
        self.count = max(0, count)
        self.byteExactKeys = byteExactKeys
        self.deferredReads = deferredReads
        let scope = captureProvided()
        providedIDs = scope?.ids
        if let scope {
            self.keySource = keySource.provided(scope)
            self.buildContent = { state, index in withProvided(scope) { buildContent(state, index) } }
        } else {
            self.keySource = keySource
            self.buildContent = buildContent
        }
    }

    func build(_ state: State, _ index: Int) -> El<State> {
        buildContent(state, index).element
    }

    func keyed(_ row: El<State>, storageKey: String) -> El<State> {
        var keyed = row
        keyed.assignStoredKey(storageKey, authored: VirtualRowKeyEncoding.authoredKey(storageKey))
        return keyed
    }
}
