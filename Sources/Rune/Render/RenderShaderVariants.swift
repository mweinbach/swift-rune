// crates/rune-render/src/{uber_wgsl,variant,metallib}.rs
import Foundation
import RuneRef

/// Lazily assemble the exact source submitted by the WebGPU renderer.
/// The image sampler at binding 4 is paired with the plain view at binding 6.
/// Only the Windfoil shader also binds outline data at index 5.
public enum RenderShaderVariants {
    static let pin = "const PINNED_KIND: f32 = -1.0;"
    static let branch = "/* RUNE_OUTLINE_BRANCH */"

    private static func source(_ name: String) -> String? {
        guard let url = DefaultFonts.resourceBundle.url(
            forResource: "rune-" + name, withExtension: "wgsl", subdirectory: "Web"
        ), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return MetalShaderSourceID.normalized(text)
    }

    private static let frame = source("frame")

    public static let classic: String? = {
        guard let frame else { return nil }
        return CLIP_WGSL + "\n" + frame
    }()

    public static let windfoil: String? = {
        guard let frame, let outline = source("outline"),
              frame.components(separatedBy: branch).count == 2 else { return nil }
        return CLIP_WGSL + "\n" + outline + "\n"
            + frame.replacingOccurrences(of: branch, with: RenderShaderIDs.glyphBranch)
    }()

    /// Batched separable blur and area reduction over one isolated page.
    public static let blurAtlas = source("webgpu-blur-atlas")

    /// Composite shaders receive the same clip and feather functions as UI.
    public static let blurAtlasComposite = source("webgpu-blur-atlas-composite").map { CLIP_WGSL + "\n" + $0 }

    public static func pinned(_ kind: UInt32, outlines: Bool = true) -> String? {
        guard let source = outlines ? windfoil : classic,
              source.components(separatedBy: pin).count == 2 else { return nil }
        return source.replacingOccurrences(of: pin, with: "const PINNED_KIND: f32 = \(kind).0;")
    }

    /// FNV-1a of layout fields in wgpu descriptor order. Values are little
    /// endian 64-bit words, regardless of the CPU's pointer size.
    static func layoutHash(outlines: Bool, sampler: Bool, stride: Int) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func append(_ words: UInt64...) {
            for word in words {
                var value = word
                for _ in 0..<8 {
                    hash = (hash ^ (value & 255)) &* 0x100000001b3
                    value >>= 8
                }
            }
        }
        // binding, visibility, count, buffer/texture/sampler, type, dynamic
        // offset or view dimension, minimum size or multisampling flag.
        append(4 + (outlines ? 1 : 0) + (sampler ? 2 : 0))
        append(0, 3, 0, 1, 0, 0, 0)
        append(1, 2, 0, 2, sampler ? 0 : 1, 1, 0)
        append(2, 2, 0, 2, 1, 1, 0)
        append(3, 3, 0, 1, 0, 0, 0)
        if sampler { append(4, 2, 0, 3, 0) }
        if outlines { append(5, 2, 0, 2, 4, 1, 0) }
        // The filtering path samples a second view of the same image page.
        if sampler { append(6, 2, 0, 2, 1, 1, 0) }
        // Instance data has seven Float32x4 attributes and one Uint32x4.
        append(UInt64(stride), 1, 8)
        for location in UInt64(0)..<8 {
            append(location == 7 ? 34 : 30, location * 16, location)
        }
        // Triangle strip, CCW, no culling, fill, one group, no immediates.
        append(4, 0, 0, 0, 0, 0, 0, 1, 0)
        return hash
    }

    public static func abiHash(outlines: Bool) -> UInt64 {
        layoutHash(outlines: outlines, sampler: true, stride: MemoryLayout<RenderInstance>.stride)
    }

    public static var shaderFingerprint: String { RenderShaderIDs.wgsl }
}

public func pinnedWgslBlake3(_ kind: UInt32) -> String? {
    if let recorded = RenderShaderIDs.pinned[kind] { return recorded }
    return RenderShaderVariants.pinned(kind).map { Blake3.hashHex(Array($0.utf8)) }
}

/// The outline-capable shader, its normalized source digest and layout hash.
/// Hosts packaging only the CPU renderer may omit the Web resources.
public func uberShaderIdentity() -> (wgsl: String, blake3: String, abi: UInt64)? {
    guard let code = RenderShaderVariants.windfoil else { return nil }
    return (code, RenderShaderIDs.windfoil, RenderShaderVariants.abiHash(outlines: true))
}
