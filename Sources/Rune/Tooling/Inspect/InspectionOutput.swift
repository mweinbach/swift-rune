#if !os(WASI)
import Foundation

/// Inspector output is a local, create-only operation. Syntax checks run
/// before queueing work. Directory traversal and exclusive creation only run
/// on the writer, including for the final copy out of the video staging area.
struct InspectionOutput: Sendable {
    let root: URL
    let parents: [String]
    let leaf: String
    let method: String
    let original: String

    private static func device(_ name: String) -> Bool {
        let stem = name.split(separator: ".", omittingEmptySubsequences: false).first?.uppercased() ?? ""
        if ["CON", "PRN", "AUX", "NUL"].contains(stem) { return true }
        return stem.count == 4 && (stem.hasPrefix("COM") || stem.hasPrefix("LPT")) &&
            stem.last.map { ("1"..."9").contains($0) } == true
    }

    private static func scheme(_ raw: String) -> Bool {
        let head = raw.prefix { $0 != "/" && $0 != "\\" }
        guard let colon = head.firstIndex(of: ":") else { return false }
        let prefix = head[..<colon]
        return prefix.utf8.count >= 2 && prefix.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0))
        }
    }

    static func validate(_ raw: String, method: String, extensions: [String]) throws {
        func invalid(_ reason: String) -> InspectionFailure { .init("\(method) \"path\" \(reason)") }
        guard !raw.isEmpty else { throw invalid("must be non-empty") }
        guard !raw.utf8.contains(0) else { throw invalid("must not contain NUL bytes") }
        guard !raw.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw invalid("must not contain control characters")
        }
        guard !raw.hasPrefix("\\\\"), !raw.hasPrefix("//?/"), !raw.hasPrefix("//./") else {
            throw invalid("must not use a device or UNC path")
        }
        guard !raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..") else {
            throw invalid("must not contain parent-directory (..) traversal")
        }
        #if os(Windows)
        let drive = raw.count > 1 && raw.dropFirst().first == ":"
        if drive && !["/", "\\"].contains(raw.dropFirst(2).first) { throw invalid("must not be drive-relative") }
        if raw.hasPrefix("//") || raw.dropFirst(drive ? 2 : 0).contains(":") {
            throw invalid("must not contain alternate streams or UNC paths")
        }
        #endif
        guard !scheme(raw) else { throw invalid("must be a local file path") }
        guard !raw.hasSuffix("/"), !raw.hasSuffix("\\") else { throw invalid("must name a file") }
        let leaf = (raw as NSString).lastPathComponent
        let stem = (leaf as NSString).deletingPathExtension
        guard !stem.isEmpty && stem != "." && stem != ".." && !device(stem) else { throw invalid("has invalid file name") }
        guard extensions.contains((leaf as NSString).pathExtension.lowercased()) else {
            throw invalid("must end with \(extensions.map { "." + $0 }.joined(separator: ", "))")
        }
    }

    static func localArgument(_ path: String) -> String {
        #if os(Windows)
        if path.hasPrefix("\\\\?\\"), path.dropFirst(5).hasPrefix(":\\") { return String(path.dropFirst(4)) }
        #endif
        if (path as NSString).isAbsolutePath || path.hasPrefix("./") || path.hasPrefix(".\\") { return path }
        if path.hasPrefix("-") || scheme(path) { return "./" + path }
        #if !os(Windows)
        if path.prefix(while: { $0 != "/" && $0 != "\\" }).contains(":") { return "./" + path }
        #endif
        return path
    }

    init(_ raw: String, method: String) throws {
        let extensions: [String]
        switch method {
        case "snap": extensions = ["png"]
        case "capture.save": extensions = ["runecap"]
        case "record.start": extensions = InspectionRecordConfig.Format.allCases.map(\.rawValue)
        default: throw InspectionFailure("invalid inspector output method")
        }
        try Self.validate(raw, method: method, extensions: extensions)
        let manager = FileManager.default
        let cwd = URL(fileURLWithPath: manager.currentDirectoryPath, isDirectory: true)
        var roots = [cwd, manager.temporaryDirectory]
        #if os(macOS)
        let macTemporary = URL(fileURLWithPath: "/tmp", isDirectory: true)
        if macTemporary.resolvingSymlinksInPath().path == "/private/tmp" { roots.append(macTemporary) }
        #endif
        let target = URL(fileURLWithPath: raw, isDirectory: false, relativeTo: cwd).absoluteURL
        let components = target.pathComponents.filter { $0 != "." }
        var best: (URL, Int)?
        for url in roots {
            let canonical = url.resolvingSymlinksInPath()
            for prefix in [url.pathComponents, canonical.pathComponents] {
                guard components.count > prefix.count,
                      components.starts(with: prefix, by: { $0.utf8.elementsEqual($1.utf8) }),
                      prefix.count > (best?.1 ?? 0) else { continue }
                best = (canonical, prefix.count)
            }
        }
        guard let (base, depth) = best, let last = components.last else {
            throw InspectionFailure("\(method) output path must be inside the current working directory or temp directory")
        }
        let relative = components.dropFirst(depth)
        guard relative.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else {
            throw InspectionFailure("invalid \(method) output component")
        }
        self.root = base
        self.parents = Array(relative.dropLast())
        self.leaf = last
        self.method = method
        self.original = raw
    }

    func write(_ bytes: Data) throws {
        try create { sink in try sink(bytes) }
    }

    func copy(from staged: URL, maxBytes: UInt64) throws {
        let handle = try FileHandle(forReadingFrom: staged)
        defer { try? handle.close() }
        try create { sink in
            var remaining = maxBytes
            while let block = try handle.read(upToCount: 65_536), !block.isEmpty {
                guard UInt64(block.count) <= remaining else { throw InspectionFailure("recording exceeded maxBytes") }
                try sink(block)
                remaining -= UInt64(block.count)
            }
        }
    }
}
#endif
