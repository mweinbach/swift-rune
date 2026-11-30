import Foundation

/// An element found by `Runtime.elementAt` / `elementsAt` / `elementAtWith` / `elementAtIn`.
/// Matches `crates/rune/src/runtime/pick.rs` `Picked`.
/// `Equatable` compares element identity (`path` and `key`), ignoring geometry and attached data.
public struct Picked: Sendable, Equatable {
    public let path: String
    public let key: String?
    internal let rectValue: [Float]
    internal let localPoint: [Float]
    /// `El.data` values from the picked element up to the root, nearest first.
    internal let dataChain: [any Sendable]

    public init(
        path: String,
        key: String?,
        rect: [Float] = [0, 0, 0, 0],
        local: [Float] = [0, 0],
        dataChain: [any Sendable] = []
    ) {
        self.path = path
        self.key = key
        self.rectValue = rect
        self.localPoint = local
        self.dataChain = dataChain
    }

    public static func == (lhs: Picked, rhs: Picked) -> Bool {
        lhs.path == rhs.path && lhs.key == rhs.key
    }

    /// The picked element's drawn `[x, y, w, h]` rect in window points (`Picked::rect`).
    public func rect() -> [Float] {
        rectValue
    }

    /// The queried point in this element's unscaled local coordinates `[x, y]` (`Picked::local`).
    public func local() -> [Float] {
        localPoint
    }

    /// Nearest `El.data(_:)` value of type `T` on the picked element or any ancestor (`Picked::data`).
    public func data<T: Sendable>(as type: T.Type = T.self) -> T? {
        for item in dataChain {
            if let typed = item as? T {
                return typed
            }
        }
        return nil
    }
}

/// Options for `Runtime.elementAtWith`, `elementsAtWith`, and `containsWith`.
/// Matches `crates/rune/src/runtime/pick.rs` `Pick`.
public struct Pick: Sendable, Equatable {
    public var includeTransparent: Bool
    public var onlyInteractive: Bool
    public var onlyDropTargets: Bool

    public init(transparent: Bool = false, interactive: Bool = false, dropTargets: Bool = false) {
        self.includeTransparent = transparent
        self.onlyInteractive = interactive
        self.onlyDropTargets = dropTargets
    }

    public static var `default`: Pick { Pick() }

    /// Also find elements whose own or inherited opacity is 0.
    public func transparent(_ on: Bool = true) -> Self {
        var copy = self
        copy.includeTransparent = on
        return copy
    }

    /// Only find interactive hit targets (`Pick::interactive`).
    public func interactive(_ on: Bool = true) -> Self {
        var copy = self
        copy.onlyInteractive = on
        return copy
    }

    /// Only find drop targets (`Pick::drop_targets`).
    public func dropTargets(_ on: Bool = true) -> Self {
        var copy = self
        copy.onlyDropTargets = on
        return copy
    }
}

extension El {
    func blocksHits(fill: Color, border: Color) -> Bool {
        fill.a > 0.001 || gradient != nil || (borderWidth > 0 && border.a > 0.001)
            || imagePayload != nil || pixelsPayload != nil || backdropBlur >= 0.5 || !shapes.isEmpty
    }

    var blocksInteractiveHits: Bool {
        isModal || explicitHit || hasPointerHandlers
    }
}

/// Cached per-frame presented hit-testing geometry for a node in `Runtime`.
struct HitGeometry: Sendable {
    var paintOrder: Int = 0
    var rect: MotionRect
    var clipRect: MotionRect
    var outerClip: MotionRect
    var turn: Turn?
    var opacity: Float
    var isExiting: Bool
    var hasVisualBlocker: Bool
    var isInteractiveBlocker: Bool
    /// The drawn screen clip of this node's parent, in view points (`screen_clip_of_parent`):
    /// the inherited paint clip, or under a turn the outer clip cut to the turned local clip's
    /// bounding box; `nil` is `NO_CLIP`.
    var parentScreenClip: MotionRect? = nil

    /// Half-open containment `[left, right) x [top, bottom)` matching `pointer_hit.rs:77`.
    @inline(__always)
    func unturnedLocalPoint(for windowPoint: Vec2) -> Vec2? {
        guard halfOpenContains(outerClip, windowPoint) else { return nil }
        let localPt = turn?.unturn(windowPoint) ?? windowPoint
        let shown = intersectHitRects(clipRect, rect)
        guard halfOpenContains(shown, localPt) else { return nil }
        return localPt
    }

    @inline(__always)
    func contains(_ windowPoint: Vec2) -> Bool {
        unturnedLocalPoint(for: windowPoint) != nil
    }
}

/// Repeated inspection of a large painted frame can share a vertical shortlist.
struct RepeatedPickCandidates {
    private var picks = 0
    private var height: Float = 0
    private var bands: [[String]] = []
    private var publishedHitSlots = false
    private var lastInput: (point: Vec2, paths: [String])?

    /// A native paint emits one slot and one order entry for each ordinary hit target.
    /// Synthetic reports or exits can break the correspondence and keep the path-based walk.
    mutating func didPublishNativeOrder(_ geometry: FrameGeometry<HitGeometry>, count: Int) {
        publishedHitSlots = count >= 128 && geometry.hasIndexedPaintOrder(count)
        lastInput = nil
    }

    mutating func inputPaths(at point: Vec2, order: [String], geometry: FrameGeometry<HitGeometry>) -> [String] {
        inputPaths(at: point, geometry: geometry, pathAt: { order[$0] }, fallback: { order })
    }

    mutating func inputPaths(
        at point: Vec2,
        geometry: FrameGeometry<HitGeometry>,
        pathAt: (Int) -> String,
        fallback: () -> [String]
    ) -> [String] {
        guard publishedHitSlots else { return fallback() }
        if let lastInput, lastInput.point == point { return lastInput.paths }
        guard let paths = geometry.intersectingPaths(at: point, pathAt: pathAt) else {
            let all = fallback()
            lastInput = (point, all)
            return all
        }
        lastInput = (point, paths)
        return paths
    }

    private func band(_ y: Float) -> Int {
        min(bands.count - 1, Int(y / height * Float(bands.count)))
    }

    mutating func paths(at point: Vec2, viewport: Vec2, order: [String], geometry: FrameGeometry<HitGeometry>) -> [String] {
        guard order.count >= 128, point.y >= 0, point.y < viewport.y, viewport.y.isFinite else { return order }
        if bands.isEmpty {
            // Ordinary input and single inspection requests use the existing paint order.
            picks += 1
            guard picks >= 8 else { return order }
            height = viewport.y
            let count = Int(min(24, max(1, (height / 96).rounded(.up))))
            bands = Array(repeating: [], count: count)
            for path in order {
                guard let hit = geometry[path], !hit.isExiting else { continue }
                var top = max(0, hit.outerClip.top)
                var bottom = min(height, hit.outerClip.bottom)
                // A turn can bring distant local ink into the pointer's window band.
                if hit.turn == nil {
                    top = max(top, hit.rect.top, hit.clipRect.top)
                    bottom = min(bottom, hit.rect.bottom, hit.clipRect.bottom)
                }
                if top < bottom {
                    for i in band(top)...band(bottom) { bands[i].append(path) }
                }
            }
        }
        return point.y < height ? bands[band(point.y)] : order
    }
}

private extension FrameGeometry where Value == HitGeometry {
    func hasIndexedPaintOrder(_ count: Int) -> Bool {
        !boxes.isEmpty && populated == count && byPath.isEmpty
    }

    /// Scan contiguous paint geometry before resolving the few intersected paths in
    /// the current mount. A commit may have moved a path to a different mount slot.
    func intersectingPaths(at point: Vec2, pathAt: (Int) -> String) -> [String]? {
        var hits: [Int] = []
        for case let hit? in boxes where hit.contains(point) {
            // A dense stack of overlapping nodes is cheaper to query in its original order.
            if hits.count == 32 { return nil }
            hits.append(hit.paintOrder)
        }
        hits.sort()
        return hits.map(pathAt)
    }
}

/// The paths belong to the same commit as the values. A later commit can change
/// mounted slots before input or an anchored overlay queries the previous paint.
struct FrameGeometry<Value> {
    private let pathSlots: [String: Int]
    private let layoutGeneration: UInt64?
    private var boxes: [Value?]
    private var populated = 0
    private var byPath: [String: Value]

    init(minimumCapacity: Int = 0) {
        layoutGeneration = nil
        pathSlots = [:]
        boxes = []
        byPath = Dictionary(minimumCapacity: minimumCapacity)
    }

    init(byPath: [String: Value]) {
        layoutGeneration = nil
        pathSlots = [:]
        boxes = []
        self.byPath = byPath
    }

    init(pathSlots: [String: Int], layoutGeneration: UInt64? = nil) {
        self.layoutGeneration = layoutGeneration
        self.pathSlots = pathSlots
        boxes = Array(repeating: nil, count: pathSlots.count)
        byPath = [:]
    }

    /// A commit may reorder mounted slots before the next paint. Readers of that
    /// layout still resolve the previous presentation by path.
    func indexedValues(at generation: UInt64) -> [Value?]? {
        layoutGeneration == generation ? boxes : nil
    }

    var isEmpty: Bool { populated == 0 && byPath.isEmpty }

    mutating func record(_ geometry: Value, at slot: Int, path: String) {
        if boxes.isEmpty {
            byPath[path] = geometry
        } else {
            if boxes[slot] == nil { populated += 1 }
            boxes[slot] = geometry
        }
    }

    subscript(path: String) -> Value? {
        get {
            if let slot = pathSlots[path] { return boxes[slot] }
            return byPath[path]
        }
        set {
            if let slot = pathSlots[path] {
                if boxes[slot] == nil, newValue != nil { populated += 1 }
                if boxes[slot] != nil, newValue == nil { populated -= 1 }
                boxes[slot] = newValue
            } else {
                byPath[path] = newValue
            }
        }
    }
}

@inline(__always)
func halfOpenContains(_ r: MotionRect, _ p: Vec2) -> Bool {
    r.right > r.left && r.bottom > r.top &&
    p.x >= r.left && p.y >= r.top && p.x < r.right && p.y < r.bottom
}

@inline(__always)
private func intersectHitRects(_ a: MotionRect, _ b: MotionRect) -> MotionRect {
    let l = max(a.left, b.left)
    let t = max(a.top, b.top)
    let r = max(l, min(a.right, b.right))
    let bot = max(t, min(a.bottom, b.bottom))
    return MotionRect(left: l, top: t, right: r, bottom: bot)
}

@inline(__always)
func matchesAuthoredKey(_ key: String?, _ requested: String?) -> Bool {
    guard let key, let requested else { return false }
    let a = key.utf8, b = requested.utf8
    guard a.count == b.count else { return false }
    if let lastA = a.last, let lastB = b.last, lastA != lastB { return false }
    return a.elementsEqual(b)
}

/// Matches an element selector (`"knob"` or slash-path `"slider/knob"`) against a node's `path` and `key`,
/// skipping unkeyed structural segments (`0`, `1`, `#0`, etc.) and optional `@` key prefixes.
/// Parity with `crates/rune/src/flight.rs:103` `selects` and `elements.rs:534` `keyed_suffix`.
func selectsElementSelector(_ selector: String, path: String, key: String?) -> Bool {
    if matchesAuthoredKey(key, selector) { return true }
    if !selector.utf8.contains(0x2f) {
        return false
    }
    if path.utf8.elementsEqual(selector.utf8) { return true }
    let encoded = path.utf8.contains(0x7e) && path.contains(VirtualRowKeyEncoding.marker)
    if !encoded {
        let suffix = selector.utf8
        if path.utf8.suffix(suffix.count).elementsEqual(suffix) {
            let prefix = path.utf8.dropLast(suffix.count)
            if prefix.last == 0x2f || (prefix.last == 0x40 && prefix.dropLast().last == 0x2f) { return true }
        }
    }
    let wantParts = VirtualRowKeyEncoding.components(selector, omittingEmpty: false)
    guard !wantParts.isEmpty else { return false }
    let keyedSegments = VirtualRowKeyEncoding.components(path, omittingEmpty: false).compactMap { raw -> String? in
        let seg = String(raw)
        if seg.hasPrefix("@") {
            let component = seg.dropFirst()
            return encoded ? VirtualRowKeyEncoding.authoredComponent(component) : String(component)
        }
        if !seg.isEmpty && seg.allSatisfy(\.isNumber) {
            return nil
        }
        if seg.count > 1 && seg.hasPrefix("#") && seg.dropFirst().allSatisfy(\.isNumber) {
            return nil
        }
        return encoded ? VirtualRowKeyEncoding.authoredComponent(raw) : seg
    }
    guard keyedSegments.count >= wantParts.count else { return false }
    return zip(keyedSegments.suffix(wantParts.count), wantParts).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
}
