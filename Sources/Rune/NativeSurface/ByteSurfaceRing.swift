/// A draw, an exported view or a submitted command buffer keeps the slot alive.
/// The pool itself must never extend a lease.
internal final class ByteFrameLease: Sendable {}

/// Per-importer storage for CPU-authored video. All access is confined to the
/// importing context. A picture revision names an exact immutable publication,
/// whereas the producer's frame id only links its dirty region to a predecessor.
internal final class ByteSurfacePool<Storage> {
    typealias Region = SIMD4<UInt32>
    private struct Transition {
        let from: UInt64
        let to: UInt64
        let rects: [Region]
    }

    private struct Slot {
        let storage: Storage
        let revision: UInt64
        var frameID: UInt64?
        let stagingLost: UInt64
        weak var lease: ByteFrameLease?
        var exported: Bool
    }

    private final class Ring {
        let size: SIMD2<UInt32>
        let format: SurfacePixelFormat
        var slots: [Slot] = []
        var transitions: [Transition] = []
        var previous: UInt64?
        var stagingLost: UInt64 = 0
        var generation: UInt64 = 0
        init(_ size: SIMD2<UInt32>, _ format: SurfacePixelFormat) {
            self.size = size
            self.format = format
        }

        /// Empty means a valid frame-id advance with no writes. Nil requires
        /// a complete upload, including broken lineage and expensive deltas.
        func regions(from slot: Slot?, to frame: NativeSurfaceVideoFrame) -> [Region]? {
            guard let slot, let slotID = slot.frameID, slot.stagingLost == stagingLost,
                  let pred = frame.byteDelta?.predecessorFrameId, pred != frame.id,
                  let current = frame.byteDelta?.dirtyRects, current.count <= 64 else { return nil }

            var result: [Region] = []
            let area = UInt64(size.x) * UInt64(size.y)
            let threshold = area - area / 4
            var painted: UInt64 = 0
            var count = 0
            func add(_ rects: [Region]) -> Bool {
                guard rects.count <= 64 - count else { return false }
                count += rects.count
                for rect in rects {
                    guard let valid = ByteFrameDelta.clamp(rect, width: size.x, height: size.y,
                                                          biplanar: format.isBiplanar) else { continue }
                    let texels = UInt64(valid.z) * UInt64(valid.w)
                    guard texels < threshold - painted else { return false }
                    painted += texels
                    result.append(valid)
                }
                return true
            }
            if slotID != pred {
                guard let last = transitions.last, last.to == pred else { return nil }
                if last.from != slotID {
                    guard transitions.count == 2, transitions[0].from == slotID,
                          transitions[0].to == last.from, add(transitions[0].rects) else { return nil }
                }
                guard add(last.rects) else { return nil }
            }
            return add(current) ? result : nil
        }

        func note(_ frame: NativeSurfaceVideoFrame) {
            if let prev = previous, frame.byteDelta?.predecessorFrameId == prev,
               let rects = frame.byteDelta?.dirtyRects, rects.count <= 64, prev != frame.id {
                if transitions.count == 2 { transitions.removeFirst() }
                transitions.append(Transition(from: prev, to: frame.id, rects: rects))
            } else {
                transitions.removeAll(keepingCapacity: true)
            }
            previous = frame.id
        }
    }

    private var rings: [UInt: Ring] = [:]
    private(set) var allocatedTextures: UInt64 = 0
    private(set) var fullUploads: UInt64 = 0
    private(set) var subrectUploads: UInt64 = 0
    private(set) var uploadedLumaTexels: UInt64 = 0

    struct Upload {
        let storage: Storage
        let lease: ByteFrameLease?
        let reusable: Bool
    }

    /// A busy slot is never overwritten, even if all three slots are busy.
    /// The latter case uses a single standalone upload without growing the ring.
    func upload(surface: UInt, frame: NativeSurfaceVideoFrame, revision: UInt64,
                generation: UInt64, exported: Bool = false, stagingLost: UInt64 = 0,
                writer: (Storage?, [Region]?) throws -> Storage) rethrows -> Upload {
        let size = SIMD2(frame.size.0, frame.size.1)
        let ring: Ring
        if let old = rings[surface], old.size == size, old.format == frame.format {
            ring = old
        } else {
            ring = Ring(size, frame.format)
            rings[surface] = ring
        }
        ring.generation = generation
        if ring.stagingLost != stagingLost {
            ring.transitions.removeAll(keepingCapacity: true)
            ring.previous = nil
            ring.stagingLost = stagingLost
        }
        if let i = ring.slots.firstIndex(where: { $0.revision == revision && $0.stagingLost == stagingLost }) {
            if exported { ring.slots[i].exported = true }
            let lease = ring.slots[i].lease ?? ByteFrameLease()
            ring.slots[i].lease = lease
            return Upload(storage: ring.slots[i].storage, lease: lease, reusable: !ring.slots[i].exported)
        }
        // A producer may publish fresh pixels under a reused frame ID. Older
        // pictures are still valid by immutable revision, but the next delta
        // must never patch one of those pictures by ID, even after a spill.
        for i in ring.slots.indices where ring.slots[i].frameID == frame.id {
            ring.slots[i].frameID = nil
            ring.transitions.removeAll(keepingCapacity: true)
        }
        let reuse = ring.slots.firstIndex(where: { $0.lease == nil && !$0.exported })
        let old = reuse.map { ring.slots[$0] }
        if old == nil && ring.slots.count == 3, let retired = ring.slots.firstIndex(where: { $0.lease == nil }) {
            ring.slots.remove(at: retired)
        }
        let dirty = ring.regions(from: old, to: frame)
        let storage: Storage
        do {
            storage = try writer(old?.storage, dirty)
        } catch {
            // A partial driver write might have modified a subset of planes.
            if let reuse { ring.slots.remove(at: reuse) }
            ring.transitions.removeAll()
            ring.previous = nil
            if ring.slots.isEmpty { rings.removeValue(forKey: surface) }
            throw error
        }
        if old == nil { allocatedTextures &+= frame.format.isBiplanar ? 2 : 1 }
        if let dirty {
            if !dirty.isEmpty { subrectUploads &+= 1 }
            for rect in dirty { uploadedLumaTexels &+= UInt64(rect.z) * UInt64(rect.w) }
        } else {
            fullUploads &+= 1
            uploadedLumaTexels &+= UInt64(size.x) * UInt64(size.y)
        }
        guard reuse != nil || ring.slots.count < 3 else {
            return Upload(storage: storage, lease: nil, reusable: false)
        }
        let lease = ByteFrameLease()
        let slot = Slot(storage: storage, revision: revision, frameID: frame.id, stagingLost: stagingLost,
                        lease: lease, exported: exported)
        if let reuse { ring.slots.remove(at: reuse) }
        ring.slots.append(slot)
        ring.note(frame)
        return Upload(storage: storage, lease: lease, reusable: !exported)
    }

    func owns(_ revision: UInt64) -> Bool {
        rings.values.contains { $0.slots.contains { $0.revision == revision } }
    }

    func markExported(surface: UInt, revision: UInt64) {
        guard let ring = rings[surface],
              let i = ring.slots.firstIndex(where: { $0.revision == revision }) else { return }
        ring.slots[i].exported = true
    }

    /// A backend that aborts an entire preparation can release one new
    /// upload while keeping the preceding resident available for display.
    func discardPrepared(surface: UInt, revision: UInt64) {
        guard let ring = rings[surface] else { return }
        ring.slots.removeAll { $0.revision == revision }
        if ring.slots.isEmpty { rings.removeValue(forKey: surface) }
    }

    func remove(surface: UInt) { rings.removeValue(forKey: surface) }
    func retain(_ surfaces: Set<UInt>) {
        for key in rings.keys where !surfaces.contains(key) { rings.removeValue(forKey: key) }
    }
    func clear() { rings.removeAll() }
    func slotCount(for key: UInt) -> Int { rings[key]?.slots.count ?? 0 }

    func trimUnused(generation: UInt64, shown: Set<UInt>, retire: ((UInt, Storage) -> Void)? = nil) {
        for (key, ring) in rings where ring.slots.count > 1 {
            if shown.contains(key), ring.generation >= generation { continue }
            let count = ring.slots.count
            var keepOne = !ring.slots.contains(where: { $0.lease != nil })
            ring.slots.removeAll { slot in
                if slot.lease != nil { return false }
                if keepOne { keepOne = false; return false }
                retire?(key, slot.storage)
                return true
            }
            if count != ring.slots.count { ring.transitions.removeAll() }
        }
    }

    func includeIdle(in result: inout ImportResidency) {
        for ring in rings.values {
            guard let bytes = try? ring.format.planeByteSizes(width: ring.size.x, height: ring.size.y) else { continue }
            let total = bytes.reduce(UInt64(0)) { $0 + UInt64($1) }
            for slot in ring.slots where slot.lease == nil {
                result.includeIdle(bytes: total, planes: UInt32(bytes.count))
            }
        }
    }
}
