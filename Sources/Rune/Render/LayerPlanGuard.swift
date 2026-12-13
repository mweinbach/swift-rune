/// A layer plan is kept only when its geometry and all non-instance inputs
/// still match the current renderer. The upload diff owns geometry receipts.
/// Public RenderFrame generation numbers alone cannot authorize a hit.
struct LayerPlanGuard: Equatable {
    let geometry: UInt64
    let cacheBudget: UInt64
    let bindings: UInt64
    let surfaceHashA: UInt64
    let surfaceHashB: UInt64
    let count: UInt32
    let width: UInt32
    let height: UInt32
    let surfaceCount: UInt32
    let format: UInt32
    let extraFormats: UInt32
    let layerFormat: UInt8
    let flags: UInt8

    init?(frame: RenderFrame, geometry: UInt64, viewport: (Int, Int),
          format: UInt32, storage: GpuTextureFormat, cacheBudget: UInt64,
          bindings: UInt64, extraFormats: Int = 0, isolation: Bool = true,
          breakers: PipelineBreakers? = nil) {
        guard geometry != 0, !frame.instances.isEmpty,
              frame.elementShaders.isEmpty, frame.layerMasks.isEmpty,
              frame.layerMotionBlurs.isEmpty, frame.layerScrollFadeBlurs.isEmpty, frame.layerDropShadows.isEmpty,
              let count = UInt32(exactly: frame.instances.count),
              let width = UInt32(exactly: viewport.0), width > 0,
              let height = UInt32(exactly: viewport.1), height > 0,
              let surfaceCount = UInt32(exactly: frame.surfaces.count),
              let extra = UInt32(exactly: extraFormats) else { return nil }
        var bits: UInt8 = (frame.srgbBlend ? 64 : 0) | (isolation ? 128 : 0)
        if let breakers {
            guard let mask = breakers.planMask else { return nil }
            bits |= mask
        }
        var a: UInt64 = 0xcbf2_9ce4_8422_2325
        var b: UInt64 = 0x9e37_79b9_7f4a_7c15
        for surface in frame.surfaces {
            let index = UInt64(surface.beforeInstance)
            a = (a ^ index) &* 0x0000_0100_0000_01b3
            b &+= index &* 0xbf58_476d_1ce4_e5b9
            b = (b << 27) | (b >> 37)
        }
        self.geometry = geometry
        self.cacheBudget = cacheBudget
        self.bindings = bindings
        surfaceHashA = a
        surfaceHashB = b
        self.count = count
        self.width = width
        self.height = height
        self.surfaceCount = surfaceCount
        self.format = format
        self.extraFormats = extra
        layerFormat = UInt8(LayerPolicy.formatTag(storage))
        flags = bits
    }
}

extension InstanceWritePlan {
    /// A manual frame can leave only block digests in an upload slot.
    /// An empty physical diff is still conclusive when the count matches.
    func keepsLayerGeometry(previousCount: Int?) -> Bool {
        previousCount == baseline.count
            && (spans.isEmpty || (!outcome.layerStructureChanged && !outcome.layersTouched))
    }
}
