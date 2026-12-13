import Foundation

// MARK: - CSS Color Module Level 4 Parsing & Hex Normalization (crates/rune-edit/src/html/color.rs)

/// CSS Color Module Level 4 parsing and `#rrggbb` hex normalization for `RichMark.color`.
public enum HTMLColor: Sendable {
    /// Normalize a `#rgb` or `#rrggbb` hex colour (trimmed, ASCII case-insensitive) to lowercase
    /// `#rrggbb`. Returns `nil` for any other input.
    public static func normalizeHex(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("#") else { return nil }
        let hex = s.dropFirst()
        let bytes = Array(hex.utf8)
        guard bytes.allSatisfy(isASCIIHexDigit) else { return nil }
        switch bytes.count {
        case 3:
            var out = "#"
            out.reserveCapacity(7)
            for b in bytes {
                let lo = Character(UnicodeScalar(asciiLower(b)))
                out.append(lo)
                out.append(lo)
            }
            return out
        case 6:
            var out = "#"
            out.reserveCapacity(7)
            for b in bytes {
                out.append(Character(UnicodeScalar(asciiLower(b))))
            }
            return out
        default:
            return nil
        }
    }

    /// Parse a CSS `color` value into normalized lowercase `#rrggbb`.
    ///
    /// Accepts CSS Color Module Level 4 hex (`#rgb`, `#rrggbb`, opaque/translucent `#rgba` and
    /// `#rrggbbaa`), `rgb()`/`rgba()` (comma or space syntax, numbers or percentages),
    /// `hsl()`/`hsla()`, and all 148 standard CSS named colours, with optional trailing `!important`.
    /// Returns `nil` for `currentColor`, `transparent`, `var(...)`, fully transparent alpha (`0`),
    /// keywords like `inherit`/`initial`/`unset`, and invalid syntax.
    public static func parseCSSColor(_ raw: String) -> String? {
        let s = stripImportant(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !s.isEmpty else { return nil }

        if s.hasPrefix("#") {
            let hex = s.dropFirst()
            let bytes = Array(hex.utf8)
            guard bytes.allSatisfy(isASCIIHexDigit) else { return nil }
            switch bytes.count {
            case 3, 6:
                return normalizeHex(s)
            case 4:
                if bytes[3] == 0x30 { return nil } // '0'
                var out = "#"
                out.reserveCapacity(7)
                for b in bytes[0..<3] {
                    let lo = Character(UnicodeScalar(asciiLower(b)))
                    out.append(lo)
                    out.append(lo)
                }
                return out
            case 8:
                if bytes[6] == 0x30 && bytes[7] == 0x30 { return nil }
                var out = "#"
                out.reserveCapacity(7)
                for b in bytes[0..<6] {
                    out.append(Character(UnicodeScalar(asciiLower(b))))
                }
                return out
            default:
                return nil
            }
        }

        if s.contains("(") {
            guard let color = parseFunctionalRGBA(s), color.alpha > 0 else { return nil }
            return color.hex
        }

        return lookupNamedColor(s)
    }

    /// Parse a legacy HTML `<font color="...">` attribute value into lowercase `#rrggbb`.
    /// Accepts CSS colours plus bare 3- or 6-digit hex strings without a leading `#`.
    public static func parseFontColor(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let c = parseCSSColor(s) {
            return c
        }
        let bytes = Array(s.utf8)
        if (bytes.count == 3 || bytes.count == 6) && bytes.allSatisfy(isASCIIHexDigit) {
            return normalizeHex("#" + s)
        }
        return nil
    }

    // MARK: - Helpers

    private static func isASCIIHexDigit(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
    }

    private static func asciiLower(_ b: UInt8) -> UInt8 {
        (b >= 0x41 && b <= 0x5A) ? (b + 32) : b
    }

    private static func stripImportant(_ s: String) -> String {
        guard let bang = s.lastIndex(of: "!") else { return s }
        let after = s[s.index(after: bang)...].trimmingCharacters(in: .whitespacesAndNewlines)
        if after.lowercased() == "important" {
            return String(s[..<bang]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    private static func splitColorArgs(_ inner: String) -> ((String, String, String), String?)? {
        if inner.contains(",") {
            guard !inner.contains("/") else { return nil }
            let parts = inner.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard parts.allSatisfy({ !$0.isEmpty }) else { return nil }
            switch parts.count {
            case 3: return ((parts[0], parts[1], parts[2]), nil)
            case 4: return ((parts[0], parts[1], parts[2]), parts[3])
            default: return nil
            }
        } else {
            let rgbPart: String
            let alphaPart: String?
            if let slash = inner.firstIndex(of: "/") {
                let right = inner[inner.index(after: slash)...]
                guard !right.contains("/") else { return nil }
                let trimmedAlpha = right.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedAlpha.isEmpty else { return nil }
                rgbPart = inner[..<slash].trimmingCharacters(in: .whitespacesAndNewlines)
                alphaPart = trimmedAlpha
            } else {
                rgbPart = inner
                alphaPart = nil
            }
            let parts = rgbPart.split(whereSeparator: \.isWhitespace).map(String.init)
            guard parts.count == 3 else { return nil }
            return ((parts[0], parts[1], parts[2]), alphaPart)
        }
    }

    /// CSS accepts signed decimal and scientific notation. Swift Float also
    /// accepts hexadecimal mantissas, so reject those before conversion.
    private static func decimal(_ token: Substring) -> Float? {
        guard !token.utf8.contains(120), !token.utf8.contains(88),
              let value = Float(token), value.isFinite else { return nil }
        return value
    }

    private static func parseNumber(_ token: String) -> (Float, Bool)? {
        let percent = token.hasSuffix("%")
        guard let value = decimal(percent ? token.dropLast() : token[...]) else { return nil }
        return (value, percent)
    }

    private static func parseAlpha(_ tok: String) -> Float? {
        guard let (value, pct) = parseNumber(tok) else { return nil }
        return min(max(pct ? value / 100 : value, 0), 1)
    }

    private static func parseRGBChannel(_ tok: String) -> UInt8? {
        guard let (value, pct) = parseNumber(tok) else { return nil }
        return UInt8(min(max(pct ? value * 2.55 : value, 0), 255).rounded())
    }

    private static func formatHex(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> String {
        let hexChars: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f"]
        var out = "#"
        out.reserveCapacity(7)
        for v in [r, g, b] {
            out.append(hexChars[Int(v >> 4)])
            out.append(hexChars[Int(v & 0x0F)])
        }
        return out
    }

    /// CSS text editing stores an opaque color, while an SVG paint also needs the parsed alpha.
    internal static func parseFunctionalRGBA(_ value: String) -> (hex: String, alpha: Float)? {
        guard let open = value.firstIndex(of: "("), value.hasSuffix(")") else { return nil }
        let name = value[..<open].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inner = value[value.index(after: open)..<value.index(before: value.endIndex)]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.contains("("), !inner.contains(")"),
              let ((a, b, c), rawAlpha) = splitColorArgs(inner),
              let alpha = parseAlpha(rawAlpha ?? "1") else { return nil }
        let hex: String?
        switch name {
        case "rgb", "rgba": hex = parseRGBFn(a, b, c)
        case "hsl", "hsla": hex = parseHSLFn(a, b, c)
        default: return nil
        }
        guard let hex else { return nil }
        return (hex, alpha)
    }

    private static func parseRGBFn(_ rs: String, _ gs: String, _ bs: String) -> String? {
        guard let r = parseRGBChannel(rs),
              let g = parseRGBChannel(gs),
              let b = parseRGBChannel(bs) else { return nil }
        return formatHex(r, g, b)
    }

    private static func parseHueDeg(_ tok: String) -> Float? {
        let lower = tok.lowercased()
        let deg: Float
        if lower.hasSuffix("deg") {
            guard let v = decimal(lower.dropLast(3)) else { return nil }
            deg = v
        } else if lower.hasSuffix("grad") {
            guard let v = decimal(lower.dropLast(4)) else { return nil }
            deg = v * 0.9
        } else if lower.hasSuffix("rad") {
            guard let v = decimal(lower.dropLast(3)) else { return nil }
            deg = v * Float(180.0 / Double.pi)
        } else if lower.hasSuffix("turn") {
            guard let v = decimal(lower.dropLast(4)) else { return nil }
            deg = v * 360.0
        } else {
            guard let v = decimal(lower[...]) else { return nil }
            deg = v
        }
        guard deg.isFinite else { return nil }
        let rem = deg.truncatingRemainder(dividingBy: 360.0)
        return rem < 0 ? rem + 360.0 : rem
    }

    private static func parsePercentUnit(_ tok: String) -> Float? {
        tok.hasSuffix("%") ? parseAlpha(tok) : nil
    }

    private static func parseHSLFn(_ hs: String, _ ss: String, _ ls: String) -> String? {
        guard let h = parseHueDeg(hs),
              let s = parsePercentUnit(ss),
              let l = parsePercentUnit(ls) else { return nil }
        let h30 = h / 30.0
        let a = s * min(l, 1.0 - l)
        func channel(_ n: Float) -> UInt8 {
            let k = (n + h30).truncatingRemainder(dividingBy: 12.0)
            let clamped = min(max(min(k - 3.0, 9.0 - k), -1.0), 1.0)
            let c = l - a * clamped
            return UInt8(min(max(c * 255.0, 0.0), 255.0).rounded())
        }
        return formatHex(channel(0.0), channel(8.0), channel(4.0))
    }

    private static func lookupNamedColor(_ name: String) -> String? {
        guard name.utf8.count <= 20, name.utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
        let key = name.lowercased()
        return namedColors[key]
    }

    /// All 148 standard CSS Color Module Level 4 named colours.
    public static let namedColors: [String: String] = [
        "aliceblue": "#f0f8ff",
        "antiquewhite": "#faebd7",
        "aqua": "#00ffff",
        "aquamarine": "#7fffd4",
        "azure": "#f0ffff",
        "beige": "#f5f5dc",
        "bisque": "#ffe4c4",
        "black": "#000000",
        "blanchedalmond": "#ffebcd",
        "blue": "#0000ff",
        "blueviolet": "#8a2be2",
        "brown": "#a52a2a",
        "burlywood": "#deb887",
        "cadetblue": "#5f9ea0",
        "chartreuse": "#7fff00",
        "chocolate": "#d2691e",
        "coral": "#ff7f50",
        "cornflowerblue": "#6495ed",
        "cornsilk": "#fff8dc",
        "crimson": "#dc143c",
        "cyan": "#00ffff",
        "darkblue": "#00008b",
        "darkcyan": "#008b8b",
        "darkgoldenrod": "#b8860b",
        "darkgray": "#a9a9a9",
        "darkgreen": "#006400",
        "darkgrey": "#a9a9a9",
        "darkkhaki": "#bdb76b",
        "darkmagenta": "#8b008b",
        "darkolivegreen": "#556b2f",
        "darkorange": "#ff8c00",
        "darkorchid": "#9932cc",
        "darkred": "#8b0000",
        "darksalmon": "#e9967a",
        "darkseagreen": "#8fbc8f",
        "darkslateblue": "#483d8b",
        "darkslategray": "#2f4f4f",
        "darkslategrey": "#2f4f4f",
        "darkturquoise": "#00ced1",
        "darkviolet": "#9400d3",
        "deeppink": "#ff1493",
        "deepskyblue": "#00bfff",
        "dimgray": "#696969",
        "dimgrey": "#696969",
        "dodgerblue": "#1e90ff",
        "firebrick": "#b22222",
        "floralwhite": "#fffaf0",
        "forestgreen": "#228b22",
        "fuchsia": "#ff00ff",
        "gainsboro": "#dcdcdc",
        "ghostwhite": "#f8f8ff",
        "gold": "#ffd700",
        "goldenrod": "#daa520",
        "gray": "#808080",
        "green": "#008000",
        "greenyellow": "#adff2f",
        "grey": "#808080",
        "honeydew": "#f0fff0",
        "hotpink": "#ff69b4",
        "indianred": "#cd5c5c",
        "indigo": "#4b0082",
        "ivory": "#fffff0",
        "khaki": "#f0e68c",
        "lavender": "#e6e6fa",
        "lavenderblush": "#fff0f5",
        "lawngreen": "#7cfc00",
        "lemonchiffon": "#fffacd",
        "lightblue": "#add8e6",
        "lightcoral": "#f08080",
        "lightcyan": "#e0ffff",
        "lightgoldenrodyellow": "#fafad2",
        "lightgray": "#d3d3d3",
        "lightgreen": "#90ee90",
        "lightgrey": "#d3d3d3",
        "lightpink": "#ffb6c1",
        "lightsalmon": "#ffa07a",
        "lightseagreen": "#20b2aa",
        "lightskyblue": "#87cefa",
        "lightslategray": "#778899",
        "lightslategrey": "#778899",
        "lightsteelblue": "#b0c4de",
        "lightyellow": "#ffffe0",
        "lime": "#00ff00",
        "limegreen": "#32cd32",
        "linen": "#faf0e6",
        "magenta": "#ff00ff",
        "maroon": "#800000",
        "mediumaquamarine": "#66cdaa",
        "mediumblue": "#0000cd",
        "mediumorchid": "#ba55d3",
        "mediumpurple": "#9370db",
        "mediumseagreen": "#3cb371",
        "mediumslateblue": "#7b68ee",
        "mediumspringgreen": "#00fa9a",
        "mediumturquoise": "#48d1cc",
        "mediumvioletred": "#c71585",
        "midnightblue": "#191970",
        "mintcream": "#f5fffa",
        "mistyrose": "#ffe4e1",
        "moccasin": "#ffe4b5",
        "navajowhite": "#ffdead",
        "navy": "#000080",
        "oldlace": "#fdf5e6",
        "olive": "#808000",
        "olivedrab": "#6b8e23",
        "orange": "#ffa500",
        "orangered": "#ff4500",
        "orchid": "#da70d6",
        "palegoldenrod": "#eee8aa",
        "palegreen": "#98fb98",
        "paleturquoise": "#afeeee",
        "palevioletred": "#db7093",
        "papayawhip": "#ffefd5",
        "peachpuff": "#ffdab9",
        "peru": "#cd853f",
        "pink": "#ffc0cb",
        "plum": "#dda0dd",
        "powderblue": "#b0e0e6",
        "purple": "#800080",
        "rebeccapurple": "#663399",
        "red": "#ff0000",
        "rosybrown": "#bc8f8f",
        "royalblue": "#4169e1",
        "saddlebrown": "#8b4513",
        "salmon": "#fa8072",
        "sandybrown": "#f4a460",
        "seagreen": "#2e8b57",
        "seashell": "#fff5ee",
        "sienna": "#a0522d",
        "silver": "#c0c0c0",
        "skyblue": "#87ceeb",
        "slateblue": "#6a5acd",
        "slategray": "#708090",
        "slategrey": "#708090",
        "snow": "#fffafa",
        "springgreen": "#00ff7f",
        "steelblue": "#4682b4",
        "tan": "#d2b48c",
        "teal": "#008080",
        "thistle": "#d8bfd8",
        "tomato": "#ff6347",
        "turquoise": "#40e0d0",
        "violet": "#ee82ee",
        "wheat": "#f5deb3",
        "white": "#ffffff",
        "whitesmoke": "#f5f5f5",
        "yellow": "#ffff00",
        "yellowgreen": "#9acd32",
    ]
}
