#if canImport(Metal)
import Dispatch
import Foundation
@preconcurrency import Metal

/// A caller-owned metallib, including the stage metadata omitted from
/// Metal function names. The file and DispatchData initializers preserve
/// the caller's mapping or dispatch storage while the driver loads it.
public final class MetalShaderBinary {
    public let library: MTLLibrary
    public let entries: [MetalShaderEntryPoint]

    public var ready: Bool {
        let names = Set(library.functionNames)
        return entries.allSatisfy { names.contains($0.name) }
    }

    public init(library: MTLLibrary, entries: [MetalShaderEntryPoint]) {
        self.library = library
        self.entries = entries
    }

    public convenience init(on device: MTLDevice, data: DispatchData,
                            entries: [MetalShaderEntryPoint]) throws {
        guard !data.isEmpty else { throw MetalShaderError("An empty metallib cannot be loaded") }
        try self.init(library: device.makeLibrary(data: data), entries: entries)
    }

    public convenience init(on device: MTLDevice, bytes: [UInt8],
                            entries: [MetalShaderEntryPoint]) throws {
        try self.init(on: device, data: bytes.withUnsafeBytes { DispatchData(bytes: $0) }, entries: entries)
    }

    public convenience init(on device: MTLDevice, url: URL,
                            entries: [MetalShaderEntryPoint]) throws {
        try self.init(library: device.makeLibrary(URL: url), entries: entries)
    }

    public func function(
        stage: MetalShaderStage, named entry: String? = nil,
        constants: MTLFunctionConstantValues? = nil
    ) throws -> (function: MTLFunction, metadata: MetalShaderEntryPoint) {
        let point = try MetalShaderIR(label: "metallib", entryPoints: entries)
            .resolveEntry(stage: stage, named: entry).get()
        let function: MTLFunction
        if let constants {
            function = try library.makeFunction(name: point.name, constantValues: constants)
        } else if let resolved = library.makeFunction(name: point.name) {
            function = resolved
        } else {
            throw MetalShaderError("No metallib function \(point.name)", kind: .compiler)
        }
        switch (stage, function.functionType) {
        case (.vertex, .vertex), (.fragment, .fragment), (.compute, .kernel): break
        default: throw MetalShaderError("Metallib function \(point.name) has the wrong shader stage")
        }
        return (function, point)
    }
}

public extension MetalComputePipeline {
    convenience init(
        library: MetalShaderBinary, entry: String? = nil, layout: MetalBindingLayout,
        sizes: [MetalStorageBinding] = [], constants: MTLFunctionConstantValues? = nil,
        cache: MetalPipelineCache? = nil, label: String? = nil
    ) throws {
        let resolved = try library.function(stage: .compute, named: entry, constants: constants)
        guard let size = resolved.metadata.workgroupSize else {
            throw MetalShaderError("A compute metallib must supply its workgroup size")
        }
        try self.init(function: resolved.function, layout: layout, threads: size,
                      memory: resolved.metadata.workgroupMemory, sizes: sizes, cache: cache, label: label)
    }
}
#endif
