import Foundation

/// Each variant in a family shares shader source. The fragment entry point
/// selects the operation without including dynamic uniforms in cache keys.
public enum BuiltInPass: String, Sendable, CaseIterable {
    case blit = "fs_blit"
    case primary = "fs_primary"
    case cdl = "fs_cdl"
    case lutTrilinear = "fs_lut_trilinear"
    case lutTetrahedral = "fs_lut_tetrahedral"
    case grain = "fs_grain"
    case blur = "fs_blur"
    case wipe = "fs_wipe"
    case ingest = "fs_ingest"
    case external = "fs_external"

    public var entryPoint: String { rawValue }

    public var wgslFile: String {
        switch self {
        case .blit, .primary, .cdl, .grain, .blur: "rune-grade-single.wgsl"
        case .lutTrilinear, .lutTetrahedral: "rune-grade-lut.wgsl"
        case .wipe, .ingest: "rune-grade-dual.wgsl"
        case .external: "rune-grade-external.wgsl"
        }
    }

    /// FNV-1a of the four bundled WGSL sources. Verified against the assets
    /// in the WebGPU tests so cache keys remain portable without file I/O.
    internal var sourceHash: UInt64 {
        switch self {
        case .blit, .primary, .cdl, .grain, .blur: 0x936c_9dbf_dc14_41d3
        case .lutTrilinear, .lutTetrahedral: 0xa80b_f730_02c5_7700
        case .wipe, .ingest: 0x9b3e_be69_baba_c714
        case .external: 0x03ee_b874_a0dc_eea7
        }
    }
}

public struct PipelineKey: Hashable, Sendable {
    public var shaderHash, variantHash: UInt64
    public var format: GpuTextureFormat

    public init(shaderHash: UInt64, variantHash: UInt64, format: GpuTextureFormat) {
        self.shaderHash = shaderHash
        self.variantHash = variantHash
        self.format = format
    }

    public static func forBuiltin(_ pass: BuiltInPass, format: GpuTextureFormat) -> Self {
        var entry = GradeHash()
        entry.append(pass.entryPoint)
        return Self(shaderHash: pass.sourceHash, variantHash: entry.value, format: format)
    }

    public static func forCustom(_ custom: CustomPass, format: GpuTextureFormat) -> Self {
        Self(shaderHash: custom.shaderHash, variantHash: custom.variantHash, format: format)
    }
}

public struct PipelineCacheStats: Sendable, Equatable {
    public internal(set) var cachedPipelines = 0
    public internal(set) var compiles: UInt64 = 0
    public internal(set) var hits: UInt64 = 0
    public internal(set) var evictions: UInt64 = 0

    public init() {}
}

/// The pipeline and LUT caches each use a bounded LRU. A failed compilation
/// or upload leaves the existing entries and counts alone.
internal final class GradeResourceCache<Key: Hashable, Resource> {
    private struct Item {
        let resource: Resource
        var stamp: UInt64
    }

    private var entries: [Key: Item] = [:]
    private var stamp: UInt64 = 0
    private let limit: Int
    private(set) var stats = PipelineCacheStats()
    var count: Int { entries.count }

    init(limit: Int) { self.limit = max(1, limit) }

    func get(_ key: Key, create: () throws -> Resource) rethrows -> Resource {
        stamp &+= 1
        if let item = entries[key] {
            entries[key]?.stamp = stamp
            stats.hits = gradeAdd(stats.hits)
            return item.resource
        }
        let resource = try create()
        if entries.count >= limit, let victim = entries.min(by: { $0.value.stamp < $1.value.stamp }) {
            entries.removeValue(forKey: victim.key)
            stats.evictions = gradeAdd(stats.evictions)
        }
        entries[key] = Item(resource: resource, stamp: stamp)
        stats.compiles = gradeAdd(stats.compiles)
        stats.cachedPipelines = entries.count
        return resource
    }
}

public extension CustomPass {
    func validateDefines() throws {
        for (name, value) in defines {
            guard (1...64).contains(name.utf8.count) else {
                throw GradeError.invalidCustomShader("define identifier length must be between 1 and 64 bytes")
            }
            func initial(_ byte: UInt8) -> Bool { byte == 95 || (65...90).contains(byte) || (97...122).contains(byte) }
            guard let first = name.utf8.first, initial(first),
                  name.utf8.allSatisfy({ initial($0) || (48...57).contains($0) }) else {
                throw GradeError.invalidCustomShader("invalid WGSL define identifier \(name)")
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...64).contains(trimmed.utf8.count), !trimmed.contains("//"), !trimmed.contains("/*"),
                  !trimmed.utf8.contains(where: { [59, 123, 125, 10, 13].contains($0) }) else {
                throw GradeError.invalidCustomShader("invalid WGSL define value for \(name)")
            }
        }
    }

    internal func declarations() throws -> String {
        try validateDefines()
        return defines.map { ($0.0, $0.1.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .sorted { $0 < $1 }
            .map { "const \($0.0) = \($0.1);\n" }.joined()
    }

    /// Shader ABI shared with the browser. Define names are sorted for
    /// stable cache behavior while the four parameters remain dynamic.
    func composeWGSL() throws -> String {
        try declarations() + """
        struct PassUniforms {
            v0: vec4<f32>, v1: vec4<f32>, v2: vec4<f32>, v3: vec4<f32>, u0: vec4<u32>,
        };
        @group(0) @binding(0) var<uniform> u: PassUniforms;
        @group(0) @binding(1) var t_a: texture_2d<f32>;
        @group(0) @binding(2) var t_b: texture_2d<f32>;
        @group(0) @binding(3) var s_lin: sampler;
        struct VsOut {
            @builtin(position) pos: vec4<f32>,
            @location(0) uv: vec2<f32>,
        };
        @vertex fn vs_main(@builtin(vertex_index) vi: u32) -> VsOut {
            let x = f32((vi << 1u) & 2u);
            let y = f32(vi & 2u);
            var out: VsOut;
            out.pos = vec4<f32>(x * 2.0 - 1.0, 1.0 - y * 2.0, 0.0, 1.0);
            out.uv = vec2<f32>(x, y);
            return out;
        }
        \(wgsl)
        @fragment fn fs_custom(in: VsOut) -> @location(0) vec4<f32> {
            let primary = textureSampleLevel(t_a, s_lin, in.uv, 0.0);
            let secondary = textureSampleLevel(t_b, s_lin, in.uv, 0.0);
            let params = array<vec4<f32>, 4>(u.v0, u.v1, u.v2, u.v3);
            return grade_custom(primary, secondary, in.uv, params);
        }
        """
    }
}
