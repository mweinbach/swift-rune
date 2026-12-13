import RuneMotion
import RunePerf

/// A sealed owner has already paid for its authored elements in the memo
/// cache. Parking keeps the flattened projection, structural paths and a
/// bounded set of shaped labels. No layout-store slots travel with it.
/// A remount measures live slots before accepting a projection, including
/// on a measurement retry.
internal struct ParkedMemo {
    let owner: ObjectIdentifier
    let key: NodeId
    let root: NodeId
    let paths: AnyObject
    let nodes: Int
    let bytes: Int
    var parkedAt: Double?
    var textLayouts: [NodeId: TextLayoutBox] = [:]

    /// Count each shared shape once per projection. Custom provider clusters
    /// and caret stops can dwarf their label even for a single UTF-8 byte.
    static func textBytes(_ box: TextLayoutBox) -> Int {
        var bytes = max(box.cacheCost, box.estimatedBytes) + 2 * MemoryLayout<Int>.stride
        if let measured = box.shaped.custom?.measured {
            bytes += measured.lines.capacity * MemoryLayout<MeasuredLine>.stride
            for line in measured.lines {
                bytes += line.clusters.capacity * MemoryLayout<VisualCluster>.stride
                bytes += line.carets.capacity * MemoryLayout<CaretStop>.stride
            }
        }
        return bytes
    }
}

internal struct ParkedMemoStatistics {
    let count: Int
    let nodes: Int
    let bytes: Int
    let leaseBytes: Int
    let splices: Int
    let retainedTextLayouts: Int
}

/// Protected by MemoCache's mutex. A retiring projection can own application
/// closures, so callers keep discarded entries alive until after unlocking.
internal struct ParkedMemoStore {
    static let minimumNodes = 16
    static let layoutLimit = 64 << 10
    static let nodeLimit = 16_384
    #if os(iOS) || os(Android) || os(WASI)
    static let countLimit = 16
    static let byteLimit = 2 << 20
    #else
    static let countLimit = 256
    static let byteLimit = 4 << 20
    #endif

    private let lease = MemoryLease.empty(gauge: MemoRetention.coldGauge)
    private(set) var records: [ParkedMemo] = []
    private var nodes = 0
    private var bytes = 0
    var splices = 0
    #if DEBUG
    var limitOverride: Int?
    #endif

    var statistics: ParkedMemoStatistics {
        ParkedMemoStatistics(count: records.count, nodes: nodes, bytes: bytes,
                             leaseBytes: Int(lease.bytes), splices: splices,
                             retainedTextLayouts: records.reduce(0) { $0 + $1.textLayouts.count })
    }

    private mutating func publish() {
        if records.isEmpty {
            records = []
            lease.set(0)
        } else {
            lease.set(Int64(bytes + records.capacity * MemoryLayout<ParkedMemo>.stride))
        }
    }

    mutating func stamp(_ now: Double) {
        for i in records.indices where records[i].parkedAt == nil {
            records[i].parkedAt = now.isFinite ? now : .nan
        }
    }

    mutating func remove(where rejected: (ParkedMemo) -> Bool) -> [ParkedMemo] {
        var retired: [ParkedMemo] = []
        for i in records.indices.reversed() where rejected(records[i]) {
            let old = records.remove(at: i)
            nodes -= old.nodes
            bytes -= old.bytes
            retired.append(old)
        }
        if !retired.isEmpty { publish() }
        return retired
    }

    mutating func trim(at now: Double, maximumAge: Double) -> [ParkedMemo] {
        guard now.isFinite else { return [] }
        stamp(now)
        return remove { entry in
            guard let at = entry.parkedAt else { return false }
            let age = now - at
            return age.isFinite && age >= maximumAge
        }
    }

    mutating func park(_ entries: [ParkedMemo], owners: Set<ObjectIdentifier>) -> [ParkedMemo] {
        #if DEBUG
        let limit = limitOverride ?? Self.byteLimit
        #else
        let limit = Self.byteLimit
        #endif
        var retired: [ParkedMemo] = []
        for entry in entries where owners.contains(entry.owner)
            && (Self.minimumNodes...Self.nodeLimit).contains(entry.nodes) && entry.bytes <= limit {
            // Each committed unmount becomes the most recently used entry.
            // A single sealed parent can contribute several sibling ranges.
            if let index = records.firstIndex(where: { $0.owner == entry.owner && $0.key == entry.key }) {
                let old = records.remove(at: index)
                bytes -= old.bytes
                nodes -= old.nodes
                retired.append(old)
            }
            while !records.isEmpty && (records.count >= Self.countLimit
                || nodes > Self.nodeLimit - entry.nodes || bytes > limit - entry.bytes) {
                let old = records.removeFirst()
                bytes -= old.bytes
                nodes -= old.nodes
                retired.append(old)
            }
            records.append(entry)
            bytes += entry.bytes
            nodes += entry.nodes
        }
        publish()
        return retired
    }
}

extension El {
    /// The projected subtree must remain independent of editor snapshots,
    /// native resources, live values and viewport-specific geometry.
    fileprivate var canParkMemoNode: Bool {
        guard !isSecure, !inheritsSecureText, !isModal, !hasEditLens, !isImeCursor,
              layout.aspectFit == nil, liveBindings.isEmpty, liveText == nil,
              pixelsPayload == nil, surfacePayload == nil, growthSpec == nil,
              foldGlideSpec == nil, virtualEstimate == nil, virtualRowsSource == nil,
              enterDelay == 0 else { return false }
        guard let cold = _cold else { return true }
        return cold.nativeView == nil && cold.portalData == nil && cold.imageMenu == nil
            && cold.virtualItemsSource == nil && cold.pillImageLookup == nil
            && cold.pillInlineImageLookup == nil && cold.handlersBox?.value.scrollChrome == nil
            && cold.handlersBox?.value.onPathBind == nil && cold.retainedRegion == nil
            && cold.liveRotationBinding == nil && cold.liveRangeValueBinding == nil
    }

    /// A modifier after a memo can change the root without replacing its
    /// children or cold data. Check the hot fields before replaying the root
    /// of either a parked card or a mounted virtual row.
    func hasSameSealedRoot(as old: Self) -> Bool {
        guard let sealed = memoLayoutChildren, sealed === old.memoLayoutChildren,
              sealed.matches(children), sealed.matches(old.children),
              _cold === old._cold, hasSameKeyIdentity(as: old),
              role == old.role, layout == old.layout, !memoRegionReused && !old.memoRegionReused,
              memoRegionEnvHash == old.memoRegionEnvHash,
              textContent == nil, old.textContent == nil, textStyleRef.sharesStorage(with: old.textStyleRef),
              textColor == old.textColor, shapes.isEmpty, old.shapes.isEmpty,
              shadows.isEmpty, old.shadows.isEmpty, visual.boxIdentity == old.visual.boxIdentity,
              background == old.background, corners == old.corners, opacity == old.opacity else { return false }
        return scale == old.scale && rotate == old.rotate && origin == old.origin && offset == old.offset
            && blur == old.blur && backdropBlur == old.backdropBlur && zIndex == old.zIndex
            && isolatedLayer == old.isolatedLayer && focusable == old.focusable
            && explicitlyFocusable == old.explicitlyFocusable && focusOptOut == old.focusOptOut
            && autofocus == old.autofocus && focusGroup == old.focusGroup && isModal == old.isModal
            && isInert == old.isInert && isHit == old.isHit && isSecure == old.isSecure
            && revealedOverride == old.revealedOverride
    }
}

extension MemoLayoutChildren {
    func allowsParking(of el: borrowing El<State>) -> Bool {
        (ParkedMemoStore.minimumNodes...ParkedMemoStore.nodeLimit).contains(descendantCount + 1)
            && traits.isDisjoint(with: [.virtual, .growth, .mutableLayout, .duplicateKeys, .portal,
                                       .retainedRegion, .overlayTarget, .pixels, .surface, .pathBinding, .editLens])
            && el.canParkMemoNode
    }

    func preservesNestedMemos(of old: MemoLayoutChildren<State>) -> Bool {
        guard descendantCount == old.descendantCount, children.count == old.children.count else { return false }
        for i in children.indices where !children[i].hasSameSealedRoot(as: old.children[i]) {
            return false
        }
        return true
    }
}

extension MemoFlatSpan {
    /// A retry may have allocated slots on its first trial. Only paths
    /// claimed in this trial conflict with a warm splice.
    func unclaimed(in paths: [String: Int], ids: [NodeId: Int]) -> Bool {
        for node in nodes where ids[node.nodeId] != nil || paths[node.path] != nil { return false }
        return true
    }
}

extension Runtime {
    /// Snapshot only outgoing owners. The cache retains no live layout
    /// indices, and ownership is checked again under its mutex at publish.
    internal func outgoingMemoProjections(
        replacing old: [NodeId: FlatMemoPaths<State>], current: [NodeId: FlatMemoPaths<State>],
        mounted: [NodeId: Int], frame: FlatMemoFrame
    ) -> [ParkedMemo] {
        // A multi-panel detach can relinquish more than the entire cache
        // budget at once. Visit outermost live ranges in document order and
        // bound staged snapshots as well as the final cache.
        var candidates: [(start: Int, count: Int, key: NodeId, root: NodeId,
                          paths: FlatMemoPaths<State>, span: MemoFlatSpan<State>)] = []
        for (key, paths) in old {
            guard current[key]?.owner !== paths.owner,
                  let span = paths.span, paths.rowRoot == nil, paths.alternate == nil,
                  paths.parkRoot != nil || paths.owner.retainedSiblings != nil,
                  let root = paths.parkRoot ?? span.nodes.first?.nodeId,
                  mounted[root] == nil, let start = nodeIndexById[root],
                  span.context.frame.textEpoch == frame.textEpoch,
                  span.context.frame.scale == frame.scale else { continue }
            let size = span.nodes.count + (paths.parkRoot == nil ? 0 : 1)
            guard (ParkedMemoStore.minimumNodes...ParkedMemoStore.nodeLimit).contains(size),
                  start >= 0, start <= flatNodes.count - size else { continue }
            candidates.append((start, size, key, root, paths, span))
        }
        guard !candidates.isEmpty else { return [] }
        if candidates.count > 1 {
            candidates.sort { a, b in a.start != b.start ? a.start < b.start : a.count > b.count }
        }
        var result: [ParkedMemo] = []
        var remainingNodes = ParkedMemoStore.nodeLimit
        var remainingBytes = ParkedMemoStore.byteLimit
        var end = 0
        for (start, size, key, root, paths, span) in candidates {
            guard result.count < ParkedMemoStore.countLimit, size <= remainingNodes,
                  remainingBytes > 0 else { break }
            guard start >= end,
                  span.nodes.allSatisfy({ !$0.isHidden && $0.el.canParkMemoNode }) else { continue }
            var bytes = paths.retainedBytes + span.nodes.count * MemoryLayout<LayoutEngine.ResultNode>.stride
            var labels: [NodeId: TextLayoutBox] = [:]
            var shapes: Set<ObjectIdentifier> = []
            for node in span.nodes {
                bytes += node.path.utf8.count + node.activeClipFades.capacity * MemoryLayout<EdgeFadeSpec>.stride
                // The layout pass releases detached records into exitingTextLayouts
                // before flattening. Never pin editable, redacted or run-shared shapes.
                let id = node.nodeId
                guard node.elided == nil, node.el._cold?.advanceInRun == nil,
                      let record = nodeTextLayouts[id] ?? exitingTextLayouts[id], !record.isInput,
                      record.box.paragraphs == nil, record.box.pixelScale == frame.scale,
                      prevNodeTextLayoutsForCommit?[id]?.shapeKey == record.box.shapeKey
                          || nodeTextLayouts[id]?.box === record.box else { continue }
                let cost = ParkedMemo.textBytes(record.box)
                guard cost <= ParkedMemoStore.layoutLimit else { continue }
                if shapes.insert(ObjectIdentifier(record.box)).inserted { bytes += cost }
                labels[id] = record.box
            }
            bytes += labels.capacity * MemoryLayout<(NodeId, TextLayoutBox)>.stride
            guard bytes <= remainingBytes else { continue }
            end = start + size
            remainingNodes -= size
            remainingBytes -= bytes
            result.append(ParkedMemo(owner: ObjectIdentifier(paths.owner), key: key, root: root,
                                     paths: paths, nodes: size, bytes: bytes, textLayouts: labels))
        }
        return result
    }
}
