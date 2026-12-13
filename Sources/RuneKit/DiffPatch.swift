import Foundation

public extension FileDiff {
    /// Parse a full-context patch and bound its hunks in a single pass, before
    /// computing side-by-side pairs or any intra-line change ranges.
    static func parseFolded(_ patch: String, context: Int) -> [FileDiff] {
        parseUnpaired(patch).map { file in
            var result = file.foldUnpaired(context: context)
            DiffPairs.pairLines(&result.hunks)
            return result
        }
    }

    /// Generate a Git-style unified patch, including path, mode and binary
    /// metadata. Only hunk contents are written, independent of source backing.
    func patch() -> String {
        let old = oldPath == "/dev/null" ? newPath : oldPath
        let new = newPath == "/dev/null" ? oldPath : newPath
        let a = Self.quotePath("a/", old, force: old != new && old.contains(" b/"))
        let b = Self.quotePath("b/", new)
        var output = "diff --git \(a) \(b)\n"
        let modeChange: String
        if let oldMode, let newMode, oldMode != newMode {
            modeChange = "old mode \(oldMode)\nnew mode \(newMode)\n"
        } else {
            modeChange = ""
        }
        switch status {
        case .added: output += "new file mode \(newMode ?? "100644")\n"
        case .deleted: output += "deleted file mode \(oldMode ?? "100644")\n"
        case .renamed, .copied:
            output += modeChange
            if let similarity { output += "similarity index \(similarity)%\n" }
            let verb = status == .copied ? "copy" : "rename"
            output += "\(verb) from \(Self.quotePath("", old))\n"
            output += "\(verb) to \(Self.quotePath("", new))\n"
        case .modified: output += modeChange
        }
        if isBinary {
            output += "Binary files \(Self.quotePath("a/", old)) and \(b) differ\n"
            return output
        }
        guard !hunks.isEmpty else { return output }
        let oldHeader = status == .added ? "/dev/null" : Self.quotePath("a/", old)
        let newHeader = status == .deleted ? "/dev/null" : b
        output += "--- \(oldHeader)\n+++ \(newHeader)\n"
        for hunk in hunks {
            hunk.appendUnifiedHeader(to: &output)
            output.append("\n")
            for line in hunk.lines {
                switch line.kind {
                case .context: output.append(" ")
                case .addition: output.append("+")
                case .deletion: output.append("-")
                }
                output.append(line.text)
                output.append("\n")
                if line.noNewline { output.append("\\ No newline at end of file\n") }
            }
        }
        return output
    }

    private static func quotePath(_ prefix: String, _ path: String, force: Bool = false) -> String {
        guard force || path.unicodeScalars.first?.properties.isWhitespace == true ||
            path.unicodeScalars.last?.properties.isWhitespace == true ||
            path.utf8.contains(where: { $0 < 32 || $0 == 127 || $0 == 34 || $0 == 92 }) else {
            return prefix + path
        }
        var result = "\"" + prefix
        for scalar in path.unicodeScalars {
            switch scalar.value {
            case 92: result.append("\\\\")
            case 34: result.append("\\\"")
            case 10: result.append("\\n")
            case 13: result.append("\\r")
            case 9: result.append("\\t")
            case 0..<32, 127:
                let digits = String(scalar.value, radix: 8)
                result += "\\" + String(repeating: "0", count: 3 - digits.count) + digits
            default: result.unicodeScalars.append(scalar)
            }
        }
        result.append("\"")
        return result
    }
}
