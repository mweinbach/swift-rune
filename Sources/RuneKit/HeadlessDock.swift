import Rune

public let DEFAULT_SPLIT_RATIO: Float = 0.5
public let DEFAULT_MIN_RATIO: Float = 0.05
public let DEFAULT_MAX_RATIO: Float = 0.95
public let DEFAULT_EDGE_FRACTION: Float = 0.25
public let DEFAULT_LEAF_SPLIT_RATIO: Float = 0.5
public let DEFAULT_OUTER_EDGE_FRACTION: Float = 0.25

public enum DockAxis: String, Codable, Hashable, Sendable {
    case horizontal = "Horizontal", vertical = "Vertical"
}

public enum DockEdge: String, Codable, Hashable, Sendable {
    case left = "Left", right = "Right", top = "Top", bottom = "Bottom", center = "Center"

    public var isEdge: Bool { self != .center }
    public var isCenter: Bool { self == .center }
    public var axis: DockAxis? {
        switch self {
        case .left, .right: .horizontal
        case .top, .bottom: .vertical
        case .center: nil
        }
    }
    public var isFirst: Bool { self == .left || self == .top }
}

public enum DockBranch: String, Codable, Hashable, Sendable {
    case first = "First", second = "Second"
}

/// A route from the root to a pane or splitter. Paths remain stable when
/// a split ratio changes. A structural edit may move a pane to another path.
public struct DockPath: Hashable, Sendable, Codable, ExpressibleByArrayLiteral, RandomAccessCollection {
    public private(set) var branches: [DockBranch]
    public init(_ branches: [DockBranch] = []) { self.branches = branches }
    public init(arrayLiteral elements: DockBranch...) { self.init(elements) }
    public static var root: Self { [] }
    public mutating func push(_ branch: DockBranch) { branches.append(branch) }
    public func with(_ branch: DockBranch) -> Self { var copy = self; copy.push(branch); return copy }
    public var startIndex: Int { branches.startIndex }
    public var endIndex: Int { branches.endIndex }
    public subscript(index: Int) -> DockBranch { branches[index] }
    public var depth: Int { branches.count }
    public var isRoot: Bool { branches.isEmpty }
    public var keySuffix: String { isRoot ? "root" : branches.map { $0 == .first ? "0" : "1" }.joined(separator: "-") }
    public init(from decoder: Decoder) throws { self.init(try [DockBranch](from: decoder)) }
    public func encode(to encoder: Encoder) throws { try branches.encode(to: encoder) }
}

public enum DockDropTarget<ID> {
    case empty
    case leaf(pane: ID, edge: DockEdge)
    case outer(DockEdge)

    public var edge: DockEdge {
        switch self {
        case .empty: .center
        case .leaf(_, let edge), .outer(let edge): edge
        }
    }
    public var leaf: ID? { if case .leaf(let id, _) = self { return id }; return nil }
    public var isOuter: Bool { if case .outer = self { return true }; return false }
    public var isEmptyTarget: Bool { if case .empty = self { return true }; return false }
}
extension DockDropTarget: Sendable where ID: Sendable {}
extension DockDropTarget: Equatable where ID: Equatable {}
extension DockDropTarget: Hashable where ID: Hashable {}

public func clampDockRatio(_ ratio: Float, min: Float = DEFAULT_MIN_RATIO, max: Float = DEFAULT_MAX_RATIO) -> Float {
    let lo = min.isFinite ? min.clamped(to: 0...1) : DEFAULT_MIN_RATIO
    let hi = max.isFinite ? max.clamped(to: lo...1) : Swift.max(DEFAULT_MAX_RATIO, lo)
    return (ratio.isFinite ? ratio : DEFAULT_SPLIT_RATIO).clamped(to: lo...hi)
}

private func dockEdgeFraction(_ value: Float) -> Float {
    value.isFinite ? value.clamped(to: 0...0.5) : DEFAULT_EDGE_FRACTION
}

public struct DockZoneConfig: Equatable, Codable, Sendable {
    public var edgeFraction: Float = DEFAULT_EDGE_FRACTION
    public var outerEdgeBand: Float = 0
    public var outerEdgeFraction: Float = DEFAULT_OUTER_EDGE_FRACTION
    public var leafSplitRatio: Float = DEFAULT_LEAF_SPLIT_RATIO
    public var allowCenter: Bool = true

    public init() {}

    public func edgeFraction(_ value: Float) -> Self { var c = self; c.edgeFraction = dockEdgeFraction(value); return c }
    public func outerEdgeBand(_ points: Float) -> Self {
        var c = self; c.outerEdgeBand = points.isFinite ? max(0, points) : 0; return c
    }
    public func outerEdgeFraction(_ value: Float) -> Self {
        var c = self; c.outerEdgeFraction = clampDockRatio(value); return c
    }
    public func leafSplitRatio(_ value: Float) -> Self { var c = self; c.leafSplitRatio = clampDockRatio(value); return c }
    public func allowCenter(_ allow: Bool) -> Self { var c = self; c.allowCenter = allow; return c }
    public var effectiveEdgeFraction: Float { allowCenter ? dockEdgeFraction(edgeFraction) : 0.5 }
    public func splitRatio<ID>(for target: DockDropTarget<ID>) -> Float {
        clampDockRatio(target.isOuter ? outerEdgeFraction : leafSplitRatio)
    }

    private enum CodingKeys: String, CodingKey {
        case edgeFraction = "edge_fraction", outerEdgeBand = "outer_edge_band"
        case outerEdgeFraction = "outer_edge_fraction", leafSplitRatio = "leaf_split_ratio", allowCenter = "allow_center"
    }
}

public enum DockOutcome<ID> {
    case inserted, moved, swapped, replaced(previous: ID), noOp, targetNotFound(ID)

    public var changed: Bool {
        switch self {
        case .inserted, .moved, .swapped, .replaced: true
        case .noOp, .targetNotFound: false
        }
    }
    public var isNoop: Bool { if case .noOp = self { return true }; return false }
}
extension DockOutcome: Equatable where ID: Equatable {}
extension DockOutcome: Sendable where ID: Sendable {}

private func dockBounds(_ rect: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(rect.x, rect.y, rect.z.isFinite ? max(0, rect.z) : 0, rect.w.isFinite ? max(0, rect.w) : 0)
}

internal func samePane<ID: Equatable>(_ a: ID, _ b: ID) -> Bool {
    if let a = a as? String, let b = b as? String { return a.utf8.elementsEqual(b.utf8) }
    return a == b
}

public enum DockNode<ID> {
    case leaf(ID)
    indirect case split(axis: DockAxis, ratio: Float, first: DockNode, second: DockNode)

    public var paneCount: Int {
        switch self {
        case .leaf: 1
        case .split(_, _, let first, let second): first.paneCount + second.paneCount
        }
    }

    public func visitPanes(_ visit: (ID) -> Void) {
        switch self {
        case .leaf(let id): visit(id)
        case .split(_, _, let first, let second):
            first.visitPanes(visit)
            second.visitPanes(visit)
        }
    }

    /// Bounds are [x, y, width, height]. This is the ideal geometry before
    /// styled divider widths and pane minimums are applied.
    public func leafRects(_ bounds: SIMD4<Float>, into output: inout [(ID, SIMD4<Float>)]) {
        let rect = dockBounds(bounds)
        switch self {
        case .leaf(let id): output.append((id, rect))
        case let .split(axis, ratio, first, second):
            let r = clampDockRatio(ratio, min: 0, max: 1)
            var a = rect, b = rect
            if axis == .horizontal {
                a.z *= r
                b.x += a.z
                b.z = max(0, rect.z - a.z)
            } else {
                a.w *= r
                b.y += a.w
                b.w = max(0, rect.w - a.w)
            }
            first.leafRects(a, into: &output)
            second.leafRects(b, into: &output)
        }
    }

    fileprivate func clamped(_ min: Float, _ max: Float) -> Self {
        guard case let .split(axis, ratio, first, second) = self else { return self }
        return .split(axis: axis, ratio: clampDockRatio(ratio, min: min, max: max),
                      first: first.clamped(min, max), second: second.clamped(min, max))
    }

    fileprivate func wrapping(_ pane: ID, edge: DockEdge, incomingRatio: Float) -> Self {
        let ratio = clampDockRatio(incomingRatio)
        let axis = edge.axis ?? .horizontal
        return edge.isFirst
            ? .split(axis: axis, ratio: ratio, first: .leaf(pane), second: self)
            : .split(axis: axis, ratio: clampDockRatio(1 - ratio), first: self, second: .leaf(pane))
    }

    /// Copies the ancestors along the edited path. Unchanged subtrees keep
    /// their backing storage. Removing a branch promotes its sibling.
    fileprivate func updating(_ path: ArraySlice<DockBranch>, _ edit: (Self) -> Self?) -> Self? {
        guard let next = path.first else { return edit(self) }
        guard case let .split(axis, ratio, first, second) = self else { return self }
        switch next {
        case .first:
            guard let node = first.updating(path.dropFirst(), edit) else { return second }
            return .split(axis: axis, ratio: ratio, first: node, second: second)
        case .second:
            guard let node = second.updating(path.dropFirst(), edit) else { return first }
            return .split(axis: axis, ratio: ratio, first: first, second: node)
        }
    }

    fileprivate func filtered(_ keep: (ID) -> Bool, dropped: inout Int) -> Self? {
        switch self {
        case .leaf(let id):
            if keep(id) { return self }
            dropped += 1
            return nil
        case let .split(axis, ratio, first, second):
            let a = first.filtered(keep, dropped: &dropped)
            let b = second.filtered(keep, dropped: &dropped)
            guard let a, let b else { return a ?? b }
            return .split(axis: axis, ratio: ratio, first: a, second: b)
        }
    }
}
extension DockNode: Sendable where ID: Sendable {}
extension DockNode: Equatable where ID: Equatable {}

public extension DockNode where ID: Equatable {
    func contains(_ id: ID) -> Bool {
        switch self {
        case .leaf(let pane): samePane(pane, id)
        case .split(_, _, let first, let second): first.contains(id) || second.contains(id)
        }
    }

    fileprivate func find(_ id: ID, path: inout [DockBranch]) -> Bool {
        switch self {
        case .leaf(let pane): return samePane(pane, id)
        case .split(_, _, let first, let second):
            path.append(.first)
            if first.find(id, path: &path) { return true }
            path[path.count - 1] = .second
            if second.find(id, path: &path) { return true }
            path.removeLast()
            return false
        }
    }
}

/// A persistent binary split tree. Maximizing a pane changes which leaf
/// draws without rewriting its siblings or their ratios.
public struct DockLayout<ID> {
    public private(set) var root: DockNode<ID>?
    public private(set) var maximized: ID?

    public init() {}
    public static func empty() -> Self { Self() }
    public static func single(_ id: ID) -> Self { fromRoot(.leaf(id)) }
    public static func fromRoot(_ node: DockNode<ID>?) -> Self {
        var value = Self()
        value.root = node?.clamped(DEFAULT_MIN_RATIO, DEFAULT_MAX_RATIO)
        return value
    }

    public var isEmpty: Bool { root == nil }
    public var paneCount: Int { root?.paneCount ?? 0 }
    public var panes: [ID] {
        var result: [ID] = []
        root?.visitPanes { result.append($0) }
        return result
    }

    public func node(at path: DockPath) -> DockNode<ID>? {
        guard var node = root else { return nil }
        for branch in path {
            guard case .split(_, _, let first, let second) = node else { return nil }
            node = branch == .first ? first : second
        }
        return node
    }

    public func splitRatio(_ path: DockPath) -> Float? {
        guard case .split(_, let ratio, _, _) = node(at: path) else { return nil }
        return ratio
    }

    @discardableResult
    public mutating func setRatio(_ path: DockPath, _ ratio: Float,
                                  min: Float = DEFAULT_MIN_RATIO, max: Float = DEFAULT_MAX_RATIO) -> Bool {
        guard case .split(let axis, _, let first, let second) = node(at: path) else { return false }
        let next = clampDockRatio(ratio, min: min, max: max)
        root = root?.updating(path.branches[...]) { _ in
            .split(axis: axis, ratio: next, first: first, second: second)
        }
        return true
    }

    @discardableResult
    public mutating func resetRatio(_ path: DockPath) -> Bool { setRatio(path, DEFAULT_SPLIT_RATIO) }
    public mutating func setRoot(_ id: ID) { root = .leaf(id); maximized = nil }
    public mutating func clear() { root = nil; maximized = nil }
    @discardableResult
    public mutating func restore() -> ID? { defer { maximized = nil }; return maximized }

    public func allLeafRects(_ bounds: SIMD4<Float>) -> [(ID, SIMD4<Float>)] {
        var output: [(ID, SIMD4<Float>)] = []
        root?.leafRects(bounds, into: &output)
        return output
    }
}
extension DockLayout: Sendable where ID: Sendable {}
extension DockLayout: Equatable where ID: Equatable {}
extension DockLayout: Codable where ID: Codable {}

public extension DockLayout where ID: Equatable {
    func leafRects(_ bounds: SIMD4<Float>) -> [(ID, SIMD4<Float>)] {
        if let pane = maximized, contains(pane) { return [(pane, dockBounds(bounds))] }
        return allLeafRects(bounds)
    }

    func contains(_ id: ID) -> Bool { root?.contains(id) == true }
    func findPane(_ id: ID) -> DockPath? {
        var path: [DockBranch] = []
        guard root?.find(id, path: &path) == true else { return nil }
        return DockPath(path)
    }
    func isMaximized(_ id: ID) -> Bool { maximized.map { samePane($0, id) } == true }

    @discardableResult
    mutating func maximize(_ id: ID) -> Bool {
        guard contains(id) else { return false }
        maximized = id
        return true
    }

    @discardableResult
    mutating func toggleMaximize(_ id: ID) -> Bool {
        if isMaximized(id) { maximized = nil; return false }
        return maximize(id)
    }

    @discardableResult
    mutating func remove(_ id: ID) -> Bool {
        guard let path = findPane(id) else { return false }
        root = root?.updating(path.branches[...]) { _ in nil }
        if isMaximized(id) { maximized = nil }
        return true
    }

    @discardableResult
    mutating func swap(_ a: ID, _ b: ID) -> Bool {
        guard !samePane(a, b), let first = findPane(a), let second = findPane(b) else { return false }
        root = root?.updating(first.branches[...]) { _ in .leaf(b) }
        root = root?.updating(second.branches[...]) { _ in .leaf(a) }
        return true
    }

    @discardableResult
    mutating func replace(_ target: ID, with replacement: ID) -> ID? {
        guard !contains(replacement), let path = findPane(target) else { return nil }
        root = root?.updating(path.branches[...]) { _ in .leaf(replacement) }
        if isMaximized(target) { maximized = nil }
        return target
    }

    @discardableResult
    mutating func retain(_ keep: (ID) -> Bool) -> Int {
        var dropped = 0
        root = root?.filtered(keep, dropped: &dropped)
        if let pane = maximized, !contains(pane) { maximized = nil }
        return dropped
    }

    @discardableResult
    mutating func dockAtLeaf(_ pane: ID, target: ID, edge: DockEdge, incomingRatio: Float = DEFAULT_LEAF_SPLIT_RATIO) -> DockOutcome<ID> {
        if samePane(pane, target) { return .noOp }
        guard contains(target) else { return .targetNotFound(pane) }
        if edge.isCenter {
            if contains(pane) { return swap(pane, target) ? .swapped : .noOp }
            guard let old = replace(target, with: pane) else { return .noOp }
            return .replaced(previous: old)
        }
        let moved = remove(pane)
        guard let path = findPane(target) else { return .targetNotFound(pane) }
        root = root?.updating(path.branches[...]) { $0.wrapping(pane, edge: edge, incomingRatio: incomingRatio) }
        maximized = nil
        return moved ? .moved : .inserted
    }

    @discardableResult
    mutating func dockAtRoot(_ pane: ID, edge: DockEdge, incomingRatio: Float = DEFAULT_OUTER_EDGE_FRACTION) -> DockOutcome<ID> {
        guard let existing = root else { setRoot(pane); return .inserted }
        if case .leaf(let only) = existing {
            if samePane(only, pane) { return .noOp }
            if edge.isCenter { setRoot(pane); return .replaced(previous: only) }
        } else if edge.isCenter {
            return .noOp
        }
        let moved = remove(pane)
        root = root?.wrapping(pane, edge: edge, incomingRatio: incomingRatio) ?? .leaf(pane)
        maximized = nil
        return moved ? .moved : .inserted
    }

    @discardableResult
    mutating func applyDrop(_ pane: ID, target: DockDropTarget<ID>, incomingRatio: Float) -> DockOutcome<ID> {
        switch target {
        case .empty:
            guard isEmpty else { return .noOp }
            setRoot(pane)
            return .inserted
        case let .leaf(target, edge): return dockAtLeaf(pane, target: target, edge: edge, incomingRatio: incomingRatio)
        case let .outer(edge): return dockAtRoot(pane, edge: edge, incomingRatio: incomingRatio)
        }
    }

    func wouldDropBeNoop(_ pane: ID, target: DockDropTarget<ID>) -> Bool {
        switch target {
        case .empty: return !isEmpty
        case .leaf(let id, _): return samePane(id, pane) || !contains(id)
        case .outer(let edge):
            switch root {
            case nil: return false
            case .leaf(let only): return samePane(only, pane)
            case .split: return edge.isCenter
            }
        }
    }

    /// Restore externally loaded layouts by keeping the first occurrence
    /// of each pane and dropping any stale maximized id.
    mutating func sanitize(min: Float = DEFAULT_MIN_RATIO, max: Float = DEFAULT_MAX_RATIO) {
        var seen: [ID] = []
        retain { id in
            if seen.contains(where: { samePane($0, id) }) { return false }
            seen.append(id)
            return true
        }
        root = root?.clamped(min, max)
    }
}

private func dockNearestEdge(_ left: Float, _ right: Float, _ top: Float, _ bottom: Float) -> (DockEdge, Float) {
    var pair: (DockEdge, Float) = (.left, left)
    if right < pair.1 { pair = (.right, right) }
    if top < pair.1 { pair = (.top, top) }
    if bottom < pair.1 { pair = (.bottom, bottom) }
    return pair
}

private func dockContains(x: Float, y: Float, w: Float, h: Float) -> Bool {
    w.isFinite && h.isFinite && w > 0 && h > 0 && x >= 0 && y >= 0 && x <= w && y <= h
}

public func hitTestLeaf(x: Float, y: Float, w: Float, h: Float, edgeFraction: Float) -> DockEdge? {
    guard dockContains(x: x, y: y, w: w, h: h) else { return nil }
    let fraction = dockEdgeFraction(edgeFraction)
    if fraction == 0 { return .center }
    let (edge, distance) = dockNearestEdge(x / w, 1 - x / w, y / h, 1 - y / h)
    return distance < fraction || fraction == 0.5 ? edge : .center
}

public func hitTestOuterEdge(x: Float, y: Float, w: Float, h: Float, band: Float) -> DockEdge? {
    guard band.isFinite, band > 0, dockContains(x: x, y: y, w: w, h: h) else { return nil }
    let (edge, distance) = dockNearestEdge(x, w - x, y, h - y)
    return distance < min(band, min(w, h) * 0.5) ? edge : nil
}

public func resolveDropTarget<ID: Equatable>(
    _ layout: DockLayout<ID>, rootRect: SIMD4<Float>, point: Vec2, config: DockZoneConfig = DockZoneConfig()
) -> DockDropTarget<ID>? {
    let x = point.x - rootRect.x, y = point.y - rootRect.y
    guard dockContains(x: x, y: y, w: rootRect.z, h: rootRect.w) else { return nil }
    if layout.isEmpty { return .empty }
    if let edge = hitTestOuterEdge(x: x, y: y, w: rootRect.z, h: rootRect.w, band: config.outerEdgeBand) {
        return .outer(edge)
    }
    for (id, bounds) in layout.leafRects(rootRect) {
        if let edge = hitTestLeaf(x: point.x - bounds.x, y: point.y - bounds.y, w: bounds.z, h: bounds.w,
                                  edgeFraction: config.effectiveEdgeFraction) {
            return .leaf(pane: id, edge: edge)
        }
    }
    return nil
}

public func previewRect(_ bounds: SIMD4<Float>, edge: DockEdge, fraction: Float) -> SIMD4<Float> {
    let rect = dockBounds(bounds)
    let f = clampDockRatio(fraction, min: 0, max: 1)
    switch edge {
    case .left: return SIMD4(rect.x, rect.y, rect.z * f, rect.w)
    case .right: return SIMD4(rect.x + rect.z * (1 - f), rect.y, rect.z * f, rect.w)
    case .top: return SIMD4(rect.x, rect.y, rect.z, rect.w * f)
    case .bottom: return SIMD4(rect.x, rect.y + rect.w * (1 - f), rect.z, rect.w * f)
    case .center: return rect
    }
}

// Keep the externally tagged Rust serde representation for stored layouts.
extension DockNode: Codable where ID: Codable {
    private enum Tag: String, CodingKey { case leaf = "Leaf", split = "Split" }
    private enum Key: String, CodingKey { case axis, ratio, first, second }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: Tag.self)
        guard data.allKeys.count == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected one dock node variant"))
        }
        if data.contains(.leaf) {
            self = .leaf(try data.decode(ID.self, forKey: .leaf))
        } else {
            let split = try data.nestedContainer(keyedBy: Key.self, forKey: .split)
            self = try .split(axis: split.decode(DockAxis.self, forKey: .axis), ratio: split.decode(Float.self, forKey: .ratio),
                              first: split.decode(Self.self, forKey: .first), second: split.decode(Self.self, forKey: .second))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var data = encoder.container(keyedBy: Tag.self)
        switch self {
        case .leaf(let id): try data.encode(id, forKey: .leaf)
        case let .split(axis, ratio, first, second):
            var split = data.nestedContainer(keyedBy: Key.self, forKey: .split)
            try split.encode(axis, forKey: .axis)
            try split.encode(ratio, forKey: .ratio)
            try split.encode(first, forKey: .first)
            try split.encode(second, forKey: .second)
        }
    }
}

extension DockDropTarget: Codable where ID: Codable {
    private enum Tag: String, CodingKey { case leaf = "Leaf", outer = "Outer" }
    private enum Key: String, CodingKey { case pane, edge }

    public init(from decoder: Decoder) throws {
        if let raw = try? decoder.singleValueContainer().decode(String.self), raw == "Empty" {
            self = .empty
            return
        }
        let data = try decoder.container(keyedBy: Tag.self)
        guard data.allKeys.count == 1 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Expected one dock target"))
        }
        if data.contains(.outer) {
            self = .outer(try data.decode(DockEdge.self, forKey: .outer))
        } else {
            let leaf = try data.nestedContainer(keyedBy: Key.self, forKey: .leaf)
            self = try .leaf(pane: leaf.decode(ID.self, forKey: .pane), edge: leaf.decode(DockEdge.self, forKey: .edge))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .empty:
            var data = encoder.singleValueContainer()
            try data.encode("Empty")
        case .outer(let edge):
            var data = encoder.container(keyedBy: Tag.self)
            try data.encode(edge, forKey: .outer)
        case .leaf(let id, let edge):
            var data = encoder.container(keyedBy: Tag.self)
            var leaf = data.nestedContainer(keyedBy: Key.self, forKey: .leaf)
            try leaf.encode(id, forKey: .pane)
            try leaf.encode(edge, forKey: .edge)
        }
    }
}

public extension Headless {
    typealias DockAxis = RuneKit.DockAxis
    typealias DockEdge = RuneKit.DockEdge
    typealias DockBranch = RuneKit.DockBranch
    typealias DockPath = RuneKit.DockPath
    typealias DockDropTarget<ID> = RuneKit.DockDropTarget<ID>
    typealias DockZoneConfig = RuneKit.DockZoneConfig
    typealias DockOutcome<ID> = RuneKit.DockOutcome<ID>
    typealias DockNode<ID> = RuneKit.DockNode<ID>
    typealias DockLayout<ID> = RuneKit.DockLayout<ID>
}
