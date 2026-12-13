/// Wide logical row positions for virtual lists. The persistent AVL tree stores
/// runs of identical measurements. Appending ten million estimated rows takes
/// one leaf. Measuring a row copies only the path from that leaf to the root.
internal struct RowExtentIndex: Sendable {
    private struct Run: Sendable {
        var count: Int
        let extent: Double?
        let generation: UInt32

        func matches(_ other: Run) -> Bool {
            generation == other.generation && extent == other.extent
        }
    }

    private final class Node: Sendable {
        enum Kind: Sendable {
            case leaf(Run)
            case branch(Node, Node)
        }
        let kind: Kind
        let count: Int
        let defaultCount: Int
        let sum: Double
        let minimumGeneration: UInt32
        let height: Int
        let runCount: Int

        init(_ run: Run) {
            precondition(run.count > 0)
            kind = .leaf(run)
            count = run.count
            defaultCount = run.extent == nil ? run.count : 0
            sum = Double(count) * (run.extent ?? 0)
            minimumGeneration = run.generation
            height = 1
            runCount = 1
        }

        init(_ left: Node, _ right: Node) {
            kind = .branch(left, right)
            // Checked arithmetic prevents a wrapped row count on 32-bit hosts.
            count = left.count + right.count
            defaultCount = left.defaultCount + right.defaultCount
            sum = left.sum + right.sum
            minimumGeneration = min(left.minimumGeneration, right.minimumGeneration)
            height = max(left.height, right.height) + 1
            runCount = left.runCount + right.runCount
        }

        func extent(_ estimate: Double) -> Double { sum + Double(defaultCount) * estimate }

        func run(at index: Int) -> Run {
            switch kind {
            case .leaf(let run): return run
            case .branch(let a, let b): return index < a.count ? a.run(at: index) : b.run(at: index - a.count)
            }
        }

        /// Balance a join whose heights differ by at most two.
        static func balanced(_ a: Node, _ b: Node) -> Node {
            if a.height > b.height + 1, case .branch(let l, let r) = a.kind {
                if r.height > l.height, case .branch(let rl, let rr) = r.kind {
                    return Node(Node(l, rl), Node(rr, b))
                }
                return Node(l, Node(r, b))
            }
            if b.height > a.height + 1, case .branch(let l, let r) = b.kind {
                if l.height > r.height, case .branch(let ll, let lr) = l.kind {
                    return Node(Node(a, ll), Node(lr, r))
                }
                return Node(Node(a, l), r)
            }
            return Node(a, b)
        }

        static func join(_ lhs: Node?, _ rhs: Node?) -> Node? {
            guard let a = lhs else { return rhs }
            guard let b = rhs else { return a }
            if a.height > b.height + 1, case .branch(let l, let r) = a.kind {
                return balanced(l, join(r, b)!)
            }
            if b.height > a.height + 1, case .branch(let l, let r) = b.kind {
                return balanced(join(a, l)!, r)
            }
            return Node(a, b)
        }

        func split(_ index: Int) -> (Node?, Node?) {
            if index <= 0 { return (nil, self) }
            if index >= count { return (self, nil) }
            switch kind {
            case .leaf(var left):
                var right = left
                left.count = index
                right.count -= index
                return (Node(left), Node(right))
            case .branch(let a, let b):
                if index == a.count { return (a, b) }
                if index < a.count {
                    let (first, last) = a.split(index)
                    return (first, Self.join(last, b))
                }
                let (first, last) = b.split(index - a.count)
                return (Self.join(a, first), last)
            }
        }

        /// Concatenate two normalized subtrees, coalescing their boundary.
        static func concat(_ lhs: Node?, _ rhs: Node?) -> Node? {
            guard let a = lhs else { return rhs }
            guard let b = rhs else { return a }
            var end = a.run(at: a.count - 1)
            let start = b.run(at: 0)
            guard end.matches(start) else { return join(a, b) }
            let left = a.split(a.count - end.count).0
            let right = b.split(start.count).1
            end.count += start.count
            return join(join(left, Node(end)), right)
        }

        static func build(_ runs: ArraySlice<Run>) -> Node? {
            guard let first = runs.first else { return nil }
            if runs.count == 1 { return Node(first) }
            let half = runs.startIndex + runs.count / 2
            return Node(build(runs[..<half])!, build(runs[half...])!)
        }

        func stale(in range: Range<Int>, start: Int, generation: UInt32, last: Bool) -> (Range<Int>, UInt32)? {
            guard minimumGeneration < generation, start < range.upperBound, start + count > range.lowerBound else {
                return nil
            }
            switch kind {
            case .leaf(let run):
                return (max(range.lowerBound, start)..<min(range.upperBound, start + count), run.generation)
            case .branch(let a, let b):
                let second = start + a.count
                if last {
                    return b.stale(in: range, start: second, generation: generation, last: true)
                        ?? a.stale(in: range, start: start, generation: generation, last: true)
                }
                return a.stale(in: range, start: start, generation: generation, last: false)
                    ?? b.stale(in: range, start: second, generation: generation, last: false)
            }
        }

        func renumber(_ current: UInt32) -> Node {
            switch kind {
            case .leaf(let run):
                return Node(Run(count: count, extent: run.extent, generation: run.generation == current ? 1 : 0))
            case .branch(let a, let b): return Self.concat(a.renumber(current), b.renumber(current))!
            }
        }

        var balanced: Bool {
            switch kind {
            case .leaf(let run): return run.count > 0 && height == 1
            case .branch(let a, let b):
                return abs(a.height - b.height) <= 1 && a.balanced && b.balanced &&
                    !a.run(at: a.count - 1).matches(b.run(at: 0))
            }
        }
    }

    private var root: Node?
    private(set) var defaultExtent: Double
    private(set) var gap: Double
    private(set) var generation: UInt32 = 0
    private(set) var mutationGeneration: UInt64 = 0

    var count: Int { root?.count ?? 0 }
    var isEmpty: Bool { root == nil }
    var defaultCount: Int { root?.defaultCount ?? 0 }
    var explicitCount: Int { count - defaultCount }
    var runCount: Int { root?.runCount ?? 0 }

    /// A full binary tree has one fewer branch than leaf. Include the object
    /// header, child/run payload and inline subtree summaries.
    var estimatedBytes: Int {
        let nodes = max(0, runCount * 2 - 1)
        let stride = 2 * MemoryLayout<UnsafeRawPointer>.stride + MemoryLayout<Node.Kind>.stride
            + 4 * MemoryLayout<Int>.stride + MemoryLayout<Double>.stride
            + MemoryLayout<UInt32>.stride
        let alignment = MemoryLayout<UnsafeRawPointer>.alignment
        return nodes * ((stride + alignment - 1) / alignment * alignment)
    }
    var treeHeight: Int { root?.height ?? 0 }
    var hasStale: Bool { (root?.minimumGeneration ?? generation) < generation }
    var totalExtent: Double { rowEnd(count) }
    var balanced: Bool { root?.balanced ?? true }

    private static func valid(_ value: Double) -> Double { value.isFinite && value > 0 ? value : 0 }

    init(count: Int = 0, defaultExtent: Double, gap: Double = 0) {
        precondition(count >= 0)
        self.defaultExtent = Self.valid(defaultExtent)
        self.gap = Self.valid(gap)
        if count > 0 { root = Node(Run(count: count, extent: nil, generation: 0)) }
    }

    init<S: Sequence>(extents: S, defaultExtent: Double, gap: Double = 0) where S.Element == Double? {
        self.init(defaultExtent: defaultExtent, gap: gap)
        root = Self.makeTree(extents, generation: 0)
    }

    private static func makeTree<S: Sequence>(_ extents: S, generation: UInt32) -> Node? where S.Element == Double? {
        var runs: [Run] = []
        for value in extents {
            let extent = value.map(Self.valid)
            if let last = runs.last, last.extent == extent {
                runs[runs.count - 1].count += 1
            } else {
                runs.append(Run(count: 1, extent: extent, generation: generation))
            }
        }
        return Node.build(runs[...])
    }

    @discardableResult
    mutating func setDefaultExtent(_ value: Double) -> Bool {
        let next = Self.valid(value)
        guard next != defaultExtent else { return false }
        defaultExtent = next
        mutationGeneration &+= 1
        return defaultCount > 0
    }

    @discardableResult
    mutating func setGap(_ value: Double) -> Bool {
        let next = Self.valid(value)
        guard next != gap else { return false }
        gap = next
        mutationGeneration &+= 1
        return count > 1
    }

    mutating func advanceGeneration(from previous: UInt64) {
        mutationGeneration = previous &+ 1
    }

    @discardableResult
    mutating func invalidateGeneration() -> UInt32 {
        guard !isEmpty else { return generation }
        if generation == .max {
            root = root?.renumber(generation)
            generation = 2
        } else {
            generation += 1
        }
        mutationGeneration &+= 1
        return generation
    }

    func firstStaleWithGeneration(in range: Range<Int>) -> (Range<Int>, UInt32)? {
        guard !range.isEmpty else { return nil }
        return root?.stale(in: range, start: 0, generation: generation, last: false)
    }

    func firstStale(in range: Range<Int>) -> Range<Int>? { firstStaleWithGeneration(in: range)?.0 }

    func lastStale(in range: Range<Int>) -> Range<Int>? {
        guard !range.isEmpty else { return nil }
        return root?.stale(in: range, start: 0, generation: generation, last: true)?.0
    }

    func runGeneration(at index: Int) -> UInt32 {
        guard (0..<count).contains(index), let root else { return generation }
        return root.run(at: index).generation
    }

    func isStale(_ index: Int) -> Bool {
        (0..<count).contains(index) && root!.run(at: index).generation < generation
    }

    func extent(of index: Int) -> Double? {
        guard (0..<count).contains(index) else { return nil }
        return root!.run(at: index).extent ?? defaultExtent
    }

    func isExplicit(_ index: Int) -> Bool {
        (0..<count).contains(index) && root!.run(at: index).extent != nil
    }

    @discardableResult
    mutating func setExtent(_ value: Double?, at index: Int) -> Bool {
        guard (0..<count).contains(index) else { return false }
        let next = value.map(Self.valid)
        let previous = root!.run(at: index)
        guard previous.extent != next || previous.generation != generation else { return false }
        replace(index..<(index + 1), tree: Node(Run(count: 1, extent: next, generation: generation)))
        return (previous.extent ?? defaultExtent) != (next ?? defaultExtent)
    }

    mutating func resetAllToDefault() {
        root = count == 0 ? nil : Node(Run(count: count, extent: nil, generation: generation))
        mutationGeneration &+= 1
    }

    private mutating func replace(_ range: Range<Int>, tree: Node?) {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        if range.isEmpty && tree == nil { return }
        let (prefix, tail) = root?.split(range.upperBound) ?? (nil, nil)
        let head = prefix?.split(range.lowerBound).0
        root = Node.concat(Node.concat(head, tree), tail)
        mutationGeneration &+= 1
    }

    mutating func splice<S: Sequence>(_ range: Range<Int>, with extents: S) where S.Element == Double? {
        replace(range, tree: Self.makeTree(extents, generation: generation))
    }

    mutating func spliceDefault(_ range: Range<Int>, count: Int, stale: Bool = false) {
        precondition(count >= 0)
        let age = stale && generation > 0 ? generation - 1 : generation
        replace(range, tree: count > 0 ? Node(Run(count: count, extent: nil, generation: age)) : nil)
    }

    mutating func appendDefault(_ length: Int, stale: Bool = false) {
        spliceDefault(count..<count, count: length, stale: stale)
    }

    mutating func prependDefault(_ length: Int) { spliceDefault(0..<0, count: length) }

    private func sum(_ end: Int) -> Double {
        guard var node = root, end > 0 else { return 0 }
        var remaining = end
        var amount: Double = 0
        while remaining < node.count {
            switch node.kind {
            case .leaf(let run): return amount + Double(remaining) * (run.extent ?? defaultExtent)
            case .branch(let left, let right):
                if remaining <= left.count {
                    node = left
                } else {
                    remaining -= left.count
                    amount += left.extent(defaultExtent)
                    node = right
                }
            }
        }
        return amount + node.extent(defaultExtent)
    }

    func offset(of row: Int) -> Double {
        guard row > 0, !isEmpty else { return 0 }
        return sum(min(row, count)) + Double(min(row, count - 1)) * gap
    }

    func rowEnd(_ end: Int) -> Double {
        let k = min(end, count)
        return k > 0 ? sum(k) + Double(k - 1) * gap : 0
    }

    private enum Boundary { case step, end, start }

    /// Descend by subtree summaries, then binary-search one uniform run.
    private func partition(_ boundary: Boundary, at y: Double, padding: Double) -> Int {
        guard var node = root, !y.isNaN, y != -.infinity else { return 0 }
        if y == .infinity { return node.count }
        var index = 0
        var raw: Double = 0
        while case .branch(let left, let right) = node.kind {
            let end = index + left.count
            let extent = raw + left.extent(defaultExtent)
            let pos = padding + (extent + Double(boundary == .end ? end - 1 : end) * gap)
            if boundary == .start ? pos < y : pos <= y {
                index = end
                raw = extent
                node = right
            } else {
                node = left
            }
        }
        guard case .leaf(let run) = node.kind else { return index }
        let extent = run.extent ?? defaultExtent
        var lo = 0, hi = run.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let end = boundary == .start ? mid : mid + 1
            let gaps = boundary == .step ? index + mid + 1 : index + mid
            let pos = padding + ((raw + Double(end) * extent) + Double(gaps) * gap)
            if boundary == .start ? pos < y : pos <= y { lo = mid + 1 } else { hi = mid }
        }
        return index + lo
    }

    func index(at y: Double, padding: Double = 0) -> (row: Int, local: Double) {
        guard !isEmpty, !y.isNaN, y != -.infinity else { return (0, 0) }
        if y == .infinity { return (count - 1, extent(of: count - 1) ?? 0) }
        let row = min(count - 1, partition(.step, at: y, padding: padding))
        return (row, max(0, y - (padding + offset(of: row))))
    }

    func firstEnding(after y: Double, padding: Double = 0) -> Int {
        partition(.end, at: y, padding: padding)
    }

    func firstStarting(atOrAfter y: Double, padding: Double = 0) -> Int {
        partition(.start, at: y, padding: padding)
    }

    func visibleRange(origin: Double, viewport: Double) -> Range<Int> {
        guard origin.isFinite, viewport.isFinite, !isEmpty else { return 0..<0 }
        let start = firstEnding(after: origin)
        let end = firstStarting(atOrAfter: origin + max(0, viewport))
        return start..<max(start, end)
    }

    func localBounds(of index: Int, origin: Double) -> (start: Float, end: Float)? {
        guard let extent = extent(of: index) else { return nil }
        let start = offset(of: index)
        return (Float(start - origin), Float(start + extent - origin))
    }
}
