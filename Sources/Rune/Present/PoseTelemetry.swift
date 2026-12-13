/// Stable numeric indexes and diagnostic strings shared with the native profiler.
public enum PoseRejectReason: Int, Error, Sendable, CaseIterable {
    case noArmedLayer, multipleRetainedLayers, nonDirectCompositing, outsidePaintedCoverage
    case ambiguousOuterClip, fractionalOuterClip, enclosingLayer, innerLayersOrEffects
    case resourceBudgetExceeded, unrelatedDirtyOrCommit, scrollChainHandoff, unsupportedSubtree
    case generationMismatch, viewportOrDpiChanged, atlasOrBindingChanged, compositorOrEffectPass
    case postCompositeOverlay, surfaceOrDeviceLost, submitFailed, emptyOrClippedOut
    case dragOrResizeActive, wheelHandlerOrModifier

    public static let count = allCases.count

    public var asStr: String {
        switch self {
        case .noArmedLayer: "no_armed_layer"
        case .multipleRetainedLayers: "multiple_retained_layers"
        case .nonDirectCompositing: "non_direct_compositing"
        case .outsidePaintedCoverage: "outside_painted_coverage"
        case .ambiguousOuterClip: "ambiguous_outer_clip"
        case .fractionalOuterClip: "fractional_outer_clip"
        case .enclosingLayer: "enclosing_layer"
        case .innerLayersOrEffects: "inner_layers_or_effects"
        case .resourceBudgetExceeded: "resource_budget_exceeded"
        case .unrelatedDirtyOrCommit: "unrelated_dirty_or_commit"
        case .scrollChainHandoff: "scroll_chain_handoff"
        case .unsupportedSubtree: "unsupported_subtree"
        case .generationMismatch: "generation_mismatch"
        case .viewportOrDpiChanged: "viewport_or_dpi_changed"
        case .atlasOrBindingChanged: "atlas_or_binding_changed"
        case .compositorOrEffectPass: "compositor_or_effect_pass"
        case .postCompositeOverlay: "post_composite_overlay"
        case .surfaceOrDeviceLost: "surface_or_device_lost"
        case .submitFailed: "submit_failed"
        case .emptyOrClippedOut: "empty_or_clipped_out"
        case .dragOrResizeActive: "drag_or_resize_active"
        case .wheelHandlerOrModifier: "wheel_handler_or_modifier"
        }
    }
}

public struct PoseTelemetry: Sendable, Equatable {
    public var wheelFramesTotal: UInt64 = 0
    public var poseOnlyFrames: UInt64 = 0
    public var poseOnly16bWrites: UInt64 = 0
    public var poseOnlyBytesWritten: UInt64 = 0
    public var poseChromeFrames: UInt64 = 0
    public var poseChromeQuadWrites: UInt64 = 0
    public var poseChromeBytesWritten: UInt64 = 0
    public var rejectedTotal: UInt64 = 0
    public private(set) var rejections = [UInt64](repeating: 0, count: PoseRejectReason.count)

    public init() {}

    public mutating func recordWheelFrame() { wheelFramesTotal = presentAdding(wheelFramesTotal) }

    public mutating func recordAdmitted(_ wroteUniform: Bool) {
        recordAdmittedSubmit(PoseSubmit(wroteProjection: wroteUniform), hasChrome: false)
    }

    public mutating func recordAdmittedSubmit(_ submit: PoseSubmit, hasChrome: Bool) {
        poseOnlyFrames = presentAdding(poseOnlyFrames)
        if submit.wroteProjection {
            poseOnly16bWrites = presentAdding(poseOnly16bWrites)
            poseOnlyBytesWritten = presentAdding(poseOnlyBytesWritten, POSE_PROJECTION_UNIFORM_BYTES)
        }
        if hasChrome { poseChromeFrames = presentAdding(poseChromeFrames) }
        if submit.chromeQuadsWritten > 0 {
            poseChromeQuadWrites = presentAdding(poseChromeQuadWrites, UInt64(submit.chromeQuadsWritten))
            poseChromeBytesWritten = presentAdding(poseChromeBytesWritten, submit.chromeBytesWritten)
        }
    }

    public var totalPosePayloadBytes: UInt64 { presentAdding(poseOnlyBytesWritten, poseChromeBytesWritten) }

    public mutating func recordRejected(_ reason: PoseRejectReason) {
        rejectedTotal = presentAdding(rejectedTotal)
        rejections[reason.rawValue] = presentAdding(rejections[reason.rawValue])
    }

    public func rejectionCount(_ reason: PoseRejectReason) -> UInt64 { rejections[reason.rawValue] }

    public var admissionRate: Double {
        let total = presentAdding(poseOnlyFrames, rejectedTotal)
        return total > 0 ? Double(poseOnlyFrames) / Double(total) : 0
    }
}
