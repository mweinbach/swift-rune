import Foundation

extension AndroidPipeline {
    func build() throws {
        try makeDirectory(work)
        defer { try? FileManager.default.removeItem(at: work) }
        var libraries = [AndroidABI: [AndroidZIP.Entry]]()
        for compiler in compilers {
            libraries[compiler.abi] = try nativeLibraries(compiler)
        }
        let base = try linkResources()
        let dex = try compileSources()
        let assets = try swift?.assets() ?? []
        if signing.debug && !ProjectEnvironment.isFile(signing.keystore) {
            guard let keytool = tools.keytool else {
                throw CLIError("`keytool` not found in JAVA_HOME/bin or PATH (required to create a debug keystore)")
            }
            try makeDirectory(signing.keystore.deletingLastPathComponent())
            try system.androidTool(keytool, signing.generateDebugKey)
        }
        try makeDirectory(out)
        for apk in apks {
            let native = apk.abis.flatMap { libraries[$0] ?? [] }
            try AndroidZIP.write(dex + assets + native, merging: base).write(to: apk.unaligned)
            try alignAndSign(apk)
            system.write("Built \(apk.output.path)")
        }
    }

    private func makeDirectory(_ path: URL) throws {
        do { try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true) }
        catch { throw CLIError("failed to create \(path.path): \(error.localizedDescription)") }
    }

    private func nativeLibraries(_ compiler: AndroidNDKTools) throws -> [AndroidZIP.Entry] {
        let abi = compiler.abi
        let profile = config.options.release ? "release" : "debug"
        let triple = swift == nil ? abi.rustTarget : abi.swiftTriple(minSDK)
        system.write("Building \(config.package) for \(abi.rawValue) (\(triple), \(profile))...")
        let built: URL
        if let swift {
            let args = swift.build(config, target: target, abi: abi, minSDK: minSDK)
            try system.androidChecked(system.swift, args, in: config.project.directory,
                                      setting: ["ANDROID_NDK_HOME": tools.ndk.path, "ANDROID_HOME": tools.sdk.path],
                                      label: "swift build")
            built = target.appendingPathComponent("\(triple)/\(profile)/lib\(config.package).so")
        } else {
            let spec = config.cargoBuild(for: compiler)
            try system.androidChecked(system.cargo, spec.arguments, setting: spec.environment, label: "cargo build")
            built = target.appendingPathComponent("\(triple)/\(profile)/lib\(library).so")
        }
        let runtime = try tools.resolveLibraries(built, for: compiler, swiftRuntime: swift?.runtime(abi, minSDK: minSDK),
                                                 options: config.options, using: system)
        let base = "lib/\(abi.rawValue)"
        let strip = tools.host.candidates("llvm-strip").map { tools.bin.appendingPathComponent($0) }
            .first(where: ProjectEnvironment.isFile)
        var result = [AndroidZIP.Entry]()
        for file in [built] + runtime {
            let name = file == built ? "lib\(library).so" : file.lastPathComponent
            let apkPath = "\(base)/\(name)"
            let payload: URL
            if swift != nil, let strip {
                payload = work.appendingPathComponent(apkPath)
                try makeDirectory(payload.deletingLastPathComponent())
                try system.androidTool(strip, ["--strip-unneeded", "-o", payload.path, file.path])
            } else { payload = file }
            result.append(.init(name: apkPath, data: try Data(contentsOf: payload, options: .mappedIfSafe)))
        }
        return result
    }

    private func linkResources() throws -> Data {
        let aapt2 = tools.buildTools.aapt2
        let base = work.appendingPathComponent("base.apk")
        var link = ["link", "-I", tools.androidJar.path, "--manifest", config.manifest.path,
                    "--min-sdk-version", String(minSDK)]
        if let resources {
            system.write("Compiling Android resources from \(resources.path)...")
            let archive = work.appendingPathComponent("compiled-res.zip")
            let generated = work.appendingPathComponent("gen")
            try system.androidTool(aapt2, ["compile", "--dir", resources.path, "-o", archive.path], label: "aapt2 compile")
            try makeDirectory(generated)
            link += ["--auto-add-overlay", "--java", generated.path, archive.path]
        }
        try system.androidTool(aapt2, link + ["-o", base.path], label: "aapt2 link")
        return try Data(contentsOf: base)
    }

    private func compileSources() throws -> [AndroidZIP.Entry] {
        var files = sources
        if resources != nil { try files.add(work.appendingPathComponent("gen")) }
        system.write("Compiling Kotlin/Java host (\(files.kotlin.count) .kt, \(files.java.count) .java)...")
        let jar = work.appendingPathComponent("classes.jar"), classes = work.appendingPathComponent("classes")
        let dex = work.appendingPathComponent("dex")
        try makeDirectory(dex)
        if !files.java.isEmpty { try makeDirectory(classes) }
        var stdlib: URL?
        if !files.kotlin.isEmpty {
            let kotlin = try tools.requireKotlin()
            stdlib = kotlin.stdlib
            let destination = files.java.isEmpty ? jar : classes
            let arguments = ["-cp", tools.androidJar.path, "-jvm-target", "11", "-d", destination.path]
            try system.androidTool(kotlin.compiler, arguments + files.kotlin.map(\.path) + files.java.map(\.path))
        }
        if !files.java.isEmpty {
            let javac = try tools.requireJavaCompiler()
            let args = tools.javaArguments(classes: classes, stdlib: stdlib, swiftHost: swift != nil)
            try system.androidTool(javac, args + files.java.map(\.path))
            let entries = try AndroidFiles.collect(classes).map { file in
                let relative = String(file.path.dropFirst(classes.path.count + 1))
                return AndroidZIP.Entry(name: relative, data: try Data(contentsOf: file))
            }
            try AndroidZIP.write(entries).write(to: jar)
        }
        var arguments = ["--lib", tools.androidJar.path, "--min-api", String(minSDK), "--output", dex.path, jar.path]
        if let stdlib { arguments.append(stdlib.path) }
        try system.androidTool(tools.buildTools.d8, arguments)
        let filesInDex = try FileManager.default.contentsOfDirectory(at: dex, includingPropertiesForKeys: nil)
        let entries = filesInDex.filter { $0.lastPathComponent.hasPrefix("classes") && $0.pathExtension == "dex" }
        guard !entries.isEmpty else { throw CLIError("`d8` produced no `classes*.dex` files in \(dex.path)") }
        func order(_ file: URL) -> UInt32 {
            let suffix = file.deletingPathExtension().lastPathComponent.dropFirst("classes".count)
            return suffix.isEmpty ? 1 : UInt32(suffix) ?? .max
        }
        return try entries.sorted { (order($0), $0.path) < (order($1), $1.path) }.map {
            .init(name: $0.lastPathComponent, data: try Data(contentsOf: $0))
        }
    }

    private func alignAndSign(_ apk: AndroidAPK) throws {
        let buildTools = tools.buildTools
        let alignment = try system.run(buildTools.zipalign.path, AndroidSigning.align(apk))
        guard alignment.status == 0 else {
            throw AndroidSigning.alignmentError(alignment, version: buildTools.version)
        }
        try system.androidTool(buildTools.zipalign, ["-c", "-P", "16", "4", apk.aligned.path])
        // Publish only after verification. A failed re-sign must not
        // overwrite an earlier, installable APK in the output directory.
        let signed = work.appendingPathComponent("signed-\(apk.label).apk")
        let command = signing.sign(aligned: apk.aligned, output: signed)
        try system.androidTool(buildTools.apksigner, command.arguments, setting: command.environment)
        try system.androidTool(buildTools.apksigner, ["verify", signed.path])
        try system.androidTool(buildTools.zipalign, ["-c", "-P", "16", "4", signed.path])
        try Data(contentsOf: signed, options: .mappedIfSafe).write(to: apk.output, options: .atomic)
    }
}

extension AndroidToolchain {
    func javaArguments(classes: URL, stdlib: URL?, swiftHost: Bool) -> [String] {
        let paths = [androidJar, classes, stdlib].compactMap { $0?.path }.joined(separator: host.pathSeparator)
        let language = swiftHost && stdlib == nil ? ["--release", "8"] : ["-source", "11", "-target", "11"]
        return language + ["-cp", paths, "-d", classes.path]
    }
}
