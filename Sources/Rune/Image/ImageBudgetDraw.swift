/// One sampled frame produces the same split in the direct atlas and in a
/// window's retained atlas. The companion tail is primed before any worker
/// can drop the decoded source.
struct ImageBudgetDraw {
    let generation: UInt64
    let gamut: ColorGamut
    let tailMeta: TailPageMeta
    var preferredTail: Int?
    var tail: ImageTailMip?
    var shared: PublishedTail?
    var dropHeads = false
    var texture: ImageTextureSource?

    var premultiplied: Bool {
        if case .block(_, _, let value) = tailMeta { return value }
        return true
    }

    var linear: Bool {
        if case .block(_, let srgb, _) = tailMeta { return !srgb }
        return false
    }
}

extension ImageAtlasResidency {
    func canHold(_ page: ImagePage, sourceID: UInt64, generation: UInt64) -> Bool {
        if let shared = page.sharedTailRef {
            return ImageResidency.gpuBudgetActive() && shared.isLive
                && (device == nil || shared.deviceKey == device)
        }
        guard ImageResidency.gpuBudgetActive(), page.imageTextureSource != nil else { return true }
        return ImageResidency.isHeadResident(scope: scope, sourceID: sourceID, generation: generation,
                                             allocID: page.imageTextureSource?.gpuAllocID ?? 0)
    }

    func touchHeld(_ page: ImagePage, sourceID: UInt64, generation: UInt64) -> Bool {
        if let shared = page.sharedTailRef {
            return ImageResidency.gpuBudgetActive() && shared.isLive
                && (device == nil || shared.deviceKey == device)
        }
        guard ImageResidency.gpuBudgetActive(), page.imageTextureSource != nil else { return true }
        return ImageResidency.touchOrPromoteHead(
            scope: scope, sourceID: sourceID, generation: generation, atlasID: id
        ) == .resident
    }

    func plan(
        sample: PixelsPresentation, pixels: Pixels, drawnSize: SIMD2<Float>, filter: ImageFilter,
        limit: UInt32, device: UInt64?, acceptsShared: Bool, hasTail: (Int, TailPageMeta) -> Bool,
        textureAt: (Int) -> ImageTextureSource?
    ) -> ImageBudgetDraw? {
        guard ImageResidency.gpuBudgetActive(), !sample.animated, let state = pixels.imageState,
              let meta = sample.still.map(GpuOnlyMeta.init) ?? sample.gpuOnly?.meta,
              meta.mipCount > 0 else { return nil }
        let level = meta.level(for: drawnSize, filter: filter, limit: limit)
        let size = SIMD2(max(1, meta.size.x >> level), max(1, meta.size.y >> level))
        let generation = sample.generation
        let tailMeta: TailPageMeta = meta.block.map {
            .block(format: $0.format, srgb: $0.srgb, premultiplied: $0.premultiplied)
        } ?? .rgba8
        var draw = ImageBudgetDraw(generation: generation, gamut: meta.gamut, tailMeta: tailMeta)
        guard level < meta.mipCount, size.x <= limit, size.y <= limit else { return draw }
        let wantsTail = ImageResidency.isBudgetTailLevel(size.x, size.y)
        let first = ImageResidency.firstTailLevel(baseSize: meta.size, mipCount: meta.mipCount)
        if let target = wantsTail ? level : first?.level {
            if wantsTail { draw.preferredTail = target }
            var useLocal = true
            if acceptsShared {
                let gpu = state.gpu
                var published = gpu.liveTail(device: device, generation: generation, level: target)
                if published == nil, let device, !ImageUploaders.shared.live(device: device).isEmpty {
                    // A live worker owns the requested mip. Until it completes,
                    // draw the larger primary level without retaining the draw.
                    state.dispatchTailUpload(pixels: pixels, device: device, level: target)
                    published = gpu.liveTail(device: device, generation: generation, level: target)
                    useLocal = false
                }
                if published == nil { published = gpu.liveTail(device: device, generation: generation) }
                if let published, published.canBind(limit: limit), published.meta == tailMeta {
                    draw.shared = published
                    useLocal = false
                }
            }
            if useLocal && !hasTail(target, tailMeta) {
                if let decoded = sample.still {
                    draw.tail = ImageTailMip(decoded, level: target, generation: generation)
                } else if let snapshot = state.gpu.takeTailSnapshot(generation: generation) {
                    draw.tail = snapshot
                }
                if wantsTail && draw.tail?.level != target { sample.gpuOnly?.requestReload() }
            }
        }
        if wantsTail { return draw }

        let found = ImageResidency.touchOrPromoteHead(
            scope: scope, sourceID: pixels.id, generation: generation, atlasID: id
        )
        if found == .resident, let texture = textureAt(level),
           texture.budgetScope == scope, texture.generation == generation, texture.size == size,
           ImageResidency.isHeadResident(scope: scope, sourceID: pixels.id, generation: generation,
                                         allocID: texture.gpuAllocID) {
            draw.texture = texture
            return draw
        }
        func live() -> Bool {
            let slot = state.gpu
            if let device { return slot.handle(deviceKey: device, generation: generation) != nil }
            return slot.anyLiveHandle(generation: generation) != nil
        }

        var preuploaded = found == .resident || live()
        if found != .resident {
            draw.dropHeads = true
            if !preuploaded && sample.still == nil {
                if let device { state.gpu.notePendingReload(device) }
                sample.gpuOnly?.requestReload()
                return draw
            }
            if !preuploaded, let device,
               state.dispatchGpuUpload(pixels: pixels, targetDevice: device) {
                guard live() else { return draw }
                preuploaded = true
            }

            let bytes: UInt64
            if let info = meta.block {
                bytes = ImageResidency.blockHeadBytes(
                    format: info.format, baseSize: meta.size, mipCount: meta.mipCount
                )
            } else {
                bytes = ImageResidency.rgbaHeadBytes(baseSize: meta.size, mipCount: meta.mipCount)
            }
            ImageResidency.registerHead(HeadRegistration(
                scope: scope, sourceID: pixels.id, generation: generation, bytes: bytes,
                live: pixels, atlasID: id, supportsPurgeable: false
            ))
        }
        draw.texture = ImageTextureSource(
            pixels: pixels, sample: sample, meta: meta, level: level,
            size: size, preuploaded: preuploaded, residency: self
        )
        return draw
    }
}
