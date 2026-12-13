import Foundation

/// RSG2/RSG3 optional custom-fragment table. Separate source definitions
/// from placements so a hundred instances of a shader only send it once.
/// UTF-8 fields and all records are word-aligned for WASM and typed arrays.
struct WebElementShaderPacket {
    private final class Sources: @unchecked Sendable {
        let lock = NSLock()
        private var entries: [(spec: ShaderSpec, bytes: [UInt8])] = []
        private var retainedBytes = 0

        func record(_ spec: ShaderSpec) -> [UInt8]? {
            if let hit = lock.withLock({
                guard let index = entries.firstIndex(where: { $0.spec == spec }) else { return nil as [UInt8]? }
                let entry = entries.remove(at: index)
                entries.append(entry)
                return entry.bytes
            }) { return hit }
            // WebGPU receives the original WGSL even when a construct
            // falls outside the WebGL translator's supported subset.
            let entry = Array(spec.entryPoint.utf8)
            let wgsl = Array((elementShaderPreludeWGSL + "\n" + spec.source).utf8)
            let glsl = Array(((try? ElementShaderGLSL.source(for: spec)) ?? "").utf8)
            guard let a = UInt32(exactly: entry.count), let b = UInt32(exactly: wgsl.count),
                  let c = UInt32(exactly: glsl.count) else { return nil }
            let header = [UInt32(truncatingIfNeeded: spec.contentHash), UInt32(spec.contentHash >> 32), a, b, c]
            var result = header.withUnsafeBytes { Array($0) }
            for string in [entry, wgsl, glsl] {
                result.append(contentsOf: string)
                while result.count % 4 != 0 { result.append(0) }
            }
            let budget = 2 * 1024 * 1024
            if result.count <= budget {
                lock.withLock {
                    while entries.count >= maxShaderPipelines || retainedBytes + result.count > budget {
                        retainedBytes -= entries.removeFirst().bytes.count
                    }
                    entries.append((spec, result))
                    retainedBytes += result.count
                }
            }
            return result
        }
    }

    private static let sources = Sources()

    /// An optional batch contains source records without any layer markers.
    /// Unsupported native shaders have no browser-side pipeline.
    static func prewarmBytes(_ specs: [ShaderSpec]) -> [UInt8]? {
        guard !specs.isEmpty else { return [] }
        let batch = dedupPrewarmSpecs(specs.lazy.filter { $0.language == .wgsl && !$0.entryPoint.isEmpty })
        guard !batch.isEmpty else { return [] }
        var result = withUnsafeBytes(of: UInt32(batch.count)) { Array($0) }
        for spec in batch {
            guard let record = sources.record(spec) else { return nil }
            result.append(contentsOf: record)
        }
        return result
    }

    let bytes: [UInt8]
    private(set) var extended = false

    init?(_ frame: RenderFrame) {
        // Preserve the original 78-word records for captures without
        // auxiliary inputs or a hidden pending policy.
        extended = frame.elementShaders.contains { draw in
            draw.spec.language == .wgsl && (draw.pending != .unshaded || draw.textures.contains { $0.page != nil })
        }
        if frame.elementShaders.isEmpty { bytes = []; return }
        var definitions: [UInt8] = []
        var placements: [UInt32] = []
        var indices: [ShaderSpec: UInt32] = [:]
        var previous: UInt32?
        for draw in frame.elementShaders.sorted(by: { $0.layerInstance < $1.layerInstance })
            where draw.spec.language == .wgsl && !draw.spec.entryPoint.isEmpty {
            guard draw.paramCount <= 64, let index = Int(exactly: draw.layerInstance), frame.instances.indices.contains(index),
                  frame.instances[index].params.y == KIND_LAYER,
                  frame.instances[index].params.w == layerShaderParam, previous != draw.layerInstance else { return nil }
            previous = draw.layerInstance
            let id: UInt32
            if let old = indices[draw.spec] { id = old }
            else {
                guard let ordinal = UInt32(exactly: indices.count), let record = Self.sources.record(draw.spec) else { return nil }
                indices[draw.spec] = ordinal
                id = ordinal
                definitions.append(contentsOf: record)
            }
            placements.append(draw.layerInstance)
            placements.append(id)
            let block = draw.uniformBlock(layerRect: .zero, srgbBlend: frame.srgbBlend)
            if extended {
                placements.append(contentsOf: block)
                placements.append(UInt32(draw.pending.rawValue))
                for texture in draw.textures { placements.append(texture.page ?? .max) }
            } else {
                placements.append(contentsOf: block.prefix(76))
            }
        }
        if indices.isEmpty { bytes = []; return }
        let header = [UInt32(indices.count), UInt32(placements.count / (extended ? 131 : 78))]
        var result = header.withUnsafeBytes { Array($0) }
        result.append(contentsOf: definitions)
        placements.withUnsafeBytes { result.append(contentsOf: $0) }
        bytes = result
    }
}
