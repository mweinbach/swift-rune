import Foundation

/// One physical drawable and its logical viewport. Window systems can
/// report a zero size during minimization or a wrapped negative extent
/// during resize. Keep both dimensions of the last working configuration
/// together until a valid extent arrives.
struct WindowDrawableExtent: Sendable {
    let pixels: (UInt32, UInt32)
    let logical: Vec2
    let scale: Float
    let occluded: Bool

    init(logical requested: Vec2, scale: Float, measured: (UInt32, UInt32)? = nil,
         current: (UInt32, UInt32)? = nil, maxDim: UInt32 = WindowDrawableSize.cpuMaxSurfaceDim) {
        let scale = scale.isFinite && scale >= 0.5 ? scale : 1
        func physical(_ side: Float) -> UInt32 {
            let value = (side * scale).rounded()
            guard value > 0 else { return 0 }
            return value >= Float(UInt32.max) ? UInt32.max : UInt32(value)
        }
        let expected = (physical(requested.x), physical(requested.y))
        let reported = measured ?? expected
        let pixels = WindowDrawableSize.clamp(current: current, reported: reported, maxDim: maxDim)
        self.pixels = pixels
        self.scale = scale
        self.occluded = reported.0 == 0 || reported.1 == 0
        self.logical = pixels == expected && requested.x.isFinite && requested.y.isFinite
            ? requested : Vec2(Float(pixels.0) / scale, Float(pixels.1) / scale)
    }
}

#if os(macOS)
import AppKit

extension WindowDrawableExtent {
    @MainActor
    init(view: NSView, renderer: MetalRenderer?, current: (UInt32, UInt32)?) {
        let backing = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        self.init(logical: Vec2(Float(view.bounds.width), Float(view.bounds.height)), scale: Float(backing),
                  current: current, maxDim: renderer.map { GpuDeviceLimits.metalTextureDimension($0.device) }
                      ?? WindowDrawableSize.cpuMaxSurfaceDim)
    }

    var layerSize: CGSize { CGSize(width: CGFloat(pixels.0), height: CGFloat(pixels.1)) }
    var launchSize: SIMD2<Int> { occluded ? .zero : SIMD2(Int(pixels.0), Int(pixels.1)) }
}
#endif

/// A window owns its live generation. The process-wide counter prevents
/// pointer or window ID reuse from reviving an old presentation receipt.
private final class SurfaceGenerations: @unchecked Sendable {
    static let shared = SurfaceGenerations()
    private let lock = NSLock()
    private var serial: UInt64 = 0

    func next() -> UInt64 {
        lock.withLock {
            serial = max(1, serial &+ 1)
            return serial
        }
    }
}

/// SDL and WGL own the physical drawable. Only the last requested extent
/// and format in a batch should be installed when that drawable is used.
struct PendingSurfaceResize<Value: Equatable & Sendable>: Equatable, Sendable {
    private var target: Value?
    var isPending: Bool { target != nil }

    func effective(_ configured: Value?) -> Value? { target ?? configured }

    @discardableResult
    mutating func stage(configured: Value?, next: Value) -> Bool {
        let changed = next != effective(configured)
        target = next == configured ? nil : next
        return changed
    }

    mutating func take() -> Value? {
        defer { clear() }
        return target
    }

    mutating func clear() { target = nil }
}

struct WindowSurfaceGeneration: Equatable, Sendable {
    private struct Configuration: Equatable, Sendable {
        var width: Int
        var height: Int
        var srgb: Bool
        var epoch: UInt64
    }
    private var configured: Configuration?
    var drawableSize: (UInt32, UInt32)? {
        configured.map { (UInt32(clamping: $0.width), UInt32(clamping: $0.height)) }
    }
    private var pending = PendingSurfaceResize<Configuration>()
    private var pendingGeneration: UInt64 = 0
    private(set) var generation: UInt64 = 0

    /// SDL and WGL expose a candidate drawable extent before swap and
    /// confirm it on the first successful presentation. Stage its identity
    /// early so an unchanged-frame check can never skip that first swap.
    mutating func stage(width: Int, height: Int, srgb: Bool,
                        epoch: UInt64 = 0, recreated: Bool = false) -> UInt64 {
        guard width > 0, height > 0 else { failed(); return 0 }
        let next = Configuration(width: width, height: height, srgb: srgb, epoch: epoch)
        let changed = pending.stage(configured: recreated ? nil : configured, next: next)
        guard pending.isPending else { return generation }
        if recreated || changed {
            pendingGeneration = SurfaceGenerations.shared.next()
        }
        return pendingGeneration
    }

    @discardableResult
    mutating func presented() -> Bool {
        guard let next = pending.take() else { return false }
        configured = next
        generation = pendingGeneration
        return true
    }

    mutating func failed() { pending.clear() }
    mutating func invalidate() { self = Self() }
}

extension SurfaceConfigureError {
    /// Condense a backend's multiline error tree while retaining the exact
    /// drawable, format, alpha and presentation context of the failure.
    static func diagnostic(_ text: String, width: UInt32, height: UInt32,
                           format: String, alpha: String, present: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let detail = lines.filter { !$0.isEmpty && $0 != "Caused by:" }.joined(separator: ": ")
        return "\(detail) (\(width)x\(height), \(format), \(alpha), \(present))"
    }
}
