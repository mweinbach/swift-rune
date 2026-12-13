/// Changes in coded pixels relative to a specific predecessor. Each rectangle
/// contains x, y, width and height. An empty list identifies an unchanged
/// picture. A missing list requires a complete upload.
public struct ByteFrameDelta: Sendable, Equatable {
    public var dirtyRects: [SIMD4<UInt32>]?
    public var predecessorFrameId: UInt64?

    public init(predecessorFrameId: UInt64? = nil, dirtyRects: [SIMD4<UInt32>]? = nil) {
        self.predecessorFrameId = predecessorFrameId
        self.dirtyRects = dirtyRects
    }

    public var isNone: Bool { dirtyRects == nil && predecessorFrameId == nil }

    public func withDirtyRects(_ rects: [SIMD4<UInt32>]) -> Self { withOptionalDirtyRects(rects) }
    public func withOptionalDirtyRects(_ rects: [SIMD4<UInt32>]?) -> Self {
        Self(predecessorFrameId: predecessorFrameId, dirtyRects: rects)
    }
    public func withPredecessorFrameId(_ id: UInt64) -> Self { withOptionalPredecessorFrameId(id) }
    public func withOptionalPredecessorFrameId(_ id: UInt64?) -> Self {
        Self(predecessorFrameId: id, dirtyRects: dirtyRects)
    }

    /// Clip before adding an extent. Saturation is necessary for untrusted
    /// producer coordinates. Shared 4:2:0 chroma requires aligned luma bounds.
    static func clamp(_ rect: SIMD4<UInt32>, width: UInt32, height: UInt32,
                      biplanar: Bool) -> SIMD4<UInt32>? {
        guard rect.x < width, rect.y < height, rect.z > 0, rect.w > 0 else { return nil }
        var x = rect.x, y = rect.y
        var right = x + min(width - x, rect.z)
        var bottom = y + min(height - y, rect.w)
        if biplanar {
            x &= ~1
            y &= ~1
            if right < width { right += right & 1 }
            if bottom < height { bottom += bottom & 1 }
        }
        return SIMD4(x, y, right - x, bottom - y)
    }
}

/// A complete byte frame plus owned metadata. Keeping the two together prevents
/// overwritten mailbox frames from leaking their rectangles into later pictures.
public struct DirtyByteFrame: Sendable, Equatable {
    public var frame: ByteFrame
    public var delta: ByteFrameDelta
    public var dirtyRects: [SIMD4<UInt32>]? { delta.dirtyRects }
    public var predecessorFrameId: UInt64? { delta.predecessorFrameId }

    public init(frame: ByteFrame, delta: ByteFrameDelta = .init()) {
        self.frame = frame
        self.delta = delta
    }

    public func withDirtyRects(_ rects: [SIMD4<UInt32>]) -> Self { withOptionalDirtyRects(rects) }
    public func withOptionalDirtyRects(_ rects: [SIMD4<UInt32>]?) -> Self {
        frame.withDelta(delta.withOptionalDirtyRects(rects))
    }
    public func withPredecessorFrameId(_ id: UInt64) -> Self { withOptionalPredecessorFrameId(id) }
    public func withOptionalPredecessorFrameId(_ id: UInt64?) -> Self {
        frame.withDelta(delta.withOptionalPredecessorFrameId(id))
    }
    public consuming func intoParts() -> (ByteFrame, ByteFrameDelta) { (frame, delta) }
}

public extension ByteFrame {
    func withDelta(_ delta: ByteFrameDelta) -> DirtyByteFrame { DirtyByteFrame(frame: self, delta: delta) }
    func withDirtyRects(_ rects: [SIMD4<UInt32>]) -> DirtyByteFrame { withOptionalDirtyRects(rects) }
    func withOptionalDirtyRects(_ rects: [SIMD4<UInt32>]?) -> DirtyByteFrame {
        withDelta(.init(dirtyRects: rects))
    }
    func withPredecessorFrameId(_ id: UInt64) -> DirtyByteFrame { withOptionalPredecessorFrameId(id) }
    func withOptionalPredecessorFrameId(_ id: UInt64?) -> DirtyByteFrame {
        withDelta(.init(predecessorFrameId: id))
    }
}
