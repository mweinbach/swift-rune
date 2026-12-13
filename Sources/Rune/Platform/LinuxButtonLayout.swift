import Foundation

extension LinuxTitlebar {
    /// KWin uses the kdecoration2 one-letter button codes. When only the
    /// left side is customized KWin keeps its default HIAX on the right.
    public static func parseKwinrcButtonLayout(_ contents: String) -> ButtonLayout? {
        var left: String?, right: String?
        settings(in: contents, section: "org.kde.kdecoration2", caseInsensitive: false) { key, value in
            if key == "ButtonsOnLeft" { left = value }
            if key == "ButtonsOnRight" { right = value }
        }
        guard left != nil || right != nil else { return nil }
        func buttons(_ codes: String) -> [String] {
            codes.compactMap {
                switch $0 {
                case "I": "minimize"
                case "A": "maximize"
                case "X": "close"
                default: nil
                }
            }
        }
        return ButtonLayout.fromSides(leading: buttons(left ?? ""), trailing: buttons(right ?? "HIAX"))
    }

    public static func parseGTKSettingsIniButtonLayout(_ contents: String) -> ButtonLayout? {
        var layout: String?
        settings(in: contents, section: "Settings", caseInsensitive: true) { key, value in
            if key.lowercased() == "gtk-decoration-layout" {
                layout = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        return layout.map(ButtonLayout.parse)
    }

    private static func settings(in contents: String, section: String, caseInsensitive: Bool,
                                 apply: (String, String) -> Void) {
        var inside = false
        let lines = contents.first == "\u{feff}" ? contents.dropFirst() : contents[...]
        for raw in lines.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                let name = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                inside = caseInsensitive ? name.lowercased() == section.lowercased() : name == section
            } else if inside, let eq = line.firstIndex(of: "=") {
                apply(line[..<eq].trimmingCharacters(in: .whitespaces),
                      line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces))
            }
        }
    }

    public static func resolveButtonLayoutFallback(
        isKde: Bool, kwinrc: () -> ButtonLayout?, gsettings: () -> ButtonLayout?, gtkIni: () -> ButtonLayout?
    ) -> ButtonLayout? {
        isKde ? kwinrc() ?? gtkIni() : gsettings() ?? gtkIni() ?? kwinrc()
    }
}
