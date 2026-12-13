import Foundation
import Rune
@_spi(Development) import RuneHot

/// Compile exactly the checked source image. Keeping the source inputs
/// and resulting images in a session directory avoids change events from
/// generated files and races with an editor's next save.
final class SwiftDevPlugin {
    let scratch: DevScratch
    let target: SwiftDevTarget
    private let config: DevConfiguration
    private let system: ProjectEnvironment
    private let inputs: [String]
    private var compiler: HotDylibCompiler?

    init(_ config: DevConfiguration, scratch: DevScratch, layout: DevProjectLayout, snapshot: ProjectSnapshot,
         using system: ProjectEnvironment) throws {
        self.config = config
        self.scratch = scratch
        self.system = system
        target = try SwiftDevTarget(config)
        inputs = target.sourceKeys(layout: layout, snapshot: snapshot)
        let symbol = Data(HotPluginABI.entrySymbol.utf8)
        guard inputs.contains(where: { snapshot[$0]?.range(of: symbol) != nil }) else {
            throw CLIError("No \(HotPluginABI.entrySymbol) factory found under \(target.directory.path).")
        }
    }

    var isConnected: Bool {
        ProjectEnvironment.isFile(scratch.directory.appendingPathComponent(HotDevelopmentNotice.connected))
    }

    func apply(to command: inout CLIProcess) {
        var environment = command.environment ?? system.environment
        environment["RUNE_DEV_HOT"] = "1"
        environment[HotDevelopmentNotice.environmentKey] = scratch.directory.path
        command.environment = environment
    }

    private func makeCompiler() throws -> HotDylibCompiler {
        var bin = config.target(using: system).appendingPathComponent("debug", isDirectory: true).resolvingSymlinksInPath()
        if HotDylibCompiler.locateDynamicRuntime(in: bin) == nil {
            let args = ["build"] + config.swiftBuildOptions(using: system) + ["--show-bin-path"]
            let result = try system.run(system.swift, args, in: config.project.directory, setting: ["RUNE_DEV_HOT": "1"])
            guard result.status == 0, !result.text.isEmpty else {
                throw CLIError("could not locate the SwiftPM output directory: \(result.failure)")
            }
            bin = system.path(result.text, in: config.project.directory)
        }
        guard let runtime = HotDylibCompiler.locateDynamicRuntime(in: bin) else {
            throw CLIError("missing \(HotDylibCompiler.dynamicRuntimeLibraryName) in \(bin.path)")
        }
        var flags = ["-L", runtime.deletingLastPathComponent().path]
        let description = bin.appendingPathComponent("description.json")
        if let data = try? Data(contentsOf: description) {
            let imports = try JSONDecoder().decode(SwiftDevImports.self, from: data)
            flags += imports.arguments(for: target.name)
        }
        return HotDylibCompiler(config: .init(binPath: bin, cacheDir: scratch.directory,
                                             moduleName: HotDevelopmentNotice.moduleName, extraSwiftFlags: flags,
                                             swiftcPath: system.swiftCompiler))
    }

    func canApply(_ keys: [String]) -> Bool { Set(keys).isSubset(of: inputs) }

    func clearError() { try? HotDevelopmentNotice.idle.publish(in: scratch.directory) }

    func compile(_ snapshot: ProjectSnapshot) throws -> Bool {
        let mirror = DevMirror(directory: scratch.directory.appendingPathComponent("inputs"), crateKey: "external")
        var files = [URL]()
        for key in inputs {
            guard let data = snapshot[key] else { throw CLIError("missing Swift source \(key)") }
            let path = try mirror.destination(key)
            try DevMirror.write(data, to: path)
            files.append(path)
        }
        if compiler == nil { compiler = try makeCompiler() }
        guard let compiler else { throw CLIError("Swift plugin compiler unavailable") }
        try HotDevelopmentNotice.compiling.publish(in: scratch.directory)
        switch compiler.compile(sourceFiles: files) {
        case .success(let output):
            if !output.warnings.isEmpty { system.warn(output.warnings) }
            try HotDevelopmentNotice.ready(generation: output.generation, elapsedMs: output.elapsedMs)
                .publish(in: scratch.directory)
            return true
        case .failure(let failure):
            for error in failure.errors { system.warn("rune dev: \(error)") }
            try HotDevelopmentNotice.failed(failure.errors).publish(in: scratch.directory)
            return false
        }
    }
}
