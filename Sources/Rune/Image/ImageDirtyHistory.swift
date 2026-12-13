/// Pixel changes are retained by generation because two windows can paint the same
/// producer at different rates. Dropping a generation forces older consumers to copy
/// the complete frame. Later writes covering an earlier patch supersede it.
internal struct ImageDirtyHistory: Sendable {
    typealias Rect = SIMD4<UInt32>
    static let capacity = 64
    private var base: UInt64 = 1
    private var entries: [(generation: UInt64, rect: Rect)] = []

    static func contains(_ a: Rect, _ b: Rect) -> Bool {
        a.x <= b.x && a.y <= b.y
            && UInt64(a.x) + UInt64(a.z) >= UInt64(b.x) + UInt64(b.z)
            && UInt64(a.y) + UInt64(a.w) >= UInt64(b.y) + UInt64(b.w)
    }

    static func clipped(_ rects: [Rect], width: UInt32, height: UInt32) -> [Rect] {
        var result: [Rect] = []
        result.reserveCapacity(min(capacity, rects.count))
        for r in rects where r.x < width && r.y < height && r.z > 0 && r.w > 0 {
            let rect = Rect(r.x, r.y, min(width - r.x, r.z), min(height - r.y, r.w))
            if result.count <= capacity {
                if result.contains(where: { contains($0, rect) }) { continue }
                result.removeAll { contains(rect, $0) }
            }
            result.append(rect)
        }
        return result
    }

    mutating func reset(_ generation: UInt64) {
        base = generation
        entries.removeAll(keepingCapacity: true)
    }

    mutating func record(_ generation: UInt64, _ rects: [Rect], width: UInt32, height: UInt32) {
        guard generation > base, rects.count <= Self.capacity,
              rects.reduce(UInt64(0), { $0 + Self.area($1) }) < UInt64(width) * UInt64(height) else {
            reset(generation)
            return
        }
        entries.removeAll { old in rects.contains { Self.contains($0, old.rect) } }
        while entries.count + rects.count > Self.capacity, let dropped = entries.first?.generation {
            entries.removeFirst(entries.prefix { $0.generation == dropped }.count)
            base = dropped
        }
        for rect in rects { entries.append((generation, rect)) }
    }

    func rects(since generation: UInt64, width: UInt32, height: UInt32) -> [Rect]? {
        guard generation >= base else { return nil }
        let fullArea = UInt64(width) * UInt64(height)
        var area: UInt64 = 0
        var result: [Rect] = []
        for entry in entries where entry.generation > generation {
            let r = entry.rect
            if result.contains(where: { Self.contains($0, r) }) { continue }
            result.removeAll { old in
                guard Self.contains(r, old) else { return false }
                area -= Self.area(old)
                return true
            }
            area += Self.area(r)
            if area >= fullArea { return nil }
            result.append(r)
        }
        return result.isEmpty ? nil : result
    }

    private static func area(_ rect: Rect) -> UInt64 { UInt64(rect.z) * UInt64(rect.w) }

    static func extract(_ bytes: [UInt8], width: UInt32, rect: Rect) -> [UInt8] {
        let rowBytes = Int(rect.z) * 4
        let count = rowBytes * Int(rect.w)
        let stride = Int(width) * 4
        let start = Int(rect.y) * stride + Int(rect.x) * 4
        if rowBytes == stride { return Array(bytes[start..<(start + count)]) }
        var result: [UInt8] = []
        result.reserveCapacity(count)
        for y in 0..<Int(rect.w) {
            let offset = start + y * stride
            result.append(contentsOf: bytes[offset..<(offset + rowBytes)])
        }
        return result
    }
}

/// Damage in page coordinates, in (x, y, width, height) texels. The slot bounds
/// distinguish adjacent images when projecting damage into a view.
public struct DirtyAtlasRect: Equatable, Sendable {
    public var page: Int
    public var rect: SIMD4<UInt32>
    public var slot: SIMD4<UInt32>

    public init(page: Int, rect: SIMD4<UInt32>, slot: SIMD4<UInt32>) {
        self.page = page
        self.rect = rect
        self.slot = slot
    }
}

extension ImagePage {
    /// A full upload, grow or dirty-list overflow on a live page still
    /// leaves all the other pages unchanged. A retired page has no bounds
    /// against which to validate the previous frame.
    func appendDamage(at index: Int, to result: inout [DirtyAtlasRect]) -> Bool {
        guard isActive else { return false }
        if dirty == nil && !pendingAdopt { return true }
        if pendingAdopt || fullUpload || resized || dirtyOverflow || dirtyRects.isEmpty {
            guard width != 0, height != 0 else { return false }
            let full = SIMD4<UInt32>(0, 0, width, height)
            result.append(DirtyAtlasRect(page: index, rect: full, slot: full))
        } else {
            for item in dirtyRects {
                result.append(DirtyAtlasRect(page: index, rect: item.rect, slot: item.slot))
            }
        }
        return true
    }
}

public enum DirtyImages: Equatable, Sendable {
    case none
    case rects([DirtyAtlasRect])
    case whole

    public var isNone: Bool { if case .none = self { true } else { false } }
    public var isWhole: Bool { if case .whole = self { true } else { false } }
    public var asRects: [DirtyAtlasRect] { if case .rects(let rects) = self { rects } else { [] } }
}
