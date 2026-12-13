/// Optional flags keep individual builder calls independent. A field bound
/// via a Swift lens may see different model defaults on successive reads.
internal struct FieldSubstitutionSettings: Equatable, Sendable {
    var smartQuotes: Bool?
    var smartDashes: Bool?
    var textReplacement: Bool?
    var shortcuts: [UserTextReplacement]?

    func resolve(_ model: TextSubstitutions) -> TextSubstitutions {
        .init(smartQuotes: smartQuotes ?? model.smartQuotes,
              smartDashes: smartDashes ?? model.smartDashes,
              textReplacement: textReplacement ?? model.textReplacement)
    }
}

/// Installed only on a view's borrowed editor. Host resources are resolved
/// lazily when the user actually types a quote or a word boundary.
internal final class FieldSubstitutionSource: Sendable, Equatable {
    let settings: FieldSubstitutionSettings

    init(_ settings: FieldSubstitutionSettings = .init()) { self.settings = settings }

    static let inherited = FieldSubstitutionSource()
    static let disabled = FieldSubstitutionSource(
        .init(smartQuotes: false, smartDashes: false, textReplacement: false)
    )

    static func == (lhs: FieldSubstitutionSource, rhs: FieldSubstitutionSource) -> Bool {
        lhs === rhs || lhs.settings == rhs.settings
    }
}

extension ElColdData {
    func substitutionsForField(secure: Bool) -> FieldSubstitutionSource? {
        if secure { return .disabled }
        switch inputMode ?? .text {
        case .text, .search: return fieldSubstitutions
        case .none, .email, .url, .numeric, .decimal, .tel: return .disabled
        }
    }
}

public extension El {
    private func configuredSubstitutions(_ update: (inout FieldSubstitutionSettings) -> Void) -> Self {
        var copy = self
        let cold = copy.ensureCold()
        var settings = cold.fieldSubstitutions?.settings ?? FieldSubstitutionSettings()
        update(&settings)
        cold.fieldSubstitutions = FieldSubstitutionSource(settings)
        copy.handlers.fieldSubstitutionSource = cold.substitutionsForField(secure: isSecure)
        return copy
    }

    /// Configure automatic substitutions for this field, leaving the model's
    /// settings intact. Password and non-prose fields suppress substitutions.
    func textSubstitutions(_ options: TextSubstitutions) -> Self {
        configuredSubstitutions {
            $0.smartQuotes = options.smartQuotes
            $0.smartDashes = options.smartDashes
            $0.textReplacement = options.textReplacement
        }
    }

    func smartQuotes(_ enabled: Bool = true) -> Self {
        configuredSubstitutions { $0.smartQuotes = enabled }
    }

    func smartDashes(_ enabled: Bool = true) -> Self {
        configuredSubstitutions { $0.smartDashes = enabled }
    }

    func textReplacement(_ enabled: Bool = true) -> Self {
        configuredSubstitutions { $0.textReplacement = enabled }
    }

    /// Add per-field shortcuts, preferring them over matching system entries.
    func textReplacements(_ shortcuts: [UserTextReplacement]) -> Self {
        configuredSubstitutions { $0.shortcuts = shortcuts.isEmpty ? nil : shortcuts }
    }
}
