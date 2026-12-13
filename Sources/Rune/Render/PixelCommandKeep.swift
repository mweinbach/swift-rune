// crates/rune/src/runtime/paint/{keep_scan,keep_pixels_tests,shift}.rs
import RuneMotion

/// Texel-space commands, before atlas normalization and layer folding.
/// Only the atlas knows whether a placement can still be sampled. Keep
/// neither a reference to Pixels nor a copy of its RGBA storage here.
final class PixelCommandKeep {
    struct Key: Equatable {
        let size: SIMD2<Float>
        let exact: SIMD2<Float>
        let radii: SIMD4<Float>
        let fit: SurfaceFit?
        let place: SurfacePlace
        let snap: Float
        let flags: UInt32
        let tile: SIMD4<Float>?
        let wrap: PixelsWrap?
    }

    struct Draw {
        var command: RenderInstance
        let size: SIMD2<Float>
    }

    struct Record {
        let key: Key
        let origin: SIMD2<Float>
        var held: WindowImageAtlas.Packer.Held
        let draw: Draw

        func replay(origin next: SIMD2<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
                    color: SIMD4<Float>) -> Draw? {
            var result = draw
            if origin != next {
                if let tile = key.tile {
                    let x = next.x + tile.x, y = next.y + tile.y
                    guard x.isFinite && y.isFinite else { return nil }
                    result.command.rect.x = next.x
                    result.command.rect.y = next.y
                    result.command.border.x = x
                    result.command.border.y = y
                } else if key.fit == nil || (!key.place.unscaled && key.fit != .fit) {
                    // Fill, stretch and unplaced images use the box verbatim.
                    result.command.rect.x = next.x
                    result.command.rect.y = next.y
                } else {
                    // An unsnapped fit adds a fractional inset to the origin.
                    // Subtracting and adding it back can move the result by an ulp.
                    guard key.snap == 1, Self.grid(origin), Self.grid(next), Self.grid(key.size),
                          Self.grid(SIMD2(draw.command.rect.x, draw.command.rect.y)) else { return nil }
                    result.command.rect.x += next.x - origin.x
                    result.command.rect.y += next.y - origin.y
                }
            }
            result.command.clip = clip
            result.command.fade = fade
            result.command.fill = color
            return result
        }

        private static func grid(_ p: SIMD2<Float>) -> Bool {
            abs(p.x) < 131_072 && abs(p.y) < 131_072 && p.x.rounded() == p.x && p.y.rounded() == p.y
        }
    }

    private var previous: [NodeId: Record] = [:]
    private var current: [NodeId: Record] = [:]
    private(set) var hits = 0

    func begin() {
        swap(&previous, &current)
        current.removeAll(keepingCapacity: current.capacity / 4 <= max(16, current.count))
        hits = 0
    }

    var retainedBytes: Int { PaintKeep.bytes(previous) + PaintKeep.bytes(current) }

    /// A pixel-only paint keeps the current commands in place. The next
    /// full paint may replay them against the freshly published placement.
    func refreshGenerations(_ updates: [(id: UInt64, generation: UInt64)]) {
        guard !current.isEmpty, !updates.isEmpty else { return }
        let generations = Dictionary(uniqueKeysWithValues: updates)
        for index in current.values.indices {
            if let generation = generations[current.values[index].held.id] {
                current.values[index].held.generation = generation
            }
        }
    }

    func trimUnused() {
        PaintKeep.shrinkDict(&current, maxCapacity: 32)
        PaintKeep.trimSpare(&previous, live: current.count, floor: 32, idle: false)
    }

    func match(_ node: NodeId, pixels: Pixels, key: Key) -> Record? {
        guard let old = previous[node], old.held.id == pixels.id, old.key == key else { return nil }
        return old
    }

    func record(_ node: NodeId, key: Key, origin: SIMD2<Float>, held: WindowImageAtlas.Packer.Held,
                draw: Draw, reused: Bool) {
        if reused { hits += 1 }
        if current.count < 2048 { current[node] = Record(key: key, origin: origin, held: held, draw: draw) }
    }
}

extension Runtime {
    @inline(never)
    func pixelCommand(
        _ pixels: Pixels, node: NodeId, keep: PixelCommandKeep?, el: El<State>, box: SIMD4<Float>,
        exactSize: SIMD2<Float>, radii: SIMD4<Float>, color: SIMD4<Float>, flags: UInt32,
        clip: SIMD4<Float>, fade: SIMD4<UInt32>, scale: SIMD2<Float>, snap: Float, visible: Bool, at now: Double
    ) -> PixelCommandKeep.Draw? {
        let origin = SIMD2(box.x, box.y)
        let spec = el._cold?.pixelsWrap
        let tile: SIMD4<Float>?
        if let spec {
            guard spec.rect.count >= 4 else { return nil }
            tile = SIMD4(spec.rect[0] * scale.x, spec.rect[1] * scale.y,
                         spec.rect[2] * scale.x, spec.rect[3] * scale.y)
        } else {
            tile = nil
        }
        let key = PixelCommandKeep.Key(
            size: SIMD2(box.z, box.w), exact: el.pixelsFitMode == .fit ? exactSize : .zero,
            radii: radii, fit: el.pixelsFitMode, place: el.surfacePlace, snap: snap, flags: flags,
            tile: tile, wrap: spec?.mode)
        #if DEBUG
        var expected: (WindowImageAtlas.Packer.Held, PixelCommandKeep.Draw)?
        #endif
        if let keep, let old = keep.match(node, pixels: pixels, key: key),
           let draw = old.replay(origin: origin, clip: clip, fade: fade, color: color),
           verifyPaintKeep ? imagePacker.canHold(old.held) : imagePacker.hold(old.held) {
            if !verifyPaintKeep {
                if visible { recordShownPixels(pixels, generation: old.held.generation) }
                keep.record(node, key: key, origin: origin, held: old.held, draw: draw, reused: true)
                paintKeepLastKept += 1
                return draw
            }
            #if DEBUG
            expected = (old.held, draw)
            #endif
        }
        guard let (region, sample, placement, held, imageFlags) = placedPixels(
            pixels, at: now, visible: visible, box: box, exactSize: exactSize, element: el,
            scale: scale, snapWeight: snap, retain: keep != nil
        ) else { return nil }
        let command = RenderInstance(
            rect: placement.rect,
            radii: placement.radii(radii, fitted: el.pixelsFitMode != nil),
            fill: color, border: placement.bounds(in: region.edges),
            params: SIMD4(Float(region.page), KIND_IMAGE, Float(flags | imageFlags), placement.wrap),
            uv: placement.uv(in: region.edges), clip: clip, fade: fade)
        let draw = PixelCommandKeep.Draw(command: command, size: SIMD2(Float(sample.width), Float(sample.height)))
        if let keep, let held {
            #if DEBUG
            // A publishing thread can legitimately replace the image between
            // checking the old slot and sampling it again for verification.
            if let (prior, predicted) = expected, prior.generation == held.generation, prior.limit == held.limit {
                if predicted.command != command || predicted.size != draw.size { paintKeepMismatch(node, "pixels") }
                paintKeepLastKept += 1
                keep.record(node, key: key, origin: origin, held: held, draw: draw, reused: true)
                return draw
            }
            #endif
            paintKeepLastMisses += 1
            keep.record(node, key: key, origin: origin, held: held, draw: draw, reused: false)
        }
        return draw
    }
}
