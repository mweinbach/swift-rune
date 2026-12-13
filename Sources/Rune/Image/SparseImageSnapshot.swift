import RuneRef

/// Immutable contents of the live rectangles in a GPU-backed window atlas.
/// Receipts are renderer-local, so a new renderer must be able to replay
/// the entire shelf even after a previous one consumed its dirty regions.
final class SparseImageSnapshot: AtlasByteSource {
    let width: Int
    let height: Int
    let slots: [SIMD2<UInt32>: PendingPageWrite]
    let pending: [PendingPageWrite]
    let usedRows: UInt32

    var allDisjoint: Bool { !pending.isEmpty && pending.allSatisfy(\.disjoint) }

    func slotsCovered(by incoming: [SIMD4<UInt32>]) -> Bool {
        slots.values.allSatisfy { slot in
            incoming.contains { ImageDirtyHistory.contains($0, slot.rect) }
        }
    }

    init(page: ImagePage, slots: [SIMD2<UInt32>: PendingPageWrite]) {
        width = Int(page.width)
        height = Int(page.height)
        self.slots = slots
        pending = page.pending
        usedRows = min(page.height, page.shelves.usedRows)
    }

    var byteCount: Int { width * height * 4 }

    /// A valid patch is relative to the last published revision. Regions
    /// are kept in order when several updates overlapped in a single paint.
    func uploads(incremental: Bool, _ write: (SIMD4<Int>, [UInt8]) throws -> Void) rethrows {
        if incremental && !pending.isEmpty {
            for region in pending { try write(SIMD4<Int>(clamping: region.rect), region.bytes) }
        } else {
            for region in slots.values { try write(SIMD4<Int>(clamping: region.rect), region.bytes) }
        }
    }

    func makeTexels() -> [UInt8] { makeRows(0..<height) }

    /// Managed Metal textures require a defined value even in unused shelf
    /// regions. Seed the texture in bounded strips instead of retaining a
    /// second dense shadow for the full life of that page.
    func makeRows(_ rows: Range<Int>) -> [UInt8] {
        precondition(rows.lowerBound >= 0 && rows.upperBound <= height)
        var result = [UInt8](repeating: 0, count: width * rows.count * 4)
        result.withUnsafeMutableBytes { dst in
            guard let start = dst.baseAddress else { return }
            uploads(incremental: false) { rect, bytes in
                let low = max(rows.lowerBound, rect.y)
                let high = min(rows.upperBound, rect.y + rect.w)
                guard low < high else { return }
                bytes.withUnsafeBytes { src in
                    guard let base = src.baseAddress else { return }
                    let rowBytes = rect.z * 4
                    for y in low..<high {
                        let offset = ((y - rows.lowerBound) * width + rect.x) * 4
                        (start + offset).copyMemory(from: base + (y - rect.y) * rowBytes, byteCount: rowBytes)
                    }
                }
            }
        }
        return result
    }
}

extension RGBA8Atlas {
    var sparseImages: SparseImageSnapshot? {
        guard let image = deferredSource as? SparseImageSnapshot,
              image.width == width, image.height == height else { return nil }
        return image
    }
}
