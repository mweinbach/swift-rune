/// A selected retained draw belongs to the exact frame that requested it.
/// The host consumes the operation once when encoding the next UI submission.
enum StagedPoseOp: Sendable, Equatable {
    case poseOnly(PosePlan)
    case armAndDraw(plan: PosePlan, baseStreamRev: UInt64)
}

/// A static prefix, directly composited moving range, and static suffix.
/// The frame retains its immutable atlas pages and display metadata.
struct PoseArmInput: Sendable {
    var frame: RenderFrame
    var plan: PosePlan
    var baseStreamRev: UInt64
    private(set) var rangesMatch: Bool

    init(frame: RenderFrame, plan: PosePlan, baseStreamRev: UInt64 = 0) {
        self.frame = frame
        self.plan = plan
        self.baseStreamRev = baseStreamRev
        rangesMatch = true
    }

    init(frame: RenderFrame, prefix: [RenderInstance], retained: [RenderInstance],
         suffix: [RenderInstance], plan: PosePlan, baseStreamRev: UInt64 = 0) {
        self.init(frame: frame, plan: plan, baseStreamRev: baseStreamRev)
        rangesMatch = prefix.count == plan.prefixEnd && plan.retainedStart == plan.prefixEnd
            && prefix.count + retained.count == plan.retainedEnd
            && prefix.count + retained.count + suffix.count == plan.totalInstances
        guard rangesMatch else { return }
        var joined: [RenderInstance] = []
        joined.reserveCapacity(Int(plan.totalInstances))
        joined.append(contentsOf: prefix)
        joined.append(contentsOf: retained)
        joined.append(contentsOf: suffix)
        self.frame.instances = joined
    }

    var viewport: SIMD2<UInt32> { SIMD2(UInt32(clamping: frame.width), UInt32(clamping: frame.height)) }

    var valid: Bool {
        rangesMatch && frame.width > 0 && frame.height > 0 && frame.width <= Int(Int32.max)
            && frame.height <= Int(Int32.max) && frame.instances.count == plan.totalInstances
            && plan.isValidRenderLayout && frame.surfaces.isEmpty && frame.materials.isEmpty
            && frame.filters.isEmpty && frame.elementShaders.isEmpty && frame.elidedLayers.isEmpty
            && plan.validChrome(in: frame.instances, arming: true)
            && stationaryScopes != nil
    }

    /// An isolated scope can be rasterized once at arm time only when
    /// every marker and descendant stays on the same side of the moving
    /// span. Dynamic scrollbar slots must remain direct root draws.
    var stationaryScopes: [ClosedRange<Int>]? {
        guard plan.isValidRenderLayout, frame.instances.count == plan.totalInstances else { return nil }
        if !InstanceBytes.hasLayerOrEffect(frame.instances[...]) { return [] }
        var scopes: [ClosedRange<Int>] = []
        var depth = 0, start = 0
        for i in frame.instances.indices {
            let q = frame.instances[i]
            switch q.primitiveKind {
            case .effect, .backdropBlur, nil: return nil
            case .layer:
                // Side-table filters cannot be encoded from the arm stream.
                guard q.params.w == 0 || q.params.w == 1 || q.params.w == layerAffineParam ||
                        q.params.w == layerPerspectiveParam || q.params.w == layerFadeStopsParam,
                      q.params.z.isFinite, q.params.z >= 0, q.fill.w.isFinite else { return nil }
                if depth == 0 {
                    guard q.layerBlendMode == .normal, q.layerBlend == .sourceOver else { return nil }
                    start = i
                }
                depth += 1
            case .layerEnd:
                guard depth > 0 else { return nil }
                depth -= 1
                if depth == 0 {
                    guard i < plan.retainedStart || start >= plan.retainedEnd else { return nil }
                    let range = start...i
                    guard !plan.chromeQuads().contains(where: { range.contains(Int($0.slot)) }) else { return nil }
                    scopes.append(range)
                }
            default: break
            }
        }
        return depth == 0 ? scopes : nil
    }
}

/// A cropped stationary scope can be encoded with the ordinary layer
/// renderer at arm time. Transforms use window coordinates, so preserve
/// their full viewport when deriving the capture rectangle.
struct PoseLayerCapture {
    let range: ClosedRange<Int>
    let rect: SIMD4<Float>

    static func plan(_ input: PoseArmInput) -> [Self]? {
        guard let ranges = input.stationaryScopes else { return nil }
        if ranges.isEmpty { return [] }
        let size = SIMD2<Float>(input.viewport)
        let scan = LayerScopeScan(instances: input.frame.instances, viewport: size)
        var result: [Self] = []
        var budget = MAX_SUBTREE_CAPTURE_BYTES
        for range in ranges {
            guard let i = scan.indices[range.lowerBound] else { return nil }
            let scope = scan.scopes[i]
            guard scope.parent == nil, scope.begin == range.lowerBound, scope.end == range.upperBound,
                  scope.vis.x.isFinite, scope.vis.y.isFinite, scope.vis.z.isFinite, scope.vis.w.isFinite else {
                return nil
            }
            let full = scope.transform != nil || scope.free
            let left = full ? 0 : max(0, scope.vis.x)
            let top = full ? 0 : max(0, scope.vis.y)
            let right = full ? size.x : min(size.x, scope.vis.z)
            let bottom = full ? size.y : min(size.y, scope.vis.w)
            let rect: SIMD4<Float>
            if scope.planned == .hidden || right <= left || bottom <= top {
                rect = .zero
            } else {
                guard let w = UInt64(exactly: right - left), let h = UInt64(exactly: bottom - top),
                      w > 0, h > 0, h <= budget / 8 / w else { return nil }
                budget -= w * h * 8
                rect = SIMD4(left, top, right - left, bottom - top)
            }
            result.append(Self(range: range, rect: rect))
        }
        return result
    }

    func crop(_ frame: RenderFrame) -> RenderFrame {
        var isolated = frame
        isolated.instances = Array(frame.instances[range])
        isolated.marks = frame.marks.count == frame.instances.count ? Array(frame.marks[range]) : []
        isolated.clearColor = .zero
        isolated.width = Int(rect.z)
        isolated.height = Int(rect.w)
        isolated.knownGlyphMaskUse = frame.knownGlyphMaskUse
        isolated.baseGlyphUsedRows = frame.baseGlyphUsedRows
        isolated.glyphPageRows = frame.glyphPageRows
        return ScaledPaint(frame: isolated, scale: 1).translated(dx: -rect.x, dy: -rect.y).frame
    }
}

struct ArmedPoseDraw: Equatable, Sendable {
    var atlasEpoch: UInt64
    var bindingEpoch: UInt64
}

struct ArmedGpuLayout: Equatable, Sendable {
    var layerId: RetainedLayerId
    var contentKey: LayerContentKey
    var prefixEnd: UInt32
    var retainedStart: UInt32
    var retainedEnd: UInt32
    var totalInstances: UInt32
    var viewport: SIMD2<UInt32>
    var format: UInt64
    var srgbBlend: Bool
    var atlasEpoch: UInt64
    var bindingEpoch: UInt64
    var baseStreamRev: UInt64

    func matches(_ plan: PosePlan) -> Bool {
        layerId == plan.layerId && contentKey == plan.contentKey && prefixEnd == plan.prefixEnd
            && retainedStart == plan.retainedStart && retainedEnd == plan.retainedEnd
            && totalInstances == plan.totalInstances
    }
}

extension PosePlan {
    var isValidRenderLayout: Bool {
        prefixEnd == retainedStart && retainedStart <= retainedEnd && retainedEnd <= totalInstances
            && retainedEnd - retainedStart <= POSE_MAX_RETAINED_INSTANCES
            && projection.x.isFinite && projection.y.isFinite && projection.z == 0 && projection.w == 0
    }

    func validChrome(in instances: [RenderInstance], arming: Bool) -> Bool {
        let count = Int(chromeCount)
        guard count <= POSE_MAX_CHROME_QUADS, count <= chrome.count else { return false }
        for index in 0..<count {
            let patch = chrome[index]
            guard patch.slot < totalInstances,
                  patch.slot < retainedStart || patch.slot >= retainedEnd,
                  patch.instance.primitiveKind == .rect, patch.instance.fade == .zero,
                  index == 0 || chrome[0].slot != patch.slot,
                  patch.slot < instances.count else { return false }
            let original = instances[Int(patch.slot)]
            guard original.primitiveKind == .rect, !arming || original.fade == .zero else { return false }
        }
        return true
    }

    /// Clip before adding widths to keep hostile or stale UINT32 dimensions
    /// from wrapping an otherwise-valid viewport.
    func clampedScissor(to viewport: SIMD2<UInt32>) -> SIMD4<UInt32> {
        let x = min(scissorPx.x, viewport.x), y = min(scissorPx.y, viewport.y)
        return SIMD4(x, y, min(scissorPx.z, viewport.x - x), min(scissorPx.w, viewport.y - y))
    }
}

/// Bounded patch mask keeps the draw path independent of the retained length.
/// A host may submit identical chrome on consecutive poses without rewriting it.
struct PoseWrites {
    var plan: PosePlan
    var changed: UInt8
    var maySkipGround = false
    var submit: PoseSubmit {
        .withChromeQuads(wroteProjection: true, chromeQuadsWritten: UInt32(changed.nonzeroBitCount))
    }

    func forEachChrome(_ body: (PoseChromeQuad) -> Void) {
        if changed & 1 != 0 { body(plan.chrome[0]) }
        if changed & 2 != 0 { body(plan.chrome[1]) }
    }
}

final class PoseGpuState {
    private(set) var armed: ArmedGpuLayout?
    private(set) var frame: RenderFrame?
    private(set) var staged: StagedPoseOp?
    private(set) var stagedArm: PoseArmInput?
    /// Materializes the owner's current scroll pose only if encoding is refused.
    /// Never sent to completion handlers or persisted with the GPU resources.
    private(set) var stagedFallback: (() -> RenderFrame)?
    private(set) var lastSubmit: PoseSubmit?
    private(set) var projectionWrites: UInt64 = 0
    private(set) var chromeQuadWrites: UInt64 = 0
    private(set) var chromeBytes: UInt64 = 0
    private(set) var poseDraws: UInt64 = 0
    private(set) var atlasEpoch = UploadSerial.next()
    private(set) var bindingEpoch = UploadSerial.next()
    // Chrome is allowed in the fixed prefix. Once slot zero was patched,
    // the armed frame's first instance no longer describes the GPU contents.
    private var changedGround = false
    private var stationaryScopes: [ClosedRange<Int>] = []
    private var first: PoseChromeQuad?
    private var second: PoseChromeQuad?

    func stage(_ operation: StagedPoseOp?, armInput: PoseArmInput? = nil,
               fallback: (() -> RenderFrame)? = nil) {
        staged = operation
        stagedArm = armInput
        stagedFallback = fallback
        lastSubmit = nil
    }

    func takeStaged() -> StagedPoseOp? {
        defer { staged = nil; stagedArm = nil; stagedFallback = nil }
        return staged
    }

    func takeLastSubmit() -> PoseSubmit? {
        defer { lastSubmit = nil }
        return lastSubmit
    }

    func disarm() {
        if armed != nil {
            atlasEpoch = UploadSerial.next()
            bindingEpoch = UploadSerial.next()
        }
        armed = nil
        stationaryScopes = []
        frame = nil
        first = nil
        second = nil
        staged = nil
        stagedArm = nil
        stagedFallback = nil
        lastSubmit = nil
        projectionWrites = 0
        chromeQuadWrites = 0
        chromeBytes = 0
        poseDraws = 0
    }

    /// Called after the initial static buffers and texture bindings are ready.
    func install(_ input: PoseArmInput, format: UInt64) {
        let plan = input.plan
        frame = input.frame
        stationaryScopes = input.stationaryScopes ?? []
        changedGround = false
        atlasEpoch = UploadSerial.next()
        bindingEpoch = UploadSerial.next()
        armed = ArmedGpuLayout(
            layerId: plan.layerId, contentKey: plan.contentKey, prefixEnd: plan.prefixEnd,
            retainedStart: plan.retainedStart, retainedEnd: plan.retainedEnd,
            totalInstances: plan.totalInstances, viewport: input.viewport, format: format,
            srgbBlend: input.frame.srgbBlend, atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch,
            baseStreamRev: input.baseStreamRev)
        if plan.chromeCount > 0 {
            let slot = plan.chrome[0].slot
            first = PoseChromeQuad(slot: slot, instance: input.frame.instances[Int(slot)])
        }
        if plan.chromeCount > 1 {
            let slot = plan.chrome[1].slot
            second = PoseChromeQuad(slot: slot, instance: input.frame.instances[Int(slot)])
        }
    }

    func canExecute(_ plan: PosePlan) -> Bool {
        guard let armed, let frame, armed.matches(plan), plan.isValidRenderLayout,
              frame.instances.count == plan.totalInstances, armed.atlasEpoch == atlasEpoch,
              armed.bindingEpoch == bindingEpoch else { return false }
        guard plan.validChrome(in: frame.instances, arming: false) else { return false }
        for patch in plan.chromeQuads() {
            let slot = Int(patch.slot)
            var lo = 0, hi = stationaryScopes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if stationaryScopes[mid].upperBound < slot { lo = mid + 1 } else { hi = mid }
            }
            if lo < stationaryScopes.count && stationaryScopes[lo].contains(slot) { return false }
        }
        return true
    }

    func writes(_ plan: PosePlan) -> PoseWrites? {
        lastSubmit = nil
        guard canExecute(plan) else { return nil }
        var changed: UInt8 = 0
        if plan.chromeCount > 0 && plan.chrome[0] != first && plan.chrome[0] != second { changed |= 1 }
        if plan.chromeCount > 1 && plan.chrome[1] != first && plan.chrome[1] != second { changed |= 2 }
        if !changedGround && plan.chromeQuads().contains(where: { $0.slot == 0 }) { changedGround = true }
        return PoseWrites(plan: plan, changed: changed, maySkipGround: plan.prefixEnd > 0 && !changedGround)
    }

    @discardableResult
    func didSubmit(_ writes: PoseWrites) -> PoseSubmit {
        let submit = writes.submit
        // The next plan may swap scrollbar order or collapse to one bar.
        // Forget omitted slots so a later reappearance cannot reuse a stale
        // value after another patch occupied the same slot.
        first = writes.plan.chromeCount > 0 ? writes.plan.chrome[0] : nil
        second = writes.plan.chromeCount > 1 ? writes.plan.chrome[1] : nil
        projectionWrites &+= 1
        chromeQuadWrites &+= UInt64(submit.chromeQuadsWritten)
        chromeBytes &+= submit.chromeBytesWritten
        poseDraws &+= 1
        lastSubmit = submit
        return submit
    }
}

/// Shared host contract for both graphics APIs. Borrowing a prepared layer is
/// conditional on its actual resident device, buffer and target identities.
protocol PoseRenderer: AnyObject {
    var gpuPose: PoseGpuState { get }
    func poseResourcesMatch(_ layout: ArmedGpuLayout) -> Bool
    func preparePoseResources(_ input: PoseArmInput) -> UInt64?
    func releasePoseResources()
}

extension PoseRenderer {
    func poseEpochs() -> (UInt64, UInt64) { (gpuPose.atlasEpoch, gpuPose.bindingEpoch) }
    func clearStagedPose() { gpuPose.stage(nil) }
    func stagePoseOp(_ operation: StagedPoseOp, armInput: PoseArmInput? = nil,
                     fallback: (() -> RenderFrame)? = nil) {
        gpuPose.stage(operation, armInput: armInput, fallback: fallback)
    }
    func stagePoseArm(_ input: PoseArmInput, fallback: (() -> RenderFrame)? = nil) {
        gpuPose.stage(.armAndDraw(plan: input.plan, baseStreamRev: input.baseStreamRev),
                      armInput: input, fallback: fallback)
    }

    /// Called synchronously by the GL and Metal UI paths. A pose-only frame
    /// may intentionally carry stale, untranslated instances. Hold the fallback
    /// across consumption (which disarms on failure), then invoke it once here.
    /// An ordinary draw with no staged operation invalidates any old arm.
    func ordinaryFrameAfterPose(_ frame: RenderFrame, encode: () -> Bool) -> RenderFrame? {
        let fallback = gpuPose.stagedFallback
        if gpuPose.staged != nil && encode() { return nil }
        if gpuPose.staged != nil || gpuPose.armed != nil { disarmPose() }
        return fallback?() ?? frame
    }
    func takeStagedPoseOp() -> StagedPoseOp? { gpuPose.takeStaged() }
    func takeLastPoseSubmit() -> PoseSubmit? { gpuPose.takeLastSubmit() }
    func lastPoseSubmit() -> PoseSubmit? { gpuPose.lastSubmit }
    func isPoseArmed() -> Bool { gpuPose.armed.map(poseResourcesMatch) ?? false }
    func pose16BWrites() -> UInt64 { gpuPose.projectionWrites }
    func poseChromeQuadWrites() -> UInt64 { gpuPose.chromeQuadWrites }
    func poseChromeBytes() -> UInt64 { gpuPose.chromeBytes }
    func poseDraws() -> UInt64 { gpuPose.poseDraws }

    func disarmPose() {
        if gpuPose.armed != nil { releasePoseResources() }
        gpuPose.disarm()
    }

    /// A newly installed outline layout invalidates the armed shader and
    /// vertex bindings. Preserve a host-selected retry so its lazy full-frame
    /// fallback still runs if the old pose is presented after adoption.
    func invalidatePoseBindings() {
        guard gpuPose.armed != nil else { return }
        let operation = gpuPose.staged
        let input = gpuPose.stagedArm
        let fallback = gpuPose.stagedFallback
        disarmPose()
        if let operation { gpuPose.stage(operation, armInput: input, fallback: fallback) }
    }

    func canPreflightPose(layerId: RetainedLayerId, contentKey: LayerContentKey, viewport: SIMD2<UInt32>) -> Bool {
        guard let armed = gpuPose.armed, armed.layerId == layerId, armed.contentKey == contentKey,
              armed.viewport == viewport, armed.atlasEpoch == gpuPose.atlasEpoch,
              armed.bindingEpoch == gpuPose.bindingEpoch else { return false }
        return poseResourcesMatch(armed)
    }

    func isArmedFor(layerId: RetainedLayerId, contentKey: LayerContentKey,
                    baseStreamRev: UInt64, viewport: SIMD2<UInt32>) -> Bool {
        gpuPose.armed?.baseStreamRev == baseStreamRev
            && canPreflightPose(layerId: layerId, contentKey: contentKey, viewport: viewport)
    }

    func canExecutePosePlan(_ plan: PosePlan) -> Bool {
        gpuPose.canExecute(plan) && isPoseArmed()
    }

    /// Consume a host selection once. A refused or stale selection falls back
    /// to the host's current ordinary frame, never a partially translated list.
    func consumeStagedPose(frame: RenderFrame, viewport: SIMD2<UInt32>,
                           encode: (PosePlan, SIMD4<Float>) -> PoseSubmit?) -> Bool {
        let prepared = gpuPose.stagedArm
        guard let operation = takeStagedPoseOp() else { return false }
        let plan: PosePlan
        switch operation {
        case let .poseOnly(selected):
            plan = selected
        case let .armAndDraw(selected, revision):
            let input = prepared ?? PoseArmInput(frame: frame, plan: selected, baseStreamRev: revision)
            guard input.plan == selected, input.baseStreamRev == revision, input.viewport == viewport,
                  input.frame.srgbBlend == frame.srgbBlend, armPoseUI(input) else {
                disarmPose()
                return false
            }
            plan = selected
        }
        guard let armed = gpuPose.armed, armed.viewport == viewport, armed.srgbBlend == frame.srgbBlend,
              canExecutePosePlan(plan), encode(plan, frame.clearColor) != nil else {
            disarmPose()
            return false
        }
        return true
    }

    @discardableResult
    func armPoseUI(_ input: PoseArmInput) -> Bool {
        disarmPose()
        guard input.valid, let format = preparePoseResources(input) else {
            releasePoseResources()
            return false
        }
        gpuPose.install(input, format: format)
        return true
    }
}
