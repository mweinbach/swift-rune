#if canImport(CRuneGL)
import CRuneGL

extension PortableGLRenderer {
    var backdropStats: RuneGLBackdropStats { rune_gl_backdrop_stats(handle) }

    func withBackdropSchedule(_ frame: RenderFrame, handle: OpaquePointer, enabled: Bool,
                              draw: (BackdropBlurPacking?) throws -> Void) rethrows {
        guard enabled, ShaderSourceRegistry.shared.override(named: "frame_blur.frag") == nil else {
            try draw(nil)
            return
        }
        let packing = BackdropBlurPacking(frame, maxDimension: min(16_384, UInt32(clamping: adapterLimits.maxTextureDimension2D)))
        guard !packing.groups.isEmpty else {
            try draw(nil)
            return
        }
        var records: [RuneGLBackdrop] = []
        records.reserveCapacity(packing.inputs.count)
        for group in packing.groups {
            let first = UInt32(records.count)
            for (index, tile) in zip(group.members, group.tiles) {
                let input = packing.inputs[index]
                let plan = input.plan, area = plan.region
                records.append(RuneGLBackdrop(
                    at: UInt32(input.at), group_first: first, group_count: UInt32(group.members.count),
                    levels: UInt32(plan.levels), share: plan.share,
                    left: area.x, top: area.y, right: area.z, bottom: area.w,
                    origin_x: tile.origin.x, origin_y: tile.origin.y,
                    tile_x: tile.tileOrigin.x, tile_y: tile.tileOrigin.y,
                    tile_width: tile.tileSize.x, tile_height: tile.tileSize.y,
                    pyramid_width: packing.size.x, pyramid_height: packing.size.y
                ))
            }
        }
        try records.withUnsafeBufferPointer { table in
            rune_gl_frame_backdrops(handle, table.baseAddress, table.count)
            defer { rune_gl_frame_backdrops(handle, nil, 0) }
            try draw(packing)
        }
    }
}
#endif
