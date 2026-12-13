import Foundation

enum TileBounds: Sendable, Equatable {
    case box(SIMD4<Float>)
    case empty
    case unbounded
}

extension RenderInstance {
    /// Grow pre-clip damage by one pixel for antialiasing on either side
    /// of a tile seam. Unknown geometry must be sent to every dirty tile.
    func tileBounds() -> TileBounds {
        guard let q = damageQuadBounds(), q.x.isFinite, q.y.isFinite, q.z.isFinite, q.w.isFinite else {
            return .unbounded
        }
        var x0 = min(q.x, q.z) - 1, x1 = max(q.x, q.z) + 1
        var y0 = min(q.y, q.w) - 1, y1 = max(q.y, q.w) + 1
        guard x0.isFinite, x1.isFinite, y0.isFinite, y1.isFinite else { return .unbounded }
        if clip.x.isFinite && clip.y.isFinite && clip.z.isFinite && clip.w.isFinite {
            x0 = max(x0, clip.x - 1)
            x1 = min(x1, clip.z + 1)
            y0 = max(y0, clip.y - 1)
            y1 = min(y1, clip.w + 1)
        }
        return x1 <= x0 || y1 <= y0 ? .empty : .box(SIMD4(x0, y0, x1, y1))
    }
}

struct TileDrawRun: Sendable, Equatable {
    var range: Range<UInt32>
    /// Effective inline scissor, in absolute pixel coordinates.
    let clip: SIMD4<Float>

    func scissor(in tile: TilePlacement) -> SIMD4<UInt32>? {
        let r = tile.rect
        let left = max(0, floorf(clip.x - r.x)), top = max(0, floorf(clip.y - r.y))
        let right = min(r.z, ceilf(clip.z - r.x)), bottom = min(r.w, ceilf(clip.w - r.y))
        guard left < right && top < bottom else { return nil }
        return SIMD4(UInt32(left), UInt32(top), UInt32(right - left), UInt32(bottom - top))
    }
}

extension TileGrid {
    /// Bin once using a visible-grid lookup. Work scales with touched
    /// cells, independent of the number of offscreen rows in the layer.
    /// Source indices are stable across batches and retain painter order.
    func dirtyRuns(instances: [RenderInstance], plan: [LayerPlanScope], layerIndex: Int,
                   dirty: [TilePlacement]) -> [[TileDrawRun]] {
        var runs = [[TileDrawRun]](repeating: [], count: dirty.count)
        guard !dirty.isEmpty, visibleCount > 0, plan.indices.contains(layerIndex) else { return runs }
        let layer = plan[layerIndex]
        var index = Int(layer.begin) + 1
        let end = min(instances.count, Int(layer.end))
        guard index < end else { return runs }
        let vc = Int(colEnd - colStart)
        var lookup = [Int](repeating: -1, count: min(visibleCount, MAX_VISIBLE_TILES_PER_LAYER))
        let conservative = visibleCount > MAX_VISIBLE_TILES_PER_LAYER
        var active = [Int]()
        for (i, tile) in dirty.enumerated() where tile.col >= colStart && tile.col < colEnd &&
            tile.row >= rowStart && tile.row < rowEnd {
            if !conservative { lookup[Int(tile.row - rowStart) * vc + Int(tile.col - colStart)] = i }
            active.append(i)
        }
        if active.isEmpty { return runs }

        let step = Float(tileSize)
        let minX = origin.x + Float(colStart) * step, minY = origin.y + Float(rowStart) * step
        let maxLocalX = min(Float(layerSize.x), Float(colEnd) * step)
        let maxLocalY = min(Float(layerSize.y), Float(rowEnd) * step)
        var stack: [SIMD4<Float>] = [NO_CLIP]
        var nextScope = layerIndex + 1

        func push(_ dest: Int, _ current: UInt32, _ clip: SIMD4<Float>) {
            let n = runs[dest].count
            if n > 0, runs[dest][n - 1].range.upperBound == current, runs[dest][n - 1].clip == clip {
                let start = runs[dest][n - 1].range.lowerBound
                runs[dest][n - 1].range = start..<(current + 1)
            } else {
                runs[dest].append(TileDrawRun(range: current..<(current + 1), clip: clip))
            }
        }
        while index < end {
            let at = UInt32(index)
            let inst = instances[index]
            index += 1
            if inst.params.y == KIND_LAYER {
                while nextScope < plan.count && plan[nextScope].begin < at { nextScope += 1 }
                if nextScope < plan.count && plan[nextScope].begin == at {
                    let child = plan[nextScope]
                    nextScope += 1
                    if child.planned != .inline {
                        index = max(index, Int(child.end) + 1)
                        continue
                    }
                }
                let parent = stack[stack.count - 1], clip = inst.clip
                stack.append(SIMD4(max(parent.x, clip.x), max(parent.y, clip.y),
                                   min(parent.z, clip.z), min(parent.w, clip.w)))
                continue
            }
            if inst.params.y == KIND_LAYER_END {
                if stack.count > 1 { stack.removeLast() }
                continue
            }
            let clip = stack[stack.count - 1]
            switch conservative ? TileBounds.unbounded : inst.tileBounds() {
            case .empty: continue
            case .unbounded:
                for tile in active { push(tile, at, clip) }
            case .box(let b):
                guard b.z > minX && b.x < origin.x + maxLocalX &&
                        b.w > minY && b.y < origin.y + maxLocalY else { continue }
                let c0 = max(colStart, UInt32(floorf(max(b.x - origin.x, 0) / step)))
                let r0 = max(rowStart, UInt32(floorf(max(b.y - origin.y, 0) / step)))
                let c1 = min(colEnd, max(c0 + 1, UInt32(ceilf(min(maxLocalX, b.z - origin.x) / step))))
                let r1 = min(rowEnd, max(r0 + 1, UInt32(ceilf(min(maxLocalY, b.w - origin.y) / step))))
                if c0 >= c1 || r0 >= r1 { continue }
                for row in r0..<r1 {
                    let base = Int(row - rowStart) * vc
                    for col in c0..<c1 {
                        let tile = lookup[base + Int(col - colStart)]
                        if tile >= 0 { push(tile, at, clip) }
                    }
                }
            }
        }
        return runs
    }
}
