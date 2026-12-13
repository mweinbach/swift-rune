/// Win32 child placement is in physical pixels. Round both edges before
/// computing the inner offset to keep fractional adjacent slots seamless.
struct NativePhysicalRect: Equatable {
    let x: Int32, y: Int32, width: Int32, height: Int32

    init(_ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: SIMD4<Float>) {
        func sanitize(_ v: Float) -> Float {
            v.isFinite ? min(1_000_000, max(-1_000_000, v)) : 0
        }
        let left = sanitize(rect.x)
        let top = sanitize(rect.y)
        let right = sanitize(left + max(0, sanitize(rect.z)))
        let bottom = sanitize(top + max(0, sanitize(rect.w)))
        x = Int32(left.rounded())
        y = Int32(top.rounded())
        width = max(0, Int32(right.rounded()) - x)
        height = max(0, Int32(bottom.rounded()) - y)
    }

    var isEmpty: Bool { width <= 0 || height <= 0 }

    func region(radius: Float) -> NativeRoundRegion? {
        guard !isEmpty, radius.isFinite, radius > 0 else { return nil }
        let side = min(width, height)
        let ellipse = Int32(clamping: Int64(min(Float(side), (min(radius, Float(side) * 0.5) * 2).rounded())))
        guard ellipse > 0 else { return nil }
        return NativeRoundRegion(right: width == .max ? width : width + 1,
                                 bottom: height == .max ? height : height + 1, ellipse: ellipse)
    }
}

struct NativeRoundRegion: Equatable {
    let right, bottom, ellipse: Int32
}

struct WindowsNativeViewState: Equatable {
    let viewId: NativeViewId
    let clip: NativePhysicalRect
    let inner: NativePhysicalRect
    let region: NativeRoundRegion?
    let hitEnabled: Bool

    init?(_ draw: NativeViewDraw) {
        let full = NativePhysicalRect(draw.rect)
        clip = draw.clip.map(NativePhysicalRect.init) ?? full
        guard !full.isEmpty, !clip.isEmpty else { return nil }
        inner = NativePhysicalRect(full.x - clip.x, full.y - clip.y, full.width, full.height)
        viewId = draw.viewId
        region = inner.region(radius: draw.radius)
        hitEnabled = !draw.inert
    }

    struct Changes: Equatable {
        let show, clip, inner, region, hit, wentInert: Bool
    }

    func changes(since previous: Self?) -> Changes {
        Changes(show: previous == nil, clip: previous?.clip != clip, inner: previous?.inner != inner,
                region: previous == nil || previous?.region != region, hit: previous?.hitEnabled != hitEnabled,
                wentInert: previous?.hitEnabled == true && !hitEnabled)
    }
}

/// Each draw contributes at most one visible placement. An empty last
/// placement withdraws a slot, even if an earlier duplicate was visible.
struct WindowsNativeViewPlan {
    var placements: [(index: Int, state: WindowsNativeViewState)]
    var hidden: [NativeViewId]

    init(previous: [WindowsNativeViewState], draws: [NativeViewDraw]) {
        placements = NativeViewDraw.lastIndices(draws).compactMap { index in
            WindowsNativeViewState(draws[index]).map { (index, $0) }
        }
        let ids = Set(placements.map { $0.state.viewId })
        hidden = previous.compactMap { ids.contains($0.viewId) ? nil : $0.viewId }
    }

    func matches(_ previous: [WindowsNativeViewState]) -> Bool {
        previous.count == placements.count && zip(previous, placements).allSatisfy { $0 == $1.state }
    }

    /// Control windows created by other facilities may lie between our clips.
    /// Leave their z order alone when the relative paint order already matches.
    static func needsReorder(topToBottom: [UInt], bottomToTop: [UInt]) -> Bool {
        guard bottomToTop.count > 1 else { return false }
        var remaining = bottomToTop.endIndex
        for value in topToBottom where remaining > 0 {
            if bottomToTop[remaining - 1] == value { remaining -= 1 }
        }
        return remaining != 0
    }
}
