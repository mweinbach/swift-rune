import Foundation
import RuneMotion

// MARK: - LiveRegion (`rune::LiveRegion`, commit 1a9fe6739)

/// ARIA live-region politeness including explicit `off` (`rune::LiveRegion`).
public enum LiveRegion: String, Sendable, Hashable, Codable {
    case off
    case polite
    case assertive

    /// Maps active politeness levels to `LiveRegionPoliteness` (`nil` for `.off`).
    public var politeness: LiveRegionPoliteness? {
        switch self {
        case .off: return nil
        case .polite: return .polite
        case .assertive: return .assertive
        }
    }
}

// MARK: - List Style (`accesskit::ListStyle`, commit 6aa631952)

/// List item marker style exposed to assistive technology (`accesskit::ListStyle`).
public enum AccessibilityListStyle: String, Sendable, Hashable, Codable {
    case circle
    case disc
    case image
    case numeric
    case square
    case other
}

// MARK: - Custom Accessibility Actions (`El::a11y_action`, commit ca29ccaaa)

/// Named custom accessibility action advertised on a node (`accesskit::CustomAction`).
public struct AccessibilityCustomAction: Sendable, Hashable, Codable {
    /// Deterministic 32-bit FNV-1a identifier derived from `name` (probed on collision).
    public var id: Int32
    /// Author-provided action identifier string.
    public var name: String
    /// Localized user-facing action description (VoiceOver Actions rotor / JSON `description`).
    public var description: String

    public init(id: Int32, name: String, description: String) {
        self.id = id
        self.name = name
        self.description = description
    }

    /// Stable 32-bit FNV-1a id for an AccessKit `CustomAction` (`a11y/actions.rs::hash_custom_action_id`).
    public static func hashID(_ id: String) -> Int32 {
        var h: UInt32 = 0x811c_9dc5
        for b in id.utf8 {
            h ^= UInt32(b)
            h = h &* 0x0100_0193
        }
        return Int32(bitPattern: h)
    }

    /// Resolves unique, deterministic `Int32` IDs in registration order (`a11y/actions.rs::resolve_custom_action_ids`).
    public static func resolveIDs(_ names: [String]) -> [Int32] {
        var ids: [Int32] = []
        ids.reserveCapacity(names.count)
        for name in names {
            var id = hashID(name)
            while ids.contains(id) {
                id = id &+ 1
            }
            ids.append(id)
        }
        return ids
    }

    /// Filters blank ids/labels and replaces duplicate ids in place, preserving first-registration order.
    internal static func normalized<State>(
        from raw: [(name: String, label: String, handler: (inout State, inout Tx) -> Void)]
    ) -> [(action: AccessibilityCustomAction, handler: (inout State, inout Tx) -> Void)] {
        guard !raw.isEmpty else { return [] }
        var deduped: [(name: String, label: String, handler: (inout State, inout Tx) -> Void)] = []
        deduped.reserveCapacity(raw.count)
        for entry in raw {
            guard !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !entry.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            if let existing = deduped.firstIndex(where: { $0.name == entry.name }) {
                deduped[existing] = entry
            } else {
                deduped.append(entry)
            }
        }
        guard !deduped.isEmpty else { return [] }
        let ids = resolveIDs(deduped.map(\.name))
        return zip(deduped, ids).map { entry, id in
            (AccessibilityCustomAction(id: id, name: entry.name, description: entry.label), entry.handler)
        }
    }
}

// MARK: - A11yRange Validation Helpers (`el/a11y.rs`, commits 7be8b01be & 5b4bf76d9)

public extension A11yRange {
    /// The bounds `(min, max)` when finite and ordered (`min <= max`).
    func usableBounds() -> (min: Double, max: Double)? {
        guard min.isFinite, max.isFinite, min <= max else { return nil }
        return (min, max)
    }

    /// The step when value and bounds are finite, ordered (`min <= max`), and step is finite positive.
    func usableStep() -> Double? {
        guard value.isFinite, usableBounds() != nil, let step, step.isFinite, step > 0 else {
            return nil
        }
        return step
    }
}

// MARK: - Spoken Text Extraction & Resolved Link Hrefs (commits 07ed376ae, 07bf8c5d3, 2079bb52c)

/// Extraction mode for `A11ySpokenText.extractSlice` (`el/text_spec.rs::Extract`).
public enum TextExtractMode: Sendable, Hashable {
    /// Clipboard copy: skips uncopied padding/isolates, keeps original text over replaced images.
    case copy
    /// Screen reader spoken text: skips uncopied bytes and substitutes labelled replaced inline images.
    case spoken
    /// Static HTML export: skips uncopied bytes and substitutes labelled replaced inline images.
    case export
}

/// Link ID resolution policy for `A11ySpokenText.resolvedLinkHref` (`el/text_spec.rs::LinkIds`).
public enum TextLinkIDPolicy: Sendable, Hashable {
    /// Relative paths (e.g. `notes/42`, `/notes/7`) are allowed as well as safe absolute URLs.
    case relative
    /// Only safe absolute URLs (`http:`, `https:`, `mailto:`) are accepted from opaque `link.id`.
    case absolute
}

/// Shared text extraction and link URL resolution for accessibility (`a11y/text.rs`, `el/text_spec.rs`).
public enum A11ySpokenText {
    /// Whether any pill carries a replaced inline image with an accessible label (`InlineImage.label`).
    public static func hasReplacedLabels(pills: [PillChip]) -> Bool {
        pills.contains { chip in
            chip.inlineImage != nil && chip.replacedImageLabel != nil
        }
    }

    /// Extracts `content[range]` according to `mode`, skipping `uncopied` byte spans and
    /// substituting labelled replaced inline images in `.spoken` / `.export` modes.
    public static func extractSlice(
        content: String,
        range: Range<Int>,
        uncopied: [Range<Int>] = [],
        pills: [PillChip] = [],
        source: TextCaseMapping? = nil,
        mode: TextExtractMode
    ) -> String? {
        let len = content.utf8.count
        let start = max(0, min(len, SelectionMath.floorCharBoundary(in: content, offset: range.lowerBound)))
        let end = max(start, min(len, SelectionMath.floorCharBoundary(in: content, offset: range.upperBound)))
        guard start < end else { return "" }

        let useLabels = (mode == .spoken || mode == .export)
        let replacements: [(range: Range<Int>, label: String)] = useLabels ? pills.compactMap { chip in
            guard chip.inlineImage != nil,
                  let label = chip.replacedImageLabel,
                  chip.range.lowerBound < end, chip.range.upperBound > start,
                  !chip.range.isEmpty else {
                return nil
            }
            return (chip.range, label)
        }.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) : []

        if uncopied.isEmpty && replacements.isEmpty {
            return CopyJoin.validCopySlice(in: content, range: start..<end, uncopied: [], source: source)
        }

        // Merge uncopied spans and replaced-image spans in byte order.
        var out = ""
        var cursor = start
        var uIdx = 0
        var rIdx = 0
        let sortedUncopied = uncopied
            .filter { $0.upperBound > start && $0.lowerBound < end && !$0.isEmpty }
            .sorted { $0.lowerBound < $1.lowerBound }

        func appendSource(_ lo: Int, _ hi: Int) -> Bool {
            guard lo < hi else { return true }
            guard let part = CopyJoin.validCopySlice(in: content, range: lo..<hi, uncopied: [], source: source) else {
                return false
            }
            out.append(part)
            return true
        }

        while cursor < end {
            while uIdx < sortedUncopied.count && sortedUncopied[uIdx].upperBound <= cursor { uIdx += 1 }
            while rIdx < replacements.count && replacements[rIdx].range.upperBound <= cursor { rIdx += 1 }

            let nextU = uIdx < sortedUncopied.count ? sortedUncopied[uIdx] : nil
            let nextR = rIdx < replacements.count ? replacements[rIdx] : nil

            if nextU == nil && nextR == nil {
                guard appendSource(cursor, end) else { return nil }
                cursor = end
                break
            }

            let uStart = nextU?.lowerBound ?? Int.max
            let rStart = nextR?.range.lowerBound ?? Int.max

            if rStart <= uStart, let rep = nextR {
                let lo = max(cursor, rep.range.lowerBound)
                if lo > cursor {
                    guard appendSource(cursor, min(lo, end)) else { return nil }
                }
                if rep.range.lowerBound >= cursor {
                    out.append(rep.label)
                }
                cursor = max(cursor, min(rep.range.upperBound, end))
                rIdx += 1
            } else if let unc = nextU {
                let lo = max(cursor, unc.lowerBound)
                if lo > cursor {
                    guard appendSource(cursor, min(lo, end)) else { return nil }
                }
                cursor = max(cursor, min(unc.upperBound, end))
                uIdx += 1
            }
        }
        return out
    }

    /// Authored spoken text for an `El` (stripping `uncopiedRanges`, expanding labelled inline images).
    public static func spokenText<State>(for el: El<State>) -> String? {
        guard !el.isSecure else { return nil }
        guard let raw = el.plainText ?? el.richSpans?.map(\.text).joined() else { return nil }
        let uncopied = el.uncopiedRanges
        let pills = el.pillChips
        if uncopied.isEmpty && !hasReplacedLabels(pills: pills) {
            return raw
        }
        return extractSlice(
            content: raw,
            range: 0..<raw.utf8.count,
            uncopied: uncopied,
            pills: pills,
            mode: .spoken
        ) ?? raw
    }

    /// Authored spoken slice for `el` over `range`.
    public static func spokenSlice<State>(for el: El<State>, range: Range<Int>) -> String {
        guard !el.isSecure, let raw = el.plainText ?? el.richSpans?.map(\.text).joined() else { return "" }
        return extractSlice(
            content: raw,
            range: range,
            uncopied: el.uncopiedRanges,
            pills: el.pillChips,
            mode: .spoken
        ) ?? ""
    }

    /// Resolves the safe URL for an inline link (`el/text_spec.rs::resolved_link_href`, commit 2079bb52c).
    /// When `href` is explicitly provided, it is validated without falling back to `id`.
    public static func resolvedLinkHref(
        id: String,
        href: String? = nil,
        redacted: Bool = false,
        policy: TextLinkIDPolicy = .absolute
    ) -> String? {
        guard !redacted else { return nil }
        if let href {
            let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            if let safe = try? UrlOpener.validate(trimmed) {
                return safe
            }
            if isSafeRelativeHref(trimmed) {
                return trimmed
            }
            // Refused explicit href (e.g. `javascript:`) NEVER falls back to `id`.
            return nil
        }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else { return nil }
        if let safe = try? UrlOpener.validate(trimmedID) {
            return safe
        }
        if policy == .relative, isSafeRelativeHref(trimmedID) {
            return trimmedID
        }
        return nil
    }

    /// Relative hrefs without a disallowed scheme (no control chars, no `:` before first `/` or `?` or `#`, not `//`).
    private static func isSafeRelativeHref(_ s: String) -> Bool {
        guard !s.isEmpty, !s.hasPrefix("//") else { return false }
        for scalar in s.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return false }
        }
        for ch in s {
            if ch == ":" { return false }
            if ch == "/" || ch == "?" || ch == "#" { break }
        }
        return true
    }
}

internal extension PillChip {
    /// Label carried by a replaced inline image (`InlineImage.label` or `PillChip.label`).
    var replacedImageLabel: String? {
        let candidate = inlineImage?.label ?? label
        guard let candidate,
              candidate.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }
        return candidate
    }
}

// MARK: - El Wave 1B Accessibility Extensions (zero edits to frozen `El.swift`)

/// Type-erased wrapper storing ancestor `onA11yAction` delegation handlers in `El.runtimeExtras`.
internal struct ErasedA11yActionDelegate<State> {
    let handle: (inout State, String, AccessibilityAction, inout Tx) -> Bool
}

public extension El {
    internal static var rawRoleExtraKey: String { "a11yRawRole" }
    internal static var explicitGroupExtraKey: String { "a11yExplicitGroup" }
    internal static var liveOffExtraKey: String { "a11yLiveOff" }
    internal static var a11yDelegateExtraKey: String { "a11yActionDelegate" }
    internal static var rowSpanExtraKey: String { "a11yRowSpan" }
    internal static var columnSpanExtraKey: String { "a11yColumnSpan" }

    /// Fallback storage hook for merged table-cell `rowSpan` (`#2988`) prior to Wave 2 `El.rowSpan`.
    internal var a11yRowSpanValue: Int? {
        (runtimeExtras[Self.rowSpanExtraKey] as? Int).map { max(1, $0) }
    }

    /// Fallback storage hook for merged table-cell `columnSpan` (`#2988`) prior to Wave 2 `El.columnSpan`.
    internal var a11yColumnSpanValue: Int? {
        (runtimeExtras[Self.columnSpanExtraKey] as? Int).map { max(1, $0) }
    }

    /// Internal builder hook for merged table-cell `rowSpan` (`#2988`) so Wave 2 can expose `public func rowSpan(_:)`.
    internal func a11yRowSpan(_ rows: Int) -> Self {
        var copy = self
        copy.runtimeExtras[Self.rowSpanExtraKey] = max(1, rows)
        return copy
    }

    /// Internal builder hook for merged table-cell `columnSpan` (`#2988`) so Wave 2 can expose `public func columnSpan(_:)`.
    internal func a11yColumnSpan(_ columns: Int) -> Self {
        var copy = self
        copy.runtimeExtras[Self.columnSpanExtraKey] = max(1, columns)
        return copy
    }

    /// Sets a role by canonical string name (`El::role(&str)`), including Wave 1B roles such as
    /// `"feed"`, `"scrollbar"`, `"log"`, `"list-marker"`, and explicit `"group"`.
    func role(_ rawRole: String) -> Self {
        var copy = self
        let normalized = rawRole.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        copy.runtimeExtras[Self.rawRoleExtraKey] = normalized
        if normalized == "group" {
            copy.runtimeExtras[Self.explicitGroupExtraKey] = true
        }
        if let mapped = ElementRole(rawValue: normalized) {
            copy.role = mapped
        } else {
            switch normalized {
            case "none", "presentation": copy.role = .presentation
            case "image", "img": copy.role = .image
            case "switch": copy.role = .switchControl
            case "alertdialog": copy.role = .alertDialog
            case "menubar": copy.role = .menuBar
            case "menuitem": copy.role = .menuItem
            case "menuitemcheckbox": copy.role = .menuItemCheckbox
            case "menuitemradio": copy.role = .menuItemRadio
            case "listitem": copy.role = .listItem
            case "treeitem": copy.role = .treeItem
            case "treegrid": copy.role = .treeGrid
            case "gridcell": copy.role = .gridCell
            case "rowheader": copy.role = .rowHeader
            case "columnheader": copy.role = .columnHeader
            case "tablist": copy.role = .tabList
            case "contentinfo": copy.role = .contentInfo
            case "progressbar": copy.role = .progress
            case "segmented": copy.role = .radiogroup
            case "segment": copy.role = .radio
            case "toggle", "swatch", "sidebar-toggle": copy.role = .button
            case "sidebar-list": copy.role = .list
            case "sidebar-grip": copy.role = .separator
            case "scroll-view": copy.role = .scrollView
            case "feed": copy.role = .group
            case "scrollbar": copy.role = .group
            case "log": copy.role = .group
            case "list-marker": copy.role = .text
            case "label", "paragraph": copy.role = .text
            default: break
            }
        }
        return copy
    }

    /// Raw string role name set via `role(_ rawRole: String)`, if any.
    var a11yRawRole: String? {
        runtimeExtras[Self.rawRoleExtraKey] as? String
    }

    /// Whether `role("group")` was explicitly authored on this element (`a11y.explicit_group`).
    var a11yExplicitGroup: Bool {
        (runtimeExtras[Self.explicitGroupExtraKey] as? Bool) ?? false
    }

    /// Marks this element as having an explicit `group` role (`El::role("group")`).
    func explicitGroupRole() -> Self {
        var copy = self
        copy.role = .group
        copy.runtimeExtras[Self.rawRoleExtraKey] = "group"
        copy.runtimeExtras[Self.explicitGroupExtraKey] = true
        return copy
    }

    /// Sets ARIA live-region semantics including explicit `.off` (`El::live_region(LiveRegion::Off)`).
    func liveRegion(_ live: LiveRegion) -> Self {
        var copy = self
        switch live {
        case .off:
            copy.a11yLive = nil
            copy.runtimeExtras[Self.liveOffExtraKey] = true
        case .polite:
            copy.a11yLive = .polite
            copy.runtimeExtras[Self.liveOffExtraKey] = false
        case .assertive:
            copy.a11yLive = .assertive
            copy.runtimeExtras[Self.liveOffExtraKey] = false
        }
        return copy
    }

    /// True when `El.liveRegion(.off)` was explicitly authored on this element.
    var isA11yLiveExplicitlyOff: Bool {
        (runtimeExtras[Self.liveOffExtraKey] as? Bool) ?? false
    }

    /// Effective live region combining explicit `liveRegion(...)` with role defaults (`status`, `log`, `alert`).
    var effectiveA11yLiveRegion: LiveRegion? {
        if isA11yLiveExplicitlyOff { return .off }
        if let explicit = a11yLive {
            return explicit == .assertive ? .assertive : .polite
        }
        return AccessibilityRoleRules.defaultLive(role: role, rawRole: a11yRawRole)
    }

    /// Installs an ancestor accessibility action delegate (`El::on_a11y_action`, commit 793c9eb0f).
    /// Descendant composite items (`option`, `treeitem`, `row`, `cell`, `gridcell`, `tab`, `menuitem*`)
    /// advertise `press` (`Click`) and unhandled actions bubble to the nearest enabled ancestor delegate.
    func onA11yAction(
        _ handler: @escaping (inout State, String, AccessibilityAction, inout Tx) -> Bool
    ) -> Self {
        var copy = self
        copy.runtimeExtras[Self.a11yDelegateExtraKey] = ErasedA11yActionDelegate(handle: handler)
        return copy
    }

    internal var a11yActionDelegate: ErasedA11yActionDelegate<State>? {
        runtimeExtras[Self.a11yDelegateExtraKey] as? ErasedA11yActionDelegate<State>
    }

    internal static func liftA11yActionDelegateBox<Parent>(
        to _: Parent.Type,
        from raw: Any?,
        isValid: @escaping () -> Bool,
        get: @escaping () -> State?,
        set: @escaping (State) -> Void
    ) -> Any? {
        guard let box = raw as? ErasedA11yActionDelegate<State> else { return nil }
        return ErasedA11yActionDelegate<Parent> { _, targetKey, action, tx in
            guard isValid(), var child = get() else { return false }
            let handled = box.handle(&child, targetKey, action, &tx)
            set(child)
            return handled
        }
    }

    /// Attaches an `InlineIcon` with accessible `label` and optional `help` tooltip (`InlineIcon::label` / `help`, commit 07ed376ae).
    func inlineIcon(
        at byteOffset: Int,
        _ icon: InlineIcon,
        label: String?,
        help: String? = nil
    ) -> Self {
        var copy = self.inlineIcon(at: byteOffset, icon)
        let cleanLabel = label.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let cleanHelp = help.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        if cleanLabel != nil || cleanHelp != nil {
            var chips = copy.pillChips
            if let idx = chips.firstIndex(where: { $0.isBare && $0.range.lowerBound == byteOffset }) {
                chips[idx].label = cleanLabel
                chips[idx].help = cleanHelp
                copy.runtimeExtras["pillChips"] = chips
            }
        }
        return copy
    }

    /// Effective disabled state: either hard `disabled(true)` or `ariaDisabled(true)` (`RuntimeCore::node_disabled`).
    internal var isA11yEffectivelyDisabled: Bool {
        a11yDisabled || (_cold?.a11yAriaDisabled ?? false)
    }

    /// Whether `ariaDisabled(true)` is set on this element (disabled to activation, focusable if focusable).
    var isAriaDisabled: Bool {
        _cold?.a11yAriaDisabled ?? false
    }

    /// Authored `roleDescription` string, if any.
    var a11yRoleDescription: String? {
        _cold?.a11yRoleDescriptionStorage?.stringValue
    }

    /// Resolved range applying live range value binding (`El.liveRangeValue`) without a view commit (commit 71ac99355).
    internal var effectiveA11yRange: A11yRange? {
        guard let liveBinding = _cold?.liveRangeValueBinding else {
            return a11yRange
        }
        let base = a11yRange ?? A11yRange(value: 0.0, min: 0.0, max: 1.0, step: nil)
        if let liveValue = liveBinding.peekF32() {
            return A11yRange(value: Double(liveValue), min: base.min, max: base.max, step: base.step)
        }
        return base
    }

    /// Resolved deduplicated custom accessibility actions (`El.onA11yAction` / `El.a11yAction`).
    internal var resolvedCustomA11yActions: [(action: AccessibilityCustomAction, handler: (inout State, inout Tx) -> Void)] {
        guard hasAuthoredHandlers else { return [] }
        return AccessibilityCustomAction.normalized(from: handlers.onA11yActions)
    }
}
