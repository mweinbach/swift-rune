// crates/rune-render/src/lib.rs
import RuneRef
#if canImport(Metal)
import Metal
#endif

/// Factors used by Rune's premultiplied color and alpha equations.
public enum RenderBlendFactor: Sendable, Equatable {
    case zero, one, dst, dstAlpha, srcAlpha, oneMinusSrc, oneMinusSrcAlpha, oneMinusDstAlpha
}

public enum RenderBlendOperation: Sendable, Equatable {
    case add, min, max
}

public struct RenderBlendComponent: Sendable, Equatable {
    public let srcFactor: RenderBlendFactor
    public let dstFactor: RenderBlendFactor
    public let operation: RenderBlendOperation

    public init(_ srcFactor: RenderBlendFactor, _ dstFactor: RenderBlendFactor,
                _ operation: RenderBlendOperation = .add) {
        self.srcFactor = srcFactor
        self.dstFactor = dstFactor
        self.operation = operation
    }
}

/// Fixed-function state suitable for a compositor using the same blend space
/// and attachment format as the current renderer.
public struct RenderBlendState: Sendable, Equatable {
    public let color: RenderBlendComponent
    public let alpha: RenderBlendComponent

    public init(color: RenderBlendComponent, alpha: RenderBlendComponent) {
        self.color = color
        self.alpha = alpha
    }
}

public func blendModeState(_ mode: BlendMode) -> RenderBlendState {
    let over = RenderBlendComponent(.one, .oneMinusSrcAlpha)
    func both(_ component: RenderBlendComponent) -> RenderBlendState {
        RenderBlendState(color: component, alpha: component)
    }
    switch mode {
    case .normal: return both(over)
    case .plusLighter: return both(.init(.one, .one))
    case .multiply: return .init(color: .init(.dst, .oneMinusSrcAlpha), alpha: over)
    case .screen: return .init(color: .init(.one, .oneMinusSrc), alpha: over)
    case .darken: return .init(color: .init(.one, .one, .min), alpha: over)
    case .lighten: return .init(color: .init(.one, .one, .max), alpha: over)
    case .dstOver: return both(.init(.oneMinusDstAlpha, .one))
    case .srcAtop: return .init(color: .init(.dstAlpha, .oneMinusSrcAlpha), alpha: .init(.zero, .one))
    case .dstOut: return both(.init(.zero, .oneMinusSrcAlpha))
    case .xor: return both(.init(.oneMinusDstAlpha, .oneMinusSrcAlpha))
    case .srcIn: return both(.init(.dstAlpha, .zero))
    case .dstIn: return both(.init(.zero, .srcAlpha))
    }
}

public func blendState(_ blend: RenderBlend) -> RenderBlendState {
    blendModeState(blend == .plusLighter ? .plusLighter : .normal)
}

#if canImport(Metal)
extension RenderBlendState {
    public func apply(to attachment: MTLRenderPipelineColorAttachmentDescriptor) {
        func factor(_ factor: RenderBlendFactor) -> MTLBlendFactor {
            switch factor {
            case .zero: .zero
            case .one: .one
            case .dst: .destinationColor
            case .dstAlpha: .destinationAlpha
            case .srcAlpha: .sourceAlpha
            case .oneMinusSrc: .oneMinusSourceColor
            case .oneMinusSrcAlpha: .oneMinusSourceAlpha
            case .oneMinusDstAlpha: .oneMinusDestinationAlpha
            }
        }
        func operation(_ operation: RenderBlendOperation) -> MTLBlendOperation {
            switch operation {
            case .add: .add
            case .min: .min
            case .max: .max
            }
        }
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = factor(color.srcFactor)
        attachment.sourceAlphaBlendFactor = factor(alpha.srcFactor)
        attachment.destinationRGBBlendFactor = factor(color.dstFactor)
        attachment.destinationAlphaBlendFactor = factor(alpha.dstFactor)
        attachment.rgbBlendOperation = operation(color.operation)
        attachment.alphaBlendOperation = operation(alpha.operation)
    }
}
#endif

/// The same clipping helpers available to Rune's custom WGSL shaders.
public let CLIP_WGSL = RenderShaders.clipWGSL
