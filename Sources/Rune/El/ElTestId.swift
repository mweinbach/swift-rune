// `El::test_id` and `App::test_id_attribute` (upstream 320e59160, el/a11y.rs + app/web.rs).

/// HTML attribute naming for `El.testId` (`App::test_id_attribute`, upstream `app/web.rs`).
public enum TestIdAttribute {
    /// Default HTML attribute name emitted for `El.testId` (`DEFAULT_TEST_ID_ATTRIBUTE`).
    public static let defaultName = "data-testid"

    private static let reserved: Set<String> = [
        "id", "class", "style", "role", "href", "src", "srcset", "sizes",
        "alt", "title", "type", "name", "value", "tabindex", "inert",
        "hidden", "disabled", "readonly", "required", "placeholder",
        "autocomplete", "autocorrect", "autocapitalize", "inputmode",
        "spellcheck", "dir", "lang", "start", "target", "rel",
        "width", "height", "loading", "decoding", "wrap", "novalidate",
        "slot", "is", "contenteditable", "draggable", "popover",
    ]

    /// Validates and normalizes an HTML attribute name for `App.testIdAttribute`
    /// (`normalize_test_id_attribute`). Returns `nil` (falling back to `defaultName`) for empty
    /// strings, non-ASCII or unsafe characters, HTML `on*` event handlers, `aria-*`, `data-rune-*`,
    /// or attributes managed by Rune's web mirror, focus proxies, and `--html` export. ASCII
    /// letters are lowercased.
    public static func normalize(_ attr: String) -> String? {
        let bytes = Array(attr.utf8)
        func isAlpha(_ b: UInt8) -> Bool { (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) }
        func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }
        guard let first = bytes.first, isAlpha(first),
              bytes.dropFirst().allSatisfy({ isAlpha($0) || isDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") })
        else { return nil }
        let lower = String(decoding: bytes.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF8.self)
        if (lower.hasPrefix("on") && !lower.contains("-"))
            || lower.hasPrefix("aria-")
            || lower.hasPrefix("data-rune-")
            || reserved.contains(lower) {
            return nil
        }
        return lower
    }
}

extension El {
    /// Test selector identifier for automated tests (`El::test_id`): emitted on web
    /// accessibility mirror nodes, `--html` exports, and active focused text-input proxies under
    /// `App.testIdAttribute` (default `"data-testid"`), and reported on `ElementInfo.testId` and
    /// `--tree` JSON (`"testId"`).
    ///
    /// Duplicates are allowed (for repeated list rows or menu items). Unmirrored containers
    /// carrying a test id emit a plain `<div>` with no ARIA role in the web mirror, and text
    /// elements with a test id do not merge into neighbouring text runs. Passing an empty string
    /// clears any previous test id without allocating.
    public func testId(_ id: String) -> Self {
        var copy = self
        if id.isEmpty {
            if copy._cold?.a11yTestId != nil {
                copy.ensureCold().a11yTestId = nil
            }
            return copy
        }
        copy.ensureCold().a11yTestId = id
        return copy
    }

    /// The non-empty `El.testId`, if any (read by `ElementInfo.testId`, `--html`, and the
    /// accessibility snapshot's `AccessibilityNode.testId`).
    public var a11yTestId: String? {
        guard let id = _cold?.a11yTestId, !id.isEmpty else { return nil }
        return id
    }
}

extension App {
    /// HTML attribute name emitted for `El.testId` on web accessibility mirror nodes, active
    /// focused text-input proxies, and `--html` static exports (`App::test_id_attribute`, default
    /// `"data-testid"`).
    ///
    /// ASCII letters are lowercased. Invalid or reserved names (empty, starting with a non-letter,
    /// containing characters outside ASCII letters, digits, `-` and `_`, `on*` event handlers,
    /// `aria-*`, `data-rune-*`, or attributes managed by Rune's mirror and export) fall back to
    /// `"data-testid"`.
    public func testIdAttribute(_ attr: String) -> App<State> {
        var copy = self
        copy.testIdAttributeName = TestIdAttribute.normalize(attr) ?? TestIdAttribute.defaultName
        return copy
    }
}

extension Runtime {
    /// Effective HTML attribute name for `El.testId` (`RuntimeCore::test_id_attribute`;
    /// `App.testIdAttribute`, default `"data-testid"`).
    public var testIdAttribute: String {
        testIdAttributeOverride ?? TestIdAttribute.defaultName
    }

    /// Sets the HTML attribute name for `El.testId` (`App::test_id_attribute`). Invalid or
    /// reserved names (see `TestIdAttribute.normalize`) and `nil` fall back to `"data-testid"`.
    public func setTestIdAttribute(_ attr: String?) {
        testIdAttributeOverride = attr.flatMap(TestIdAttribute.normalize)
    }
}
