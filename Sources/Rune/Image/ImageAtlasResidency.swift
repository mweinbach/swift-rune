/// A lease lives as long as any snapshot of the corresponding atlas. Moving
/// an atlas to another device splits a shared lease so an older snapshot can
/// still finish presenting on the original device.
struct ImageAtlasResidency: Sendable {
    private final class Lease: @unchecked Sendable {
        let id = ImageResidency.nextAtlasID()
        var device: UInt64?

        init(_ device: UInt64?) { self.device = device }

        var scope: UInt64 {
            device.map(ImageResidency.deviceScope) ?? ImageResidency.atlasScope(id)
        }

        deinit {
            ImageResidency.unregisterAtlas(atlasID: id, scope: scope, evictScopeOffscreen: false)
        }
    }

    private var lease: Lease
    var id: UInt64 { lease.id }
    var scope: UInt64 { lease.scope }
    var device: UInt64? { lease.device }
    var residentBytes: UInt64 { ImageResidency.residentBytesForAtlas(atlasID: id, scope: scope) }

    init(device: UInt64? = nil) { lease = Lease(device) }

    mutating func setDevice(_ key: UInt64?) {
        guard lease.device != key else { return }
        guard isKnownUniquelyReferenced(&lease) else {
            lease = Lease(key)
            return
        }
        let old = scope
        lease.device = key
        if ImageResidency.gpuBudgetActive() {
            ImageResidency.migrateScope(oldScope: old, newScope: scope)
        }
    }

    mutating func clear() {
        if isKnownUniquelyReferenced(&lease) {
            ImageResidency.unregisterAtlas(atlasID: id, scope: scope, evictScopeOffscreen: true)
        } else {
            lease = Lease(lease.device)
        }
    }

    func sync<S: Sequence>(_ pages: S) where S.Element == ImagePage {
        guard ImageResidency.gpuBudgetActive() else { return }
        var tails: [(UInt64, UInt64)] = []
        var unmanaged: [(UInt64, UInt64)] = []
        for page in pages where page.isActive {
            if page.isSharedTailPage { continue }
            if page.isTailPage {
                tails.append((page.pageID, page.tailPageBytes))
            } else if page.imageTextureSource == nil {
                unmanaged.append((page.pageID, UInt64(page.pixelBytes)))
            }
        }
        ImageResidency.syncAtlasPages(atlasID: id, tailPages: tails, unmanagedPages: unmanaged)
    }

    func rest(critical: Bool, unseen: Bool) {
        if critical {
            ImageResidency.evictHeadsOnCriticalPressure(atlasID: id, scope: scope, unseen: unseen)
        } else if unseen {
            ImageResidency.demoteAllHeadsForAtlas(atlasID: id, scope: scope)
        } else {
            ImageResidency.demoteUnshownHeadsForAtlas(atlasID: id, scope: scope)
        }
    }

    func keepAtRest(
        _ page: ImagePage, id sourceID: UInt64, generation: UInt64, shown: Bool, unseen: Bool
    ) -> Bool {
        if let source = page.imageTextureSource {
            // Another window can re-upload this same decoded generation
            // after eviction. Its new allocation cannot keep our old view.
            return ImageResidency.isHeadTracked(scope: scope, sourceID: sourceID, generation: generation,
                                                allocID: source.gpuAllocID)
        }
        if let shared = page.sharedTailRef {
            return shared.isLive && (device == nil || shared.deviceKey == device)
        }
        return page.isTailPage || (shown && !unseen)
    }
}
