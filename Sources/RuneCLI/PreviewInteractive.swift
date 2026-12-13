import Foundation
import RunePreview

extension PreviewCommand {
    func loadInteractive(_ path: String, budget: inout ByteBudget) throws -> InteractiveInput {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let folder = try PreviewDirectory(root)
        var names: [String] = []
        func collect(_ directory: URL, prefix: String, depth: Int) throws {
            guard depth < PreviewLimits.maxAssetDepth else {
                throw CLIError("interactive directory nesting exceeds maximum depth \(PreviewLimits.maxAssetDepth - 1) at \(directory.path)")
            }
            // Reopen each level before traversal so Windows junctions and POSIX
            // symlinks are rejected. Asset reads remain anchored at the root.
            _ = try PreviewDirectory(directory)
            let manager = FileManager.default
            for name in try manager.contentsOfDirectory(atPath: directory.path).sorted() where !name.hasPrefix(".") {
                let url = directory.appendingPathComponent(name)
                let attrs = try manager.attributesOfItem(atPath: url.path)
                let type = attrs[.type] as? FileAttributeType
                guard type != .typeSymbolicLink else {
                    throw CLIError("refusing to bundle symlink or junction inside interactive dir: \(url.path)")
                }
                if type == .typeRegular &&
                    (name.hasSuffix(".map") || name.hasSuffix(".d.ts") || (prefix.isEmpty && ["index.html", "manifest.json"].contains(name))) {
                    continue
                }
                guard isSafePathSegment(name) else { throw CLIError("unsafe path segment \(name.debugDescription) inside interactive dir \(path)") }
                let relative = prefix + name
                switch type {
                case .typeDirectory:
                    try collect(url, prefix: relative + "/", depth: depth + 1)
                case .typeRegular:
                    guard names.count < PreviewLimits.maxAssets else {
                        throw CLIError("interactive directory exceeds maximum \(PreviewLimits.maxAssets) files")
                    }
                    names.append(relative)
                default: continue
                }
            }
        }
        try collect(root, prefix: "", depth: 1)
        names.sort()
        let top = names.filter { !$0.contains("/") }
        let candidates = top.filter { $0.hasSuffix(".wasm") }
        let wasmName: String
        if candidates.count == 1 { wasmName = candidates[0] }
        else if let preferred = candidates.first(where: { $0.hasSuffix("_bg.wasm") }) { wasmName = preferred }
        else if candidates.isEmpty { throw CLIError("interactive directory \(path) contains no top-level .wasm file") }
        else { throw CLIError("interactive directory \(path) contains multiple .wasm files without a unique *_bg.wasm entry") }

        let stem = wasmName.dropLast(wasmName.hasSuffix("_bg.wasm") ? 8 : 5)
        let preferred = String(stem) + ".js"
        let scripts = top.filter { $0.hasSuffix(".js") || $0.hasSuffix(".mjs") }
        guard let jsName = scripts.first(where: { $0 == preferred }) ?? scripts.first(where: { $0 == "index.js" })
            ?? (scripts.count == 1 ? scripts.first : nil) else {
            throw CLIError("interactive directory \(path) is missing matching top-level JS entry module (expected \(preferred))")
        }

        func read(_ name: String) throws -> NamedBytes {
            let bytes = try folder.readFile(name, singleLimit: PreviewLimits.maxSingleAssetBytes, budget: &budget)
            return PreviewSide.named(name, bytes)
        }
        let wasm = try read(wasmName)
        let js = try read(jsName)
        let support = try names.filter { $0 != wasmName && $0 != jsName }.map(read)
        return InteractiveInput(entryJS: js, wasm: wasm, supportFiles: support,
                                requiresJSPI: requiresJSPI, requiresWebGPU: requiresWebGPU, supportsWebGL2: supportsWebGL2)
    }
}
