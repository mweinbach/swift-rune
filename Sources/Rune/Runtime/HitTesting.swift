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
    var slant: Float = 0
    var textOutset: Vec2 = .zero

    /// Invert the presentation through the paint clips, even for ink
    /// (e.g. an inline icon) overflowing the label's own layout rectangle.
    @inline(__always)
    func clippedLocalPoint(for windowPoint: Vec2) -> Vec2? {
        guard halfOpenContains(outerClip, windowPoint) else { return nil }
        let localPt: Vec2
        if let turn {
            guard let p = turn.unturnPoint(windowPoint) else { return nil }
            localPt = p
        } else {
            localPt = windowPoint
        }
        return halfOpenContains(clipRect, localPt) ? localPt : nil
    }

    /// Half-open containment `[left, right) x [top, bottom)` matching `pointer_hit.rs:77`.
    @inline(__always)
    func unturnedLocalPoint(for windowPoint: Vec2) -> Vec2? {
        guard let localPt = clippedLocalPoint(for: windowPoint),
              halfOpenContains(rect.expandedHorizontally(textOutset), localPt) else { return nil }
        if slant != 0 {
            let hx = rect.width * 0.5, hy = rect.height * 0.5
            guard hx > 0, hy > 0 else { return nil }
            let t = max(-hx / hy, min(hx / hy, slant))
            let dx = localPt.x - (rect.left + hx)
            let dy = localPt.y - (rect.top + hy)
            guard abs(dx + t * dy) <= max(0, hx - abs(t) * hy) else { return nil }
        }
        return localPt
    }

    @inline(__always)
    func contains(_ windowPoint: Vec2) -> Bool {
        unturnedLocalPoint(for: windowPoint) != nil
    }
}

/// One publication owns both the native slot order and the path fallback.
/// Geometry and order changes retire all query answers before the next read.
struct RepeatedPickCandidates {
    struct HitGridBasis: Equatable {
        let tree: UInt64
        let scaleBits: UInt32
    }

    private final class Storage {
        let hits = SpatialHitGrid()
        var basis: HitGridBasis?
        var hitsDirty = true
        let help = SpatialHitGrid()
        let interactive = SpatialHitGrid()
        var modal: [ModalHitKey: ModalOverflow] = [:]
        var modalBuilds = 0

        func invalidate() {
            // The next query can carry a matching hit grid across paint
            // publications. Last-input answers and auxiliary grids expire.
            hitsDirty = true
            help.invalidate()
            interactive.invalidate()
            if !modal.isEmpty { modal.removeAll(keepingCapacity: true) }
        }
    }

    private var picks = 0
    private var height: Float = 0
    private var storage: Storage?
    private var publishedHitSlots = false
    private var lastInput: (point: Vec2, paths: [String])?

    var interactionBytes: Int {
        var bytes = retainedBytes
        if let lastInput { bytes += PaintKeep.bytes(lastInput.paths) }
        if let storage { bytes += InteractionHeap.table(storage.modal) }
        return bytes
    }

    var modalRebuilds: Int { storage?.modalBuilds ?? 0 }

    func modalOverflow(_ key: ModalHitKey) -> ModalOverflow? { storage?.modal[key] }

    mutating func installModalOverflow(_ overflow: ModalOverflow, for key: ModalHitKey) {
        if storage == nil { storage = Storage() }
        storage?.modal[key] = overflow
        storage?.modalBuilds += 1
    }

    var rebuilds: Int { storage?.hits.rebuilds ?? 0 }
    var retainedBytes: Int {
        guard let storage else { return 0 }
        let modal = storage.modal.values.reduce(0) { $0 + $1.indices.capacity * MemoryLayout<Int>.stride }
        return storage.hits.retainedBytes + storage.help.retainedBytes + storage.interactive.retainedBytes + modal
    }

    mutating func invalidate() {
        storage?.invalidate()
        picks = 0
        height = 0
        publishedHitSlots = false
        lastInput = nil
    }

    mutating func trim() {
        storage = nil
        lastInput = nil
    }

    mutating func didPublishNativeOrder(_ geometry: FrameGeometry<HitGeometry>, count: Int) {
        invalidate()
        publishedHitSlots = count >= SpatialHitGrid.threshold && geometry.hasIndexedPaintOrder(count)
    }

    /// Direct slot users without a viewport can still query the contiguous
    /// frame, preserving the existing native contiguous-storage optimization.
    mutating func inputPaths(at point: Vec2, order: [String], geometry: FrameGeometry<HitGeometry>) -> [String] {
        guard publishedHitSlots else { return order }
        return geometry.intersectingPaths(at: point, pathAt: { order[$0] }) ?? order
    }

    mutating func inputPaths(
        at point: Vec2, viewport: Vec2, count: Int, geometry: FrameGeometry<HitGeometry>,
        pathAt: (Int) -> String, fallback: () -> [String],
        basis: HitGridBasis? = nil, movesIndependently: (String) -> Bool = { _ in false }
    ) -> [String] {
        guard SpatialHitGrid.canIndex(count: count, viewport: viewport, point: point) else { return fallback() }
        if let lastInput, lastInput.point == point, storage?.basis == basis { return lastInput.paths }
        if storage == nil { storage = Storage() }
        guard let storage else { return fallback() }
        func bounds(_ i: Int) -> MotionRect? {
            let path = pathAt(i)
            // A moving, pass-through highlight must remain discoverable by
            // general picking. Keep it in the overflow bucket every frame.
            if movesIndependently(path) { return nil }
            return geometry[path]?.indexedBounds()
        }
        if storage.hitsDirty || storage.basis != basis {
            if basis == nil || storage.basis != basis
                || !storage.hits.matches(count: count, viewport: viewport, bounds: bounds) {
                storage.hits.invalidate()
            }
            storage.hitsDirty = false
            storage.basis = basis
        }
        guard let order = storage.hits.query(count: count, viewport: viewport, point: point, bounds: bounds)
            else { return fallback() }
        var paths: [String] = []
        for index in order {
            let path = pathAt(index)
            if let hit = geometry[path], hit.isExiting || !hit.contains(point) { continue }
            // Dense stacks can carry thousands of targets. The original
            // order permits the frontmost blocker to stop that walk early.
            if paths.count == 32 { return fallback() }
            paths.append(path)
        }
        lastInput = (point, paths)
        return paths
    }

    mutating func helpCursor(
        at point: Vec2, viewport: Vec2, count: Int, interactive: Bool,
        geometry: FrameGeometry<HitGeometry>, record: (Int) -> (String, SIMD4<Float>)
    ) -> SpatialHitGrid.Cursor? {
        guard SpatialHitGrid.canIndex(count: count, viewport: viewport, point: point) else { return nil }
        if storage == nil { storage = Storage() }
        let grid = interactive ? storage?.interactive : storage?.help
        return grid?.query(count: count, viewport: viewport, point: point, descending: true) { i in
            let (path, box) = record(i)
            let rect = MotionRect(left: box.x, top: box.y, right: box.z, bottom: box.w)
            return geometry[path]?.indexedBounds(rect) ?? rect
        }
    }

    /// An isolated inspection without a native publication keeps the Swift
    /// warm-up rule. Ordinary frame input starts indexing on its first query.
    mutating func paths(at point: Vec2, viewport: Vec2, order: [String], geometry: FrameGeometry<HitGeometry>) -> [String] {
        guard SpatialHitGrid.canIndex(count: order.count, viewport: viewport, point: point) else { return order }
        if height != 0 && height != viewport.y { invalidate() }
        height = viewport.y
        if picks < 8 { picks += 1 }
        guard picks >= 8 else { return order }
        return inputPaths(at: point, viewport: viewport, count: order.count, geometry: geometry,
                          pathAt: { order[$0] }, fallback: { order })
    }
}

extension Runtime {
    func paintCandidates(at point: Vec2) -> [String] {
        pickCandidates.inputPaths(at: point, viewport: viewport, count: paintOrderCount,
                                  geometry: hitGeometryByPath, pathAt: { paintOrderPath(at: $0) },
                                  fallback: { paintOrderPaths },
                                  basis: .init(tree: layoutCommitGen, scaleBits: pixelScale.bitPattern),
                                  movesIndependently: { path in
            guard let i = nodeByPath[path], flatNodes.indices.contains(i),
                  flatNodes[i].el._cold?.hoverPassesBelow == true else { return false }
            return flatNodes[i].el.liveBindings.contains { $0.target == .rect }
        })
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

    // pathSlots aliases the mounted node index.
    var interactionBytes: Int { PaintKeep.bytes(boxes) + InteractionHeap.table(byPath) }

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

    /// Repainting a mounted layout reuses its path-to-slot assignment.
    /// Exits and the reference painter use the path dictionary instead.
    func samePresentation(as previous: Self) -> Bool where Value: Equatable {
        guard layoutGeneration == previous.layoutGeneration, populated == previous.populated,
              boxes.count == previous.boxes.count, byPath.count == previous.byPath.count else { return false }
        if layoutGeneration == nil && pathSlots != previous.pathSlots { return false }
        return boxes == previous.boxes && byPath == previous.byPath
    }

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
