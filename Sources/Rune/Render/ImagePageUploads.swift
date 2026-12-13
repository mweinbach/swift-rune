/// A publication of a caller-managed image atlas on one renderer. This is a
/// receipt, not a texture owner. Replacing, pruning or clearing the backing
/// invalidates prior receipts.
public struct UploadedImages: Sendable, Equatable {
    let generation: UInt64
    public let textureCount: Int
    public let textureBytes: UInt64
    public let uploadedBytes: UInt64
    public let copiedBytes: UInt64
    public let regions: Int
}

public enum ImageUploadError: Error, Equatable, Sendable {
    case stalePublication
    case invalidRegion(page: Int)
    case activeDraw
}

/// The device owns the textures. The atlas owns the source slots. Each
/// successful drain hands the *value* of the atlas a unique receipt, so
/// switching devices or revisiting an earlier copy always replays the slots.
final class ImagePageUploads {
    typealias Size = SIMD2<Int>

    enum Preparation: Equatable {
        case keep
        case replace
        case grow(fromRows: Int)
        case discard
    }

    private(set) var pages: [Size?] = []
    private var immutable: [Int: UInt64] = [:]
    private(set) var current: UploadedImages?
    private(set) var binding = false
    private(set) var changedPages: Set<Int> = []
    private var source: UInt64 = 0
    private var atlasID: UInt64?
    private var budgetScope: UInt64?
    private var uploadPin: PlainSubmitPinGuard?
    private var revisions: [UInt64] = []
    private var uploadedSlots: [Set<SIMD2<UInt64>>] = []
    private var tags: [SIMD2<UInt64>] = []
    private var lastAtlas: UInt64?
    private var lastLimit = 0
    private var lastFullSync: UInt64 = 0
    private var lastDirty: UInt64 = 0
    private var lastRetainingCPU = false
    private var visits: [Int] = []
    private var retry: [Int] = []
    private var liveBytes: UInt64 = 0
    private var liveCount: Int = 0

    func isImageSlotUploaded(_ page: Int, _ tag: SIMD2<UInt64>) -> Bool {
        uploadedSlots.indices.contains(page) && pages.indices.contains(page) &&
            pages[page] != nil && immutable[page] != 0 && uploadedSlots[page].contains(tag)
    }

    /// A page can remain resident while its shelf slots are reused. A draw with an
    /// old slot revision must see a missing input rather than the new occupant.
    private func validateShaderInputs(_ frame: inout RenderFrame) {
        for i in frame.elementShaders.indices {
            let draw = frame.elementShaders[i]
            var inputs = draw.textures
            var invalid = false
            for slot in inputs.indices {
                guard let page = inputs[slot].page,
                      !isImageSlotUploaded(Int(page), inputs[slot].contentTag) else { continue }
                inputs[slot] = .init()
                invalid = true
            }
            guard invalid else { continue }
            let updated = draw.withTextures(inputs)
            let marker = Int(draw.layerInstance)
            if frame.instances.indices.contains(marker),
               frame.instances[marker].params.y == KIND_LAYER,
               frame.instances[marker].params.w == layerShaderParam,
               frame.instances[marker].uv == packU64ToFloat4(draw.stateHash) {
                frame.instances[marker].uv = packU64ToFloat4(updated.stateHash)
                frame.instanceStream = nil
            }
            frame.elementShaders[i] = updated
        }
    }
    private var patches: [ImageAtlasPatch?] = []
    private var damage = DirtyImages.whole

    /// A change to an existing page can leave the color texture alive.
    /// The draw still verifies that the patches start at the revisions
    /// of the last submitted frame, which may have skipped a publication.
    var mayRetainTarget: Bool { current != nil && !damage.isWhole }

    private func publishDamage(_ dirty: DirtyImages, matchingPages: Bool) {
        guard matchingPages, revisions.count <= pages.count,
              (revisions.count..<pages.count).allSatisfy(changedPages.contains) else {
            revisions = Array(repeating: source, count: pages.count)
            patches = []
            damage = .whole
            return
        }
        // A no-op upload after a real write must not erase its proof when
        // the consumer hasn't drawn that publication yet.
        guard !changedPages.isEmpty else { return }
        // A zero predecessor is reserved for a newly appended page.
        // Existing slots must still prove their previous publication.
        revisions.append(contentsOf: repeatElement(0, count: pages.count - revisions.count))
        let prior = revisions
        for page in changedPages { revisions[page] = source }
        patches = Array(repeating: nil, count: pages.count)
        guard case .rects(let edits) = dirty,
              Set(edits.map({ $0.page })) == changedPages else { damage = .whole; return }
        for edit in edits {
            let i = edit.page, r = SIMD4<Int>(clamping: edit.rect)
            let edges = SIMD4(r.x, r.y, r.x + r.z, r.y + r.w)
            if patches[i] == nil { patches[i] = ImageAtlasPatch(fromRevision: prior[i], edges: edges) }
            else { patches[i]?.include(edges) }
        }
        damage = dirty
    }

    /// The caller owns only the image pages. Keep all other frame data and
    /// decline partial drawing when unversioned glyph coverage is present.
    func bindingFrame(_ input: RenderFrame) -> RenderFrame {
        precondition(binding && current != nil)
        var frame = input
        validateShaderInputs(&frame)
        frame.imagePageRevisions = revisions
        frame.imagePagePatches = patches
        frame.imageDamage = damage
        frame.imageAtlasID = atlasID
        frame.imageBudgetScope = budgetScope
        if frame.glyphPageRevisions.isEmpty {
            guard frame.maskFills == nil, frame.glyphPageFills.isEmpty, frame.outlines == nil,
                  !frame.instances.contains(where: { $0.primitiveKind == .glyph }) else { return frame }
            frame.glyphPageRevisions = [0]
        }
        if frame.instanceStream == nil {
            // Fresh generation, no prefix proof. The normal damage tracker
            // compares instance bytes against the previous real GPU upload.
            frame.instanceStream = InstanceStream(
                paint: source, generation: UploadSerial.next(), scaleBits: Float(1).bitPattern,
                viewportBits: SIMD2(Float(frame.width).bitPattern, Float(frame.height).bitPattern),
                textEmitKey: 0, glyphResets: 0
            )
        }
        return frame
    }

    var populated: Bool { !pages.isEmpty }

    /// Preserve only the atlas that established this budgeted publication.
    /// No draw remains pending after give-back, even if live pages survive.
    func keepPagesForRest(_ atlas: ImageAtlas?) -> Bool {
        guard !binding else { return false }
        uploadPin = nil
        guard let atlas else { return false }
        return populated && ImageResidency.gpuBudgetActive() &&
            atlasID == atlas.atlasID && budgetScope == atlas.budgetScope
    }
    var firstSize: Size { immutable[0] == nil ? pages.first.flatMap { $0 } ?? Size(1, 1) : Size(1, 1) }
    var textureCount: Int { liveCount }
    var textureBytes: UInt64 { liveBytes }

    private func cost(at index: Int) -> UInt64 {
        guard pages.indices.contains(index), let size = pages[index] else { return 0 }
        return immutable[index] ?? (UInt64(size.x) * UInt64(size.y) * 4)
    }

    private func subtractCost(_ index: Int) {
        let bytes = cost(at: index)
        liveBytes &-= bytes
        if bytes > 0 { liveCount -= 1 }
    }

    private func addCost(_ index: Int) {
        let bytes = cost(at: index)
        liveBytes &+= bytes
        if bytes > 0 { liveCount += 1 }
    }

    private func prepareVisits(_ images: inout ImageAtlas, count: Int, full: Bool) {
        images.takeDirtyPages(&visits)
        if full {
            visits.removeAll(keepingCapacity: true)
            visits.append(contentsOf: 0..<count)
        } else {
            visits.append(contentsOf: retry)
            if pages.count < count { visits.append(contentsOf: pages.count..<count) }
            if visits.count > 1 {
                visits.sort()
                var written = 0
                for i in visits.indices where written == 0 || visits[written - 1] != visits[i] {
                    visits[written] = visits[i]
                    written += 1
                }
                visits.removeLast(visits.count - written)
            }
        }
        retry.removeAll(keepingCapacity: true)
    }

    private func publish(_ images: inout ImageAtlas, limit: Int, retainingCPU: Bool,
                         uploaded: UInt64, copied: UInt64, regions: Int,
                         dirty: DirtyImages, matchingPages: Bool) -> UploadedImages {
        if !retainingCPU { images.releaseCpuPages(afterUpload: visits) }
        lastAtlas = images.atlasID
        lastLimit = limit
        lastRetainingCPU = retainingCPU
        lastFullSync = images.fullSyncEpoch
        lastDirty = images.dirtyEpoch
        source = UploadSerial.next()
        images.imageUploadReceipt = source
        publishDamage(dirty, matchingPages: matchingPages)
        let publication = UploadedImages(generation: source, textureCount: textureCount, textureBytes: textureBytes,
                                         uploadedBytes: uploaded, copiedBytes: copied, regions: regions)
        current = publication
        return publication
    }

    func forget() {
        current = nil
        source = 0
        atlasID = nil
        budgetScope = nil
        uploadPin = nil
        revisions = []
        uploadedSlots = []
        tags = []
        lastAtlas = nil
        liveCount = 0
        liveBytes = 0
        visits = []
        retry = []
        patches = []
        damage = .whole
        changedPages.removeAll()
        pages.removeAll()
        immutable.removeAll()
    }

    func withBinding<T>(_ publication: UploadedImages, _ draw: () throws -> T) throws -> T {
        guard !binding else { throw ImageUploadError.activeDraw }
        guard current?.generation == publication.generation else { throw ImageUploadError.stalePublication }
        binding = true
        defer {
            binding = false
            uploadPin = nil
        }
        return try draw()
    }

    /// The stand-in for slot zero always exists, even if every source page
    /// has been pruned. Holes occupy their original indices.
    func upload(
        _ images: inout ImageAtlas, limit: Int, retainingCPU: Bool,
        native: ImageTextureBindings? = nil, resize: (Int) throws -> Void,
        prepare: (Int, Size?, Preparation) throws -> Bool,
        write: (Int, SIMD4<Int>, [UInt8]) throws -> Void
    ) throws -> UploadedImages {
        try upload(&images, limit: limit, retainingCPU: retainingCPU, native: native, resize: resize,
                   preparePage: { i, size, action, _ in try prepare(i, size, action) }, write: write)
    }

    /// A retained texture may still have in-flight readers. Pass its dirty
    /// bit with the visit, avoiding a snapshot of the entire atlas.
    func upload(
        _ images: inout ImageAtlas, limit: Int, retainingCPU: Bool,
        native: ImageTextureBindings? = nil, resize: (Int) throws -> Void,
        preparePage: (Int, Size?, Preparation, Bool) throws -> Bool,
        write: (Int, SIMD4<Int>, [UInt8]) throws -> Void
    ) throws -> UploadedImages {
        guard !binding else { throw ImageUploadError.activeDraw }
        if !retainingCPU, let native {
            images.setGpuDeviceKey(ImageUploadGuard.registeredDevice(native.deviceKey))
        }
        let active = ImageResidency.gpuBudgetActive()
        let budgetChanged = active != (budgetScope != nil)
        atlasID = active ? images.atlasID : nil
        budgetScope = active ? images.budgetScope : nil
        uploadPin = PlainSubmitPinGuard(atlasID: atlasID)
        defer { if current == nil { uploadPin = nil } }
        let sameSource = source != 0 && images.imageUploadReceipt == source
        let count = max(1, images.pages.count)
        let oldCount = pages.count
        let wasPublished = current != nil
        let full = !sameSource || !wasPublished || lastAtlas != images.atlasID ||
            budgetChanged || lastLimit != limit || lastFullSync != images.fullSyncEpoch ||
            lastRetainingCPU != retainingCPU || native?.needsFullSync == true
        current = nil
        changedPages.removeAll(keepingCapacity: true)
        if !full && oldCount == count && lastDirty == images.dirtyEpoch && retry.isEmpty {
            visits.removeAll(keepingCapacity: true)
            native?.clearChanges()
            return publish(&images, limit: limit, retainingCPU: retainingCPU, uploaded: 0, copied: 0,
                           regions: 0, dirty: .none, matchingPages: true)
        }
        let dirty = images.dirtyImages
        prepareVisits(&images, count: count, full: full)
        native?.resolve(images, retainingCPU: retainingCPU, visiting: full ? nil : visits)
        if let native { changedPages.formUnion(native.changed) }
        var uploaded: UInt64 = native?.uploadedBytes ?? 0, copied: UInt64 = 0, regions = native?.regions ?? 0
        var matching = sameSource && wasPublished && oldCount <= count
        do {
            if full || count != oldCount { try resize(count) }
            if count < oldCount {
                changedPages.formUnion(count..<oldCount)
                for index in count..<oldCount {
                    subtractCost(index)
                    immutable[index] = nil
                }
                pages.removeLast(oldCount - count)
                uploadedSlots.removeLast(oldCount - count)
            } else if count > oldCount {
                pages.append(contentsOf: repeatElement(nil, count: count - oldCount))
                uploadedSlots.append(contentsOf: repeatElement([], count: count - oldCount))
            }
            for index in visits where index < count {
                ImageUploadThreadCounters.increment(\.uploadPagesVisited)
                let priorSize = pages[index]
                let priorImmutable = immutable[index]
                subtractCost(index)
                immutable[index] = native?.pageBytes[index]
                defer {
                    if matching && priorSize != pages[index] {
                        if let size = pages[index] {
                            let bounds = SIMD4<UInt32>(0, 0, UInt32(size.x), UInt32(size.y))
                            matching = dirty.asRects.contains {
                                $0.page == index && $0.rect == bounds && $0.slot == bounds
                            }
                        } else {
                            matching = false
                        }
                    }
                    addCost(index)
                }
                images.collectPageSlotTags(index, &tags)
                uploadedSlots[index] = Set(tags)
                guard images.pages.indices.contains(index), images.pages[index].isActive,
                      let w = Int(exactly: images.pages[index].width),
                      let h = Int(exactly: images.pages[index].height),
                      w > 0, h > 0, w <= limit, h <= limit else {
                    if index >= oldCount || !sameSource || pages[index] != nil {
                        _ = try preparePage(index, nil, .discard, false)
                        changedPages.insert(index)
                        pages[index] = nil
                    }
                    if images.pages.indices.contains(index) { images.clearPageUploads(at: index) }
                    continue
                }
                let size = Size(w, h)
                let nativeTail = images.pages[index].isTailPage && immutable[index] != nil
                if native != nil && (images.pages[index].imageTextureSource != nil || nativeTail) {
                    if nativeTail {
                        images.clearPageUploads(at: index)
                        if !retainingCPU { images.finishTailUpload(at: index, nativeOK: true) }
                    }
                    // The view is owned by the immutable chain. Retire any
                    // prior sparse allocation without reading dense pixels.
                    if !sameSource || priorImmutable == nil {
                        _ = try preparePage(index, nil, .discard, false)
                        changedPages.insert(index)
                    }
                    pages[index] = immutable[index] == nil ? nil : size
                    if immutable[index] == nil { retry.append(index) }
                    continue
                }
                let action: Preparation
                if sameSource, priorImmutable == nil, let old = pages[index], old == size {
                    action = .keep
                } else if sameSource, priorImmutable == nil, let old = pages[index], old.x == w, old.y < h,
                          images.canCopyRowsOnGrow(at: index) {
                    action = .grow(fromRows: old.y)
                } else {
                    action = .replace
                }
                let needsWrite = images.pages[index].dirty != nil || images.pages[index].fullUpload ||
                    !images.pages[index].pending.isEmpty || images.pages[index].resized
                let preserved = try preparePage(index, size, action, needsWrite)
                if !preserved || action != .keep { changedPages.insert(index) }
                if preserved, case .grow(let rows) = action {
                    copied &+= UInt64(w) * UInt64(rows) * 4
                }
                pages[index] = size
                // The atlas callback is synchronous and nonthrowing. Do
                // not validate the new receipt if any driver write failed.
                var failure: (any Error)?
                images.drainPageUploads(at: index, forceFull: !preserved) { x, y, width, height, bytes in
                    guard failure == nil else { return }
                    guard x < w, y < h, width > 0, height > 0, width <= w - Int(x), height <= h - Int(y),
                          UInt64(width) * UInt64(height) * 4 == bytes.count else {
                        failure = ImageUploadError.invalidRegion(page: index)
                        return
                    }
                    do {
                        try write(index, SIMD4(Int(x), Int(y), Int(width), Int(height)), bytes)
                        changedPages.insert(index)
                        regions += 1
                        uploaded &+= UInt64(bytes.count)
                    } catch {
                        failure = error
                    }
                }
                if let failure { throw failure }
            }
        } catch {
            images.invalidate()
            forget()
            throw error
        }
        // When a chain's first mip disappears, another unchanged view
        // becomes its byte owner. This changes accounting, not GPU storage.
        if let native, !full {
            for index in native.changed where index < count && immutable[index] != native.pageBytes[index] {
                subtractCost(index)
                immutable[index] = native.pageBytes[index]
                addCost(index)
            }
        }
        return publish(&images, limit: limit, retainingCPU: retainingCPU, uploaded: uploaded,
                       copied: copied, regions: regions, dirty: dirty, matchingPages: matching)
    }

    /// Drop pages whose shelf disappeared or changed dimensions, retaining
    /// untouched pages and their sparse-update eligibility.
    func prune(_ atlas: ImageAtlas, native: ImageTextureBindings? = nil, resize: (Int) throws -> Void, discard: (Int) throws -> Void) throws -> Bool {
        guard !binding else { throw ImageUploadError.activeDraw }
        guard !pages.isEmpty else { return false }
        let before = textureCount
        let priorImmutable = immutable
        native?.prune(atlas)
        immutable = native?.pageBytes ?? [:]
        changedPages.removeAll(keepingCapacity: true)
        let count = min(pages.count, max(1, atlas.pages.count))
        do {
            if count < pages.count {
                try resize(count)
                changedPages.formUnion(count..<pages.count)
                pages.removeLast(pages.count - count)
                uploadedSlots.removeLast(uploadedSlots.count - count)
                current = nil
            }
            for index in pages.indices {
                guard let old = pages[index] else { continue }
                if (priorImmutable[index] == nil) == (immutable[index] == nil),
                   atlas.pages.indices.contains(index), atlas.pages[index].isActive,
                   atlas.pages[index].width == old.x, atlas.pages[index].height == old.y { continue }
                try discard(index)
                changedPages.insert(index)
                pages[index] = nil
                current = nil
            }
            liveCount = 0
            liveBytes = 0
            for index in pages.indices { addCost(index) }
            if !changedPages.isEmpty { lastAtlas = nil }
            return textureCount < before
        } catch {
            forget()
            throw error
        }
    }
}
