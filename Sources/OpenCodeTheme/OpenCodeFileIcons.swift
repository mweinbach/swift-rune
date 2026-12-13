import Foundation
import Rune

/// File and folder badges from @opencode/ui. Explicit filename mappings
/// precede extension lookup, including compound suffixes such as d.ts.
public enum OpenCodeFileIcons {
    public typealias FolderPair = (closed: OpenCodeIconData, open: OpenCodeIconData)
    public static let all: [SVGIcon] = allData.map(\.svgIcon)

    struct State {
        var table = IconPack.Table()
        var files: [String: OpenCodeIconData] = [:]
        var suffixes: [String: OpenCodeIconData] = [:]
        var folders: [String: FolderPair] = [:]
        var mappings: Int { files.count + suffixes.count + folders.count }
    }

    private static let registry = IconPack.Registry(State())

    public static func hasRegisteredPack() -> Bool {
        let state = registry.snapshot
        return !state.table.icons.isEmpty || state.mappings != 0
    }

    public static func data(named name: String) -> OpenCodeIconData? {
        inlineData(name) ?? registry.snapshot.table.icons[name]
    }

    public static func byName(_ name: String) -> SVGIcon? { data(named: name)?.svgIcon }

    public static func byFileName(_ name: String) -> OpenCodeIconData? {
        fileNames[name].flatMap(inlineData) ?? registry.snapshot.files[name]
    }

    public static func byExtension(_ ext: String) -> OpenCodeIconData? {
        extensions[ext].flatMap(inlineData) ?? registry.snapshot.suffixes[ext]
    }

    private static func inlineFolder(_ name: String) -> FolderPair? {
        guard let pair = folderNames[name], let closed = inlineData(pair[0]), let open = inlineData(pair[1])
        else { return nil }
        return (closed, open)
    }

    public static func byFolderName(_ name: String) -> FolderPair? {
        inlineFolder(name) ?? registry.snapshot.folders[name]
    }

    /// Inspect just the last nonempty component. Tree rows usually supply
    /// an already lowercase ASCII filename, often under a long prefix.
    static func basename(_ path: String) -> String {
        let bytes = path.utf8
        var end = bytes.endIndex
        var start = end
        var needsFolding = false
        while start != bytes.startIndex {
            let previous = bytes.index(before: start)
            let byte = bytes[previous]
            if byte == 0x2F || byte == 0x5C {
                if start != end { break }
                end = previous
            } else if byte >= 128 || (65...90).contains(byte) {
                needsFolding = true
            }
            start = previous
        }
        let name = path[start..<end]
        return needsFolding ? name.lowercased() : String(name)
    }

    public static func fileData(_ path: String) -> OpenCodeIconData {
        let name = basename(path)
        if let known = fileNames[name].flatMap(inlineData) { return known }
        let state = registry.snapshot
        if let exact = state.files[name] { return exact }
        var suffix = name[...]
        while !suffix.isEmpty {
            if suffix.utf8.count <= IconPack.maxName {
                let key = String(suffix)
                if let hit = extensions[key].flatMap(inlineData) ?? state.suffixes[key] { return hit }
            }
            guard let dot = suffix.firstIndex(of: ".") else { break }
            suffix = suffix[suffix.index(after: dot)...]
        }
        return documentData
    }

    public static func file(_ path: String) -> SVGIcon { fileData(path).svgIcon }

    public static func folderData(_ path: String, expanded: Bool = false) -> OpenCodeIconData {
        let name = basename(path)
        let state = registry.snapshot
        for key in [name, ".\(name)", "_\(name)", "__\(name)__"] {
            if let pair = inlineFolder(key) ?? state.folders[key] {
                return expanded ? pair.open : pair.closed
            }
        }
        return expanded ? folderOpenData : folderData
    }

    public static func folder(_ path: String, expanded: Bool = false) -> SVGIcon {
        folderData(path, expanded: expanded).svgIcon
    }

    /// Installs an object with optional icons, fileNames, fileExtensions and
    /// folderNames tables. Each folder maps to a closed and open icon pair.
    /// Returns the number of new icons, excluding mapping-only additions.
    @discardableResult
    public static func registerFileIconsJSON(_ json: String) throws -> Int {
        try register(json, into: registry)
    }

    static func register(_ json: String, into registry: IconPack.Registry<State>) throws -> Int {
        let input = try ParsedPack(json)
        return try registry.register { state in
            let count = state.table.icons.count
            for icon in input.icons.values where inlineData(icon.name) == nil && state.table.icons[icon.name] == nil {
                try state.table.insert(icon)
            }
            func resolve(_ name: String) throws -> OpenCodeIconData {
                try IconPack.name(name, "File icon target")
                guard let icon = inlineData(name) ?? state.table.icons[name] else {
                    throw IconPackError("Unknown file icon \(name)")
                }
                return icon
            }
            // Validate targets even if their keys are already mapped. Duplicate
            // keys never override built-ins or previous successful packs.
            for (key, name) in input.fileNames {
                let icon = try resolve(name)
                if fileNames[key] == nil, state.files[key] == nil { state.files[key] = icon }
            }
            for (key, name) in input.fileExtensions {
                let icon = try resolve(name)
                if extensions[key] == nil, state.suffixes[key] == nil { state.suffixes[key] = icon }
            }
            for (key, names) in input.folderNames {
                let pair = try (resolve(names.0), resolve(names.1))
                if folderNames[key] == nil, state.folders[key] == nil { state.folders[key] = pair }
            }
            guard state.mappings <= IconPack.maxMappings else {
                throw IconPackError("File icon registry exceeds \(IconPack.maxMappings) dynamic mappings")
            }
            return state.table.icons.count - count
        }
    }

    #if !OpenCodeSlimWebIcons
    /// Emit the non-core definitions and lookup tables for a slim build.
    public static func exportExtraJSON() -> String {
        var icons: [String: IconPack.Definition] = [:]
        for icon in allData where !coreNames.contains(icon.name) {
            icons[icon.name] = .init(icon)
        }
        let extra = FilePack(icons: icons, fileNames: fileNames, fileExtensions: extensions, folderNames: folderNames)
        return IconPack.export(extra)
    }

    private struct FilePack: Encodable {
        var icons: [String: IconPack.Definition]
        var fileNames: [String: String]
        var fileExtensions: [String: String]
        var folderNames: [String: [String]]
    }
    #endif

    /// Parse first, then resolve the complete set of references under the
    /// registry lock. A mapping may precede its icon in the JSON.
    private struct ParsedPack {
        var icons: [String: OpenCodeIconData] = [:]
        var fileNames: [String: String] = [:]
        var fileExtensions: [String: String] = [:]
        var folderNames: [String: (String, String)] = [:]

        init(_ json: String) throws {
            var input = try IconPackJSON(json, kind: "File")
            try input.object { scanner, field in
                switch field {
                case "icons":
                    icons.removeAll(keepingCapacity: true)
                    try scanner.object { value, name in
                        try IconPack.name(name, "File icon name")
                        icons[name] = try value.icon(name)
                    }
                case "fileNames":
                    fileNames = try Self.mappings(&scanner, field, Self.target)
                case "fileExtensions":
                    fileExtensions = try Self.mappings(&scanner, field, Self.target)
                case "folderNames":
                    folderNames = try Self.mappings(&scanner, field) { value in
                        var closed: String?
                        var open: String?
                        try value.array { element in
                            guard open == nil else { throw IconPackError("Expected two folder icon names") }
                            if closed == nil { closed = try Self.target(&element) }
                            else { open = try Self.target(&element) }
                        }
                        guard let closed, let open else { throw IconPackError("Expected two folder icon names") }
                        return (closed, open)
                    }
                default: try scanner.skipValue()
                }
            }
            try input.finish()
        }

        private static func target(_ scanner: inout IconPackJSON) throws -> String {
            let name = try scanner.string()
            try IconPack.name(name, "File icon target")
            return name
        }

        private static func mappings<T>(_ input: inout IconPackJSON, _ field: String,
                                        _ parse: (inout IconPackJSON) throws -> T) throws -> [String: T] {
            var result: [String: T] = [:]
            try input.object { scanner, name in
                try IconPack.name(name, field)
                let folded = name.lowercased()
                try IconPack.name(folded, field)
                result[folded] = try parse(&scanner)
            }
            return result
        }
    }
}
