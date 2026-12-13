/// A preserving flip chain returns the same backing surface every
/// `bufferCount` successful presents. A nonzero generation identifies the
/// chain across teardown and recreation, even at an unchanged resolution.
public enum CopyRingTarget: Sendable, Equatable {
    case nonPreserving
    case preserving(generation: UInt64, bufferCount: UInt8)
}

public enum CopyPlan: Sendable, Equatable {
    case whole
    /// Disjoint (x, y, width, height) copies from the complete retained image.
    case subRects([SIMD4<UInt32>])
}

/// Tracks the updates a rotating back buffer has missed since its previous
/// turn. Present damage remains the current frame's damage. Only the copies
/// from the retained image span the full ring.
public struct CopyRing: Sendable {
    public static let maxRingBuffers = 4
    private typealias Rect = SIMD4<UInt32>
    private var target: CopyRingTarget = .nonPreserving
    private var extent = SIMD2<UInt32>.zero
    private var history: [[Rect]] = []
    private var next = 0
    public private(set) var seededFrames: UInt8 = 0

    public init() {}

    public var isSeeded: Bool {
        guard case .preserving(_, let count) = target else { return false }
        return seededFrames >= count
    }

    /// Call when a planned present fails, is discarded, or loses its target.
    public mutating func reset() {
        target = .nonPreserving
        extent = .zero
        seededFrames = 0
        next = 0
        history.removeAll(keepingCapacity: true)
    }

    private mutating func configure(_ candidate: CopyRingTarget, _ size: (UInt32, UInt32)) -> UInt8? {
        guard size.0 > 0, size.1 > 0, case let .preserving(generation, buffers) = candidate,
              generation != 0, (2...Self.maxRingBuffers).contains(Int(buffers)) else {
            reset()
            return nil
        }
        let dims = SIMD2(size.0, size.1)
        if target != candidate || extent != dims {
            reset()
            target = candidate
            extent = dims
        }
        return buffers
    }

    public mutating func noteWhole(_ target: CopyRingTarget, size: (UInt32, UInt32)) {
        guard configure(target, size) != nil else { return }
        seededFrames = 1
        next = 0
        history.removeAll(keepingCapacity: true)
    }

    public mutating func planCopy(_ target: CopyRingTarget, size: (UInt32, UInt32),
                                  partial: Bool, rects: [SIMD4<UInt32>]) -> CopyPlan {
        guard let buffers = configure(target, size) else { return .whole }
        guard partial else {
            noteWhole(target, size: size)
            return .whole
        }
        var frame: [Rect] = []
        frame.reserveCapacity(min(FrameDamage.maxRects + 1, rects.count))
        for r in rects where r.x < size.0 && r.y < size.1 && r.z > 0 && r.w > 0 {
            let clipped = Rect(r.x, r.y, r.x + min(size.0 - r.x, r.z), r.y + min(size.1 - r.y, r.w))
            Self.insert(clipped, into: &frame)
            while frame.count > FrameDamage.maxRects { Self.mergeClosest(&frame) }
        }
        if frame.isEmpty {
            noteWhole(target, size: size)
            return .whole
        }
        frame.sort(by: Self.sortOrder)
        if next == history.count { history.append(frame) } else { history[next] = frame }
        next = (next + 1) % Int(buffers)
        if seededFrames < buffers {
            seededFrames += 1
            return .whole
        }
        var regions: [Rect] = []
        regions.reserveCapacity(history.reduce(0) { $0 + $1.count })
        for previous in history {
            for rect in previous { Self.insert(rect, into: &regions) }
        }
        while regions.count > FrameDamage.maxRects { Self.mergeClosest(&regions) }
        // The disjoint union always fits inside the UInt32 × UInt32 viewport.
        // Compare the 60% threshold exactly even for the maximum dimensions.
        let covered = regions.reduce(UInt64(0)) { $0 + Self.area($1) }
        let viewport = UInt64(size.0) * UInt64(size.1)
        guard covered > 0, covered.multipliedFullWidth(by: 5) < viewport.multipliedFullWidth(by: 3) else {
            return .whole
        }
        regions.sort(by: Self.sortOrder)
        for i in regions.indices {
            regions[i].z -= regions[i].x
            regions[i].w -= regions[i].y
        }
        return .subRects(regions)
    }

    // Work in half-open bounds until the final copy list. Merge touching
    // edges too, rechecking each union against the other candidates.
    private static func insert(_ value: Rect, into list: inout [Rect]) {
        var r = value
        while let i = list.firstIndex(where: {
            $0.x <= r.z && r.x <= $0.z && $0.y <= r.w && r.y <= $0.w
        }) {
            r = union(r, list[i])
            list.swapAt(i, list.count - 1)
            list.removeLast()
        }
        list.append(r)
    }

    private static func union(_ a: Rect, _ b: Rect) -> Rect {
        Rect(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }

    private static func area(_ r: Rect) -> UInt64 {
        UInt64(r.z - r.x) * UInt64(r.w - r.y)
    }

    private static func sortOrder(_ a: Rect, _ b: Rect) -> Bool {
        (a.y, a.x, a.z, a.w) < (b.y, b.x, b.z, b.w)
    }

    private static func mergeClosest(_ list: inout [Rect]) {
        var best = (UInt64.max, UInt64.max)
        var first = 0, second = 1
        for a in list.indices {
            let leftArea = area(list[a])
            for b in (a + 1)..<list.count {
                let total = area(union(list[a], list[b]))
                let cost = (total - leftArea - area(list[b]), total)
                if cost < best { first = a; second = b; best = cost }
            }
        }
        let combined = union(list[first], list[second])
        list.swapAt(second, list.count - 1)
        list.removeLast()
        list.swapAt(first, list.count - 1)
        list.removeLast()
        insert(combined, into: &list)
    }
}

extension CopyRing {
    /// Synchronously bridges native half-open dirty bounds to the copy plan.
    /// A null copy list always requests a complete copy. Never advance the
    /// history past a failed present, even when the caller retries the frame.
    mutating func submit(_ target: CopyRingTarget, width: Int, height: Int,
                         dirty: UnsafePointer<Int32>?, count: Int32,
                         present: (UnsafePointer<Int32>?, Int32) -> Int32) -> Int32 {
        let size = (UInt32(clamping: width), UInt32(clamping: height))
        var rects: [Rect] = []
        if count == 0 {
            // The DXGI adapter reports an unchanged frame as one retained pixel.
            rects = [Rect(0, 0, 1, 1)]
        } else if let dirty, count > 0 && count <= FrameDamage.maxRects {
            rects.reserveCapacity(Int(count))
            for index in 0..<Int(count) {
                let r = dirty.advanced(by: index * 4)
                guard r[0] >= 0, r[1] >= 0, r[2] > r[0], r[3] > r[1],
                      r[2] <= width, r[3] <= height else {
                    rects.removeAll()
                    break
                }
                rects.append(Rect(UInt32(r[0]), UInt32(r[1]), UInt32(r[2] - r[0]), UInt32(r[3] - r[1])))
            }
        }
        let result: Int32
        switch planCopy(target, size: size, partial: !rects.isEmpty, rects: rects) {
        case .whole:
            result = present(nil, 0)
        case .subRects(let copies):
            result = withUnsafeTemporaryAllocation(of: Int32.self, capacity: FrameDamage.maxRects * 4) { edges in
                for (i, r) in copies.enumerated() {
                    edges[4 * i] = Int32(r.x)
                    edges[4 * i + 1] = Int32(r.y)
                    edges[4 * i + 2] = Int32(r.x + r.z)
                    edges[4 * i + 3] = Int32(r.y + r.w)
                }
                return present(edges.baseAddress, Int32(copies.count))
            }
        }
        if result == 0 { reset() }
        return result
    }
}
