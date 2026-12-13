import Foundation
import RuneRef

/// Stable page and texel edges of an image, independent of later shelf growth.
internal struct ImageAtlasRegion: Hashable {
    struct Origin: Hashable {
        let page: Int
        let x: Int
        let y: Int
    }
    let page: Int
    let edges: SIMD4<Float>
    var origin: Origin { Origin(page: page, x: Int(edges.x), y: Int(edges.y)) }
}

private let emptyRuntimeImageAtlas = RGBA8Atlas(width: 64, height: 64)

extension Runtime {
    internal typealias ImageAtlasPacker = WindowImageAtlas.Packer
}

/// Window-owned storage can be lent to a detached, state-erased visual subtree.
internal enum WindowImageAtlas {
    internal struct Packer {
        private struct Page {
            var pixels: ImagePage
            var revision: UInt64
            var patch: ImageAtlasPatch?
            var published = false
            var slots: [SIMD2<UInt32>: PendingPageWrite] = [:]

            // Cover all earlier writes since the last publication. We
            // still need the predecessor when only this page is replaced.
            var patchBase: UInt64 { published ? revision : patch?.fromRevision ?? revision }

            mutating func recordFullPage(from base: UInt64) {
                let bounds = SIMD4<Int>(0, 0, Int(pixels.width), Int(pixels.height))
                patch = ImageAtlasPatch(fromRevision: base, edges: bounds)
                published = false
            }

            var atlas: RGBA8Atlas {
                guard pixels.isActive else { return RGBA8Atlas() }
                if let source = pixels.imageTextureSource { return source.atlas }
                if let tail = pixels.tailAtlas { return tail }
                if pixels.data.isEmpty {
                    let source = SparseImageSnapshot(page: pixels, slots: slots)
                    return RGBA8Atlas(width: source.width, height: source.height, source: source)
                }
                return RGBA8Atlas(width: Int(pixels.width), height: Int(pixels.height), texels: pixels.data)
            }

            mutating func retainSlot(_ region: ImageAtlasRegion, bytes: [UInt8]) {
                let edges = SIMD4<UInt32>(region.edges)
                let w = edges.z - edges.x, h = edges.w - edges.y
                let count = Int(w) * Int(h) * 4
                slots[SIMD2(edges.x, edges.y)] = PendingPageWrite(
                    x: edges.x, y: edges.y, w: w, h: h, bytes: bytes.count == count ? bytes : Array(bytes.prefix(count)),
                    slot: SIMD4(edges.x, edges.y, w, h))
            }
        }

        private struct Snapshot {
            var atlases: [RGBA8Atlas]
            var revisions: [UInt64]
            var patches: [ImageAtlasPatch?]
            var damage: DirtyImages
        }

        private var pages: [Page] = []
        private var snapshot: Snapshot?
        private var published = false
        private var dirtyWhole = false
        private(set) var revision: UInt64 = ImageAtlasRevisionSeed.allocate()
        private var globalPatch: ImageAtlasPatch?
        private var globalPublished = false
        private(set) var backing: ImageAtlas.Backing

        private var residency: ImageAtlasResidency
        var atlasID: UInt64 { residency.id }
        var budgetScope: UInt64 { residency.scope }
        var gpuDeviceKey: UInt64? {
            didSet {
                if gpuDeviceKey != oldValue { rescanResidency = true }
                residency.setDevice(gpuDeviceKey)
            }
        }

        init(backing: ImageAtlas.Backing = .gpu, gpuDeviceKey: UInt64? = nil) {
            self.residency = ImageAtlasResidency(device: gpuDeviceKey)
            self.backing = backing
            self.gpuDeviceKey = gpuDeviceKey
        }

        var pageCount: Int { pages.count }
        var cpuBytes: Int { pages.reduce(0) { $0 + $1.pixels.cpuBytes } }
        var atlas: RGBA8Atlas { snapshot?.atlases.first ?? pages.first?.atlas ?? emptyRuntimeImageAtlas }
        var atlases: [RGBA8Atlas] { mutating get { tables().atlases } }
        func atlas(at page: Int) -> RGBA8Atlas {
            guard pages.indices.contains(page) else { return emptyRuntimeImageAtlas }
            return snapshot?.atlases[page] ?? pages[page].atlas
        }

        mutating func setBacking(_ next: ImageAtlas.Backing) {
            guard next != backing else { return }
            backing = next
            snapshot = nil
            for i in pages.indices where pages[i].pixels.isActive {
                if let texture = pages[i].pixels.imageTextureSource {
                    if next == .cpu && !texture.hasCPU { texture.requestReload() }
                    continue
                }
                if case .block = pages[i].pixels.tailMeta { continue }
                switch next {
                case .gpu: pages[i].pixels.dropCpuData()
                case .cpu: pages[i].pixels.data = pages[i].atlas.texels
                }
            }
        }

        /// Preserve stable placements across a failed handover but retire
        /// every patch relative to the old renderer's texture contents.
        mutating func invalidate() {
            guard !pages.isEmpty else { return }
            dirtyWhole = true
            snapshot = nil
            published = false
            globalPublished = false
            globalPatch = nil
            revision &+= 1
            for i in pages.indices where pages[i].pixels.isActive {
                pages[i].pixels.clearUploadState()
                pages[i].pixels.imageTextureSource?.invalidate()
                pages[i].pixels.dirty = 0..<pages[i].pixels.height
                pages[i].pixels.fullUpload = true
                pages[i].patch = nil
                pages[i].revision &+= 1
                pages[i].published = false
            }
        }

        var dirtyImages: DirtyImages {
            if published { return .none }
            if dirtyWhole { return .whole }
            if let snapshot { return snapshot.damage }
            var rects: [DirtyAtlasRect] = []
            for (index, page) in pages.enumerated() where page.pixels.isActive {
                guard page.pixels.appendDamage(at: index, to: &rects) else { return .whole }
            }
            return rects.isEmpty ? .none : .rects(rects)
        }

        private mutating func tables() -> Snapshot {
            if let snapshot { return snapshot }
            let result = Snapshot(atlases: pages.map(\.atlas), revisions: pages.map(\.revision),
                                  patches: pages.map(\.patch), damage: dirtyImages)
            snapshot = result
            return result
        }

        mutating func publish(into frame: inout RenderFrame) {
            let budgeted = ImageResidency.gpuBudgetActive()
            frame.imageAtlasID = budgeted ? atlasID : nil
            frame.imageBudgetScope = budgeted ? budgetScope : nil
            let snapshot = tables()
            if pages.count > 1 { frame.imagePages = snapshot.atlases }
            frame.imageLayoutSource = atlasID
            frame.imageLayoutGeneration = layoutGen
            frame.imagePageRevisions = snapshot.revisions
            frame.imagePagePatches = snapshot.patches
            frame.imageDamage = snapshot.damage
            frame.imagePatch = globalPatch
            if !published {
                for index in pages.indices {
                    pages[index].published = true
                    pages[index].pixels.clearUploadState()
                }
                published = true
                dirtyWhole = false
                globalPublished = true
            }
        }

        private struct BitmapStorage: Hashable {
            let address: UInt
            let width: Int
            let height: Int

            init(_ bytes: [UInt8], width: Int, height: Int) {
                address = bytes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
                self.width = width
                self.height = height
            }
        }

        private enum BitmapKey: Hashable {
            case image(Int, Int, [UInt8])
            case colorGlyph(Int, Int, Data)

            func hash(into hasher: inout Hasher) {
                // Equality still checks all pixels, including images with identical transparent borders.
                switch self {
                case let .image(w, h, bytes):
                    hasher.combine(0)
                    hasher.combine(w)
                    hasher.combine(h)
                    // Artwork often has transparent outer rows. Sample the interior as well
                    // before the exact byte comparison used to deduplicate separate allocations.
                    bytes.withUnsafeBytes { buffer in
                        for row in [0, h / 4, h / 2, 3 * h / 4, h - 1] {
                            let start = max(0, (row * w + w / 2) * 4 - 32)
                            let end = min(buffer.count, start + 64)
                            hasher.combine(bytes: UnsafeRawBufferPointer(rebasing: buffer[start..<end]))
                        }
                    }
                case let .colorGlyph(w, h, bytes):
                    hasher.combine(1)
                    hasher.combine(w)
                    hasher.combine(h)
                    hasher.combine(bytes)
                }
            }
        }

        private var cache: [BitmapKey: ImageAtlasRegion] = [:]
        // The content cache holds the canonical byte array strongly. Its address therefore
        // identifies immutable storage until the corresponding cache entry is removed.
        private var bitmapStorage: [BitmapStorage: ImageAtlasRegion] = [:]
        private var placedBitmaps: Set<ImageAtlasRegion> = []
        private struct PixelSlot {
            var edges: ImageAtlasRegion
            var generation: UInt64
            var frame: Int
            weak var source: Pixels?
            var animated: Bool
            var staticGamut: ColorGamut?
            var shown = true
            var lastFrame: UInt64 = 0
        }
        private var budgetFrame: UInt64 = 0
        private struct PixelKey: Hashable {
            var id: UInt64
            var level: Int
        }
        private var pixelSlots: [PixelKey: PixelSlot] = [:]
        private var sharedTailPages: [SIMD2<UInt64>: Int] = [:]
        private var sourceSlots: [UInt64: Set<PixelKey>] = [:]
        private var visibleSlots = Set<PixelKey>()
        private var residencyCursor = ImageResidency.coordinator.cursor
        private var rescanResidency = false
        private var needsReclaim = false
        private var registeredRevision: UInt64?

        private mutating func store(_ key: PixelKey, _ slot: PixelSlot) {
            pixelSlots[key] = slot
            sourceSlots[key.id, default: []].insert(key)
        }

        private mutating func forget(_ key: PixelKey) -> PixelSlot? {
            guard let old = pixelSlots.removeValue(forKey: key) else { return nil }
            sourceSlots[key.id]?.remove(key)
            if sourceSlots[key.id]?.isEmpty == true { sourceSlots.removeValue(forKey: key.id) }
            visibleSlots.remove(key)
            needsReclaim = true
            return old
        }

        /// A still draw may keep its placement, never the backing pixels.
        /// The atlas owns the weak source and can reclaim an unseen slot.
        struct Held {
            let id: UInt64
            var generation: UInt64
            let region: ImageAtlasRegion
            fileprivate let level: Int
            let limit: UInt32
            fileprivate var gpuAllocID: UInt64 = 0
        }

        func canHold(_ held: Held) -> Bool {
            guard held.limit == ImageAtlasLimits.maxSide(),
                  let slot = pixelSlots[PixelKey(id: held.id, level: held.level)] else { return false }
            return !slot.animated && slot.frame == 0 && slot.generation == held.generation &&
                (pages[slot.edges.page].pixels.imageTextureSource?.gpuAllocID ?? 0) == held.gpuAllocID &&
                slot.edges == held.region && slot.source?.generation == held.generation &&
                residency.canHold(pages[slot.edges.page].pixels, sourceID: held.id, generation: held.generation)
        }

        mutating func hold(_ held: Held) -> Bool {
            guard canHold(held), residency.touchHeld(
                pages[held.region.page].pixels, sourceID: held.id, generation: held.generation
            ) else { return false }
            placedSlots.insert(PixelKey(id: held.id, level: held.level))
            return true
        }

        /// A settled frame can be reused only while every visible streaming
        /// image still has its submitted contents. Never keep a source alive
        /// solely to compare it with a future version.
        func allShownCurrent(_ shown: Set<UInt64>) -> Bool {
            if needsShelfCompaction { return false }
            guard !shown.isEmpty else { return true }
            return visibleSlots.allSatisfy { key in
                guard let slot = pixelSlots[key] else { return true }
                return !shown.contains(key.id) || (
                    slot.frame == 0 && !slot.animated && slot.source?.generation == slot.generation &&
                    residency.canHold(pages[slot.edges.page].pixels, sourceID: key.id, generation: slot.generation)
                )
            }
        }

        /// Prepare every update before touching an atlas. A resize, gamut
        /// change, missing source, animated frame or replacement mip can
        /// change draw geometry or flags, so the caller must paint normally.
        mutating func tryRefreshShownInPlace(_ shown: Set<UInt64>) -> [(id: UInt64, generation: UInt64)]? {
            guard placedSlots.isEmpty, retiredDuringPaint.isEmpty, !compactBeforePaint, !needsShelfCompaction,
                  pixelSlots.count >= shown.count else { return nil }
            let limit = Int(ImageAtlasLimits.maxSide())
            var pending: [(PixelKey, PixelSlot, PixelsPresentation)] = []
            for key in visibleSlots where shown.contains(key.id) {
                guard let slot = pixelSlots[key] else { return nil }
                let size = dimensions(slot.edges)
                guard !slot.animated, slot.frame == 0,
                      size.x > 0, size.y > 0, size.x <= limit, size.y <= limit,
                      pages.indices.contains(slot.edges.page), pages[slot.edges.page].pixels.isActive,
                      residency.canHold(pages[slot.edges.page].pixels, sourceID: key.id, generation: slot.generation),
                      let pixels = slot.source else { return nil }
                if slot.generation == pixels.generation { continue }
                guard key.level == 0, slot.generation != 0, let gamut = slot.staticGamut,
                      let sample = PixelsPresentation.staticRGBA(pixels),
                      Int(sample.width) == size.x, Int(sample.height) == size.y,
                      sample.gamut == gamut else { return nil }
                pending.append((key, slot, sample))
            }
            var updated: [(UInt64, UInt64)] = []
            updated.reserveCapacity(pending.count)
            for (key, slot, sample) in pending {
                replaceStaticRGBA(sample, over: slot)
                pixelSlots[key]?.generation = sample.generation
                updated.append((key.id, sample.generation))
            }
            return updated
        }

        private var freeSlots: [SIMD2<Int>: [ImageAtlasRegion]] = [:]
        private var placedSlots: Set<PixelKey> = []
        private var retiredDuringPaint: [ImageAtlasRegion] = []
        private var allocatedArea = 0
        private var freeArea = 0
        private var compactBeforePaint = false
        private var needsShelfCompaction = false
        private(set) var layoutGen: UInt64 = 0
        private var contentVersions: [ImageAtlasRegion.Origin: UInt64] = [:]

        mutating func beginPaint() {
            // Previous RenderFrames retain their own backing pixels. Repack between paints
            // when changing image dimensions leave mostly unusable rectangles behind.
            if needsShelfCompaction {
                _ = restWithMoves()
            } else if compactBeforePaint {
                if ImageResidency.gpuBudgetActive() { releaseRecycledShelves() }
                else { resetStorage() }
            }
        }

        private mutating func resetStorage() {
            let next = layoutGen &+ 1
            let dropped = dirtyWhole || !pages.isEmpty
            self = Self(backing: backing, gpuDeviceKey: gpuDeviceKey)
            dirtyWhole = dropped
            layoutGen = next
        }

        /// Recycled regions preserve exact-size reuse during ordinary frame
        /// building. A trim returns them to their bands before measuring rows.
        private mutating func releaseRecycledShelves() {
            guard !freeSlots.isEmpty else { return }
            for size in Array(freeSlots.keys) {
                guard let slots = freeSlots.removeValue(forKey: size) else { continue }
                for region in slots {
                    guard pages[region.page].pixels.isShelf else {
                        freeSlots[size, default: []].append(region)
                        continue
                    }
                    let pixels = SIMD4<UInt32>(region.edges)
                    pages[region.page].pixels.freeRect(x: pixels.x, y: pixels.y, w: UInt32(size.x))
                    freeArea -= size.x * size.y
                    allocatedArea -= size.x * size.y
                    contentVersions.removeValue(forKey: region.origin)
                }
            }
            compactBeforePaint = freeArea > max(64 * 64, 2 * (allocatedArea - freeArea))
        }

        mutating func rest() { _ = restWithMoves() }

        mutating func trimUnused() { _ = compactShelves(atRest: false) }

        @discardableResult
        mutating func restWithMoves() -> [RelocatedSlot] {
            if ImageResidency.gpuBudgetActive() { return rest(critical: false, unseen: false) }
            return compactShelves(atRest: true)
        }

        mutating func restUnseen() {
            guard ImageResidency.gpuBudgetActive() else { resetStorage(); return }
            _ = rest(critical: false, unseen: true)
        }

        mutating func onMemoryPressure(critical: Bool, unseen: Bool) {
            guard ImageResidency.gpuBudgetActive() else { return }
            _ = rest(critical: critical, unseen: unseen)
        }

        private mutating func rest(critical: Bool, unseen: Bool) -> [RelocatedSlot] {
            guard placedSlots.isEmpty, placedBitmaps.isEmpty, retiredDuringPaint.isEmpty else { return [] }
            residency.rest(critical: critical, unseen: unseen)
            for (key, slot) in pixelSlots {
                guard slot.source != nil, residency.keepAtRest(
                    pages[slot.edges.page].pixels, id: key.id, generation: slot.generation,
                    shown: slot.shown, unseen: unseen
                ) else {
                    recycle(slot.edges)
                    _ = forget(key)
                    continue
                }
            }
            if unseen {
                for region in cache.values { recycle(region) }
                cache.removeAll()
                bitmapStorage.removeAll()
            }
            reclaimEmptyPages()
            let moves = compactShelves(atRest: !unseen)
            residency.sync(pages.lazy.map(\.pixels))
            return moves
        }

        private mutating func compactShelves(atRest: Bool) -> [RelocatedSlot] {
            guard placedSlots.isEmpty && placedBitmaps.isEmpty && retiredDuringPaint.isEmpty else { return [] }
            if cache.isEmpty && pixelSlots.isEmpty {
                if !pages.isEmpty { resetStorage() }
                return []
            }
            releaseRecycledShelves()
            if atRest { needsShelfCompaction = false }
            var moved: [RelocatedSlot] = []
            var changed = false
            for index in pages.indices where pages[index].pixels.isShelf {
                let height = pages[index].pixels.height
                guard height > IMAGE_PAGE_START_ROWS else { continue }
                if atRest {
                    if pages[index].pixels.shelves.usedRows > IMAGE_PAGE_START_ROWS {
                        let live = pages[index].slots.values.map(\.slot)
                        let changes = pages[index].pixels.compactShelves(at: index, live: live)
                        if !changes.isEmpty {
                            moveSnapshots(on: index, changes: changes)
                            moved.append(contentsOf: changes)
                        }
                    }
                    pages[index].pixels.shrinkToFitRows()
                } else if !pages[index].pixels.pending.contains(where: \.isPatch) {
                    pages[index].pixels.shrinkIfOversized()
                    let allocator = pages[index].pixels.shelves
                    let half = pages[index].pixels.height / 2
                    if half >= IMAGE_PAGE_START_ROWS, allocator.usedRows > half {
                        let area = pages[index].slots.values.reduce(UInt64(0)) { $0 + UInt64($1.w) * UInt64($1.h) }
                        let sparse = area * 4 < UInt64(allocator.usedRows) * UInt64(pages[index].pixels.width)
                        if (sparse || allocator.liveRows <= half) && pages[index].slots.values.contains(where: {
                            $0.y + $0.h > half && allocator.canFit(w: $0.w, h: $0.h, below: min($0.y, half))
                        }) {
                            // A frame still using the old placement must keep its UVs.
                            // The next full paint can move these slots before traversal.
                            needsShelfCompaction = true
                        }
                    }
                }
                if height != pages[index].pixels.height {
                    changed = true
                    let base = pages[index].patchBase
                    pages[index].revision &+= 1
                    pages[index].recordFullPage(from: base)
                }
            }
            if changed {
                snapshot = nil
                published = false
                globalPublished = false
                revision &+= 1
                globalPatch = nil
            }
            if !moved.isEmpty {
                dirtyWhole = true
                layoutGen &+= 1
                movePlacements(moved)
            }
            return moved
        }

        private mutating func moveSnapshots(on index: Int, changes: [RelocatedSlot]) {
            // Remove all old positions before inserting new ones. A repack
            // may place a bitmap over another moving bitmap's old origin.
            var retained: [PendingPageWrite] = []
            for change in changes {
                if let old = pages[index].slots.removeValue(forKey: SIMD2(change.old.x, change.old.y)) {
                    retained.append(old.placed(at: change.new))
                }
            }
            for slot in retained { pages[index].slots[SIMD2(slot.x, slot.y)] = slot }
        }

        private mutating func movePlacements(_ moved: [RelocatedSlot]) {
            var replacements: [ImageAtlasRegion.Origin: ImageAtlasRegion] = [:]
            var versions: [ImageAtlasRegion.Origin: UInt64] = [:]
            for change in moved {
                let p = change.new
                let old = ImageAtlasRegion.Origin(page: change.page, x: Int(change.old.x), y: Int(change.old.y))
                let next = ImageAtlasRegion(page: change.page, edges: SIMD4(
                    Float(p.x), Float(p.y), Float(p.x + p.z), Float(p.y + p.w)))
                replacements[old] = next
                versions[next.origin] = contentVersions.removeValue(forKey: old)
            }
            contentVersions.merge(versions) { _, new in new }
            cache = cache.mapValues { replacements[$0.origin] ?? $0 }
            bitmapStorage = bitmapStorage.mapValues { replacements[$0.origin] ?? $0 }
            for key in Array(pixelSlots.keys) {
                if let slot = pixelSlots[key], let new = replacements[slot.edges.origin] {
                    pixelSlots[key]?.edges = new
                }
            }
        }

        func version(at region: ImageAtlasRegion) -> UInt64 {
            contentVersions[region.origin] ?? 0
        }

        /// A whole-texel crop can start inside its allocation. In that case
        /// the exact slot key is unavailable, so track mutations of its page.
        func samplingVersion(at region: ImageAtlasRegion) -> UInt64 {
            if let version = contentVersions[region.origin] { return version }
            return pages.indices.contains(region.page) ? pages[region.page].revision : revision
        }

        /// Streaming pixels and decoded animations overwrite their own atlas rectangle.
        mutating func insert(
            _ sample: PixelsPresentation, for id: UInt64, drawnSize: SIMD2<Float>, filter: ImageFilter = .linear,
            source: Pixels? = nil
        ) -> ImageAtlasRegion {
            place(sample, for: id, drawnSize: drawnSize, filter: filter, source: source, retain: false).region
        }

        mutating func placeIfReady(
            _ sample: PixelsPresentation, for id: UInt64, drawnSize: SIMD2<Float>, filter: ImageFilter,
            source: Pixels, retain: Bool
        ) -> (region: ImageAtlasRegion, held: Held?, flags: UInt32)? {
            let limit = ImageAtlasLimits.maxSide()
            if let plan = residency.plan(
                sample: sample, pixels: source, drawnSize: drawnSize, filter: filter, limit: limit,
                device: backing == .gpu ? gpuDeviceKey : nil, acceptsShared: backing == .gpu, hasTail: { level, meta in
                    guard let old = pixelSlots[PixelKey(id: id, level: level)],
                          old.generation == sample.generation else { return false }
                    return pages[old.edges.page].pixels.tailMeta == meta && !pages[old.edges.page].pixels.isSharedTailPage
                }, textureAt: { level in
                    guard let old = pixelSlots[PixelKey(id: id, level: level)] else { return nil }
                    return pages[old.edges.page].pixels.imageTextureSource
                }
            ) {
                return placeBudgeted(plan, sample: sample, pixels: source, limit: limit, retain: retain)
            }
            let candidate = sample.dedicatedTexture(
                for: source, drawnSize: drawnSize, filter: filter, limit: limit,
                device: backing == .gpu ? gpuDeviceKey : nil, dedicateReleasable: true,
                existing: { level in
                    guard let slot = pixelSlots[PixelKey(id: id, level: level)],
                          slot.generation == sample.generation else { return nil }
                    return pages[slot.edges.page].pixels.imageTextureSource
                },
                uploadedSibling: {
                    pages.contains {
                        guard let texture = $0.pixels.imageTextureSource else { return false }
                        return texture.sourceId == id && texture.generation == sample.generation && texture.isUploaded
                    }
                }
            )
            switch candidate {
            case .pending: return nil
            case .shelf:
                return place(sample, for: id, drawnSize: drawnSize, filter: filter, source: source, retain: retain)
            case .texture(let texture):
                if backing == .cpu && !texture.hasCPU {
                    texture.requestReload()
                    return nil
                }
                let region = insertTexture(texture, pixels: source)
                let held = retain ? Held(id: id, generation: sample.generation, region: region, level: texture.level, limit: limit) : nil
                var flags = texture.gamut.renderImageFlag
                if texture.premultiplied { flags |= IMAGE_FLAG_PREMULTIPLIED }
                if texture.linear { flags |= IMAGE_FLAG_LINEAR }
                if texture.opaque { flags |= IMAGE_FLAG_OPAQUE }
                return (region, held, flags)
            }
        }

        private mutating func removeRetained(_ key: PixelKey) {
            guard let old = forget(key) else { return }
            if placedSlots.remove(key) != nil {
                retiredDuringPaint.append(old.edges)
            } else {
                recycle(old.edges)
            }
        }

        private mutating func insertTail(
            _ mip: ImageTailMip, sample: PixelsPresentation, pixels: Pixels
        ) {
            let key = PixelKey(id: pixels.id, level: mip.level)
            if let old = pixelSlots[key], old.generation == mip.generation,
               pages[old.edges.page].pixels.tailMeta == mip.meta, !pages[old.edges.page].pixels.isSharedTailPage { return }
            removeRetained(key)
            var allocation: (Int, UInt32, UInt32)?
            for i in pages.indices where pages[i].pixels.tailMeta == mip.meta {
                if let (x, y) = pages[i].pixels.allocateTail(w: mip.width, h: mip.height) {
                    allocation = (i, x, y)
                    break
                }
            }
            if allocation == nil {
                var page = Page(
                    pixels: ImagePage(tail: mip.meta, retainCPU: backing == .cpu),
                    revision: ImageAtlasRevisionSeed.allocate()
                )
                guard let (x, y) = page.pixels.allocateTail(w: mip.width, h: mip.height) else { return }
                let i = pages.firstIndex(where: { !$0.pixels.isActive }) ?? pages.count
                if i == pages.count { pages.append(page) } else { pages[i] = page }
                allocation = (i, x, y)
            }
            guard let (i, x, y) = allocation else { return }
            let region = ImageAtlasRegion(page: i, edges: SIMD4(
                Float(x), Float(y), Float(x + mip.width), Float(y + mip.height)
            ))
            var tile = mip.tile(x: x, y: y)
            if let owner = sample.gpuOnly, let decoded = sample.still {
                tile.release = TailUploadReceipt(owner, decoded)
            }
            pages[i].pixels.writeTail(tile)
            let rect = SIMD4<Int>(region.edges)
            if pages[i].published || pages[i].patch == nil {
                pages[i].patch = ImageAtlasPatch(fromRevision: pages[i].revision, edges: rect)
            } else {
                pages[i].patch?.include(rect)
            }
            pages[i].published = false
            pages[i].revision &+= 1
            store(key, PixelSlot(
                edges: region, generation: mip.generation, frame: 0, source: pixels,
                animated: false, staticGamut: nil, shown: false, lastFrame: budgetFrame
            ))
            published = false
            snapshot = nil
            globalPatch = nil
            revision &+= 1
            contentVersions[region.origin] = revision
        }

        private mutating func bindTail(_ tail: PublishedTail, pixels: Pixels) {
            let key = PixelKey(id: pixels.id, level: tail.level)
            let r = tail.rect
            let edges = SIMD4(Float(r.x), Float(r.y), Float(r.x + r.z), Float(r.y + r.w))
            if let old = pixelSlots[key], old.generation == tail.generation, old.edges.edges == edges,
               pages[old.edges.page].pixels.binds(tail) { return }
            removeRetained(key)
            let index: Int
            if let existing = sharedTailPages[tail.page.binding], pages.indices.contains(existing),
               pages[existing].pixels.binds(tail) {
                index = existing
            } else {
                let page = Page(pixels: ImagePage(shared: tail), revision: ImageAtlasRevisionSeed.allocate())
                index = pages.firstIndex(where: { !$0.pixels.isActive }) ?? pages.count
                if index == pages.count { pages.append(page) } else { pages[index] = page }
                sharedTailPages[tail.page.binding] = index
            }
            pages[index].pixels.liveSlots += 1
            let region = ImageAtlasRegion(page: index, edges: edges)
            store(key, PixelSlot(
                edges: region, generation: tail.generation, frame: 0, source: pixels,
                animated: false, staticGamut: nil, shown: false, lastFrame: budgetFrame
            ))
            published = false
            snapshot = nil
            globalPatch = nil
            revision &+= 1
            contentVersions[region.origin] = revision
        }

        private mutating func placeBudgeted(
            _ plan: ImageBudgetDraw, sample: PixelsPresentation, pixels: Pixels, limit: UInt32, retain: Bool
        ) -> (region: ImageAtlasRegion, held: Held?, flags: UInt32)? {
            if let shared = plan.shared { bindTail(shared, pixels: pixels) }
            if let mip = plan.tail { insertTail(mip, sample: sample, pixels: pixels) }
            if plan.dropHeads {
                for key in sourceSlots[pixels.id] ?? [] {
                    if let old = pixelSlots[key], pages[old.edges.page].pixels.imageTextureSource != nil {
                        removeRetained(key)
                    }
                }
            }
            let region: ImageAtlasRegion
            let heldLevel: Int?
            if let texture = plan.texture, backing == .gpu || texture.hasCPU {
                region = insertTexture(texture, pixels: pixels)
                heldLevel = texture.level
            } else {
                plan.texture?.requestReload()
                let preferred = plan.preferredTail.map { PixelKey(id: pixels.id, level: $0) }
                func usable(_ key: PixelKey) -> Bool {
                    guard key.id == pixels.id, let slot = pixelSlots[key],
                          slot.generation == plan.generation else { return false }
                    let size = dimensions(slot.edges)
                    let page = pages[slot.edges.page].pixels
                    if let shared = plan.shared { return key.level == shared.level && page.binds(shared) }
                    return !page.isSharedTailPage && page.tailMeta == plan.tailMeta &&
                        size.x <= Int(limit) && size.y <= Int(limit)
                }
                guard let key = preferred.flatMap({ usable($0) ? $0 : nil }) ??
                        (sourceSlots[pixels.id] ?? []).filter(usable).min(by: { $0.level < $1.level }),
                      let slot = pixelSlots[key] else { return nil }
                placedSlots.insert(key)
                region = slot.edges
                heldLevel = key == preferred ? key.level : nil
            }
            let held = retain ? heldLevel.map {
                Held(id: pixels.id, generation: plan.generation, region: region, level: $0, limit: limit,
                     gpuAllocID: pages[region.page].pixels.imageTextureSource?.gpuAllocID ?? 0)
            } : nil
            var flags = plan.gamut.renderImageFlag
            if plan.premultiplied { flags |= IMAGE_FLAG_PREMULTIPLIED }
            if plan.linear { flags |= IMAGE_FLAG_LINEAR }
            if sample.opaque { flags |= IMAGE_FLAG_OPAQUE }
            return (region, held, flags)
        }

        private mutating func finishBudgetedSlots() {
            ImageResidency.finishAtlasFrame(atlasID: atlasID, deferUnpinUntilSubmit: gpuDeviceKey != nil)
            var reconsider = visibleSlots
            if let events = ImageResidency.coordinator.changes(since: &residencyCursor, scope: budgetScope) {
                for event in events {
                    let source: UInt64
                    switch event {
                    case .sourceDropped(let id), .headEvicted(_, let id, _): source = id
                    }
                    if let keys = sourceSlots[source] { reconsider.formUnion(keys) }
                }
            } else {
                rescanResidency = true
            }
            if rescanResidency {
                reconsider.formUnion(pixelSlots.keys)
                rescanResidency = false
            }
            for key in reconsider where !placedSlots.contains(key) {
                guard let slot = pixelSlots[key] else { continue }
                if slot.source != nil && residency.keepAtRest(
                    pages[slot.edges.page].pixels, id: key.id, generation: slot.generation, shown: false, unseen: false
                ) {
                    pixelSlots[key]?.shown = false
                } else {
                    removeRetained(key)
                }
            }
            for key in placedSlots {
                pixelSlots[key]?.shown = true
                pixelSlots[key]?.lastFrame = budgetFrame
            }
            if budgetFrame != .max { budgetFrame += 1 }
        }

        private mutating func insertTexture(_ texture: ImageTextureSource, pixels: Pixels) -> ImageAtlasRegion {
            let key = PixelKey(id: texture.sourceId, level: texture.level)
            let firstDraw = placedSlots.insert(key).inserted
            var replaced: Int?
            if let old = pixelSlots[key] {
                let prior = pages[old.edges.page].pixels
                if prior.imageTextureSource === texture { return old.edges }
                if firstDraw, prior.imageTextureSource != nil,
                   prior.width == texture.size.x, prior.height == texture.size.y {
                    replaced = old.edges.page
                } else if firstDraw { recycle(old.edges) }
                else { retiredDuringPaint.append(old.edges) }
            }
            let page = Page(pixels: ImagePage(texture: texture, retainCPU: false),
                            revision: ImageAtlasRevisionSeed.allocate())
            let index: Int
            if let spare = replaced ?? pages.firstIndex(where: { !$0.pixels.isActive }) {
                index = spare
                let base = pages[index].patchBase
                pages[index] = page
                if replaced != nil { pages[index].recordFullPage(from: base) }
            } else {
                index = pages.count
                pages.append(page)
            }
            let edges = SIMD4<Float>(0, 0, Float(texture.size.x), Float(texture.size.y))
            let region = ImageAtlasRegion(page: index, edges: edges)
            store(key, PixelSlot(edges: region, generation: texture.generation, frame: 0,
                                        source: pixels, animated: false, staticGamut: nil))
            published = false
            snapshot = nil
            globalPatch = nil
            revision &+= 1
            contentVersions[region.origin] = revision
            return region
        }

        mutating func place(
            _ sample: PixelsPresentation, for id: UInt64, drawnSize: SIMD2<Float>, filter: ImageFilter,
            source: Pixels?, retain: Bool
        ) -> (region: ImageAtlasRegion, held: Held?, flags: UInt32) {
            // Read the size limit once. It must describe the same mip we actually placed.
            let limit = retain && !sample.animated && sample.frameIndex == 0 ? ImageAtlasLimits.maxSide() : nil
            let selection = sample.selectedMip(for: drawnSize, filter: filter, limit: limit)
            let key = PixelKey(id: id, level: selection?.level ?? 0)
            // Preserve the exact premultiplied linear sample even at level
            // zero. Both renderers consume the flag, so sharing this slot
            // between a GPU draw and a CPU snapshot requires no conversion.
            let premultiplied = selection != nil || sample.premultiplied
            let flags = sample.gamut.renderImageFlag | (premultiplied ? IMAGE_FLAG_PREMULTIPLIED : 0)
                | (sample.opaque ? IMAGE_FLAG_OPAQUE : 0)
            let region = insert(sample, key: key, mip: selection?.mip, source: source)
            let held = limit.map { Held(id: id, generation: sample.generation, region: region, level: key.level, limit: $0) }
            return (region, held, flags)
        }

        private mutating func insert(_ sample: PixelsPresentation, key: PixelKey, mip: ImageMipLevel?,
                                     source: Pixels?) -> ImageAtlasRegion {
            let firstDraw = placedSlots.insert(key).inserted
            let w = Int(mip?.width ?? sample.width)
            let h = Int(mip?.height ?? sample.height)
            let size = SIMD2(w, h)
            let edges: ImageAtlasRegion
            if let slot = pixelSlots[key], dimensions(slot.edges) == size,
               pages[slot.edges.page].pixels.imageTextureSource == nil, !pages[slot.edges.page].pixels.isTailPage {
                if slot.generation == sample.generation && slot.frame == sample.frameIndex { return slot.edges }
                edges = slot.edges
                if key.level == 0, slot.frame == 0, sample.frameIndex == 0, let gamut = slot.staticGamut,
                   sample.staticGamut == gamut {
                    replaceStaticRGBA(sample, over: slot)
                    pixelSlots[key]?.generation = sample.generation
                    return edges
                }
            } else {
                if let old = pixelSlots[key] {
                    // This paint may still sample the old size before another image requests it.
                    if firstDraw { recycle(old.edges) } else { retiredDuringPaint.append(old.edges) }
                }
                edges = allocate(width: w, height: h)
            }
            let bytes = mip.map { Array($0.rgba) } ?? sample.rgba
            write(bytes, width: w, height: h, at: edges)
            store(key, PixelSlot(edges: edges, generation: sample.generation, frame: sample.frameIndex,
                                        source: source, animated: sample.animated, staticGamut: sample.staticGamut))
            return edges
        }

        private mutating func replaceStaticRGBA(_ sample: PixelsPresentation, over slot: PixelSlot) {
            let edges = slot.edges
            let rgba = sample.rgba
            guard let changed = sample.dirtyRects(since: slot.generation) else {
                write(rgba, width: Int(sample.width), height: Int(sample.height), at: edges)
                return
            }
            for rect in changed {
                let patch = ImageDirtyHistory.extract(rgba, width: sample.width, rect: rect)
                let x = edges.edges.x + Float(rect.x), y = edges.edges.y + Float(rect.y)
                let target = ImageAtlasRegion(
                    page: edges.page, edges: SIMD4(x, y, x + Float(rect.z), y + Float(rect.w))
                )
                write(patch, width: Int(rect.z), height: Int(rect.w), at: target, owner: edges)
            }
            pages[edges.page].retainSlot(edges, bytes: rgba)
        }

        /// Snapshot only when residency is requested. Recycled rectangles
        /// stay in Swift's allocator for reuse, so measure the highest live
        /// texel edge instead of charging every previously occupied shelf.
        func residencyPages() -> [ImagePageResidency] {
            var rows = [Int](repeating: 0, count: pages.count)
            func include(_ region: ImageAtlasRegion) {
                if rows.indices.contains(region.page) {
                    rows[region.page] = max(rows[region.page], Int(region.edges.w))
                }
            }
            for region in cache.values { include(region) }
            for key in visibleSlots {
                if let slot = pixelSlots[key] { include(slot.edges) }
            }
            for region in retiredDuringPaint { include(region) }
            return pages.indices.map { i in
                let page = pages[i].pixels
                let used = page.isActive ? min(rows[i], Int(page.height)) : 0
                let bytes = page.imageTextureSource == nil && !page.isTailPage
                    ? UInt64(used) * UInt64(page.width) * 4 : UInt64(page.usedPixelBytes)
                return ImagePageResidency(used: used > 0 ? bytes : 0, shown: used > 0)
            }
        }

        private func dimensions(_ region: ImageAtlasRegion) -> SIMD2<Int> {
            let edges = region.edges
            return SIMD2(Int(edges.z - edges.x), Int(edges.w - edges.y))
        }

        private mutating func recycle(_ edges: ImageAtlasRegion) {
            snapshot = nil
            if let shared = pages[edges.page].pixels.sharedTailRef {
                pages[edges.page].pixels.liveSlots -= 1
                if pages[edges.page].pixels.liveSlots == 0 {
                    if sharedTailPages[shared.binding] == edges.page {
                        sharedTailPages.removeValue(forKey: shared.binding)
                    }
                    dirtyWhole = true
                    pages[edges.page].pixels.empty()
                    pages[edges.page].revision = ImageAtlasRevisionSeed.allocate()
                    published = false
                    globalPatch = nil
                    revision &+= 1
                }
                contentVersions.removeValue(forKey: edges.origin)
                return
            }
            if pages[edges.page].pixels.isTailPage {
                let rect = SIMD4<UInt32>(edges.edges)
                pages[edges.page].pixels.freeRect(x: rect.x, y: rect.y, w: rect.z - rect.x)
                contentVersions.removeValue(forKey: edges.origin)
                return
            }
            if pages[edges.page].pixels.imageTextureSource != nil {
                dirtyWhole = true
                pages[edges.page].pixels.empty()
                pages[edges.page].patch = nil
                pages[edges.page].revision = ImageAtlasRevisionSeed.allocate()
                contentVersions.removeValue(forKey: edges.origin)
                globalPatch = nil
                revision &+= 1
                published = false
                return
            }
            pages[edges.page].pixels.hasFreedSinceReset = true
            pages[edges.page].slots.removeValue(forKey: SIMD2(UInt32(edges.edges.x), UInt32(edges.edges.y)))
            let size = dimensions(edges)
            freeSlots[size, default: []].append(edges)
            freeArea += size.x * size.y
        }

        mutating func finishPixelPaint() {
            for region in retiredDuringPaint { recycle(region) }
            let updatedSlots = !retiredDuringPaint.isEmpty || placedBitmaps.count < cache.count
            let budgeted = ImageResidency.gpuBudgetActive()
            if budgeted {
                finishBudgetedSlots()
            } else if placedSlots.count < pixelSlots.count {
                for (key, slot) in pixelSlots where !placedSlots.contains(key) {
                    recycle(slot.edges)
                    _ = forget(key)
                }
            }
            if placedBitmaps.count < cache.count {
                for (key, edges) in cache where !placedBitmaps.contains(edges) {
                    if case let .image(w, h, bytes) = key {
                        bitmapStorage.removeValue(forKey: BitmapStorage(bytes, width: w, height: h))
                    }
                    recycle(edges)
                    cache.removeValue(forKey: key)
                }
            }
            retiredDuringPaint.removeAll(keepingCapacity: true)
            swap(&placedSlots, &visibleSlots)
            placedSlots.removeAll(keepingCapacity: true)
            placedBitmaps.removeAll(keepingCapacity: true)
            if updatedSlots || needsReclaim {
                reclaimEmptyPages()
                needsReclaim = false
                registeredRevision = nil
            }
            if !budgeted { registeredRevision = nil }
            if budgeted, registeredRevision != revision {
                residency.sync(pages.lazy.map(\.pixels))
                registeredRevision = revision
            }
            let liveArea = allocatedArea - freeArea
            compactBeforePaint = freeArea > max(64 * 64, 2 * liveArea)
        }

        mutating func insert(_ img: RGBA8Atlas) -> ImageAtlasRegion {
            guard Self.validSize(img.width, img.height), img.texels.count / 4 / img.height >= img.width else {
                return insert(RGBA8Atlas())
            }
            let storage = BitmapStorage(img.texels, width: img.width, height: img.height)
            if let cached = bitmapStorage[storage] {
                placedBitmaps.insert(cached)
                return cached
            }
            let key = BitmapKey.image(img.width, img.height, img.texels)
            if let cached = cache[key] {
                placedBitmaps.insert(cached)
                return cached
            }
            let region = place(img.texels, width: img.width, height: img.height, key: key)
            bitmapStorage[storage] = region
            return region
        }

        mutating func insert(_ glyph: GlyphAtlas.ColorGlyphEntry) -> ImageAtlasRegion {
            guard Self.validSize(glyph.pixelSize.x, glyph.pixelSize.y), glyph.rgba.count % 4 == 0,
                  glyph.rgba.count / 4 / glyph.pixelSize.y >= glyph.pixelSize.x else { return insert(RGBA8Atlas()) }
            let key = BitmapKey.colorGlyph(glyph.pixelSize.x, glyph.pixelSize.y, glyph.rgba)
            if let cached = cache[key] {
                placedBitmaps.insert(cached)
                return cached
            }
            // Font rasterizers supply premultiplied sRGB. Both Rune image shaders consume straight sRGB.
            var pixels = Array(glyph.rgba)
            for offset in stride(from: 0, to: pixels.count, by: 4) {
                let a = Int(pixels[offset + 3])
                if a == 255 || a == 0 { continue }
                for channel in offset..<(offset + 3) {
                    pixels[channel] = UInt8(clamping: (Int(pixels[channel]) * 255 + a / 2) / a)
                }
            }
            return place(pixels, width: glyph.pixelSize.x, height: glyph.pixelSize.y, key: key)
        }

        /// Returns texel edges, which remain stable when later inserts enlarge the backing texture.
        private mutating func place(_ pixels: [UInt8], width bw: Int, height bh: Int, key: BitmapKey) -> ImageAtlasRegion {
            let edges = allocate(width: bw, height: bh)
            write(pixels, width: bw, height: bh, at: edges)
            cache[key] = edges
            placedBitmaps.insert(edges)
            return edges
        }

        private static func validSize(_ width: Int, _ height: Int) -> Bool {
            // Passthrough Swift atlas images may occupy a full backend texture. Streamed Pixels
            // are already bounded to Rune's smaller IMAGE_MAX_SIDE by their setter.
            (1...16_384).contains(width) && (1...16_384).contains(height)
        }

        private mutating func reclaimEmptyPages() {
            guard !pages.isEmpty else { return }
            let live = Set(cache.values.map(\.page)).union(pixelSlots.values.map { $0.edges.page })
            let firstSpare = pages[0].pixels.isShelf
            let kept = max(firstSpare ? 1 : 0, (live.max() ?? -1) + 1)
            var discarded = Set<Int>()
            for i in pages.indices where !live.contains(i) && !(i == 0 && firstSpare) && pages[i].pixels.isActive {
                discarded.insert(i)
                pages[i].pixels.empty()
                pages[i].slots.removeAll()
                pages[i].patch = nil
                pages[i].revision = ImageAtlasRevisionSeed.allocate()
            }
            if kept < pages.count { pages.removeLast(pages.count - kept) }
            guard !discarded.isEmpty else { return }
            dirtyWhole = true
            snapshot = nil
            published = false
            revision &+= 1
            globalPatch = nil
            contentVersions = contentVersions.filter { !discarded.contains($0.key.page) }
            for size in Array(freeSlots.keys) {
                let previous = freeSlots[size]?.count ?? 0
                freeSlots[size]?.removeAll { discarded.contains($0.page) }
                let left = freeSlots[size]?.count ?? 0
                if left == 0 { freeSlots.removeValue(forKey: size) }
                let area = (previous - left) * size.x * size.y
                freeArea -= area
                allocatedArea -= area
            }
        }

        private mutating func allocate(width bw: Int, height bh: Int) -> ImageAtlasRegion {
            let size = SIMD2(bw, bh)
            if let recycled = freeSlots[size]?.popLast() {
                freeArea -= bw * bh
                if freeSlots[size]?.isEmpty == true { freeSlots.removeValue(forKey: size) }
                return recycled
            }
            // A bitmap shown last frame may appear later in this traversal. Only slots retired
            // at the end of a paint can be reused; a new leading row never displaces live images.
            snapshot = nil
            allocatedArea += bw * bh
            let w = UInt32(bw), h = UInt32(bh)
            func region(_ page: Int, _ x: UInt32, _ y: UInt32) -> ImageAtlasRegion {
                ImageAtlasRegion(page: page, edges: SIMD4(Float(x), Float(y), Float(x + w), Float(y + h)))
            }
            for page in pages.indices {
                if !pages[page].pixels.isActive {
                    pages[page] = Page(pixels: ImagePage(width: w, height: h, retainCpu: backing == .cpu),
                                       revision: ImageAtlasRevisionSeed.allocate())
                }
                if let (x, y) = pages[page].pixels.allocate(width: w, height: h) {
                    return region(page, x, y)
                }
            }
            var page = ImagePage(width: w, height: h, retainCpu: backing == .cpu)
            _ = page.allocate(width: w, height: h)
            let index = pages.count
            pages.append(Page(pixels: page, revision: ImageAtlasRevisionSeed.allocate()))
            return region(index, 0, 0)
        }

        private mutating func write(
            _ bytes: [UInt8], width: Int, height: Int, at region: ImageAtlasRegion,
            owner: ImageAtlasRegion? = nil
        ) {
            snapshot = nil
            published = false
            let page = region.page
            let rect = SIMD4<Int>(region.edges)
            let slot = owner.map {
                let b = $0.edges
                return SIMD4<UInt32>(UInt32(b.x), UInt32(b.y), UInt32(b.z - b.x), UInt32(b.w - b.y))
            }
            let origin = SIMD2(UInt32(rect.x), UInt32(rect.y))
            let fresh = owner == nil && pages[page].slots[origin] == nil
            pages[page].pixels.write(
                bytes, x: origin.x, y: origin.y, w: UInt32(width), h: UInt32(height),
                slot: slot, fresh: fresh
            )
            // Newly allocated or resized textures always replay complete
            // slots. Avoid maintaining a second, linearly searched list of
            // every initial bitmap when a paint contains thousands of icons.
            if pages[page].pixels.fullUpload || pages[page].pixels.resized {
                pages[page].pixels.pending.removeAll(keepingCapacity: true)
            }
            if owner == nil { pages[page].retainSlot(region, bytes: bytes) }
            if pages[page].published || pages[page].patch == nil {
                pages[page].patch = ImageAtlasPatch(fromRevision: pages[page].revision, edges: rect)
                pages[page].published = false
            } else {
                pages[page].patch?.include(rect)
            }
            pages[page].revision &+= 1
            if page == 0 {
                if globalPublished || globalPatch == nil {
                    globalPatch = ImageAtlasPatch(fromRevision: revision, edges: rect)
                    globalPublished = false
                } else {
                    globalPatch?.include(rect)
                }
            }
            revision &+= 1
            contentVersions[(owner ?? region).origin] = revision
        }
    }
}
