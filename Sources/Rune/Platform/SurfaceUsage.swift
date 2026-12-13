/// Native surface operations needed by the current presentation path.
struct SurfaceUsage: OptionSet, Sendable {
    let rawValue: UInt8
    static let renderAttachment = Self(rawValue: 1 << 0)
    static let copySource = Self(rawValue: 1 << 1)
    static let copyDestination = Self(rawValue: 1 << 2)
    static let textureBinding = Self(rawValue: 1 << 3)
}

func initialSurfaceUsage(capabilities: SurfaceUsage, metal: Bool) -> SurfaceUsage {
    if metal { return .renderAttachment }
    return capabilities.intersection([.copySource, .copyDestination]).union(.renderAttachment)
}

/// Match the pyramid's sampling margin even when the blur's rectangle is
/// just outside the drawable. Its outer taps may still read the viewport.
public func backdropBlurVisible(_ instance: RenderInstance, viewport: SIMD2<UInt32>) -> Bool {
    let rect = instance.rect, sigma = instance.params.x
    guard sigma.isFinite && rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.w.isFinite else {
        return false
    }
    let n = BackdropBlurSchedule.levels(sigma: sigma).count
    let reach = min(max(0, sigma), BackdropBlurSchedule.sigmas[n]) * 3 + 2
    return min(rect.x + rect.z + reach, Float(viewport.x)) > max(rect.x - reach, 0)
        && min(rect.y + rect.w + reach, Float(viewport.y)) > max(rect.y - reach, 0)
}

func instancesNeedBackdropCopy(_ instances: [RenderInstance], viewport: SIMD2<UInt32>,
                               hasCompositor: Bool) -> Bool {
    for instance in instances {
        switch instance.params.y {
        case KIND_BACKDROP_BLUR:
            if backdropBlurVisible(instance, viewport: viewport) { return true }
        case KIND_EFFECT where hasCompositor && instance.params.x != 0:
            return true
        default:
            break
        }
    }
    return false
}

func frameNeedsDrawableCopySrc(_ instances: [RenderInstance], viewport: SIMD2<UInt32>,
                               hasCompositor: Bool, hasPendingCaptures: Bool, hasAlphaPass: Bool) -> Bool {
    guard !hasAlphaPass else { return false }
    return hasPendingCaptures || instancesNeedBackdropCopy(instances, viewport: viewport, hasCompositor: hasCompositor)
}

enum MetalCopySrcEvent: Equatable, Sendable {
    case preAcquire(needed: Bool)
    case postStep(needed: Bool)
    case framePresented(used: Bool)
    case copySrcUnsupported
    case configureFailed(hasCopySrc: Bool)
    case reset
}

enum MetalCopySrcEffect: Equatable, Sendable {
    case enableCopySrc, disableCopySrc
}

/// Count only successful presentations towards a downgrade. Reconfigure
/// before acquisition so a frame never changes its own drawable's usage.
enum MetalCopySrc: Equatable, Sendable {
    case framebufferOnly
    case active
    case cooldown(idleFrames: Int)
    case pendingDowngrade
    case unsupported

    static let idleFrames = 60

    var needsPreAcquireCheck: Bool { self == .framebufferOnly || self == .pendingDowngrade }
    var needsPostStepCheck: Bool { self == .framebufferOnly }
    var tracksPresented: Bool {
        if case .cooldown = self { return true }
        return self == .active
    }
    var hasCopySrc: Bool { tracksPresented || self == .pendingDowngrade }
    var usage: SurfaceUsage { hasCopySrc ? [.renderAttachment, .copySource] : .renderAttachment }

    @discardableResult
    mutating func step(_ event: MetalCopySrcEvent) -> MetalCopySrcEffect? {
        switch (self, event) {
        case (.framebufferOnly, .preAcquire(true)), (.framebufferOnly, .postStep(true)):
            self = .active
            return .enableCopySrc
        case (.pendingDowngrade, .preAcquire(false)):
            self = .framebufferOnly
            return .disableCopySrc
        case (.cooldown, .preAcquire(true)), (.cooldown, .postStep(true)),
             (.pendingDowngrade, .preAcquire(true)), (.pendingDowngrade, .postStep(true)),
             (.active, .framePresented(true)), (.cooldown, .framePresented(true)),
             (.pendingDowngrade, .framePresented(true)):
            self = .active
        case (.active, .framePresented(false)):
            self = .cooldown(idleFrames: 1)
        case (.cooldown(let idle), .framePresented(false)):
            self = idle >= Self.idleFrames - 1 ? .pendingDowngrade : .cooldown(idleFrames: idle + 1)
        case (_, .copySrcUnsupported):
            self = .unsupported
        case (_, .configureFailed(let hasCopySrc)):
            self = hasCopySrc ? .active : .framebufferOnly
        case (_, .reset):
            self = .framebufferOnly
        default:
            break
        }
        return nil
    }

    mutating func notePresented(used: Bool) { step(.framePresented(used: used)) }
    mutating func reset() { step(.reset) }

    /// A failed reconfiguration leaves the previous configuration usable.
    /// Query capabilities lazily only when enabling drawable reads.
    @discardableResult
    mutating func apply(_ effect: MetalCopySrcEffect, usage: inout SurfaceUsage,
                        supported: () -> SurfaceUsage, configure: (SurfaceUsage) throws -> Void) rethrows -> Bool {
        var next = SurfaceUsage.renderAttachment
        if effect == .enableCopySrc {
            let caps = supported()
            guard caps.contains(.copySource) else {
                step(.copySrcUnsupported)
                return false
            }
            next.formUnion(caps.intersection([.copySource, .textureBinding]))
        }
        guard next != usage else { return false }
        do {
            try configure(next)
            usage = next
            return true
        } catch {
            step(.configureFailed(hasCopySrc: usage.contains(.copySource)))
            throw error
        }
    }
}

#if canImport(Metal) && canImport(QuartzCore)
import Metal
import QuartzCore

struct DrawableReadDemand: Sendable {
    let hasCompositor: Bool
    let customTarget: Bool
    let hasPendingCaptures: Bool

    init<State>(_ runtime: Runtime<State>, compositor: AnyCompositor<State>?) {
        hasCompositor = compositor != nil
        customTarget = compositor?.drawsOwnContent == true || compositor?.features.contains(.requiresMetal) == true
        hasPendingCaptures = runtime.hasPendingFrameCaptures
    }
}

/// Swift hosts evaluate the scene before acquiring a drawable, so the
/// capture queue and the final instance stream can be checked together.
@MainActor
struct MetalDrawableUsage {
    private var state = MetalCopySrc.framebufferOnly
    private var usage = initialSurfaceUsage(capabilities: [], metal: true)
    private var needed = false

    private func needsRead(_ frame: RenderFrame, demand: DrawableReadDemand?) -> Bool {
        let viewport = SIMD2(UInt32(clamping: frame.width), UInt32(clamping: frame.height))
        // Swift exposes the Metal target texture to custom compositors. A
        // compositor drawing its own pass can sample it outside an effect.
        return demand?.customTarget == true || frameNeedsDrawableCopySrc(frame.instances, viewport: viewport,
            hasCompositor: demand?.hasCompositor == true, hasPendingCaptures: demand?.hasPendingCaptures == true,
            hasAlphaPass: false)
    }

    /// Check a late producer latch without editing a layer that still owns
    /// a drawable. The real configuration change happens after release.
    mutating func needsReacquire(_ frame: RenderFrame, demand: DrawableReadDemand?) -> Bool {
        needed = needsRead(frame, demand: demand)
        return state.needsPostStepCheck && needed
    }

    @discardableResult
    mutating func prepare(_ frame: RenderFrame, layer: CAMetalLayer, demand: DrawableReadDemand?) -> Bool {
        needed = needsRead(frame, demand: demand)
        if let effect = state.step(.preAcquire(needed: needed)) {
            state.apply(effect, usage: &usage, supported: { [.copySource, .textureBinding] }) { next in
                layer.framebufferOnly = !next.contains(.copySource)
            }
            return true
        }
        // UIKit may supply a preconfigured layer when the view is attached.
        if layer.framebufferOnly == state.hasCopySrc {
            layer.framebufferOnly = !state.hasCopySrc
            return true
        }
        return false
    }

    mutating func presented() { state.notePresented(used: needed) }
}
#endif
