// Shared native_menu/plan.rs. The fallback painted bar also supports .app,
// unlike the native bars on Windows and Linux.
enum NativeMenuPlan {
    static func topRank(_ name: String) -> UInt8 {
        switch name {
        case "File": 1
        case "Edit": 2
        case "Window": 4
        case "Help": 5
        default: 3
        }
    }

    static func groups<State>(_ items: [NativeMenuItem<State>]) -> [(name: String, items: [NativeMenuItem<State>])] {
        var groups: [(name: String, items: [NativeMenuItem<State>])] = []
        for item in items {
            guard case .named(let name) = item.location else { continue }
            if let index = groups.firstIndex(where: { $0.name.utf8.elementsEqual(name.utf8) }) {
                groups[index].items.append(item)
            } else {
                let position = groups.firstIndex { topRank($0.name) > topRank(name) } ?? groups.count
                groups.insert((name, [item]), at: position)
            }
        }
        return groups
    }

    static func matches(chord: Chord?, shortcut: ParsedShortcut?, platform: KeyPlatform,
                        physical: PhysicalKeyCode?, logical: KeyEvent?, mods: Mods) -> Bool {
        if let logical, chord?.matches(logical, on: platform) == true { return true }
        guard let shortcut else { return false }
        let name = shortcut.keyName
        let alnum = name.utf8.count == 1 && name.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))
        }
        // Alphanumerics follow the active layout when a logical key is known.
        if alnum && logical != nil { return false }
        guard let physical,
              let pressed = try? ParsedShortcut.fromPhysicalKey(physical, mods: mods, platform: platform) else { return false }
        return pressed == shortcut
    }
}
