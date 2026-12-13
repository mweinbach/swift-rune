// Keyboard glyph selection from rune-text/src/fonts/{fallback,system_fonts/keyboard}.rs.
import Foundation

/// Dedicated keyboard symbols use the UI face in prose and inline code.
/// Plain arrows stay with the surrounding run, including fixed-width arrows.
public func isKeyboardSymbol(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar {
    case "⌘", "⇧", "⌥", "⌃", "⏎", "↩", "↵", "⌫", "⌦", "⎋", "⇥", "⇤", "⇪", "⇞", "⇟", "⌤", "⌧", "⏏":
        return true
    default:
        return false
    }
}

enum KeyboardSymbols {
    static func prefersAppleUI(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "⌘", "⇧", "⌥", "⌃", "⏎", "⌫", "⌦", "⎋", "⇪", "⌧", "⏏": return true
        default: return false
        }
    }

    static func mayRoute(_ text: String, family: FontFamily) -> Bool {
        // Every key symbol starts with E2. Avoid grapheme iteration on ASCII.
        family == .systemUI && text.utf8.contains(0xe2) && text.unicodeScalars.contains(where: isKeyboardSymbol)
    }

    static func route(_ cluster: Character, override: SpanFamily?) -> Bool {
        if case .named = override { return false }
        return cluster.unicodeScalars.contains(where: isKeyboardSymbol) && !isEmojiCluster(cluster)
    }

    static func ranges(_ text: String, family: FontFamily) -> [Range<Int>] {
        guard mayRoute(text, family: family) else { return [] }
        return TextFallbackRange.ranges(.keyboard, in: text)
    }

    /// Only proportional, non-colour families can lead the stack. An app
    /// may supply a mono face in its sans slot, or a private font whose
    /// public name is also installed elsewhere with different attributes.
    static func candidates(
        sans: String, selection: LocalFontSelection?, symbols: [String] = platformSymbols
    ) -> [String] {
        let useSystem = selection?.system ?? systemFontsEnabled()
        var names = [String]()
        func push(_ requested: String) {
            let name = selection?.aliases.resolveName(requested) ?? requested
            let key = name.lowercased()
            guard !name.isEmpty, !names.contains(where: { $0.lowercased() == key }),
                  !key.contains("emoji"), selection?.pendingSystem.contains(key) != true else { return }
            if let faces = selection?.faces[key], !faces.isEmpty {
                guard faces.contains(where: { !$0.fixedPitch && !$0.color }) else { return }
            } else {
                guard useSystem || name == DefaultFonts.sansFamily,
                      name != DefaultFonts.monoFamily, !key.contains("mono"),
                      !["menlo", "consolas", "courier", "courier new"].contains(key) else { return }
                if InstalledFontsRegistry.isMonospace(name) { return }
            }
            names.append(name)
        }
        #if canImport(CoreText)
        if useSystem { push(".SF NS"); push(".SF UI") }
        #endif
        for family in FontFamily.candidates(in: sans) { push(family) }
        push(DefaultFonts.sansFamily)
        for name in symbols { push(name) }
        return names
    }

    private static var platformSymbols: [String] {
        #if canImport(CoreText)
        ["Apple Symbols", "Arial Unicode MS"]
        #elseif os(Windows)
        ["Segoe UI Symbol", "Segoe UI"]
        #else
        SystemFontFallbackRules.linuxSymbolFallbacks
        #endif
    }
}
