import Foundation

extension DevMirror {
    func packageKey(_ name: String?, in snapshot: ProjectSnapshot) -> String {
        let prefix = crateKey.last == "/" ? String(crateKey.dropLast()) : crateKey
        guard let name else { return prefix }
        func matches(_ manifest: String) -> Bool {
            Self.cargo(manifest, in: snapshot)?["package"]?["name"]?.string == name
        }
        let suffix = "/Cargo.toml"
        if matches(prefix + suffix) { return prefix }
        if let key = snapshot.keys.sorted(by: ProjectWatch.less).first(where: { $0.hasSuffix(suffix) && matches($0) }) {
            return String(key.dropLast(suffix.count))
        }
        return prefix
    }

    func binEntryKeys(in snapshot: ProjectSnapshot, package: String? = nil, bin: String? = nil) -> [String] {
        let prefix = packageKey(package, in: snapshot)
        let manifest = Self.cargo(prefix + "/Cargo.toml", in: snapshot)
        let metadata = manifest?["package"]
        let name = metadata?["name"]?.string
        let main = prefix + "/src/main.rs"
        let binFolder = prefix + "/src/bin/"
        var candidates = [(String?, String)](), seen = Set<String>()
        for table in manifest?["bin"]?.items ?? [] {
            let binary = table["name"]?.string
            var choices = [String]()
            if let declared = table["path"]?.string {
                choices.append(prefix + "/" + ProjectGlob.normalize(declared))
            } else if let binary {
                if name == binary { choices.append(main) }
                choices += [binFolder + binary + ".rs", binFolder + binary + "/main.rs"]
            }
            if let key = choices.first(where: { snapshot[$0] != nil }) {
                seen.insert(key)
                candidates.append((binary, key))
            }
        }
        if metadata?["autobins"]?.bool != false {
            if snapshot[main] != nil && seen.insert(main).inserted { candidates.append((name, main)) }
            for key in snapshot.keys where key.hasPrefix(binFolder) {
                let relative = key.dropFirst(binFolder.count)
                let binary: String
                if !relative.contains("/"), relative.hasSuffix(".rs") { binary = String(relative.dropLast(3)) }
                else if let slash = relative.firstIndex(of: "/"), relative[slash...] == "/main.rs" {
                    binary = String(relative[..<slash])
                } else { continue }
                if seen.insert(key).inserted { candidates.append((binary, key)) }
            }
        }
        if let target = bin ?? metadata?["default-run"]?.string {
            let matched = Set(candidates.compactMap { $0.0 == target ? $0.1 : nil })
            if !matched.isEmpty { return matched.sorted(by: ProjectWatch.less) }
        }
        if !seen.isEmpty { return seen.sorted(by: ProjectWatch.less) }
        return snapshot[main] == nil ? [] : [main]
    }

    /// Force Cargo to relink the selected entry on a warm target. Atomic
    /// replacement preserves the bytes and releases the old read handle
    /// before the Windows rename.
    @discardableResult
    func touchBinEntries(_ snapshot: ProjectSnapshot, package: String?, bin: String?) throws -> [URL] {
        let fm = FileManager.default
        func modified(_ file: URL) -> Date? {
            (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        }
        var touched = [URL]()
        for key in binEntryKeys(in: snapshot, package: package, bin: bin) {
            let file = try destination(key)
            guard ProjectEnvironment.isFile(file) else { continue }
            let before = modified(file)
            try Self.write(try ProjectWatch.read(file), to: file)
            if let before, let after = modified(file), after <= before {
                for interval in [0.01, 1.0] {
                    let target = before.addingTimeInterval(interval)
                    try? fm.setAttributes([.modificationDate: target], ofItemAtPath: file.path)
                    if let new = modified(file), new > before { break }
                }
            }
            touched.append(file)
        }
        return touched
    }
}
