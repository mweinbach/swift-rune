/// An exact device-pixel self-copy followed by small updates from the
/// retained painter. Destinations use tile-aligned, half-open edges.
struct CpuBootScrollBlit: Equatable, Sendable {
    let srcX: UInt32
    let srcY: UInt32
    let dstX: UInt32
    let dstY: UInt32
    let width: UInt32
    let height: UInt32

    var srcRect: [UInt32] { [srcX, srcY, srcX + width, srcY + height] }
    var dstRect: [UInt32] { [dstX, dstY, dstX + width, dstY + height] }

    func isValid(for size: (UInt32, UInt32)) -> Bool {
        width > 0 && height > 0 && (srcX != dstX || srcY != dstY) &&
        width <= size.0 && height <= size.1 &&
        max(srcX, dstX) <= size.0 - width && max(srcY, dstY) <= size.1 - height
    }

    init?(_ rect: [UInt32], dx: Int32 = 0, dy: Int32, size: (UInt32, UInt32)) {
        guard rect.count == 4, dx != 0 || dy != 0 else { return nil }
        let x0 = rect[0], y0 = rect[1], x1 = rect[2], y1 = rect[3]
        guard x1 > x0 && y1 > y0 && x1 <= size.0 && y1 <= size.1 else { return nil }
        let source = Int64(y0) - Int64(dy), end = Int64(y1) - Int64(dy)
        guard source >= 0 && end <= Int64(size.1) else { return nil }
        let left = Int64(x0) - Int64(dx), right = Int64(x1) - Int64(dx)
        guard left >= 0 && right <= Int64(size.0) else { return nil }
        srcX = UInt32(left)
        srcY = UInt32(source)
        dstX = x0
        dstY = y0
        width = x1 - x0
        height = y1 - y0
    }
}

struct CpuBootUploadPlan: Equatable, Sendable {
    let blit: CpuBootScrollBlit?
    let uploads: [[UInt32]]
    let presentRects: [[UInt32]]

    init(blit: CpuBootScrollBlit?, uploads: [[UInt32]], presentRects: [[UInt32]]? = nil) {
        self.blit = blit
        self.uploads = uploads
        self.presentRects = presentRects ?? uploads
    }
}

extension CpuPainter {
    /// Keep the rectangles on the paint result so a later frame cannot
    /// replace the strips belonging to an earlier upload plan.
    func uploadPlan(_ painted: CpuBootPainted, size: (UInt32, UInt32)) -> CpuBootUploadPlan {
        if let change = painted.scrolled, let bounds = painted.scrolledRect,
           let uploads = painted.dirtyRects,
           uploads.allSatisfy({ $0.count == 4 && $0[0] < $0[2] && $0[1] < $0[3] && $0[2] <= size.0 && $0[3] <= size.1 }),
           let copy = CpuBootScrollBlit(bounds, dx: painted.scrollDX, dy: change.0, size: size) {
            return .init(blit: copy, uploads: uploads, presentRects: painted.rects)
        }
        return .init(blit: nil, uploads: painted.rects)
    }
}
