import Foundation

struct PeerRewrite: Equatable {
    let url: String
    let revision: String
}

struct ManifestRewrite {
    let text: String
    let changed: Bool
    let runeDependencies: Int

    static func cargo(_ original: String, revision: String, requiredPatches: [String],
                      workspaceRoot: Bool, peer: PeerRewrite? = nil, name: String = "Cargo.toml") throws -> Self {
        let document = try ProjectTOML(original, name: name)
        let editor = TOMLChanges(document)
        let canonical = ProjectToolchain.cargo.repository
        var count = 0
        let wanted = Set(requiredPatches)

        func setRevision(_ spec: ProjectTOML.Value, _ value: String, canonicalURL: Bool) {
            if canonicalURL { editor.string(spec, "git", canonical) }
            editor.string(spec, "rev", value)
            editor.remove(spec, "branch")
            editor.remove(spec, "tag")
        }

        for entry in CargoPins.entries(document) {
            if entry.upstream {
                if !entry.patch { count += 1 }
                if workspaceRoot && entry.patch && !wanted.contains(entry.key) { continue }
                setRevision(entry.spec, revision, canonicalURL: true)
            } else if let peer, let url = entry.git, GitRepository.same(url, peer.url) {
                setRevision(entry.spec, peer.revision, canonicalURL: false)
            }
        }
        if workspaceRoot {
            let patch = document.root["patch"]
            let crates = patch?["crates-io"]
            if !wanted.isEmpty {
                if patch?.isTable == false { throw CLIError("[patch] must be a table") }
                if crates?.isTable == false { throw CLIError("[patch.crates-io] must be a table") }
            }
            let fixed = "{ git = \(ProjectTOML.quote(canonical)), rev = \(ProjectTOML.quote(revision)) }"
            if let crates, crates.isTable {
                for key in crates.keys {
                    guard let spec = crates[key] else { continue }
                    let ours = spec["git"]?.string.map { GitRepository.upstream($0, .cargo) } ?? false
                    if wanted.contains(key) {
                        if spec["path"] != nil {
                            throw CLIError("[patch.crates-io].\(key) points at a local path; Rune requires its own fork at this rev")
                        }
                        if ours { editor.remove(spec, "version") }
                        else { editor.set(crates, key, fixed) }
                    } else if ours { editor.remove(crates, key) }
                }
                for key in requiredPatches where crates[key] == nil { editor.set(crates, key, fixed) }
            } else if !requiredPatches.isEmpty {
                let records = requiredPatches.map { "\(ProjectTOML.key($0)) = \(fixed)" }
                if let patch, patch.kind == .inline {
                    editor.set(patch, "crates-io", "{ " + records.joined(separator: ", ") + " }")
                } else {
                    editor.appendSection(["[patch.crates-io]"] + records)
                }
            }
        }
        let result = try editor.finish()
        // Validate the edited form before any file in the plan is replaced.
        if result != original { _ = try ProjectTOML(result, name: name) }
        return Self(text: result, changed: result != original, runeDependencies: count)
    }

    static func swift(_ original: String, revision: String, peer: PeerRewrite? = nil) throws -> Self {
        let manifest = try SwiftProjectManifest(original)
        let source = manifest.source
        var edits = [SourceEdit](), count = 0
        for dependency in manifest.dependencies {
            guard let url = dependency.source else { continue }
            let desired: String
            if dependency.upstream {
                count += 1
                desired = revision
                let canonical = ProjectToolchain.swift.repository
                if url != canonical, let location = dependency.call.arguments.first(where: { $0.label == "url" }) {
                    edits.append(.init(source.range(location.valueRange), String(reflecting: canonical)))
                }
            } else if let peer, GitRepository.same(peer.url, url) {
                desired = peer.revision
            } else { continue }
            let selector = "revision: " + String(reflecting: desired)
            if let current = dependency.requirement {
                if current.label == "revision" && dependency.revision == desired { continue }
                edits.append(.init(source.range(current.range), selector))
            } else if let last = dependency.call.arguments.last {
                let offset = source.range(last.range).upperBound
                edits.append(.init(offset..<offset, ", " + selector))
            }
        }
        let result = try SourceEdit.apply(edits, to: source.bytes)
        if result != original { _ = try SwiftProjectManifest(result) }
        return Self(text: result, changed: result != original, runeDependencies: count)
    }
}

/// Each change refers to an existing table and a single child. Rebuild
/// touched inline tables in place, keeping all other source bytes and
/// trailing comments. Explicit and dotted tables use range edits.
private final class TOMLChanges {
    typealias Value = ProjectTOML.Value
    private struct Change { let key: String; let replacement: String? }
    private let source: ProjectTOML
    private let newline: String
    private var mutations = [ObjectIdentifier: [Change]]()
    private var edits = [SourceEdit]()
    private var additions = [Int: [String]]()
    private var sections = [[String]]()

    init(_ source: ProjectTOML) {
        self.source = source
        let end = source.bytes.firstIndex(of: 10) ?? 0
        newline = end > 0 && source.bytes[end - 1] == 13 ? "\r\n" : "\n"
    }

    func appendSection(_ records: [String]) { sections.append(records) }
    func set(_ table: Value, _ key: String, _ raw: String) {
        mutations[ObjectIdentifier(table), default: []].append(.init(key: key, replacement: raw))
    }
    func string(_ table: Value, _ key: String, _ text: String) {
        if table[key]?.string != text { set(table, key, ProjectTOML.quote(text)) }
    }
    func remove(_ table: Value, _ key: String) {
        if table[key] != nil {
            mutations[ObjectIdentifier(table), default: []].append(.init(key: key, replacement: nil))
        }
    }

    func finish() throws -> String {
        visit(source.root, prefix: [], anchor: source.root.end)
        for records in sections { additions[source.bytes.count, default: []] += [""] + records }
        for (offset, records) in additions {
            let separator = offset > 0 && source.bytes[offset - 1] != 10 ? newline : ""
            edits.append(.init(offset..<offset, separator + records.joined(separator: newline) + newline))
        }
        return try SourceEdit.apply(edits, to: source.bytes)
    }

    private func original(_ range: Range<Int>) -> String { String(decoding: source.bytes[range], as: UTF8.self) }

    private func erase(_ value: Value) {
        if let line = value.statement { edits.append(.init(line, "")); return }
        if let header = value.header { edits.append(.init(header, "")) }
        for key in value.keys {
            if let child = value[key] { erase(child) }
        }
        for item in value.items { erase(item) }
    }

    private func visit(_ table: Value, prefix: [String], anchor: Int) {
        guard table.kind == .table else { return }
        let changes = mutations[ObjectIdentifier(table)] ?? []
        let prefix = table.header != nil ? [] : prefix
        let anchor = table.header != nil ? table.end : anchor
        func insert(_ key: String, _ raw: String) {
            let fullKey = (prefix + [key]).map(ProjectTOML.key).joined(separator: ".")
            additions[anchor, default: []].append("\(fullKey) = \(raw)")
        }
        for key in table.keys {
            guard let child = table[key] else { continue }
            if let change = changes.last(where: { $0.key == key }) {
                if let replacement = change.replacement {
                    if child.statement != nil { edits.append(.init(child.range, replacement)) }
                    else { erase(child); insert(key, replacement) }
                } else { erase(child) }
            } else if child.kind == .table {
                visit(child, prefix: prefix + [key], anchor: anchor)
            } else if child.kind == .inline, touched(child), let rewritten = inline(child, required: false) {
                edits.append(.init(child.range, rewritten))
            }
        }
        for change in changes where table[change.key] == nil {
            if let raw = change.replacement { insert(change.key, raw) }
        }
    }

    /// A dotted key creates intermediate tables with no source range of
    /// their own. Leave the entire inline expression unchanged when none
    /// of those tables contains a dependency under edit.
    private func touched(_ value: Value) -> Bool {
        mutations[ObjectIdentifier(value)] != nil || value.keys.contains { key in
            guard let child = value[key], child.isTable else { return false }
            return touched(child)
        }
    }

    private func inline(_ table: Value, required: Bool) -> String? {
        let changes = mutations[ObjectIdentifier(table)] ?? []
        var changed = required || !changes.isEmpty
        var parts = [String]()
        for key in table.keys {
            guard let child = table[key] else { continue }
            if let change = changes.last(where: { $0.key == key }) {
                if let value = change.replacement { parts.append("\(ProjectTOML.key(key)) = \(value)") }
            } else if child.isTable, let value = inline(child, required: child.kind == .table) {
                changed = true
                parts.append("\(ProjectTOML.key(key)) = \(value)")
            } else if let statement = child.statement {
                parts.append(original(statement))
            }
        }
        guard changed else { return nil }
        for change in changes where table[change.key] == nil {
            if let value = change.replacement { parts.append("\(ProjectTOML.key(change.key)) = \(value)") }
        }
        return parts.isEmpty ? "{}" : "{ " + parts.joined(separator: ", ") + " }"
    }
}
