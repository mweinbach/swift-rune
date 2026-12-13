// A compositor that delegates drawing can still be called every turn. Its
// presence alone says nothing about which pixels it owns on this frame.
enum CompositorActivity: Equatable, Sendable {
    case absent, delegated, partial, whole

    var active: Bool { self == .partial || self == .whole }
    var wholeReason: String? { self == .whole ? "compositor" : nil }

    /// nil preserves the ordinary UI damage path, including scroll copies.
    var damageOverride: Bool? { active ? self == .partial : nil }

    /// Use the same decision for drawing and inspection. In particular a
    /// delegating compositor can leave the retained frame unchanged.
    func presentedDamage(_ rects: @autoclosure () -> [SIMD4<UInt32>]?) -> [SIMD4<UInt32>]? {
        self == .whole ? nil : rects()
    }

    /// An effect or owned draw can touch pixels outside the UI damage. Drop
    /// the swapchain history until ordinary UI draws reseed every buffer.
    func copyTarget(_ target: CopyRingTarget) -> CopyRingTarget {
        active ? .nonPreserving : target
    }
}

extension RenderFrame {
    var hasCompositorMarkers: Bool {
        marks.contains(where: { $0 != 0 }) || instances.contains(where: { $0.params.y == KIND_EFFECT })
    }

    func compositorActivity<State>(_ compositor: AnyCompositor<State>?) -> CompositorActivity {
        guard let compositor else { return .absent }
        guard compositor.drawsOwnContent || hasCompositorMarkers else { return .delegated }
        return compositor.partialFrames ? .partial : .whole
    }
}

/// The upload belongs to one frame, one target and one instance shadow.
/// Every probe consumes the receipt, including a probe that misses.
struct DefaultUIPrepared: Sendable {
    enum Result: Equatable { case notPrepared, targetMismatch, uploadChanged, ready }
    private struct Receipt: Sendable {
        var sequence: UInt64
        var viewport: SIMD2<Int>
        var clear: SIMD4<Float>
        var fade: SIMD2<Float>
        var srgb: Bool
        var paint: UInt64
        var count: Int
    }
    private var receipt: Receipt?
    var isPrepared: Bool { receipt != nil }

    mutating func latch(sequence: UInt64, viewport: SIMD2<Int>, frame: RenderFrame, paint: UInt64) {
        receipt = Receipt(sequence: sequence, viewport: viewport, clear: frame.clearColor,
                          fade: frame.fadeStops, srgb: frame.srgbBlend, paint: paint,
                          count: frame.instances.count)
    }

    mutating func clear() { receipt = nil }

    mutating func take(sequence: UInt64, viewport: SIMD2<Int>, frame: RenderFrame,
                       paint: UInt64?, shadowMatches: Bool) -> Result {
        guard let held = receipt else { return .notPrepared }
        receipt = nil
        guard held.viewport == viewport, held.clear == frame.clearColor else { return .targetMismatch }
        guard held.sequence == sequence, held.fade == frame.fadeStops, held.srgb == frame.srgbBlend,
              held.paint == paint, held.count == frame.instances.count, shadowMatches else { return .uploadChanged }
        return .ready
    }
}
