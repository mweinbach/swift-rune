import Foundation

#if os(macOS) && canImport(AppKit)
import AppKit
#elseif canImport(UIKit) && !os(watchOS)
import UIKit
#endif

// MARK: - Headings on macOS (`vendor/accesskit_macos.patch`, upstream #975)

/// How a heading reaches VoiceOver: AppKit's heading role with its level as the value, as WebKit
/// and Chromium give it. AccessKit's published macOS adapter said `"Heading"`, a role neither
/// AppKit nor VoiceOver knows, so the rotor and VO-Command-H found no heading.
public enum AccessibilityHeading {
    /// `NSAccessibilityRole` of a heading (`Role::Heading => ns_string!("AXHeading")`).
    public static let macRoleName = "AXHeading"

    /// A heading's `accessibilityValue`: its level. Rune stores the level one less (AccessKit's
    /// convention, `AccessibilityNode.level`), and ARIA's default is 2; clamped to 1...9.
    public static func macLevelValue(level: Int?) -> Int {
        min(max(level.map { $0 + 1 } ?? 2, 1), 9)
    }

    /// A heading's AT-SPI `"level"` object attribute (`"1"`..`"9"`, ARIA default `"2"`),
    /// matching Chromium/Firefox and `vendor/accesskit_atspi_common.patch` (`#3009`).
    /// Returns `nil` for non-heading roles.
    public static func atspiLevelAttribute(role: ElementRole, level: Int?) -> String? {
        guard role == .heading else { return nil }
        return String(macLevelValue(level: level))
    }
}

// MARK: - Table Cell Place & Span (`#2988`, `#2989`)

/// Cross-platform table-cell span and position helpers mirroring `vendor/accesskit_macos.patch`,
/// `vendor/accesskit_windows.patch`, and `vendor/accesskit_atspi_common.patch` (`#2988`, `#2989`).
public enum AccessibilityTableCell {
    /// Table cell roles that expose row/column index ranges, UIA GridItem, and AT-SPI TableCell.
    public static func isCellRole(_ role: ElementRole) -> Bool {
        switch role {
        case .cell, .gridCell, .columnHeader, .rowHeader: return true
        default: return false
        }
    }

    /// Table container roles (`table`, `grid`, `treegrid`).
    public static func isTableRole(_ role: ElementRole) -> Bool {
        switch role {
        case .table, .grid, .treeGrid: return true
        default: return false
        }
    }

    /// A cell's 0-based row index, inheriting from a `.row` parent when unset on the cell itself.
    public static func resolvedRowIndex(
        rowIndex: Int?,
        parentRole: ElementRole?,
        parentRowIndex: Int?
    ) -> Int? {
        rowIndex ?? (parentRole == .row ? parentRowIndex : nil)
    }

    /// macOS `NSAccessibilityCell` `AXRowIndexRange` / `AXColumnIndexRange` (`vendor/accesskit_macos.patch`, #2988).
    public static func macIndexRange(
        role: ElementRole,
        rowIndex: Int?,
        parentRole: ElementRole?,
        parentRowIndex: Int?,
        columnIndex: Int?,
        rowSpan: Int?,
        columnSpan: Int?,
        row: Bool
    ) -> (location: Int, length: Int)? {
        guard isCellRole(role) else { return nil }
        let index: Int?
        let span: Int?
        if row {
            index = resolvedRowIndex(rowIndex: rowIndex, parentRole: parentRole, parentRowIndex: parentRowIndex)
            span = rowSpan
        } else {
            index = columnIndex
            span = columnSpan
        }
        guard let index, index >= 0 else { return nil }
        return (index, max(1, span ?? 1))
    }

    /// Whether AT-SPI exposes `org.a11y.atspi.TableCell` for a node (`vendor/accesskit_atspi_common.patch`, #2989).
    public static func atspiSupportsTableCell(
        role: ElementRole,
        rowIndex: Int?,
        columnIndex: Int?
    ) -> Bool {
        guard isCellRole(role), let r = rowIndex, let c = columnIndex else { return false }
        return r >= 0 && c >= 0
    }

    /// AT-SPI `TableCell.Position` (0-based `(row, column)` clamped to `Int32`).
    public static func atspiPosition(rowIndex: Int?, columnIndex: Int?) -> (row: Int32, column: Int32) {
        let r = Int32(clamping: max(0, rowIndex ?? 0))
        let c = Int32(clamping: max(0, columnIndex ?? 0))
        return (r, c)
    }

    /// AT-SPI `TableCell.RowSpan` / `ColumnSpan` (1-based `(rowSpan, columnSpan)` clamped to `Int32`).
    public static func atspiSpan(rowSpan: Int?, columnSpan: Int?) -> (rowSpan: Int32, columnSpan: Int32) {
        let r = Int32(clamping: max(1, rowSpan ?? 1))
        let c = Int32(clamping: max(1, columnSpan ?? 1))
        return (r, c)
    }

    /// AT-SPI `TableCell.GetRowColumnSpan` `(row, column, rowSpan, columnSpan)`.
    public static func atspiRowColumnSpan(
        rowIndex: Int?,
        columnIndex: Int?,
        rowSpan: Int?,
        columnSpan: Int?
    ) -> (row: Int32, column: Int32, rowSpan: Int32, columnSpan: Int32) {
        let pos = atspiPosition(rowIndex: rowIndex, columnIndex: columnIndex)
        let span = atspiSpan(rowSpan: rowSpan, columnSpan: columnSpan)
        return (pos.row, pos.column, span.rowSpan, span.columnSpan)
    }

    /// Nearest enclosing table/grid/treegrid ancestor index (`table_cell_table`).
    public static func containingTableIndex<Index>(
        from start: Index,
        parent: (Index) -> Index?,
        role: (Index) -> ElementRole
    ) -> Index? {
        var up = parent(start)
        while let current = up {
            if isTableRole(role(current)) { return current }
            up = parent(current)
        }
        return nil
    }

    /// Whether UIA `IGridProvider` is supported (`vendor/accesskit_windows.patch`, #2988).
    public static func uiaSupportsGrid(role: ElementRole, rowCount: Int?, columnCount: Int?) -> Bool {
        isTableRole(role) && rowCount != nil && columnCount != nil
    }

    /// Whether UIA `IGridItemProvider` is supported (`vendor/accesskit_windows.patch`, #2988).
    public static func uiaSupportsGridItem(
        role: ElementRole,
        rowIndex: Int?,
        parentRole: ElementRole?,
        parentRowIndex: Int?,
        columnIndex: Int?,
        hasContainingGrid: Bool
    ) -> Bool {
        guard isCellRole(role), hasContainingGrid else { return false }
        guard let r = resolvedRowIndex(rowIndex: rowIndex, parentRole: parentRole, parentRowIndex: parentRowIndex),
              let c = columnIndex else {
            return false
        }
        return r >= 0 && c >= 0
    }
}

// MARK: - Key-owning groups (`a11y/node.rs`, upstream #980)

/// The role-context rules `a11y_role` reads of an element's handlers.
public enum AccessibilityRoleRules {
    /// A named control speaks its own label once. Other text and interactive children stay reachable.
    internal static func isLeafControl(_ role: ElementRole) -> Bool {
        switch role {
        case .button, .link, .checkbox, .radio, .switchControl, .tab, .menuItem,
             .menuItemCheckbox, .menuItemRadio, .option:
            return true
        default:
            return false
        }
    }

    /// Whether a list item is read through its children rather than named from them (`#2980`):
    /// a document list item nothing focuses or selects omits a synthesized label so VoiceOver
    /// does not speak it twice, while a focusable or selected row keeps its content name.
    internal static func isReadThroughListItem(role: ElementRole, focusable: Bool, selected: Bool) -> Bool {
        role == .listItem && !focusable && !selected
    }

    /// Roles where `El.checked` maps to selection (AccessKit `selected`, ARIA `aria-selected`)
    /// rather than toggle state (`toggled` / `aria-checked`), matching the web mirror (`#3035`).
    public static func checkedAsSelected(_ role: ElementRole) -> Bool {
        role == .option || role == .tab
    }

    /// Roles Rune names from descendant text when the app supplies no label (`roles::named_from_content`).
    internal static func controlName(
        given: String?, role: ElementRole, isDefaultButton: Bool, secure: Bool,
        focusable: Bool = true, selected: Bool = false,
        words: @autoclosure () -> String?
    ) -> String? {
        if let given { return given }
        guard !secure else { return nil }
        if isReadThroughListItem(role: role, focusable: focusable, selected: selected) {
            return nil
        }
        switch role {
        case .button where isDefaultButton, .listItem, .option, .treeItem, .tab, .switchControl,
             .row, .cell, .gridCell, .columnHeader, .rowHeader, .tooltip, .status, .heading, .alert,
             .menuItemCheckbox, .menuItemRadio:
            return words()
        default:
            return nil
        }
    }

    /// Roles whose accessible name AccessKit/platform readers derive from descendant labels (`roles::named_by_accesskit`).
    internal static func isNamedByAccessKit(_ role: ElementRole) -> Bool {
        switch role {
        case .button, .checkbox, .radio, .link, .menuItem:
            return true
        default:
            return false
        }
    }

    /// Default live-region politeness for `role` / `rawRole` when `El.liveRegion` isn't explicitly set (`roles::default_live`).
    public static func defaultLive(role: ElementRole, rawRole: String? = nil) -> LiveRegion? {
        if let rawRole, let spec = AccessibilityRoleSpec.byName[rawRole] { return spec.defaultLive }
        return AccessibilityRoleSpec.byName[role.rawValue]?.defaultLive
    }

    /// Container roles that own an ordered set of items (`size_of_set` / ARIA `aria-setsize`, `roles::ordered_set`).
    /// Plain tables, grids, and rows are excluded so cell properties never overwrite a row's set size.
    public static func orderedSet(role: ElementRole, rawRole: String? = nil) -> Bool {
        if rawRole == "feed" { return true }
        if rawRole == "log" || rawRole == "scrollbar" { return false }
        switch role {
        case .group, .list, .listbox, .menu, .menuBar, .radiogroup, .tabList, .tree, .treeGrid, .rowGroup:
            return true
        default:
            return rawRole == "rowgroup"
        }
    }

    /// Whether `role` is an ordered-set item inside `container` (`position_in_set` / ARIA `aria-posinset`,
    /// `roles::ordered_set_item_in`, commit e565a1e39).
    public static func orderedSetItem(
        role: ElementRole,
        inContainer container: ElementRole,
        containerRawRole: String? = nil
    ) -> Bool {
        switch role {
        case .article, .listItem, .option, .menuItem, .menuItemCheckbox, .menuItemRadio,
             .radio, .tab, .treeItem:
            return true
        case .row:
            return orderedSet(role: container, rawRole: containerRawRole)
        default:
            return false
        }
    }

    /// Composite-widget and table item roles that advertise `press` (`Action::Click`) when an enabled
    /// ancestor installs `El.onA11yAction` and the item has no `onPress` of its own (`roles::composite_item`, commit 793c9eb0f).
    public static func compositeItem(_ role: ElementRole) -> Bool {
        switch role {
        case .option, .treeItem, .row, .cell, .gridCell, .tab,
             .menuItem, .menuItemCheckbox, .menuItemRadio:
            return true
        default:
            return false
        }
    }

    /// Tabular containers (`row_count` / `column_count`, ARIA `aria-rowcount` / `aria-colcount`, `roles::table_container`).
    public static func tableContainer(_ role: ElementRole) -> Bool {
        switch role {
        case .grid, .table, .treeGrid: return true
        default: return false
        }
    }

    /// Non-dialog WAI-ARIA popup roles (`menu`, `listbox`, `tree`, `grid`, `treegrid`, `roles::popup_modal`, commit 31a075f99):
    /// not exposed as `aria-modal`, and when opened as an anchored `El.modal` keep their trigger and enclosing modal readable.
    public static func popupModal(_ role: ElementRole) -> Bool {
        switch role {
        case .menu, .listbox, .tree, .grid, .treeGrid: return true
        default: return false
        }
    }

    /// Canonical role override string for roles not represented as separate `ElementRole` cases
    /// (`"feed"`, `"scrollbar"`, `"log"`, `"list-marker"`).
    public static func roleNameOverride(rawRole: String?, resolvedRole: ElementRole, isInput: Bool = false, isSecure: Bool = false) -> String? {
        if isInput {
            if isSecure { return nil }
            if rawRole == "combobox" || resolvedRole == .combobox { return "editable-combo-box" }
            return nil
        }
        switch rawRole {
        case "feed": return "feed"
        case "scrollbar": return "scroll-bar"
        case "log": return "log"
        case "list-marker": return "list-marker"
        case "label": return "label"
        case "paragraph": return "paragraph"
        default: return nil
        }
    }

    /// Effective `aria-roledescription` (WAI-ARIA 1.2, commit 1c5daa960): omitted when unset, blank,
    /// or the element has no valid accessible role (an unroled implicit layout container or scroll view).
    public static func effectiveRoleDescription(
        authoredRole: ElementRole,
        rawRole: String?,
        resolvedRole: ElementRole,
        explicitGroup: Bool,
        hasInput: Bool,
        authoredDescription: String?
    ) -> String? {
        guard let desc = authoredDescription,
              desc.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            return nil
        }
        if authoredRole == .presentation || rawRole == "none" || rawRole == "presentation" {
            return nil
        }
        if hasInput { return desc }
        if authoredRole == .group {
            let knownRaw = rawRole == "feed" || rawRole == "scrollbar" || rawRole == "log" || rawRole == "list-marker"
            if !knownRaw {
                let hasRole = explicitGroup || (resolvedRole != .group && resolvedRole != .scrollView)
                return hasRole ? desc : nil
            }
        }
        return desc
    }

    /// A group that takes its own keys (`El::on_key`) and no press (a game's surface: arrows,
    /// Space) is no button even when it steers by drag: Return or Space doesn't press it. As the
    /// web mirror has it, a labelled one stays a group.
    public static func ownsKeys(role: ElementRole, hasKeyHandler: Bool, hasPress: Bool, hasDoublePress: Bool) -> Bool {
        role == .group && hasKeyHandler && !hasPress && !hasDoublePress
    }

    /// `RoleCtx::pressable`: a primary handler (`Handlers::has_primary`: press, double press,
    /// hover, drag, drag out) and not a key-owning group.
    public static func pressable(hasPrimary: Bool, ownsKeys: Bool) -> Bool {
        hasPrimary && !ownsKeys
    }

    /// The exposed role after applying the optional roles from Rune's `a11y/roles.rs`.
    /// A keyboard-reachable decorative element, an explicit `role("group")` with a role description,
    /// or an element declaring custom accessibility actions still enters the tree as `.group`.
    internal static func projectedRole(
        _ role: ElementRole, keyed: Bool, labelled: @autoclosure () -> Bool,
        pressable: @autoclosure () -> Bool, takesFocus: Bool,
        keyboardTarget: Bool, input: Bool, modal: Bool, scrolls: Bool,
        hasText: @autoclosure () -> Bool, hasImage: @autoclosure () -> Bool,
        terminal: @autoclosure () -> Bool = false,
        rawRole: String? = nil,
        explicitGroup: Bool = false,
        hasRoleDescription: Bool = false,
        hasCustomActions: Bool = false,
        secure: Bool = false,
        multiline: Bool = false
    ) -> ElementRole? {
        if input {
            return AccessibilityTreeBuilder.textFieldRole(secure: secure, multiline: multiline, authoredRole: role)
        }
        if let rawRole {
            switch rawRole {
            case "feed", "scrollbar", "log": return .group
            case "list-marker": return .text
            case "textbox": return keyed ? .group : nil
            default: break
            }
        }
        switch role {
        case .group:
            if modal { return .dialog }
            if takesFocus && pressable() { return .button }
            if scrolls { return .scrollView }
            if hasText() { return .text }
            if keyed || labelled() { return hasImage() ? .image : .group }
            if terminal() { return .group }
            if explicitGroup && hasRoleDescription { return .group }
        case .icon:
            if keyed || labelled() { return .image }
        case .separator:
            if keyed || labelled() || takesFocus || pressable() { return .splitter }
        case .presentation:
            break
        case .searchbox:
            if keyed { return .group }
        default:
            return role
        }
        return (keyboardTarget || hasCustomActions) ? .group : nil
    }

    internal static func projectedRole<State>(for el: borrowing El<State>, takesFocus: Bool, keyboardTarget: Bool) -> ElementRole? {
        let spoken = A11ySpokenText.spokenText(for: el)
        let hasText = AccessibilityNameSource.nonblank(spoken) != nil || el.isSecure && (el.plainText != nil || el.richSpans != nil)
        let hasRoleDesc = AccessibilityNameSource.nonblank(el.a11yRoleDescription) != nil
        let hasCustom = !el.resolvedCustomA11yActions.isEmpty
        return projectedRole(
            el.role,
            // A container carrying `El.testId` stays in the tree as a role-less group (320e59160).
            keyed: el.keyId != nil || el.a11yTestId != nil || (el.role == .group && el._cold?.a11yProxy?.viewport == true),
            labelled: AccessibilityNameSource.nonblank(el.a11yLabel) != nil,
            pressable: el.a11yPressable,
            takesFocus: takesFocus,
            keyboardTarget: keyboardTarget,
            input: el.hasEditLens,
            modal: el.isModal,
            scrolls: !el.layout.scrollAxes.isEmpty,
            hasText: hasText,
            hasImage: el.pixelsPayload != nil || el.imagePayload != nil || el.surfacePayload != nil,
            terminal: el.terminalGridPayload != nil,
            rawRole: el.a11yRawRole,
            explicitGroup: el.a11yExplicitGroup,
            hasRoleDescription: hasRoleDesc,
            hasCustomActions: hasCustom,
            secure: el.isSecure,
            multiline: el.isMultilineField
        )
    }

    public static func role<State>(for el: El<State>, focusable: Bool) -> ElementRole {
        projectedRole(for: el, takesFocus: focusable, keyboardTarget: focusable) ?? .group
    }
}

public extension El {
    /// `owns_keys` of `a11y_role`: a `.group` with `onKey` and neither `onClick`/`onClickPress`
    /// nor `onDoubleClick`.
    var a11yOwnsKeys: Bool {
        AccessibilityRoleRules.ownsKeys(
            role: role,
            hasKeyHandler: handlers.onKey != nil,
            hasPress: handlers.hasPress,
            hasDoublePress: handlers.onDoubleClick != nil
        )
    }

    /// `RoleCtx::pressable` of `a11y_role`.
    var a11yPressable: Bool {
        AccessibilityRoleRules.pressable(hasPrimary: a11yHasPrimaryHandler, ownsKeys: a11yOwnsKeys)
    }

    internal var a11yHasPrimaryHandler: Bool {
        let h = handlers
        return h.hasPress || h.onDoubleClick != nil
            || h.onHover != nil || h.onDrag != nil || h.dragOut != nil
    }

    internal var keepsControlContent: Bool {
        a11yHasPrimaryHandler || terminalGridPayload != nil || !textLinks.isEmpty
    }
}

// MARK: - Increase Contrast & the capture presets (`platform/preferences.rs`, upstream #980/#981)

public extension SystemPreferences {
    /// Native iOS accessibility traits. Other platforms and headless
    /// windows use false unless their runtime is explicitly configured.
    static func boldText() -> Bool {
        #if os(iOS) && canImport(UIKit)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { UIAccessibility.isBoldTextEnabled }
        #else
        return false
        #endif
    }

    static func buttonShapes() -> Bool {
        #if os(iOS) && canImport(UIKit)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { UIAccessibility.buttonShapesEnabled }
        #else
        return false
        #endif
    }

    static func differentiateWithoutColor() -> Bool {
        #if os(iOS) && canImport(UIKit)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { UIAccessibility.shouldDifferentiateWithoutColor }
        #else
        return false
        #endif
    }

    static func invertColors() -> Bool {
        #if os(iOS) && canImport(UIKit)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { UIAccessibility.isInvertColorsEnabled }
        #else
        return false
        #endif
    }

    static func largeContentViewerEnabled() -> Bool {
        #if os(iOS) && canImport(UIKit)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { UILargeContentViewerInteraction.isEnabled }
        #else
        return false
        #endif
    }

    /// `RUNE_INCREASE_CONTRAST=1`: `increasedContrast()` on, for captures and checks
    /// (`increased_contrast_preset`).
    static func increasedContrastPreset(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        env["RUNE_INCREASE_CONTRAST"] == "1"
    }

    /// `RUNE_CONTRAST=aquatic|desert|dusk|night-sky` (`contrast_preset`).
    static func contrastPreset(_ env: [String: String] = ProcessInfo.processInfo.environment) -> SystemContrast? {
        SystemContrast.fromEnvironment(env)
    }

    /// System Increase Contrast, UIKit Darker System Colors or a desktop
    /// contrast theme. RUNE_INCREASE_CONTRAST=1 forces the same native preference.
    static func increasedContrast(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if increasedContrastPreset(env) { return true }
        #if os(macOS) && canImport(AppKit)
        return NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        #elseif os(Windows)
        return SystemPreferences.current().contrast != nil
        #elseif os(Linux)
        return LinuxSystemSettings.current.increasedContrast
        #elseif os(Android)
        return AndroidHostSettings.increasedContrast
        #elseif canImport(UIKit) && !os(watchOS)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { UIAccessibility.isDarkerSystemColorsEnabled }
        #else
        return false
        #endif
    }

    /// `RUNE_REDUCE_TRANSPARENCY=1`: `reducedTransparency()` on, for captures and checks
    /// (`platform/preferences.rs::reduced_transparency_preset`, commit 707f6d6f5).
    static func reducedTransparencyPreset(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        env["RUNE_REDUCE_TRANSPARENCY"] == "1"
    }

    /// Decodes Windows' `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`
    /// `EnableTransparency` DWORD: `0` means transparency effects are off (reduce transparency);
    /// `1` or a missing value means transparency effects are on (`windows_enable_transparency_is_reduced`).
    static func windowsEnableTransparencyIsReduced(_ value: UInt32?) -> Bool {
        value == 0
    }

    /// Whether the system asks apps to reduce transparency: macOS's Reduce Transparency
    /// (Accessibility > Display), iOS's Reduce Transparency (`UIAccessibility.isReduceTransparencyEnabled`),
    /// or `RUNE_REDUCE_TRANSPARENCY=1` (`platform/preferences.rs::reduced_transparency`, commit 707f6d6f5).
    static func reducedTransparency(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        if reducedTransparencyPreset(env) { return true }
        #if os(Android)
        return AndroidHostSettings.reducedTransparency
        #elseif os(Linux)
        return LinuxSystemSettings.current.reducedTransparency
        #elseif os(Windows)
        return WindowsPreferences.reducedTransparency
        #elseif os(macOS) && canImport(AppKit)
        return NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        #elseif canImport(UIKit) && !os(watchOS)
        if Thread.isMainThread {
            return MainActor.assumeIsolated { UIAccessibility.isReduceTransparencyEnabled }
        }
        return false
        #else
        return false
        #endif
    }
}

// MARK: - System Text Scale (`platform/text_scale.rs`, commit b59a49220)

/// System text-size scale factor (`Cx.systemTextScale()`, `RUNE_TEXT_SCALE`, commit b59a49220).
public enum SystemTextScale {
    /// Default text-size scale factor when no OS preference or preset is active.
    public static let defaultScale: Float = 1.0
    /// Lower bound for a sanitized text-size scale factor (0.25).
    public static let minScale: Float = 0.25
    /// Upper bound for a sanitized text-size scale factor (5.0).
    public static let maxScale: Float = 5.0
    /// Apple's default iOS Dynamic Type body font size (`UIContentSizeCategoryLarge`), in points.
    public static let iosDefaultBodyPoints: Double = 17.0

    /// Sanitizes a positive finite scale factor into `0.25...5.0`, rejecting zero, negative, NaN, or infinite values.
    public static func sanitize(_ scale: Float) -> Float? {
        guard scale.isFinite, scale > 0 else { return nil }
        return min(max(scale, minScale), maxScale)
    }

    /// Converts a double-precision scale factor into a sanitized `Float`.
    public static func fromDouble(_ scale: Double) -> Float? {
        guard scale.isFinite, scale > 0 else { return nil }
        return Float(min(max(scale, Double(minScale)), Double(maxScale)))
    }

    /// Converts Windows' `TextScaleFactor` DWORD percentage (e.g. `150` -> `1.5`) into a sanitized scale factor.
    public static func fromWindowsPercent(_ percent: UInt32) -> Float? {
        guard percent > 0 else { return nil }
        return sanitize(Float(percent) / 100.0)
    }

    /// Converts an iOS Dynamic Type body point size into a scale factor relative to 17 pt `Large`.
    public static func fromIOSBodyPoints(_ points: Double) -> Float? {
        fromDouble(points / iosDefaultBodyPoints)
    }

    /// Maps an iOS `UIContentSizeCategory` string (raw `UICTContentSizeCategory*` or symbolic
    /// `UIContentSizeCategory*`) to Apple's HIG body scale relative to 17 pt `Large`.
    public static func fromIOSCategory(_ category: String) -> Float? {
        let pt: Double
        switch category {
        case "UICTContentSizeCategoryXS", "UIContentSizeCategoryExtraSmall": pt = 14.0
        case "UICTContentSizeCategoryS", "UIContentSizeCategorySmall": pt = 15.0
        case "UICTContentSizeCategoryM", "UIContentSizeCategoryMedium": pt = 16.0
        case "UICTContentSizeCategoryL", "UIContentSizeCategoryLarge": pt = 17.0
        case "UICTContentSizeCategoryXL", "UIContentSizeCategoryExtraLarge": pt = 19.0
        case "UICTContentSizeCategoryXXL", "UIContentSizeCategoryExtraExtraLarge": pt = 21.0
        case "UICTContentSizeCategoryXXXL", "UIContentSizeCategoryExtraExtraExtraLarge": pt = 23.0
        case "UICTContentSizeCategoryAccessibilityM", "UIContentSizeCategoryAccessibilityMedium": pt = 28.0
        case "UICTContentSizeCategoryAccessibilityL", "UIContentSizeCategoryAccessibilityLarge": pt = 33.0
        case "UICTContentSizeCategoryAccessibilityXL", "UIContentSizeCategoryAccessibilityExtraLarge": pt = 40.0
        case "UICTContentSizeCategoryAccessibilityXXL", "UIContentSizeCategoryAccessibilityExtraExtraLarge": pt = 47.0
        case "UICTContentSizeCategoryAccessibilityXXXL", "UIContentSizeCategoryAccessibilityExtraExtraExtraLarge": pt = 53.0
        default: return nil
        }
        return fromIOSBodyPoints(pt)
    }

    /// Parses a `RUNE_TEXT_SCALE` value (e.g. `"1.5"`).
    public static func parseEnv(_ raw: String) -> Float? {
        Float(raw.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(sanitize)
    }

    /// `RUNE_TEXT_SCALE=<factor>` capture/test preset.
    public static func preset(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Float? {
        env["RUNE_TEXT_SCALE"].flatMap(parseEnv)
    }

    /// Samples the platform's preferred text scale, with the capture preset taking priority.
    public static func current(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Float {
        preset(env) ?? readPlatform(env)
    }
}

public extension Runtime {
    /// The capture presets (`RUNE_CONTRAST`, `RUNE_INCREASE_CONTRAST`, `RUNE_REDUCE_TRANSPARENCY`,
    /// `RUNE_TEXT_SCALE`), never the machine's own settings, so headless snaps stay reproducible
    /// (`tooling.rs::runtime_for`, #981, #2575, #2576).
    func applyCapturePresets(_ env: [String: String] = ProcessInfo.processInfo.environment) {
        setSystemContrast(SystemPreferences.contrastPreset(env))
        setSystemIncreasedContrast(SystemPreferences.increasedContrastPreset(env))
        setSystemReducedTransparency(SystemPreferences.reducedTransparencyPreset(env))
        if let scale = SystemTextScale.preset(env) {
            setSystemTextScale(scale)
        }
    }

    /// What a native window reads of the system as it opens: contrast theme, Increase Contrast,
    /// Reduce Transparency, system text scale, and system caret blink (`window.rs`).
    @discardableResult
    internal func readAccessibilityVisualTraits() -> Bool {
        let before = cxSettings.accessibilityTraits
        let traits = AccessibilityVisualTraits.override
        setBoldText(traits?.contains(.boldText) ?? SystemPreferences.boldText())
        setButtonShapes(traits?.contains(.buttonShapes) ?? SystemPreferences.buttonShapes())
        setDifferentiateWithoutColor(traits?.contains(.differentiateWithoutColor) ?? SystemPreferences.differentiateWithoutColor())
        setInvertColors(traits?.contains(.invertColors) ?? SystemPreferences.invertColors())
        setLargeContentViewerEnabled(traits?.contains(.largeContentViewerEnabled) ?? SystemPreferences.largeContentViewerEnabled())
        return before != cxSettings.accessibilityTraits
    }

    func readSystemContrastSettings() {
        readAccessibilityVisualTraits()
        setSystemContrast(SystemPreferences.current().contrast)
        setSystemIncreasedContrast(SystemPreferences.increasedContrast())
        setSystemReducedTransparency(SystemPreferences.reducedTransparency())
        setSystemTextScale(SystemTextScale.current())
        _ = refreshSystemCaretBlink()
    }

    /// The system's accessibility settings changed (the a11y inbox's `settings`, macOS's
    /// `NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification`): reduced motion, contrast,
    /// Increase Contrast, Reduce Transparency, system text scale, and caret blink are read again at once.
    /// `forceReducedMotion`: the launch's `--reduced-motion` flag, which the system can't turn off.
    @discardableResult
    func readSystemAccessibilitySettings(forceReducedMotion: Bool = false) -> Bool {
        let wasDirty = needsCommit
        readAccessibilityVisualTraits()
        let prefs = SystemPreferences.current()
        setSystemReducedMotion(forceReducedMotion || prefs.reducedMotion)
        setSystemContrast(prefs.contrast)
        setSystemIncreasedContrast(SystemPreferences.increasedContrast())
        setSystemReducedTransparency(SystemPreferences.reducedTransparency())
        setSystemTextScale(SystemTextScale.current())
        let blinkChanged = refreshSystemCaretBlink()
        return (!wasDirty && needsCommit) || blinkChanged
    }
}

// MARK: - RUNE_OPEN_INACTIVE (`window.rs`, `window/event_loop.rs`, upstream #962)

/// A tool's launch (an accessibility probe, a capture) leaves the user's focus and keyboard
/// where they are, as `App::open_inactive` does.
public enum OpenInactiveLaunch {
    public static let variable = "RUNE_OPEN_INACTIVE"

    /// `std::env::var_os("RUNE_OPEN_INACTIVE").is_some()`: set, whatever its value.
    public static func isRequested(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        env[variable] != nil
    }

    /// The launch's `open_inactive`: the app's own, or the variable's.
    public static func openInactive(app: Bool, env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        app || isRequested(env)
    }

    /// Whether the launch activates the app (`activate_ignoring_other_apps`): not an accessory's,
    /// and not under `RUNE_OPEN_INACTIVE`. The activation policy stays the app's own: only an
    /// accessory switches to `.accessory`.
    public static func activatesAtLaunch(accessory: Bool, env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        !accessory && !isRequested(env)
    }

    /// Win32 `SW_SHOW` (5) and `SW_SHOWNOACTIVATE` (4).
    public static let win32Show: Int32 = 5
    public static let win32ShowNoActivate: Int32 = 4

    /// The `ShowWindow` command a Win32 window first shows with: unfocused (`App::open_inactive`
    /// or `RUNE_OPEN_INACTIVE`), it never activates (`window/create.rs` `cloak.hold(.., focus)`).
    public static func win32ShowCommand(openInactive: Bool) -> Int32 {
        openInactive ? win32ShowNoActivate : win32Show
    }
}

#if os(macOS) && canImport(AppKit)

// MARK: - The workspace's display options (`a11y/macos.rs` `DisplayOptions`, upstream #980)

/// The workspace's accessibility display options (Increase Contrast, Reduce Motion, Reduce
/// Transparency) changed: the runtime reads them again at once, as Windows' `WM_SETTINGCHANGE`
/// does, rather than at the window's next activation. Owned by the window's accessibility
/// adapter; its observer is removed when it goes.
public final class MacOSDisplayOptionsWatcher {
    private nonisolated(unsafe) var center: NotificationCenter?
    private nonisolated(unsafe) var token: NSObjectProtocol?

    public init(onChange: @escaping @MainActor () -> Void) {
        let center = NSWorkspace.shared.notificationCenter
        self.center = center
        token = center.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { onChange() }
        }
    }

    public var isWatching: Bool { token != nil }

    deinit {
        if let center, let token {
            center.removeObserver(token)
        }
    }
}

#endif
