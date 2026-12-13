import RuneMotion

/// Compact inherited and authored flags. Each bit survives changes to
/// unrelated traits during memo replay or isolated subtree painting.
internal struct FlatNodeFlags {
    enum Bit: UInt8 {
        case inert = 1, authoredInert = 2, hidden = 4, rtl = 8
        case mirrored = 16, nonScaling = 32, screenText = 64
    }
    private var raw: UInt8 = 0
    @inline(__always) subscript(_ bit: Bit) -> Bool {
        get { raw & bit.rawValue != 0 }
        set {
            if newValue { raw |= bit.rawValue }
            else { raw &= ~bit.rawValue }
        }
    }
}

/// Most visible descendants need no extra projection. A single-element
/// COW buffer on exceptional nodes preserves earlier frame snapshots.
internal struct FlatNodeProjection {
    var committed: MotionRect
    var zoomed: MotionRect
    var bounds: SIMD4<Float>
    var shift: Vec2

    @inline(__always) static func bounds(_ rect: MotionRect) -> SIMD4<Float> {
        SIMD4(rect.x, rect.y, rect.width, rect.height)
    }
}


/// Effects and growth projections used by a minority of flattened nodes. An empty array is
/// shared across all ordinary nodes, and the single stored value has native copy-on-write.
internal struct FlatNodeCold {
    var growthRowProjectionY: Float = 0
    var growthContentShiftY: Float = 0
    var virtualWindowSnapOriginY: Float = 0
    var anchorAttachNorm: Vec2?
    var activeClipFades: [EdgeFadeSpec] = []
    var ownScrollFade: EdgeFadeSpec?
    var ownClipFade: EdgeFadeSpec?
    var elided: TextElision?

    var isEmpty: Bool {
        growthRowProjectionY == 0 && growthContentShiftY == 0 && virtualWindowSnapOriginY == 0 &&
            anchorAttachNorm == nil && activeClipFades.isEmpty && ownScrollFade == nil &&
            ownClipFade == nil && elided == nil
    }
}

/// Structural identities for one sibling group. Geometry, inherited styling, handlers and
/// animation specs are evaluated for the current pass even when these paths are reused.
internal struct FlatChildPaths {
    struct Address {
        let path: String
        let key: String?
        let id: NodeId
    }
    var addresses: [Address] = []
    var duplicates: [(index: Int, warning: String)] = []
    var firstChildSlot = 0

    init() {}

    init<State>(_ children: [El<State>], count: Int, parent: String, parentId: NodeId) {
        guard count > 0 else { return }
        addresses.reserveCapacity(count)
        var seen: [String: Int] = [:]
        for i in 0..<count {
            let raw = children[i].storageKeyId
            if let portal = children[i].portalMeta {
                let path = portal.path(raw)
                addresses.append(Address(path: path, key: raw, id: NodeId.hash(path)))
                continue
            }
            var key = raw
            if let raw {
                let previous = seen[raw, default: 0]
                seen[raw] = previous + 1
                if previous != 0 {
                    let renamed = "\(raw)#dup\(previous)"
                    duplicates.append((i, "Duplicate sibling key '\(raw)' renamed to '\(renamed)' under \(parent)"))
                    key = renamed
                }
            }
            let segment = key.map { "@\($0)" } ?? String(i)
            let path = "\(parent)/\(segment)"
            let id = children[i].layoutAnim?.travel == .screen ? key.map { NodeId.hash("screen:@" + $0) } : nil
            addresses.append(Address(path: path, key: key, id: id ?? parentId.child(segment)))
        }
    }
}

/// The root path and memo owner establish all descendant structural keys. Slots are filled
/// iteratively during the real tree walk, including arbitrarily deep memo trees.
internal final class FlatMemoPaths<State> {
    let owner: MemoLayoutChildren<State>
    var span: MemoFlatSpan<State>?
    var rowRoot: MemoFlatRowRoot<State>?
    // The other authored copy variant remains reachable only while this row is mounted.
    var alternate: FlatMemoPaths<State>?
    var replayedRowRoot = false
    var allowsSpan = true
    var replayedNodes = 0
    /// Ordinary memo roots are flattened normally. Only their immutable
    /// descendants are kept. A sibling range instead includes its first node.
    var parkRoot: NodeId?
    private var restoreIndex = -1
    var restoring: Bool { restoreIndex >= 0 }

    func finishRestore() { restoreIndex = -1 }

    /// A successful splice has already matched the text epoch, scale,
    /// environment and solved child rectangles. A probe may still have used
    /// a distinct text width. Only restore the actual matching shape.
    func restoreText(from deck: [ParkedMemo], into collector: RetainedLayoutCoordinator.TextLayoutCollector) {
        guard deck.indices.contains(restoreIndex) else { return }
        for (id, box) in deck[restoreIndex].textLayouts {
            guard let fresh = collector.map[id], !fresh.isInput, fresh.box !== box,
                  fresh.box.shapeKey == box.shapeKey, fresh.box.maxWidth == box.maxWidth,
                  fresh.box.paragraphs == nil, fresh.box.shaped.custom?.measured == box.shaped.custom?.measured
            else { continue }
            collector.map[id] = .init(box: box, isInput: false)
        }
    }
    private var slots: [FlatChildPaths?] = [nil]

    var retainedBytes: Int {
        var bytes = slots.capacity * MemoryLayout<FlatChildPaths?>.stride
        for case let group? in slots {
            bytes += group.addresses.capacity * MemoryLayout<FlatChildPaths.Address>.stride
            bytes += group.duplicates.capacity * MemoryLayout<(Int, String)>.stride
        }
        if let span {
            bytes += span.nodes.capacity * MemoryLayout<Runtime<State>.FlatNode>.stride
            bytes += span.specs.capacity * MemoryLayout<NodeSpec>.stride
            bytes += (span.instants.capacity + span.clipsChildren.capacity) * MemoryLayout<Bool>.stride
        }
        if rowRoot != nil { bytes += MemoryLayout<Runtime<State>.FlatNode>.stride + MemoryLayout<NodeSpec>.stride }
        return bytes
    }

    init(_ owner: MemoLayoutChildren<State>) { self.owner = owner }

    /// Start a private commit trial. A second measure pass must still see
    /// the original projection if this trial is discarded.
    convenience init(_ owner: MemoLayoutChildren<State>, restoring key: NodeId, from deck: [ParkedMemo]) {
        self.init(owner)
        guard let index = deck.lastIndex(where: { $0.key == key && $0.owner == ObjectIdentifier(owner) }),
              let original = deck[index].paths as? FlatMemoPaths<State>, original.owner === owner else { return }
        slots = original.slots
        span = original.span
        restoreIndex = index
    }

    func children(at slot: Int, source: [El<State>], parent: String, parentId: NodeId) -> FlatChildPaths {
        if let cached = slots[slot] { return cached }
        var paths = FlatChildPaths(source, count: source.count, parent: parent, parentId: parentId)
        paths.firstChildSlot = slots.count
        slots.append(contentsOf: repeatElement(nil, count: source.count))
        slots[slot] = paths
        return paths
    }
}
