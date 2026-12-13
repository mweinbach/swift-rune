import Foundation
import RunePreview

struct PreviewSide {
    struct Frame {
        var height: UInt32
        var html: String
        var css: String
        var nodes: Int?
        var still: NamedBytes?
        var omittedInput = 0
        var omittedSecure = 0
    }

    var frames: [UInt32: Frame] = [:]
    var revision: String?
    var ref: String?
    var missingWidths: [UInt32] = []
    var live = false

    static func isBundle(_ folder: PreviewDirectory) -> Bool {
        guard let raw = try? folder.readFile("manifest.json", limit: UInt64(PreviewLimits.maxManifestBytes)),
              let text = String(validating: raw, as: UTF8.self) else { return false }
        return text.contains(PreviewLimits.formatID)
    }

    private static func discoverWidths(_ folder: PreviewDirectory) throws -> [UInt32] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        var widths = Set<UInt32>()
        for name in names where name.hasSuffix(".html") {
            let stem = name.dropLast(5)
            let digits = stem.first == "w" ? stem.dropFirst() : stem[...]
            guard let width = UInt32(digits), width > 0 else { continue }
            let path = folder.url.appendingPathComponent(name)
            let attributes = try FileManager.default.attributesOfItem(atPath: path.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            widths.insert(width)
        }
        guard widths.count <= PreviewLimits.maxViewports else {
            throw CLIError("discovered \(widths.count) viewport HTML files in \(folder.url.path), exceeding limit \(PreviewLimits.maxViewports). Pass explicit --width flags.")
        }
        return widths.isEmpty ? [1024] : widths.sorted()
    }

    static func load(_ path: String, widths: [UInt32], height: UInt32, label: String, budget: inout ByteBudget) throws -> Self {
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let folder = try PreviewDirectory(root)
        let limit = PreviewLimits.maxSingleAssetBytes
        var side = Self()
        if isBundle(folder) {
            let manifest = try loadManifest(from: root)
            try verifyBundleAssets(in: root, manifest: manifest)
            let requested = widths.isEmpty ? manifest.viewportWidths : widths
            for view in manifest.viewports where requested.contains(view.widthPx) {
                let html = try folder.readString(view.headHTML, singleLimit: limit, budget: &budget)
                let css = try folder.readString(view.headCSS, singleLimit: limit, budget: &budget)
                var still: NamedBytes?
                if let relative = view.headStill {
                    let name = String(relative.split(separator: "/").last ?? "")
                    let bytes = try folder.readFile(relative, singleLimit: limit, budget: &budget)
                    still = named(name, bytes)
                }
                side.frames[view.widthPx] = Frame(height: view.heightPx, html: splitExportedHTML(html).html,
                                                  css: css, nodes: view.headNodes, still: still,
                                                  omittedInput: view.omittedInputNodes, omittedSecure: view.omittedSecureNodes)
            }
            guard !side.frames.isEmpty else {
                throw CLIError("\(label) preview bundle \(path) has no matching viewport widths (requested \(requested), bundle provides \(manifest.viewportWidths))")
            }
            side.revision = manifest.scenario.git.headRev
            side.ref = manifest.scenario.git.headRef
            side.missingWidths = requested.filter { side.frames[$0] == nil }
            return side
        }

        func first(_ names: [String]) throws -> String? {
            for name in names {
                if let content = try folder.tryReadString(name, singleLimit: limit, budget: &budget) {
                    return content
                }
            }
            return nil
        }

        func joined(_ a: String, _ b: String?) -> String {
            [a, b ?? ""].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
        }

        let requested = try widths.isEmpty ? discoverWidths(folder) : widths
        for w in requested {
            let html: String, css: String
            if let raw = try first(["w\(w).html", "\(w).html"]) {
                let split = splitExportedHTML(raw)
                html = split.html
                css = joined(split.css, try first(["w\(w).css", "\(w).css"]))
            } else if let body = try first(["body.html"]) {
                html = body
                css = try first(["page.css", "style.css"]) ?? ""
            } else if let raw = try first(["index.html", "page.html", "story.html"]) {
                let split = splitExportedHTML(raw)
                html = split.html
                css = joined(split.css, try first(["page.css", "style.css"]))
            } else {
                throw CLIError("\(label) directory \(path) has no HTML snapshot for \(w)px (expected w\(w).html, \(w).html, index.html, body.html, or a preview bundle manifest.json)")
            }
            var still: NamedBytes?
            for name in ["w\(w).png", "\(w).png", "w\(w).svg", "\(w).svg", "w\(w).webp", "w\(w).avif"] {
                if let bytes = try folder.tryReadFile(name, singleLimit: limit, budget: &budget) {
                    still = named(name, bytes)
                    break
                }
            }
            side.frames[w] = Frame(height: height, html: html, css: css, still: still)
        }
        return side
    }

    static func named(_ name: String, _ bytes: [UInt8]) -> NamedBytes {
        let mime: String = switch (name as NSString).pathExtension.lowercased() {
        case "html", "htm": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js", "mjs": "text/javascript; charset=utf-8"
        case "wasm": "application/wasm"
        case "json": "application/json; charset=utf-8"
        case "png": "image/png"
        case "svg": "image/svg+xml"
        case "webp": "image/webp"
        case "avif": "image/avif"
        case "woff2": "font/woff2"
        case "woff": "font/woff"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        default: "application/octet-stream"
        }
        return NamedBytes(name: name, mediaType: mime, bytes: bytes)
    }
}

extension PreviewCommand {
    func exportFlags(width: UInt32, file: URL) -> [String] {
        var number = String(scale)
        if number.hasSuffix(".0") { number.removeLast(2) }
        return ["--scene", scene ?? story, "--html", file.path, "--size", "\(width)x\(height)",
                "--scale", number, "--theme", theme.rawValue]
    }

    private func exporter() throws -> CLIProcess {
        if let appBin { return CLIProcess(executable: appBin) }
        guard manifestPath != nil || package != nil || bin != nil || !features.isEmpty else {
            throw CLIError.usage("Provide --head <dir>, --app-bin <exe>, or --manifest-path <Package.swift> to capture the head.")
        }
        let isCargo = manifestPath.map { $0.hasSuffix("Cargo.toml") }
            ?? (!FileManager.default.fileExists(atPath: "Package.swift") && FileManager.default.fileExists(atPath: "Cargo.toml"))
        if isCargo {
            var command = CLIProcess(executable: ProcessInfo.processInfo.environment["CARGO"] ?? "cargo", arguments: ["run"])
            if let manifestPath { command.arguments += ["--manifest-path", manifestPath] }
            if let package { command.arguments += ["--package", package] }
            if let bin { command.arguments += ["--bin", bin] }
            if !features.isEmpty { command.arguments += ["--features", features.joined(separator: ",")] }
            command.arguments.append("--")
            return command
        }
        var command = CLIProcess(executable: ProcessInfo.processInfo.environment["SWIFT_EXEC"] ?? "swift", arguments: ["run"])
        if let manifestPath {
            let url = URL(fileURLWithPath: manifestPath)
            let root = url.lastPathComponent == "Package.swift" ? url.deletingLastPathComponent() : url
            command.arguments += ["--package-path", root.path]
        }
        if !features.isEmpty { command.arguments += ["--traits", features.joined(separator: ",")] }
        if let product = bin ?? package {
            guard !product.hasPrefix("-") else { throw CLIError.usage("invalid Swift product name") }
            command.arguments.append(product)
        }
        return command
    }

    func acquireHead(budget: inout ByteBudget) throws -> PreviewSide {
        if let head { return try PreviewSide.load(head, widths: widths, height: height, label: "head", budget: &budget) }
        let launcher = try exporter()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("rune-preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let requested: [UInt32] = widths.isEmpty ? [1024] : widths
        for width in requested {
            var command = launcher
            command.arguments += exportFlags(width: width, file: directory.appendingPathComponent("w\(width).html"))
            let result = try command.output()
            guard result.status == 0 else {
                throw CLIError("static export failed for \(launcher.executable) at \(width)px (status \(result.status)): \(result.text)")
            }
        }
        var side = try PreviewSide.load(directory.path, widths: requested, height: height, label: "head", budget: &budget)
        side.live = true
        return side
    }

    func write(_ bundle: RenderedBundle) throws {
        let root = URL(fileURLWithPath: output, isDirectory: true)
        let manager = FileManager.default
        if manager.fileExists(atPath: root.path) {
            let folder = try PreviewDirectory(root)
            let entries = try manager.contentsOfDirectory(atPath: root.path)
            guard entries.isEmpty || force || PreviewSide.isBundle(folder) else {
                throw CLIError("output directory \(output) is not empty and does not contain a Rune preview manifest.json. Pass --force to write into it.")
            }
        }
        try writeBundle(to: root, bundle: bundle)
    }
}
