import Foundation

public let LOW_FILL_RATE_UMA_GATE_MIN_BYTES: UInt64 = 4 << 20

/// Only pre-Xe integrated display engines use the lower threshold.
/// The PCI identifier is authoritative even when the branded name
/// matches a model from a different generation.
public func isIntelPreXeIntegratedDeviceID(_ id: UInt32) -> Bool {
    switch id {
    case 0x0400...0x04ff, 0x0a00...0x0aff, 0x0c00...0x0cff, 0x0d00...0x0dff,
         0x1600...0x163f, 0x22b0...0x22b3, 0x1900...0x193f, 0x1a84...0x1a85,
         0x5a84...0x5a85, 0x5900...0x593f, 0x87c0, 0x87ca, 0x3184...0x3185,
         0x3e90...0x3ebf, 0x9b21...0x9bff, 0x8a50...0x8a7f, 0x4541...0x457f,
         0x4e51...0x4e7f:
        return true
    default:
        return false
    }
}

private func preXeIntelName(_ name: String) -> Bool {
    let lower = name.lowercased()
    if lower.contains("arc") || lower.contains("xe") { return false }
    if lower.contains("iris") { return true }
    var text = lower[...]
    while let hit = text.range(of: "hd graphics") {
        if hit.lowerBound == lower.startIndex { return true }
        let prefix = lower[lower.index(before: hit.lowerBound)]
        if !prefix.isASCII || !(prefix.isLetter || prefix.isNumber) { return true }
        text = lower[hit.upperBound...]
    }
    guard let uhd = lower.range(of: "uhd graphics") else { return false }
    let word = lower[uhd.upperBound...].drop(while: { $0.isWhitespace })
        .prefix(while: { $0.isASCII && ($0.isLetter || $0.isNumber) })
    let digits = word.first == "p" ? word.dropFirst() : word
    guard let model = UInt32(digits) else { return false }
    return (600...699).contains(model)
}

public func isLowFillRateUma(_ adapter: GpuFallbackCandidate) -> Bool {
    if adapter.deviceType == .cpu { return true }
    if adapter.vendor == 0x1414, adapter.device == 0x008c, adapter.backend.lowercased() == "dx12" {
        return true
    }
    guard adapter.vendor == GpuPresentPolicy.intelVendorID, adapter.deviceType == .integratedGpu else {
        return false
    }
    if adapter.device != 0 { return isIntelPreXeIntegratedDeviceID(adapter.device) }
    return preXeIntelName(adapter.name)
}

extension RetainedDamagePolicy {
    #if (canImport(Metal) && arch(arm64)) || os(WASI)
    static let appleTileRenderer = true
    #else
    static let appleTileRenderer = false
    #endif
    static let retainedMaxBytes: UInt64 = 32 << 20
    static let largeTargetBytes: UInt64 = 8 << 20
    static let smallAreaFrames = 8
    static let behindFrames = 16
    public static let activeTrimMaxAge: Duration = .seconds(4)
    public static let unfocusedReleaseAfter: Duration = .seconds(2)

    #if os(Android)
    static let android = true
    #else
    static let android = false
    #endif

    public static var platformDefault: Self {
        appleTileRenderer ? .appleTbdr : android ? .mobileTbdr : .standard
    }

    public static func forAdapter(_ adapter: GpuFallbackCandidate?) -> Self {
        guard let adapter else { return platformDefault }
        return forAdapterInfo(adapter)
    }

    public static func forAdapterInfo(_ info: GpuFallbackCandidate) -> Self {
        forAdapterInfoWith(info, useAppleTbdr: appleTileRenderer, isAndroid: android)
    }

    public static func forAdapterInfoWith(_ info: GpuFallbackCandidate, useAppleTbdr: Bool) -> Self {
        forAdapterInfoWith(info, useAppleTbdr: useAppleTbdr, isAndroid: android)
    }

    public static func forAdapterInfoWith(
        _ info: GpuFallbackCandidate, useAppleTbdr: Bool, isAndroid: Bool
    ) -> Self {
        if useAppleTbdr { return .appleTbdr }
        let mobileBackend = ["vulkan", "gl", "gles", "opengl", "opengles"].contains(info.backend.lowercased())
        if isAndroid || (mobileBackend && GpuPresentPolicy.isMobileGpu(info)) { return .mobileTbdr }
        return isLowFillRateUma(info) ? .lowFillRateUma : .standard
    }

    var isTileBased: Bool { self == .appleTbdr || self == .mobileTbdr }

    func gates(bytes: UInt64) -> Bool { isTileBased && bytes > Self.largeTargetBytes }

    public func shortensBehindReleaseFor(_ size: (UInt32, UInt32), format: GpuTextureFormat) -> Bool {
        let bytes = RetainedDamageSpec.logicalBytesFor(size, bytesPerPixel: format.blockCopySize() ?? 4)
        return self == .lowFillRateUma ? bytes >= LOW_FILL_RATE_UMA_GATE_MIN_BYTES : gates(bytes: bytes)
    }

    public func gatesTargetFor(_ size: (UInt32, UInt32), format: GpuTextureFormat) -> Bool {
        gates(bytes: RetainedDamageSpec.logicalBytesFor(size, bytesPerPixel: format.blockCopySize() ?? 4))
    }

    public func exceedsCapFor(_ size: (UInt32, UInt32), format: GpuTextureFormat) -> Bool {
        isTileBased && RetainedDamageSpec.logicalBytesFor(size,
            bytesPerPixel: format.blockCopySize() ?? 4) > Self.retainedMaxBytes
    }

    public func rejectReason(exceededCap: Bool) -> String {
        switch self {
        case .standard: "damage gate"
        case .appleTbdr: exceededCap ? "apple tbdr size" : "apple tbdr area"
        case .mobileTbdr: exceededCap ? "mobile tbdr size" : "mobile tbdr area"
        case .lowFillRateUma: "low fill rate uma area"
        }
    }

    static func restoreViaCopy(copyDestination: Bool, metal: Bool) -> Bool {
        copyDestination && !metal
    }

    /// A zero-alpha clear is supported only when all color channels are zero.
    public static func validateArm(clearColor: SIMD4<Float>, width: Int, height: Int) -> String? {
        guard supportsDamageClear(clearColor) else { return "clear" }
        return width > 0 && height > 0 ? nil : "size"
    }

    static func armedPixels(_ rects: [SIMD4<UInt32>], size: SIMD2<UInt32>) -> UInt64 {
        var sum: UInt64 = 0
        for r in rects.prefix(maxRects) {
            let w = min(r.z, size.x - min(r.x, size.x))
            let h = min(r.w, size.y - min(r.y, size.y))
            let (next, overflow) = sum.addingReportingOverflow(UInt64(w) * UInt64(h))
            if overflow { return .max }
            sum = next
        }
        return sum
    }
}

struct RetainedDamageSpec: Sendable, Equatable {
    var size: SIMD2<UInt32>
    var format: UInt64
    var viewFormat: UInt64
    var bytesPerPixel: UInt32
    var needsBlit: Bool

    var logicalBytes: UInt64 {
        Self.logicalBytesFor((size.x, size.y), bytesPerPixel: bytesPerPixel)
    }

    func smallArea(_ pixels: UInt64) -> Bool {
        pixels > 0 && pixels <= UInt64(size.x) * UInt64(size.y) / 5
    }

    func sameGeometry(_ other: Self) -> Bool {
        size == other.size && format == other.format && viewFormat == other.viewFormat &&
            bytesPerPixel == other.bytesPerPixel
    }

    func canRestore(_ other: Self) -> Bool {
        sameGeometry(other) && (needsBlit || !other.needsBlit)
    }
}

/// Separates target-allocation decisions from native resource ownership.
/// Only successful draws count toward priming a target. Re-arming before
/// submission and disarming do not count as a displayed frame.
enum RetainedDamageState: Equatable, Sendable {
    typealias Policy = RetainedDamagePolicy
    case cold
    case coldUnfocused(since: ContinuousClock.Instant)
    case gated(RetainedDamageSpec, streak: Int, armed: Bool)
    case priming(RetainedDamageSpec)
    case primed(RetainedDamageSpec)
    case behind(RetainedDamageSpec, frames: Int, sincePartial: Int, behindSince: ContinuousClock.Instant,
                lastPartialAt: ContinuousClock.Instant, unfocusedSince: ContinuousClock.Instant? = nil)
    case current(RetainedDamageSpec, sincePartial: Int, lastPartialAt: ContinuousClock.Instant = .now,
                 unfocusedSince: ContinuousClock.Instant? = nil)

    enum Event: Equatable, Sendable {
        case arm(RetainedDamageSpec, pixels: UInt64)
        case armScroll(RetainedDamageSpec)
        case windowFocus(Bool)
        case begin
        case finish(partial: Bool)
        case missed
        case idleTrim
        case activeTrim
        case release
    }

    enum Effect: Equatable, Sendable { case none, primeDirect, allocate, reuse }

    var allocated: RetainedDamageSpec? {
        switch self {
        case let .current(spec, _, _, _), let .behind(spec, _, _, _, _, _): return spec
        default: return nil
        }
    }

    var priming: RetainedDamageSpec? {
        switch self {
        case let .priming(spec), let .gated(spec, _, true): return spec
        default: return nil
        }
    }

    var framesSincePartial: Int? {
        switch self {
        case let .current(_, count, _, _), let .behind(_, _, count, _, _, _): return count
        default: return nil
        }
    }

    var unfocusedSince: ContinuousClock.Instant? {
        switch self {
        case let .coldUnfocused(since): return since
        case let .current(_, _, _, since), let .behind(_, _, _, _, _, since): return since
        default: return nil
        }
    }

    func sustainedUnfocus(at now: @autoclosure () -> ContinuousClock.Instant = .now) -> Bool {
        guard let since = unfocusedSince else { return false }
        return since.duration(to: now()) >= Policy.unfocusedReleaseAfter
    }

    private mutating func release() {
        if let since = unfocusedSince { self = .coldUnfocused(since: since) }
        else { self = .cold }
    }

    mutating func install(_ spec: RetainedDamageSpec, now: ContinuousClock.Instant = .now) {
        self = .behind(spec, frames: 0, sincePartial: 0, behindSince: now, lastPartialAt: now, unfocusedSince: unfocusedSince)
    }

    private func aged(_ frames: Int) -> Int { frames == .max ? .max : frames + 1 }

    @discardableResult
    mutating func step(_ event: Event, apple: Bool = RetainedDamagePolicy.appleTileRenderer) -> Effect {
        step(event, policy: apple ? .appleTbdr : .standard)
    }

    @discardableResult
    mutating func step(_ event: Event, policy: RetainedDamagePolicy,
                       now: @autoclosure () -> ContinuousClock.Instant = .now) -> Effect {
        switch event {
        case let .windowFocus(focused):
            let since = focused ? nil : (unfocusedSince ?? now())
            switch self {
            case let .current(spec, age, last, _):
                self = .current(spec, sincePartial: age, lastPartialAt: last, unfocusedSince: since)
            case let .behind(spec, frames, age, stale, last, _):
                self = .behind(spec, frames: frames, sincePartial: age, behindSince: stale,
                               lastPartialAt: last, unfocusedSince: since)
            case .coldUnfocused where focused: self = .cold
            default:
                if let since { self = .coldUnfocused(since: since) }
            }
            if !focused && sustainedUnfocus(at: now()) { release() }

        case let .arm(spec, _), let .armScroll(spec):
            if case .coldUnfocused = self { return .none }
            if unfocusedSince != nil && (sustainedUnfocus(at: now()) || allocated?.canRestore(spec) != true) {
                release()
                return .none
            }
            let gated: Bool, pixels: UInt64
            if case let .arm(_, area) = event {
                gated = policy.gates(bytes: spec.logicalBytes)
                pixels = area
            } else {
                // A validated scroll copy keeps ordinary two-frame priming.
                gated = false
                pixels = 0
            }
            if policy.isTileBased && spec.logicalBytes > Policy.retainedMaxBytes {
                release()
                return .none
            }
            if gated && !spec.smallArea(pixels) {
                if allocated?.canRestore(spec) != true { release() }
                return .none
            }
            if let old = allocated {
                if old.canRestore(spec) { return .reuse }
                if old.sameGeometry(spec) {
                    self = gated ? .gated(spec, streak: Policy.smallAreaFrames, armed: false) : .primed(spec)
                    return .allocate
                }
            }
            if gated {
                if case let .gated(old, streak, armed) = self, old == spec {
                    if !armed && streak >= Policy.smallAreaFrames { return .allocate }
                    self = .gated(spec, streak: streak, armed: true)
                } else {
                    self = .gated(spec, streak: 0, armed: true)
                }
            } else {
                if case let .primed(previous) = self, previous == spec { return .allocate }
                self = .priming(spec)
            }
            return .primeDirect

        case .begin:
            if case let .current(spec, age, last, focus) = self {
                self = .behind(spec, frames: 0, sincePartial: age, behindSince: now(),
                               lastPartialAt: last, unfocusedSince: focus)
            }

        case let .finish(partial):
            switch self {
            case let .gated(spec, streak, true): self = .gated(spec, streak: aged(streak), armed: false)
            case let .priming(spec): self = .primed(spec)
            case let .behind(spec, _, age, _, last, focus):
                self = .current(spec, sincePartial: partial ? 0 : aged(age), lastPartialAt: partial ? now() : last,
                                unfocusedSince: focus)
            default: break
            }

        case .missed:
            if sustainedUnfocus(at: now()) {
                release()
                return .none
            }
            switch self {
            case let .current(spec, age, last, focus):
                self = .behind(spec, frames: 1, sincePartial: aged(age), behindSince: now(),
                               lastPartialAt: last, unfocusedSince: focus)
            case let .behind(spec, frames, age, since, last, focus):
                if aged(frames) >= Policy.behindFrames { release() }
                else {
                    self = .behind(spec, frames: aged(frames), sincePartial: aged(age),
                                   behindSince: since, lastPartialAt: last, unfocusedSince: focus)
                }
            default: release()
            }

        case .release, .idleTrim: release()
        case .activeTrim:
            let t = now()
            if sustainedUnfocus(at: t) || (framesSincePartial ?? 0) >= Policy.behindFrames {
                release()
                return .none
            }
            switch self {
            case let .behind(_, _, _, since, last, _):
                if since.duration(to: t) >= Policy.activeTrimMaxAge || last.duration(to: t) >= Policy.activeTrimMaxAge {
                    release()
                }
            case let .current(_, _, last, _):
                if last.duration(to: t) >= Policy.activeTrimMaxAge { release() }
            default: break
            }
        }
        return .none
    }
}


/// Which path actually restored the retained scene into a destination.
/// A direct full redraw has no restore operation.
enum DamageRestorePath: Sendable, Equatable { case copy, blit }

/// GL keeps a linear color target for presentation even when a retained
/// replay would be too expensive. Track replay eligibility independently
/// from that mandatory texture and count only completed direct frames.
struct RetainedReplayGate {
    var policy = RetainedDamagePolicy.standard
    private(set) var state = RetainedDamageState.cold

    mutating func reset() {
        state.step(.release, policy: policy)
    }

    mutating func arm(size: SIMD2<UInt32>, srgbBlend: Bool, edges: [SIMD4<Int32>], scroll: Bool = false) -> Bool {
        guard policy.isTileBased else { return true }
        let spec = RetainedDamageSpec(size: size, format: 0, viewFormat: srgbBlend ? 1 : 0,
                                      bytesPerPixel: 4, needsBlit: false)
        guard policy.gates(bytes: spec.logicalBytes) else {
            reset()
            return true
        }
        guard !edges.isEmpty else { return false }
        var area: UInt64 = 0
        for rect in edges.prefix(RetainedDamagePolicy.maxRects) {
            let w = Int64(min(size.x, UInt32(clamping: rect.z))) - Int64(max(0, rect.x))
            let h = Int64(min(size.y, UInt32(clamping: rect.w))) - Int64(max(0, rect.y))
            guard w > 0, h > 0 else { continue }
            let (sum, overflow) = area.addingReportingOverflow(UInt64(w * h))
            area = overflow ? .max : sum
        }
        switch state.step(scroll ? .armScroll(spec) : .arm(spec, pixels: area), policy: policy) {
        case .none, .primeDirect: return false
        case .allocate:
            state.install(spec)
            return true
        case .reuse: return true
        }
    }

    mutating func finish(success: Bool, partial: Bool) {
        guard policy.isTileBased else { return }
        if !success { reset(); return }
        if state.priming != nil {
            state.step(.finish(partial: false), policy: policy)
        } else if partial {
            state.step(.begin, policy: policy)
            state.step(.finish(partial: true), policy: policy)
        } else {
            state.step(.missed, policy: policy)
        }
    }
}
