import Foundation

/// Metadata shared by the offline Metal compiler and runtime loader.
/// A shader's function names can outlive changes to its bindings or math.
enum MetallibManifest {
    static func fnv64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }

    static let platforms = ["macos", "ios", "ios_sim"]

    static func compilerFlags(for platform: String) -> String? {
        let target: String
        switch platform {
        case "macos": target = "-mmacosx-version-min=13.0"
        case "ios": target = "-mios-version-min=16.0"
        case "ios_sim": target = "-mios-simulator-version-min=16.0"
        default: return nil
        }
        return "-std=metal3.0 \(target) -fpreserve-invariance -Wno-unused-const-variable -Wno-unused-variable -O2"
    }

    /// The same MSL is used for three different binary formats. Bind each
    /// artifact to the source revision, compiler arguments and SDK target.
    static func checksum(_ data: Data, source: UInt64, platform: String) -> UInt64? {
        guard let flags = compilerFlags(for: platform), data.starts(with: "MTLB".utf8) else { return nil }
        var hash = fnv64("metallib:\(platform):\(source):\(flags)\0")
        data.withUnsafeBytes { bytes in
            for byte in bytes {
                hash ^= UInt64(byte)
                hash &*= 0x0000_0100_0000_01b3
            }
        }
        return hash
    }

    /// One bad row must not disable an unrelated library. A repeated name
    /// is ambiguous even when the first or last occurrence looks valid.
    static func parse(_ text: String) -> [String: UInt64] {
        var seen: Set<String> = []
        var rows: [String: UInt64] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let row = line.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            guard !row.isEmpty, !row.hasPrefix("#") else { continue }
            let parts = row.split(separator: "\t", omittingEmptySubsequences: false)
            guard let first = parts.first, !first.isEmpty else { continue }
            let name = String(first)
            guard seen.insert(name).inserted else {
                rows.removeValue(forKey: name)
                continue
            }
            guard parts.count == 2, parts[1].utf8.count == 16, parts[1].allSatisfy(\.isHexDigit),
                  let hash = UInt64(parts[1], radix: 16) else { continue }
            rows[name] = hash
        }
        return rows
    }

    /// Each candidate supplies both its manifest and its binary. Never use
    /// one bundle's matching row to authorize another bundle's library, or
    /// the application's default library with overlapping entry names.
    static func verified<Candidate, Library>(
        named name: String, sourceHash: UInt64, in candidates: [Candidate],
        manifest: (Candidate) -> [String: UInt64]?, load: (Candidate) -> Library?
    ) -> Library? {
        for candidate in candidates where manifest(candidate)?[name] == sourceHash {
            if let library = load(candidate) { return library }
        }
        return nil
    }
}
