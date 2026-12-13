import RuneRef

/// Texture ownership lives here, independently of atlas page order. Rebinding
/// a mip is a view change, not another upload or a dense copy.
final class ImageTextureBindings {
    struct View {
        let texture: UploadedImageTexture
        let level: Int
        var tailMeta: TailPageMeta?
        var gpuAllocID: UInt64 = 0

        func matches(_ other: Self?) -> Bool {
            guard let other else { return false }
            return other.texture === texture && other.level == level && other.gpuAllocID == gpuAllocID
        }
    }

    let deviceKey: UInt64
    private let writer: any ImageTextureWriter
    private let limit: UInt32
    private(set) var disabled: GpuRequiredFeatures = []
    private(set) var views: [View?] = []
    private(set) var changed: Set<Int> = []
    private(set) var pageBytes: [Int: UInt64] = [:]
    private(set) var uploadedBytes: UInt64 = 0
    private(set) var regions = 0
    private(set) var needsFullSync = false
    // Only shared tails need reader fences. Avoid walking every bound mip
    // every frame to discover them, even after the last tail is unbound.
    private(set) var sharedTailReaders: [ObjectIdentifier: DeviceTailReaders] = [:]
    /// A direct atlas can bind several levels of the same chain. Charge it
    /// once. Keep each source's page indices for proportional rebinding.
    private var chainPages: [UInt64: Set<Int>] = [:]
    private var owners: [ObjectIdentifier: Set<Int>] = [:]

    init(deviceKey: UInt64, writer: any ImageTextureWriter, limit: UInt32) {
        self.deviceKey = deviceKey
        self.writer = writer
        self.limit = limit
    }

    func clearChanges() {
        uploadedBytes = 0
        regions = 0
        changed.removeAll(keepingCapacity: true)
    }

    func setDisabled(_ features: GpuRequiredFeatures) {
        guard features != disabled else { return }
        disabled = features
        needsFullSync = true
    }

    func clear() {
        views.removeAll()
        changed.removeAll()
        chainPages.removeAll()
        owners.removeAll()
        sharedTailReaders.removeAll(keepingCapacity: true)
        needsFullSync = true
        pageBytes.removeAll()
        uploadedBytes = 0
        regions = 0
    }

    func prune(_ atlas: ImageAtlas) {
        for index in views.indices where views[index] != nil {
            if let previous = views[index], let shared = atlas.sharedTailRef(at: index),
               shared.deviceKey == deviceKey, shared.isLive, shared.tailPageID == previous.texture.sourceId,
               previous.texture.tailReaders != nil { continue }
            if let previous = views[index], let tail = previous.tailMeta,
               atlas.pages.indices.contains(index), atlas.pages[index].isActive,
               atlas.pages[index].tailMeta == tail,
               atlas.pages[index].pageId == previous.texture.sourceId,
               atlas.pages[index].contentGen == previous.texture.generation { continue }
            if !atlas.pages.indices.contains(index) || !atlas.pages[index].isActive ||
               atlas.pages[index].imageTextureSource?.sourceId != views[index]?.texture.sourceId ||
               atlas.pages[index].imageTextureSource?.generation != views[index]?.texture.generation ||
               atlas.pages[index].imageTextureSource?.gpuAllocID != views[index]?.gpuAllocID {
                views[index] = nil
                pageBytes[index] = nil
            }
        }
        while views.last.map({ $0 == nil }) == true { views.removeLast() }
        updatePageBytes()
    }

    func resolve(_ atlas: ImageAtlas, retainingCPU: Bool, visiting: [Int]? = nil) {
        resolve(count: atlas.pages.count, retainingCPU: retainingCPU, visiting: visiting, shared: { i in
            let page = atlas.pages[i]
            return page.isActive ? page.sharedTailRef.map { ($0, page.tailMeta) } : nil
        }, tail: { i in
            let page = atlas.pages[i]
            guard page.isActive, case .block = page.tailMeta, let packed = page.tailAtlas else { return nil }
            return NativeImageTail(packed, pageID: page.pageId, generation: page.contentGen)
        }) { i in
            let page = atlas.pages[i]
            return page.isActive ? page.imageTextureSource : nil
        }
    }

    /// Leave the original frame, CPU snapshot and public mip dimensions
    /// untouched. Conventional atlas uploads see holes for native pages.
    func resolve(pages: [RGBA8Atlas], fallback: RGBA8Atlas, revision: UInt64 = 0,
                 pageRevisions: [UInt64] = [], retainingCPU: Bool = false) -> [RGBA8Atlas]? {
        let count = max(1, pages.count)
        let special = resolve(count: count, retainingCPU: retainingCPU, shared: { i in
            let page = pages.isEmpty ? fallback : pages[i]
            return page.sharedTailRef.map { ($0, page.tailMeta) }
        }, tail: { i in
            let page = pages.isEmpty ? fallback : pages[i]
            guard case .block = page.tailMeta else { return nil }
            let stamp = pageRevisions.indices.contains(i) ? pageRevisions[i] : revision
            return NativeImageTail(page, pageID: UInt64(i) + 1, generation: stamp)
        }) { i in
            (pages.isEmpty ? fallback : pages[i]).imageTextureSource
        }
        guard special else { return nil }
        var filtered = pages.isEmpty ? [fallback] : pages
        for i in filtered.indices where filtered[i].imageTextureSource != nil || views[i]?.tailMeta != nil {
            filtered[i] = i == 0 ? RGBA8Atlas() : RGBA8Atlas(width: 1, height: 1, texels: [])
        }
        return filtered
    }

    /// Incremental calls supply a complete set of changed page indices, plus
    /// outstanding worker adoptions. The ordinary RenderFrame path provides
    /// snapshots instead and fully reconciles them as before.
    @discardableResult
    private func resolve(count: Int, retainingCPU: Bool, visiting: [Int]? = nil,
                         shared: (Int) -> (SharedTailPageRef, TailPageMeta?)?,
                         tail: (Int) -> NativeImageTail?, source: (Int) -> ImageTextureSource?) -> Bool {
        uploadedBytes = 0
        regions = 0
        changed.removeAll(keepingCapacity: true)
        needsFullSync = false
        let features = writer.features.subtracting(disabled)

        struct MipKey: Hashable {
            let sourceId: UInt64
            let level: Int
            let allocID: UInt64
        }
        var readyViews: [MipKey: UploadedImageTexture] = [:]
        func remember(_ view: View) {
            let texture = view.texture
            guard view.tailMeta == nil && texture.available else { return }
            for level in texture.plan.levels {
                readyViews[MipKey(sourceId: texture.sourceId, level: level, allocID: view.gpuAllocID)] = texture
            }
        }

        func resolvePage(_ i: Int) -> View? {
            if let (page, meta) = shared(i) {
                guard let meta, page.isLive, page.deviceKey == deviceKey,
                      let texture = page.texture as? UploadedImageTexture,
                      texture.deviceKey == deviceKey, texture.sourceId == page.tailPageID,
                      texture.tailReaders != nil,
                      texture.plan.block == nil || texture.plan.block == ImageTexturePlan(
                        deviceTail: meta, features: features).block else { return nil }
                if !views.indices.contains(i) || views[i]?.texture !== texture {
                    ImageUploadThreadCounters.increment(\.texturesAdopted)
                }
                return View(texture: texture, level: 0, tailMeta: meta)
            }
            if let page = tail(i) {
                guard let plan = ImageTexturePlan(tail: page, features: features, limit: limit) else { return nil }
                if page.pageID != 0, page.generation != 0, views.indices.contains(i), let view = views[i],
                   view.tailMeta == page.meta, view.texture.sourceId == page.pageID,
                   view.texture.tailReaders == nil, view.texture.generation == page.generation { return view }
                guard let view = writer.encodeTail(page, plan: plan) else { return nil }
                let bytes = UInt64(page.bytes)
                let texture = UploadedImageTexture(deviceKey: deviceKey, sourceId: page.pageID,
                    generation: page.generation, plan: plan, logicalBytes: bytes, views: [view])
                uploadedBytes += bytes
                regions += 1
                return View(texture: texture, level: 0, tailMeta: page.meta)
            }
            guard let page = source(i) else { return nil }
            let key = MipKey(sourceId: page.sourceId, level: page.level, allocID: page.gpuAllocID)
            if visiting != nil, readyViews[key] == nil, let bound = chainPages[page.sourceId] {
                for index in bound { if let view = views[index] { remember(view) } }
            }
            let texture: UploadedImageTexture
            if let warmed = page.gpuHandle(deviceKey: deviceKey) as? UploadedImageTexture,
               warmed.matches(page, key: deviceKey, disabled: disabled) {
                texture = warmed
                if !views.indices.contains(i) || views[i]?.texture !== warmed {
                    ImageUploadThreadCounters.increment(\.texturesAdopted)
                }
                if !retainingCPU { page.markUploaded() }
            } else if let ready = readyViews[key], ready.matches(page, key: deviceKey, disabled: disabled) {
                texture = ready
                if !retainingCPU { page.markUploaded() }
            } else {
                guard let built = upload(page, retainingCPU: retainingCPU) else { return nil }
                texture = built
                uploadedBytes += texture.logicalBytes
                regions += texture.plan.levels.count
            }
            if let scope = page.budgetScope, let head = texture.budgetHead {
                ImageResidency.attachHeadControl(
                    scope: scope, sourceID: page.sourceId, generation: page.generation,
                    bytes: texture.logicalBytes, control: head, supportsPurgeable: head.supportsPurgeable)
                guard texture.available else { return nil }
            }
            let view = View(texture: texture, level: page.level, gpuAllocID: page.gpuAllocID)
            remember(view)
            return view
        }

        if let visiting {
            if count < views.count {
                for i in count..<views.count { replace(i, with: nil) }
                views.removeLast(views.count - count)
            }
            for i in visiting where i >= 0 && i < count {
                let view = resolvePage(i)
                if view != nil && views.count < count {
                    views.append(contentsOf: repeatElement(nil, count: count - views.count))
                }
                if views.indices.contains(i) { replace(i, with: view) }
            }
            return !pageBytes.isEmpty
        }

        var first: Int?
        for index in 0..<count where source(index) != nil || shared(index) != nil || tail(index) != nil {
            first = index
            break
        }
        guard let first else {
            for i in views.indices where views[i] != nil { changed.insert(i) }
            views.removeAll()
            updatePageBytes()
            return false
        }
        for case let view? in views { remember(view) }
        var next: [View?] = Array(repeating: nil, count: count)
        for i in first..<count { next[i] = resolvePage(i) }
        for i in 0..<max(next.count, views.count) {
            let old = views.indices.contains(i) ? views[i] : nil
            let placed = next.indices.contains(i) ? next[i] : nil
            if let placed {
                if !placed.matches(old) { changed.insert(i) }
            } else if old != nil { changed.insert(i) }
        }
        views = next
        updatePageBytes()
        return true
    }

    private func addOwner(_ index: Int, _ view: View) {
        let texture = view.texture
        if view.tailMeta == nil { chainPages[texture.sourceId, default: []].insert(index) }
        let id = ObjectIdentifier(texture)
        if let readers = texture.tailReaders { sharedTailReaders[id] = readers }
        owners[id, default: []].insert(index)
        pageBytes[index] = owners[id]?.count == 1 ? texture.logicalBytes : 0
    }

    private func replace(_ index: Int, with view: View?) {
        let old = views[index]
        if view?.matches(old) ?? (old == nil) { return }
        changed.insert(index)
        if let old {
            let id = ObjectIdentifier(old.texture)
            let sourceID = old.texture.sourceId
            if old.tailMeta == nil {
                chainPages[sourceID]?.remove(index)
                if chainPages[sourceID]?.isEmpty == true { chainPages[sourceID] = nil }
            }
            let cost = pageBytes.removeValue(forKey: index)
            owners[id]?.remove(index)
            if let first = owners[id]?.min() {
                if let cost, cost > 0 {
                    pageBytes[first] = cost
                    changed.insert(first)
                }
            } else {
                owners[id] = nil
                sharedTailReaders[id] = nil
            }
        }
        views[index] = view
        if let view { addOwner(index, view) }
    }

    /// Called only after a successful device write or adoption. A fallback
    /// page can contain compressed tiles with a zero decoded-byte budget.
    static func finishTails(in pages: [RGBA8Atlas], fallback: RGBA8Atlas, native: ImageTextureBindings?) {
        guard ImageResidency.gpuBudgetActive() else { return }
        let views = native?.views ?? []
        if pages.isEmpty {
            fallback.finishTailUpload(nativeOK: views.first.flatMap { $0 }?.tailMeta != nil)
        } else {
            for i in pages.indices where pages[i].tailMeta != nil {
                pages[i].finishTailUpload(nativeOK: views.indices.contains(i) && views[i]?.tailMeta != nil)
            }
        }
    }

    private func updatePageBytes() {
        pageBytes.removeAll(keepingCapacity: true)
        owners.removeAll(keepingCapacity: true)
        chainPages.removeAll(keepingCapacity: true)
        sharedTailReaders.removeAll(keepingCapacity: true)
        for i in views.indices {
            guard let view = views[i], view.texture.available else { continue }
            addOwner(i, view)
        }
    }

    private func upload(_ page: ImageTextureSource, retainingCPU: Bool) -> UploadedImageTexture? {
        let blocks = page.takeBlockUpload()
        let regular = blocks == nil ? page.takeStandaloneUpload() : nil
        guard let decoded = blocks?.decoded ?? regular?.decoded else {
            if !page.requestUpload(deviceKey: deviceKey) { page.requestReload() }
            return nil
        }
        guard let result = writer.upload(.decoded(decoded), deviceKey: deviceKey, sourceId: page.sourceId,
                        generation: page.generation, limit: limit, disabled: disabled, selectedLevel: page.level,
                                         budgetHead: page.budgetScope != nil && ImageResidency.gpuBudgetActive(),
                        shouldContinue: { true }) else { return nil }
        if retainingCPU { return result }
        if let blocks { page.finishBlockUpload(blocks) }
        if let regular { page.finishStandaloneUpload(regular) }
        return result
    }
}
