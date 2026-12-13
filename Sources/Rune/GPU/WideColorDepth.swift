/// Storage preference for native wide-color presentation. This is separate
/// from the working-space blend choice and never reduces capture precision.
public enum WideColorDepth: UInt8, Sendable, Equatable, Hashable, Codable {
    /// Half-float RGBA retains alpha and full HDR headroom (8 bytes per pixel).
    case float16

    /// Use BGR10 XR on opaque, compatible Apple GPUs (4 bytes per pixel).
    /// Other hosts and transparent windows retain half-float color.
    case compact
}
