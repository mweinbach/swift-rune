import Foundation

// MARK: - Surface Setup Fallback Helpers (`crates/rune/src/render/surface_setup.rs`)

/// Failure from configuring or setting up a surface on a candidate GPU (`SurfaceSetupError`).
public struct SurfaceSetupError: Error, Sendable, Equatable, CustomStringConvertible {
    public var kind: GpuFallbackFailure
    public var message: String

    public init(kind: GpuFallbackFailure, message: String) {
        self.kind = kind
        self.message = message
    }

    public static func unsupported(_ message: String) -> SurfaceSetupError {
        SurfaceSetupError(kind: .surfaceUnsupported, message: message)
    }

    public static func deviceLost(_ message: String) -> SurfaceSetupError {
        SurfaceSetupError(kind: .deviceLost, message: message)
    }

    public static func fromShader(_ error: ShaderError) -> SurfaceSetupError {
        SurfaceSetupError(kind: error.kind.fallbackFailure, message: error.message)
    }

    public var description: String { message }
}

/// DX12 presentation swapchain mode matching `wgpu::Dx12SwapchainKind`.
public enum Dx12SwapchainKind: String, Sendable, Equatable, Hashable, Codable {
    case dxgiFromVisual
    case dxgiFromHwnd
}

/// How GPU setup recovers when the initial instance leaves no working adapter (`InstanceFallback`).
public enum InstanceFallbackAction: Sendable, Equatable {
    /// Linux single-driver Vulkan widened to all installed drivers (keep `tried`).
    case widen
    /// Apple native Metal backend failed on this driver: switch to wgpu and clear `tried`.
    case switchBackend
}

/// Pure helpers matching `crates/rune/src/render/surface_setup.rs`.
public enum SurfaceSetupPolicy {
    /// Appends the explicit DX12 HWND presentation hint when a DirectComposition failure reaches a
    /// window error under Wine or Proton (`#1806`).
    public static func appendWineHwndHint(
        _ message: String,
        swapchain: Dx12SwapchainKind,
        underWine: Bool
    ) -> String {
        if swapchain == .dxgiFromVisual && underWine {
            return "\(message); under Wine/Proton without DirectComposition, set WGPU_DX12_PRESENTATION_SYSTEM=hwnd"
        }
        return message
    }

    /// Chooses whether an instance-level recovery action is available after an adapter failure.
    public static func nextInstanceFallback(
        canSwitchBackend: Bool,
        canWiden: Bool,
        kind: GpuFallbackFailure
    ) -> InstanceFallbackAction? {
        if canSwitchBackend {
            switch kind {
            case .deviceCreate, .surfaceUnsupported, .surfaceRefused, .shaderRejected:
                return .switchBackend
            default:
                break
            }
        }
        if canWiden {
            return .widen
        }
        return nil
    }
}
