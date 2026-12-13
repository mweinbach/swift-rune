import Foundation

enum DevChange: Equatable {
    case patch(files: [String])
    case waitForSyntax(file: String, error: String)
    case restart(reason: String)

    /// Every edited source must parse before comparing any contracts.
    /// During an incomplete editor save neither generation is installed.
    static func classify(crateKey: String, patterns: [String], kind: ProjectToolchain,
                         before: ProjectSnapshot, after: ProjectSnapshot,
                         validate: ((String, Data) throws -> Void)? = nil) -> Self? {
        let diff = ProjectSnapshotDiff(before: before, after: after)
        if diff.isEmpty { return nil }
        if !diff.added.isEmpty || !diff.removed.isEmpty {
            let paths = (diff.added + diff.removed).sorted(by: ProjectWatch.less)
            return .restart(reason: "files added/removed: " + paths.joined(separator: ", "))
        }
        let prefix = crateKey.hasSuffix("/") ? crateKey : crateKey + "/"
        let suffix = kind == .swift ? ".swift" : ".rs"
        let outside = diff.modified.filter { key in
            !key.hasPrefix(prefix) || !key.hasSuffix(suffix) ||
                !ProjectGlob.matchesAny(String(key.dropFirst(prefix.count)), patterns: patterns)
        }
        if !outside.isEmpty { return .restart(reason: "outside --patch globs: " + outside.joined(separator: ", ")) }

        var edits = [(String, String, String)]()
        var swift = [(String, SwiftLayoutGuard, SwiftLayoutGuard)]()
        var rust = [(String, RustLayoutGuard, RustLayoutGuard)]()
        for key in diff.modified {
            guard let old = before[key], let new = after[key], let a = String(data: old, encoding: .utf8),
                  let b = String(data: new, encoding: .utf8) else { return .restart(reason: "non-UTF-8 edit in \(key)") }
            do {
                try validate?(key, new)
                switch kind {
                case .swift:
                    swift.append((key, try SwiftLayoutGuard(a), try SwiftLayoutGuard(b)))
                case .cargo:
                    let next = try RustLayoutGuard(b, crateContext: true)
                    let previous = try RustLayoutGuard(a, crateContext: true)
                    rust.append((key, previous, next))
                    edits.append((key, a, b))
                }
            } catch { return .waitForSyntax(file: key, error: error.localizedDescription) }
        }

        func restart(_ key: String) -> Self {
            .restart(reason: "\(key) (declaration, state schema, signature, startup code, or persistent macro changed)")
        }
        for (key, old, new) in swift where old != new { return restart(key) }
        if rust.isEmpty { return .patch(files: diff.modified) }

        // Include the old and new forms of other edits so a simultaneous
        // type change cannot hide a cross-file const-generic dependency.
        let modified = Set(diff.modified)
        var unchanged = [RustLayoutGuard]()
        var fullContext = true
        for (key, bytes) in before where key.hasSuffix(".rs") && !modified.contains(key) {
            guard let text = String(data: bytes, encoding: .utf8) else { continue }
            guard let parsed = try? RustLayoutGuard(text, crateContext: true) else {
                fullContext = false
                break
            }
            unchanged.append(parsed)
        }
        for (index, (key, a, b)) in rust.enumerated() {
            if fullContext {
                var siblings = unchanged
                for (other, left, right) in rust where other != key { siblings += [left, right] }
                let pinned = RustLayoutGuard.pinnedNames(in: siblings)
                if a.contract(pinnedElsewhere: pinned) != b.contract(pinnedElsewhere: pinned) { return restart(key) }
            } else {
                // An unreadable sibling means public scalar constants may
                // escape this file. Use the more restrictive local proof.
                if RustLayoutGuard.check(edits[index].1, edits[index].2) != .compatible { return restart(key) }
            }
        }
        return .patch(files: diff.modified)
    }
}
