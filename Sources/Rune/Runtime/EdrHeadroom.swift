// crates/rune/src/runtime/cx/edr_headroom.rs and window/displays/edr.rs

/// Multipliers relative to SDR white on the screen containing the window.
/// Available headroom changes with brightness and power policy.
public struct EdrHeadroom: Equatable, Sendable {
    public var current: Float
    public var potential: Float
    public var reference: Float?

    public static let sdr = EdrHeadroom(current: 1, potential: 1)

    public init(current: Float = 1, potential: Float = 1, reference: Float? = nil) {
        self.current = current.isFinite ? max(1, current) : 1
        self.potential = potential.isFinite ? max(self.current, potential) : self.current
        self.reference = reference.flatMap { $0.isFinite && $0 > 0 ? max(1, $0) : nil }
    }

    public var isHdrActive: Bool { current > 1 }
    public var isHdrCapable: Bool { potential > 1 }

    public func sanitized() -> Self {
        Self(current: current, potential: potential, reference: reference)
    }

    static func fromRawApple(current: Double, potential: Double?, reference: Double?) -> Self {
        Self(current: Float(current), potential: Float(potential ?? current), reference: reference.map(Float.init))
    }

    /// Prefer measured headroom. On a display reporting only luminance, an
    /// unknown HDR mode establishes capability without promising HDR output.
    static func fromDisplayHdrInfo(
        current: Float? = nil, potential: Float? = nil, reference: Float? = nil,
        highDynamicRange: Bool? = nil, maxNits: Float? = nil, sdrWhiteNits: Float? = nil
    ) -> Self? {
        if current != nil || potential != nil || reference != nil {
            return Self(current: current ?? 1, potential: potential ?? current ?? 1, reference: reference)
        }
        if highDynamicRange == false { return .sdr }
        guard let maxNits, let sdrWhiteNits, maxNits.isFinite, sdrWhiteNits.isFinite,
              maxNits > 0, sdrWhiteNits > 0 else { return nil }
        let ratio = maxNits / sdrWhiteNits
        return Self(current: highDynamicRange == true ? ratio : 1, potential: ratio)
    }
}

public typealias EdrHeadroomHandler<State> = (inout State, EdrHeadroom, inout Tx) -> Bool

final class EdrReadSignal {
    var value = EdrHeadroom.sdr
    let reads = ViewReadDependency()
}

extension Cx {
    /// Records a dependency only for the view, memo or region that reads it.
    public func edrHeadroom() -> EdrHeadroom {
        guard let signal = envState.edr else { return .sdr }
        signal.reads.record()
        return signal.value
    }
}

extension CompositorFrame {
    public func edrHeadroom() -> EdrHeadroom { runtime.edrHeadroom() }
}

enum EdrSample: Equatable {
    case noSurface
    case unverified
    case reported(EdrHeadroom)

    static func fromQuery(hasSurface: Bool, sample: EdrHeadroom?) -> Self {
        if let sample { return .reported(sample) }
        return hasSurface ? .unverified : .noSurface
    }

    var resolved: EdrHeadroom? {
        switch self {
        case .noSurface: nil
        case .unverified: .sdr
        case .reported(let value): value.sanitized()
        }
    }
}

enum EdrNotice: Equatable {
    case coalesced
    case unchanged
    case requestRedraw
    case silentUpdate(EdrHeadroom)
}

struct EdrWatch {
    private enum Phase { case clean, stale, frameArmed }
    private var phase = Phase.clean
    private(set) var last = EdrHeadroom.sdr

    var isStale: Bool { phase == .stale }
    var needsSample: Bool { phase != .clean }

    @discardableResult
    mutating func seed(_ initial: EdrHeadroom) -> Bool {
        let old = last
        last = initial.sanitized()
        phase = .clean
        return last != old
    }

    mutating func resetArmed() { phase = .stale }

    mutating func onNotification(wantsRedraw: Bool, peek: () -> EdrSample) -> EdrNotice {
        guard phase != .frameArmed else { return .coalesced }
        guard let next = peek().resolved else {
            phase = .stale
            return .unchanged
        }
        phase = .clean
        guard last != next else { return .unchanged }
        if wantsRedraw {
            phase = .frameArmed
            return .requestRedraw
        }
        last = next
        return .silentUpdate(next)
    }

    mutating func flushForFrame(_ sample: () -> EdrSample) -> EdrHeadroom? {
        guard needsSample else { return nil }
        guard let next = sample().resolved else {
            phase = .stale
            return nil
        }
        return seed(next) ? next : nil
    }
}

extension Runtime {
    public func edrHeadroom() -> EdrHeadroom { edrSignal.value }

    /// Supply headroom for a headless runtime or embedded renderer. Native host
    /// callbacks are delivered separately, just before the next frame.
    public func setEdrHeadroom(_ headroom: EdrHeadroom) {
        _ = syncEdrHeadroom(headroom)
    }

    @discardableResult
    func syncEdrHeadroom(_ headroom: EdrHeadroom) -> Bool {
        let clean = headroom.sanitized()
        guard edrSignal.value != clean else { return false }
        edrSignal.value = clean
        if edrSignal.reads.changed(in: memo) { markNeedsCommit() }
        return true
    }

    func seedEdr(_ sample: EdrSample) {
        let initial = sample.resolved ?? .sdr
        edrWatch.seed(initial)
        if sample == .noSurface { edrWatch.resetArmed() }
        syncEdrHeadroom(initial)
    }

    func noteEdrChange(_ sample: () -> EdrSample) {
        let redraw = onEdrHeadroom != nil || edrHasCompositor || edrSignal.reads.observed(in: memo)
        guard redraw || edrWideColor else { return }
        switch edrWatch.onNotification(wantsRedraw: redraw, peek: sample) {
        case .coalesced, .unchanged: break
        case .requestRedraw: waker.wake()
        case .silentUpdate(let value): syncEdrHeadroom(value)
        }
    }

    @discardableResult
    func flushEdr(at now: Double, sample: () -> EdrSample) -> Bool {
        guard let next = edrWatch.flushForFrame(sample) else { return false }
        deliverEdr(next, at: now)
        return true
    }

    func deliverEdr(_ value: EdrHeadroom, at now: Double) {
        guard syncEdrHeadroom(value), let handler = onEdrHeadroom else { return }
        let clean = edrHeadroom()
        _ = updateIf(at: now) { state, tx in handler(&state, clean, &tx) }
    }
}

#if os(macOS)
import AppKit

@MainActor protocol MacEdrTarget: AnyObject {
    func seedMacEdr(_ window: NSWindow)
    func noteMacEdrChange(_ window: NSWindow?)
    func flushMacEdr(_ window: NSWindow?, at now: Double)
}

extension Runtime: MacEdrTarget {
    @MainActor private static func sampleMacEdr(_ window: NSWindow?, initial: Bool = false) -> EdrSample {
        let screen = window?.screen ?? (initial ? NSScreen.main ?? NSScreen.screens.first : nil)
        guard let screen else { return window == nil ? .noSurface : .unverified }
        return .reported(.fromRawApple(
            current: Double(screen.maximumExtendedDynamicRangeColorComponentValue),
            potential: Double(screen.maximumPotentialExtendedDynamicRangeColorComponentValue),
            reference: Double(screen.maximumReferenceExtendedDynamicRangeColorComponentValue)
        ))
    }

    @MainActor func seedMacEdr(_ window: NSWindow) {
        seedEdr(Self.sampleMacEdr(window, initial: true))
    }

    @MainActor func noteMacEdrChange(_ window: NSWindow?) {
        noteEdrChange { Self.sampleMacEdr(window) }
    }

    @MainActor func flushMacEdr(_ window: NSWindow?, at now: Double) {
        guard edrWatch.needsSample else { return }
        flushEdr(at: now) { Self.sampleMacEdr(window) }
    }
}
#endif
