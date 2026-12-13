import Foundation

/// On a manifest edit Cargo can retain an outdated hot-patch link unit.
/// Limit cleanup to the app's own units and the Rune family, preserving
/// unrelated dependencies and build scripts in both Cargo layouts.
enum DevFingerprints {
    static func manifestChanged(_ keys: [String]) -> Bool {
        let manifests = ["Cargo.toml", "Cargo.lock", ".cargo/config", ".cargo/config.toml"]
        return keys.contains { key in
            let path = key.replacingOccurrences(of: "\\", with: "/")
            return manifests.contains { name in path == name || path.hasSuffix("/" + name) }
        }
    }

    static func shouldClear(_ crate: String, package: String) -> Bool {
        if crate == "rune" || crate.hasPrefix("rune-") || crate.hasPrefix("rune_") { return true }
        return crate.replacingOccurrences(of: "-", with: "_") == package.replacingOccurrences(of: "-", with: "_")
    }

    private static func legacyCrate(_ folder: String) -> String? {
        guard let dash = folder.lastIndex(of: "-"), dash != folder.startIndex else { return nil }
        let suffix = folder[folder.index(after: dash)...]
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return String(folder[..<dash])
    }

    @discardableResult
    static func clear(target: URL, profile: String = DevConfiguration.hotProfile, package: String) -> Int {
        let root = target.appendingPathComponent(profile, isDirectory: true)
        let fm = FileManager.default
        func type(_ item: URL) -> FileAttributeType? {
            (try? fm.attributesOfItem(atPath: item.path))?[.type] as? FileAttributeType
        }
        func directories(_ folder: URL) -> [URL] {
            guard type(folder) == .typeDirectory else { return [] }
            let candidates = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return candidates.filter { type($0) == .typeDirectory }
        }
        func buildScript(_ folder: URL) -> Bool {
            guard let units = try? fm.contentsOfDirectory(atPath: folder.path) else { return true }
            return !units.isEmpty && units.allSatisfy { file in
                file.hasPrefix("run-build-script") || file.hasPrefix("build-script-") ||
                    file.hasPrefix("dep-build-script-") || file == "invoked.timestamp"
            }
        }
        guard type(root) == .typeDirectory else { return 0 }
        var count = 0
        for item in directories(root.appendingPathComponent(".fingerprint")) {
            if let name = legacyCrate(item.lastPathComponent), shouldClear(name, package: package),
               !buildScript(item), (try? fm.removeItem(at: item)) != nil { count += 1 }
        }
        for folder in directories(root.appendingPathComponent("build")) where shouldClear(folder.lastPathComponent, package: package) {
            for unit in directories(folder) {
                guard type(unit.appendingPathComponent("run")) != .typeDirectory else { continue }
                let fingerprint = unit.appendingPathComponent("fingerprint")
                if let kind = type(fingerprint), kind == .typeDirectory || kind == .typeRegular,
                   (try? fm.removeItem(at: fingerprint)) != nil { count += 1 }
            }
        }
        return count
    }
}
