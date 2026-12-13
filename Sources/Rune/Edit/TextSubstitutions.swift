/// Typographic strings used for automatic quote pairing. Each string may
/// contain multiple scalars, including spacing required by the locale.
public struct QuoteStyle: Hashable, Sendable {
    public var doubleOpen: String
    public var doubleClose: String
    public var singleOpen: String
    public var singleClose: String

    public init(
        doubleOpen: String = "“", doubleClose: String = "”",
        singleOpen: String = "‘", singleClose: String = "’"
    ) {
        self.doubleOpen = doubleOpen
        self.doubleClose = doubleClose
        self.singleOpen = singleOpen
        self.singleClose = singleClose
    }

    public static func english() -> Self { .init() }

    /// The order used by NSSpellChecker. An unavailable slot independently
    /// falls back to its English equivalent.
    public static func fromQuad(_ parts: [String]) -> Self {
        func slot(_ index: Int, _ fallback: String) -> String {
            parts.indices.contains(index) && !parts[index].isEmpty ? parts[index] : fallback
        }
        let fallback = english()
        return .init(doubleOpen: slot(0, fallback.doubleOpen), doubleClose: slot(1, fallback.doubleClose),
                     singleOpen: slot(2, fallback.singleOpen), singleClose: slot(3, fallback.singleClose))
    }

    public func doubleQuote(_ opening: Bool) -> String { opening ? doubleOpen : doubleClose }
    public func singleQuote(_ opening: Bool) -> String { opening ? singleOpen : singleClose }
}

/// Optional substitutions for user typing. Existing fields default to no substitutions.
public struct TextSubstitutions: Hashable, Sendable {
    public var smartQuotes: Bool
    public var smartDashes: Bool
    public var textReplacement: Bool

    public init(smartQuotes: Bool = false, smartDashes: Bool = false, textReplacement: Bool = false) {
        self.smartQuotes = smartQuotes
        self.smartDashes = smartDashes
        self.textReplacement = textReplacement
    }

    public static let none = Self()
    public static let prose = Self(smartQuotes: true, smartDashes: true, textReplacement: true)
    public static let all = prose

    public func any() -> Bool { smartQuotes || smartDashes || textReplacement }

    public func withSmartQuotes(_ enabled: Bool) -> Self {
        var copy = self
        copy.smartQuotes = enabled
        return copy
    }

    public func withSmartDashes(_ enabled: Bool) -> Self {
        var copy = self
        copy.smartDashes = enabled
        return copy
    }

    public func withTextReplacement(_ enabled: Bool) -> Self {
        var copy = self
        copy.textReplacement = enabled
        return copy
    }
}

/// A typing shortcut expanded on a word boundary. Display-only edits over
/// an existing UTF-8 byte range use the separate TextReplacement type.
public struct UserTextReplacement: Sendable, Hashable {
    public var replace: String
    public var with: String

    public init(replace: String, with: String) {
        self.replace = replace
        self.with = with
    }

    public init(_ replace: String, _ with: String) {
        self.init(replace: replace, with: with)
    }
}

/// Rare, immutable locale data shared when an edit is copied into a view.
internal final class TextQuoteStorage: Sendable {
    let style: QuoteStyle
    init(_ style: QuoteStyle) { self.style = style }
}

extension TextEdit {
    public func substitutions() -> TextSubstitutions {
        guard let fieldSubstitutionSource else { return automaticSubstitutions }
        return isSecure ? .none : fieldSubstitutionSource.settings.resolve(automaticSubstitutions)
    }
    public mutating func setSubstitutions(_ substitutions: TextSubstitutions) {
        automaticSubstitutions = substitutions
    }
    public func withSubstitutions(_ substitutions: TextSubstitutions) -> Self {
        var copy = self
        copy.setSubstitutions(substitutions)
        return copy
    }

    public func textReplacements() -> [UserTextReplacement] {
        guard let fieldSubstitutionSource, substitutions().textReplacement else {
            return userTextReplacements ?? []
        }
        let system = Spell.userReplacements()
        guard var custom = fieldSubstitutionSource.settings.shortcuts else {
            return system.isEmpty ? (userTextReplacements ?? []) : system
        }
        if !system.isEmpty {
            var known = Set(custom.map { Array($0.replace.utf8) })
            for entry in system where known.insert(Array(entry.replace.utf8)).inserted { custom.append(entry) }
        }
        return custom
    }
    public mutating func setTextReplacements(_ replacements: [UserTextReplacement]?) {
        userTextReplacements = replacements
    }
    public func withTextReplacements(_ replacements: [UserTextReplacement]) -> Self {
        var copy = self
        copy.userTextReplacements = replacements.isEmpty ? nil : replacements
        return copy
    }

    public func quoteStyle() -> QuoteStyle? {
        if let customQuotes { return customQuotes.style }
        guard fieldSubstitutionSource != nil, substitutions().smartQuotes else { return nil }
        return Spell.userQuotes(RuneLabels.shared.locale ?? "en")
    }
    public mutating func setQuoteStyle(_ style: QuoteStyle?) {
        customQuotes = style.map(TextQuoteStorage.init)
    }

    private static func opensQuote(after scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else { return true }
        return scalar.properties.isWhitespace || "([{</-–—“‘".unicodeScalars.contains(scalar)
    }

    private static func shortcutEnds(before scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || ".,!?;:)]}\"'”’".unicodeScalars.contains(scalar)
    }

    private static func shortcutMayFollow(_ scalar: Unicode.Scalar?) -> Bool {
        guard let scalar else { return true }
        return scalar.properties.isWhitespace || "([{</\"'“‘–—".unicodeScalars.contains(scalar)
    }

    /// Match suffixes as authored UTF-8 bytes. Only inspect as many bytes of
    /// the preceding text as the shortcut needs. Earlier entries win ties.
    private func shortcutEnding(at end: String.Index, byte: Int) -> (start: Int, replacement: String)? {
        let table = textReplacements()
        guard !table.isEmpty else { return nil }
        var length = 0
        var matched: String?
        let bytes = text.utf8[..<end]
        for entry in table {
            let count = entry.replace.utf8.count
            guard count > length, count <= byte,
                  !entry.replace.utf8.elementsEqual(entry.with.utf8),
                  bytes.suffix(count).elementsEqual(entry.replace.utf8) else { continue }
            let start = bytes.index(end, offsetBy: -count)
            guard Self.shortcutMayFollow(text.unicodeScalars[..<start].last) else { continue }
            length = count
            matched = entry.with
        }
        guard let matched else { return nil }
        let sanitized = sanitizeInput(matched)
        return sanitized.isEmpty ? nil : (byte - length, sanitized)
    }

    /// Called only after committing the originally typed scalar to history.
    /// Its range is expressed in the model's UTF-8 offsets.
    internal mutating func substituteAfterTyping(_ typed: Unicode.Scalar, at start: Int) {
        guard !isSecure, secondaryCaretsStorage.isEmpty, anchor == cursor,
              cursor == start + typed.utf8.count, start >= 0, cursor <= textByteCount else { return }
        let options = substitutions()
        let quotes = options.smartQuotes && (typed == "\"" || typed == "'")
        let dashes = options.smartDashes && typed == "-"
        let expand = options.textReplacement && Self.shortcutEnds(before: typed)
        guard quotes || dashes || expand else { return }
        if blockStorage.count > 1 || (blockStorage.count == 1 && blockStorage[0] == .code) {
            let line = lineIndexOfUTF8(start)
            if line < blockStorage.count && blockStorage[line] == .code { return }
        }
        guard !richMarks.contains(where: { $0.mark == .code && $0.start <= start && start <= $0.end }) else { return }

        let end = text.utf8.index(text.utf8.startIndex, offsetBy: start)
        let previous = text.unicodeScalars[..<end].last
        let word = expand ? shortcutEnding(at: end, byte: start) : nil
        if quotes {
            let style = quoteStyle() ?? .english()
            let opening = Self.opensQuote(after: word?.replacement.unicodeScalars.last ?? previous)
            let quote = typed == "\"" ? style.doubleQuote(opening) : style.singleQuote(opening)
            applySubstitution(from: word?.start ?? start, to: cursor, replacement: (word?.replacement ?? "") + quote)
        } else if let word {
            applySubstitution(from: word.start, to: start, replacement: word.replacement)
        } else if dashes {
            if previous == "–" {
                applySubstitution(from: start - 3, to: cursor, replacement: "—")
            } else if previous == "-" {
                let third = text.utf8[..<end].suffix(2).elementsEqual("--".utf8)
                applySubstitution(from: start - (third ? 2 : 1), to: cursor, replacement: third ? "—" : "–")
            }
        }
    }

    private mutating func applySubstitution(from start: Int, to end: Int, replacement: String) {
        let range = start..<end
        let bytes = text.utf8
        let lo = bytes.index(bytes.startIndex, offsetBy: start)
        let hi = bytes.index(lo, offsetBy: range.count)
        guard !bytes[lo..<hi].elementsEqual(replacement.utf8),
              fit(replacing: range, with: replacement).utf8.elementsEqual(replacement.utf8) else { return }
        syncRichInvariants()
        guard coverPills(start, end) == (start, end) else { return }
        breakHistoryGroup()
        let before = captureUndoBaseline()
        let marks = replacementMarks(for: range)
        let next = start + replacement.utf8.count + (cursor - end)
        applyRichReplace(range: range, replacement: replacement, insertedMarks: marks,
                         newLineBlock: nil, markNewLinesSoft: false)
        adjustMarks(replacedRange: range, newLength: replacement.utf8.count)
        setSelectionRaw(anchor: next, cursor: next)
        recordUndoChange(before: before, kind: .other)
    }
}
