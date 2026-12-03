import Foundation

// MARK: - Web Test Selector Attribute (`app/web.rs::normalize_test_id_attribute`, upstream 320e59160)

/// HTML attribute naming for `El.testId` on the web accessibility mirror, `--html` exports and
/// the focused text-input proxy (`App.testIdAttribute`, default `"data-testid"`).
public enum WebTestIdAttribute {
    /// Default HTML attribute name emitted for `El.testId` (`DEFAULT_TEST_ID_ATTRIBUTE`).
    public static let defaultName = "data-testid"

    /// Attributes Rune's web mirror, focus proxies and `--html` export manage themselves.
    static let reserved: Set<String> = [
        "id", "class", "style", "role", "href", "src", "srcset", "sizes",
        "alt", "title", "type", "name", "value", "tabindex", "inert",
        "hidden", "disabled", "readonly", "required", "placeholder",
        "autocomplete", "autocorrect", "autocapitalize", "inputmode",
        "spellcheck", "dir", "lang", "start", "target", "rel",
        "width", "height", "loading", "decoding", "wrap", "novalidate",
        "slot", "is", "contenteditable", "draggable", "popover",
    ]

    /// Validates and lowercases an HTML attribute name for `App.testIdAttribute`. Returns `nil`
    /// (callers fall back to `defaultName`) for empty strings, non-ASCII or unsafe characters,
    /// HTML `on*` event handlers, `aria-*`, `data-rune-*`, or attributes Rune manages.
    public static func normalize(_ attr: String) -> String? {
        let bytes = Array(attr.utf8)
        guard let first = bytes.first, isASCIIAlpha(first),
              bytes.dropFirst().allSatisfy({ isASCIIAlpha($0) || isASCIIDigit($0) || $0 == 0x2D || $0 == 0x5F })
        else { return nil }
        let lower = String(decoding: bytes.map { isASCIIUpper($0) ? $0 | 0x20 : $0 }, as: UTF8.self)
        if (lower.hasPrefix("on") && !lower.contains("-"))
            || lower.hasPrefix("aria-")
            || lower.hasPrefix("data-rune-")
            || reserved.contains(lower) {
            return nil
        }
        return lower
    }

    /// `normalize(_:)` with the `defaultName` fallback (`RuntimeCore::test_id_attribute`).
    public static func resolve(_ attr: String?) -> String {
        attr.flatMap(normalize) ?? defaultName
    }

    @inline(__always) private static func isASCIIUpper(_ b: UInt8) -> Bool { b >= 0x41 && b <= 0x5A }
    @inline(__always) private static func isASCIIAlpha(_ b: UInt8) -> Bool { isASCIIUpper(b) || (b >= 0x61 && b <= 0x7A) }
    @inline(__always) private static func isASCIIDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
}

// MARK: - Web Automation Mode (`App::web_automation`, upstream efdfd97e1)

extension App {
    /// On web, opts into Playwright-compatible automation mode on the accessibility mirror:
    /// mirrored controls become pointer-actionable (`pointer-events: auto`) with pointer and
    /// secondary-button forwarding into the canvas pipeline without double-firing, and mirrored
    /// text fields stay mounted as value-synced `<input>`/`<textarea>` controls (password fields
    /// keep an empty DOM value) with direct value replacement for `fill()`, `inputValue()` and
    /// `toHaveValue()`. Ignored on native.
    ///
    /// `globalThis.RUNE_AUTOMATION` read at mount overrides this setting without a rebuild
    /// (truthy values other than `"0"`, `"false"` and `"off"` enable it). Defaults to `false`.
    public func webAutomation(_ enabled: Bool) -> App<State> {
        var copy = self
        copy.isWebAutomation = enabled
        return copy
    }
}
