import Foundation
import RuneMotion
import RuneI18n
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

// MARK: - Accessibility Tree Projection (`rune::a11y`)

/// Semantic action supported by an accessibility element.
public enum AccessibilityAction: String, Sendable, Hashable, Codable {
    case press
    case focus
    case expand
    case collapse
    case increment
    case decrement
    /// Sets a new value: an editable text field's text, or a stepped range's number (`Action::SetValue`).
    case setValue = "set-value"
    case scrollIntoView = "scroll-into-view"
    /// Request the target's secondary action at its lower leading edge.
    case showContextMenu = "context-menu"
    case scrollUp = "scroll-up"
    case scrollDown = "scroll-down"
    case scrollLeft = "scroll-left"
    case scrollRight = "scroll-right"
    case setScrollOffset = "set-scroll-offset"

    /// The disclosure action a primary press can perform in the element's current state.
    internal static func disclosure(expanded: Bool?, pressable: Bool) -> Self? {
        guard let expanded, pressable else { return nil }
        return expanded ? .collapse : .expand
    }
}

/// Live-region announcement politeness (`rune::LiveRegion`).
public enum LiveRegionPoliteness: String, Sendable, Hashable, Codable {
    case polite
    case assertive
}

/// Window-level accessibility announcement state (`rune::a11y::Announcement`).
public struct AccessibilityAnnouncement: Sendable, Equatable {
    public var text: String
    public var politeness: LiveRegionPoliteness
    public private(set) var count: UInt32 = 0
    /// When it was last said (monotonic seconds, `a11y/mod.rs` `Announcement::at`, #980).
    public private(set) var at: Double? = nil

    /// How long words stay "recent" for a reader that attached as they were said (1500 ms).
    public static let recentWindow: Double = 1.5

    public init(text: String = "", politeness: LiveRegionPoliteness = .polite) {
        self.text = text
        self.politeness = politeness
    }

    /// Each priority keeps its own bounded FIFO behind the current message.
    public static let maxQueuedPerLane = 8
    private var assertive: [String] = []
    private var polite: [String] = []
    private var delivered = true
    private var frameSealed = false
    public var hasQueued: Bool { !assertive.isEmpty || !polite.isEmpty }
    public var needsDelivery: Bool { !delivered || hasQueued }

    /// Replaces the live-region snapshot. Window adapters use the consumer-aware overload.
    public mutating func say(_ text: String, politeness: LiveRegionPoliteness = .polite,
                             at now: Double = AccessibilityAnnouncement.clock()) {
        guard text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else { return }
        assertive.removeAll(keepingCapacity: true)
        polite.removeAll(keepingCapacity: true)
        install(text, politeness, at: now)
    }

    /// Assertive messages preempt an undelivered polite message without changing its serial.
    /// A window with no active reader keeps only the most recent frame for late attachment.
    public mutating func say(_ text: String, politeness: LiveRegionPoliteness,
                             consumerActive: Bool, at now: Double = AccessibilityAnnouncement.clock()) {
        guard text.unicodeScalars.contains(where: { !$0.properties.isWhitespace }) else { return }
        if !consumerActive && frameSealed {
            say(text, politeness: politeness, at: now)
            return
        }
        frameSealed = false
        if delivered && !hasQueued {
            install(text, politeness, at: now)
            return
        }
        if !delivered && politeness == .assertive && self.politeness == .polite {
            if polite.count < Self.maxQueuedPerLane { polite.insert(self.text, at: 0) }
            self.text = text
            self.politeness = .assertive
        } else if politeness == .assertive {
            Self.enqueue(text, into: &assertive)
        } else {
            Self.enqueue(text, into: &polite)
        }
        at = now
    }

    private static func enqueue(_ text: String, into queue: inout [String]) {
        if queue.count == maxQueuedPerLane { queue.removeFirst() }
        queue.append(text)
    }

    private mutating func install(_ text: String, _ politeness: LiveRegionPoliteness, at now: Double) {
        self.text = text
        self.politeness = politeness
        count &+= 1
        at = now
        delivered = false
        frameSealed = false
    }

    public mutating func markDelivered() { delivered = true }
    public mutating func sealFrame() { frameSealed = true }

    @discardableResult
    public mutating func advanceIfDelivered(at now: Double = AccessibilityAnnouncement.clock()) -> Bool {
        guard delivered else { return false }
        if !assertive.isEmpty {
            let next = assertive.removeFirst()
            install(next, .assertive, at: now)
        } else if !polite.isEmpty {
            let next = polite.removeFirst()
            install(next, .polite, at: now)
        } else {
            return false
        }
        return true
    }

    /// Web mirrors consume both live regions in one packet, retaining serials across repeated words.
    public mutating func drainPending(for cursor: inout UInt32) -> [(text: String, politeness: LiveRegionPoliteness)] {
        guard cursor != count || hasQueued else { return [] }
        var result: [(String, LiveRegionPoliteness)] = []
        if cursor != count {
            if let words { result.append(words) }
            markDelivered()
        }
        while advanceIfDelivered() {
            if let words { result.append(words) }
            markDelivered()
        }
        cursor = count
        return result
    }

    /// Said in the last moments: a reader that attached as it was said should still hear it
    /// (`Announcement::recent`, < 1.5 s).
    public func recent(now: Double = AccessibilityAnnouncement.clock()) -> Bool {
        guard let at else { return false }
        return now - at < Self.recentWindow
    }

    /// The live region's name and politeness, if anything was said (`Announcement::words`).
    public var words: (text: String, politeness: LiveRegionPoliteness)? {
        spokenText.map { ($0, politeness) }
    }

    /// The monotonic clock `say` and `recent` read by default.
    public static func clock() -> Double { ProcessInfo.processInfo.systemUptime }

    /// Alternating zero-width space suffix ensures screen readers speak repeated identical messages.
    public var spokenText: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (count % 2 == 0) ? "\(text)\u{200B}" : text
    }
}

/// Copy-on-write cold storage for rare Wave 1B properties on `AccessibilityNode`.
/// Keeps `AccessibilityNode`'s inline value size compact for low stack usage and fast tree copies.
private final class AccessibilityNodeWave1BStorage: @unchecked Sendable, Equatable {
    var roleNameOverride: String?
    var roleDescription: String?
    var listStyle: AccessibilityListStyle?
    var listStart: UInt64?
    var rowCount: Int?
    var columnCount: Int?
    var rowIndex: Int?
    var columnIndex: Int?
    var rowSpan: Int?
    var columnSpan: Int?
    var controls: [String] = []
    var owns: [String] = []
    var hasPopup: HasPopup?
    var orientation: Orientation?
    var autoComplete: AutoComplete?
    var current: Current?
    var inputMode: InputMode?
    var autofill: Autofill?
    var isAriaDisabled = false
    var isRequired = false
    var isMultiselectable = false
    var liveRegionOff = false
    var customActions: [AccessibilityCustomAction] = []
    var extraActions: [String] = []
    var modalHiddenLiveRegions: [AccessibilityIdentity: UInt64] = [:]
    var testId: String?
    var documentSelection: AccessibilityDocumentSelection?
    var proxyScroll: AccessibilityScrollRange?
    var viewportScroll: AccessibilityViewportScroll?
    var runMap: AccessibilityRunMap?
    var drawnLines: [PositionedA11yRun]?

    func copy() -> AccessibilityNodeWave1BStorage {
        let c = AccessibilityNodeWave1BStorage()
        c.roleNameOverride = roleNameOverride
        c.roleDescription = roleDescription
        c.listStyle = listStyle
        c.listStart = listStart
        c.rowCount = rowCount
        c.columnCount = columnCount
        c.rowIndex = rowIndex
        c.columnIndex = columnIndex
        c.rowSpan = rowSpan
        c.columnSpan = columnSpan
        c.controls = controls
        c.owns = owns
        c.hasPopup = hasPopup
        c.orientation = orientation
        c.autoComplete = autoComplete
        c.current = current
        c.inputMode = inputMode
        c.autofill = autofill
        c.isAriaDisabled = isAriaDisabled
        c.isRequired = isRequired
        c.isMultiselectable = isMultiselectable
        c.liveRegionOff = liveRegionOff
        c.customActions = customActions
        c.extraActions = extraActions
        c.modalHiddenLiveRegions = modalHiddenLiveRegions
        c.testId = testId
        c.documentSelection = documentSelection
        c.proxyScroll = proxyScroll
        c.viewportScroll = viewportScroll
        c.runMap = runMap
        c.drawnLines = drawnLines
        return c
    }

    var isDefault: Bool {
        roleNameOverride == nil && roleDescription == nil && listStyle == nil && listStart == nil &&
        rowCount == nil && columnCount == nil && rowIndex == nil && columnIndex == nil &&
        rowSpan == nil && columnSpan == nil &&
        controls.isEmpty && owns.isEmpty && hasPopup == nil && orientation == nil &&
        autoComplete == nil && current == nil && inputMode == nil && autofill == nil &&
        !isAriaDisabled && !isRequired && !isMultiselectable && !liveRegionOff &&
        customActions.isEmpty && extraActions.isEmpty && modalHiddenLiveRegions.isEmpty && testId == nil && documentSelection == nil && proxyScroll == nil && viewportScroll == nil && runMap == nil && drawnLines == nil
    }

    static func == (lhs: AccessibilityNodeWave1BStorage, rhs: AccessibilityNodeWave1BStorage) -> Bool {
        lhs === rhs || (
            lhs.roleNameOverride == rhs.roleNameOverride &&
            lhs.roleDescription == rhs.roleDescription &&
            lhs.listStyle == rhs.listStyle &&
            lhs.listStart == rhs.listStart &&
            lhs.rowCount == rhs.rowCount &&
            lhs.columnCount == rhs.columnCount &&
            lhs.rowIndex == rhs.rowIndex &&
            lhs.columnIndex == rhs.columnIndex &&
            lhs.rowSpan == rhs.rowSpan &&
            lhs.columnSpan == rhs.columnSpan &&
            lhs.controls.elementsEqual(rhs.controls, by: TextUTF8Key.equalBytes) &&
            lhs.owns.elementsEqual(rhs.owns, by: TextUTF8Key.equalBytes) &&
            lhs.hasPopup == rhs.hasPopup &&
            lhs.orientation == rhs.orientation &&
            lhs.autoComplete == rhs.autoComplete &&
            lhs.current == rhs.current &&
            lhs.inputMode == rhs.inputMode &&
            lhs.autofill == rhs.autofill &&
            lhs.isAriaDisabled == rhs.isAriaDisabled &&
            lhs.isRequired == rhs.isRequired &&
            lhs.isMultiselectable == rhs.isMultiselectable &&
            lhs.liveRegionOff == rhs.liveRegionOff &&
            lhs.customActions == rhs.customActions &&
            lhs.extraActions == rhs.extraActions &&
            lhs.modalHiddenLiveRegions == rhs.modalHiddenLiveRegions &&
            lhs.testId == rhs.testId && lhs.documentSelection == rhs.documentSelection &&
            lhs.proxyScroll == rhs.proxyScroll && lhs.viewportScroll == rhs.viewportScroll &&
            lhs.runMap == rhs.runMap && lhs.drawnLines == rhs.drawnLines
        )
    }
}

/// Platform-independent semantic accessibility node projected from a laid-out `El<State>`.
public struct AccessibilityNode: Sendable, Equatable {
    public var id: String
    /// Canonical target for host events. Author keys can repeat in different subtrees.
    internal var runtimePath: String?
    internal var webDocument: WebDocumentAccessibilityNode?
    public var role: ElementRole
    public var label: String?
    public var value: String?
    public var help: String?
    public var placeholder: String?
    public var range: A11yRange?
    public var frame: MotionRect
    public var isFocused: Bool
    public var isFocusable: Bool
    public var isSelected: Bool
    public var selectedState: Bool?
    public var isExpanded: Bool?
    public var level: Int?
    public var positionInSet: Int?
    public var sizeOfSet: Int?
    public var keyboardShortcut: String?
    public var url: String?
    // A relation identifies an authored key by its original bytes. Its spelling can
    // change independently of the roles, bounds, and state of the mounted rows.
    internal var activeDescendantKey: TextUTF8Key?
    public var activeDescendant: String? {
        get { activeDescendantKey?.source }
        set { activeDescendantKey = newValue.map(TextUTF8Key.init) }
    }
    public var sortAscending: Bool?
    public var isDisabled: Bool
    public var isReadOnly: Bool
    public var isInvalid: Bool
    public var isBusy: Bool
    public var toggled: A11yChecked?
    public var liveRegion: LiveRegionPoliteness?
    public var clipsChildren: Bool
    public var scrollX: Float?
    public var scrollY: Float?
    public var scrollYMax: Float?
    public var textSelection: [Int]?
    public var characterCount: Int?
    public var characterLengths: [UInt8]?
    public var characterPositions: [Float]?
    public var characterWidths: [Float]?
    public var wordStarts: [UInt8]?
    public var isModal: Bool
    public var isSecure: Bool
    public var actions: [AccessibilityAction]
    public var children: [AccessibilityNode]
    internal var keepsControlContent = false
    internal var proxyFlags: ProxyFlags = []
    /// Visual lines for windowed and elided editors. Their byte intervals refer
    /// to the control's complete value. No duplicate reader children are emitted.
    internal var drawnLines: [PositionedA11yRun]? {
        get { _w1b?.drawnLines }
        set { if _w1b != nil || newValue != nil { ensureW1B().drawnLines = newValue } }
    }
    internal var runMap: AccessibilityRunMap? {
        get { _w1b?.runMap }
        set { if _w1b != nil || newValue != nil { ensureW1B().runMap = newValue } }
    }
    internal var viewportScroll: AccessibilityViewportScroll? {
        get { _w1b?.viewportScroll }
        set { if _w1b != nil || newValue != nil { ensureW1B().viewportScroll = newValue } }
    }
    internal var proxyScroll: AccessibilityScrollRange? {
        get { _w1b?.proxyScroll }
        set { if _w1b != nil || newValue != nil { ensureW1B().proxyScroll = newValue } }
    }
    #if os(macOS) && canImport(AppKit)
    internal var fieldLayout: A11yFieldLayout?
    #endif
    private var _w1b: AccessibilityNodeWave1BStorage?

    private mutating func ensureW1B() -> AccessibilityNodeWave1BStorage {
        if let existing = _w1b {
            if isKnownUniquelyReferenced(&_w1b) {
                return existing
            }
            let copy = existing.copy()
            _w1b = copy
            return copy
        }
        let box = AccessibilityNodeWave1BStorage()
        _w1b = box
        return box
    }

    /// Canonical role name override for Wave 1B roles not represented as separate `ElementRole` cases
    /// (e.g. `"feed"`, `"scroll-bar"`, `"log"`, `"list-marker"`, `"editable-combo-box"`).
    public var roleNameOverride: String? {
        get { _w1b?.roleNameOverride }
        set { if _w1b != nil || newValue != nil { ensureW1B().roleNameOverride = newValue } }
    }

    /// Only overrides with a matching native role should replace the element's
    /// platform type. Synthetic text runs keep the underlying static text role.
    internal var nativeRoleName: String {
        guard let name = roleNameOverride else { return role.rawValue }
        switch name {
        case "list-marker", "paragraph", "scroll-bar", "feed", "log": return name
        default: return role.rawValue
        }
    }
    /// WAI-ARIA `aria-roledescription` (`El.roleDescription`, commit 1c5daa960).
    public var roleDescription: String? {
        get { _w1b?.roleDescription }
        set { if _w1b != nil || newValue != nil { ensureW1B().roleDescription = newValue } }
    }
    /// List marker style for ordered/styled list items (`accesskit::ListStyle`, commit 6aa631952).
    public var listStyle: AccessibilityListStyle? {
        get { _w1b?.listStyle }
        set { if _w1b != nil || newValue != nil { ensureW1B().listStyle = newValue } }
    }
    /// Ordered list starting index (`El.listStart`, commit 6aa631952).
    public var listStart: UInt64? {
        get { _w1b?.listStart }
        set { if _w1b != nil || newValue != nil { ensureW1B().listStart = newValue } }
    }
    /// Exact mounted run paths for textSelection. Editable fields use a
    /// single value and leave this property unset.
    public var documentSelection: AccessibilityDocumentSelection? {
        get { _w1b?.documentSelection }
        set { if _w1b != nil || newValue != nil { ensureW1B().documentSelection = newValue } }
    }

    /// Test selector identifier (`El.testId`, 320e59160), mirrored to the web DOM and `--tree`.
    public var testId: String? {
        get { _w1b?.testId }
        set { if _w1b != nil || newValue != nil { ensureW1B().testId = newValue } }
    }
    /// ARIA `aria-rowcount` (`El.rowCount`, commit e565a1e39).
    public var rowCount: Int? {
        get { _w1b?.rowCount }
        set { if _w1b != nil || newValue != nil { ensureW1B().rowCount = newValue } }
    }
    /// ARIA `aria-colcount` (`El.columnCount`, commit e565a1e39).
    public var columnCount: Int? {
        get { _w1b?.columnCount }
        set { if _w1b != nil || newValue != nil { ensureW1B().columnCount = newValue } }
    }
    /// 0-based ARIA row index (`El.rowIndex`, dumped 1-based, commit e565a1e39).
    public var rowIndex: Int? {
        get { _w1b?.rowIndex }
        set { if _w1b != nil || newValue != nil { ensureW1B().rowIndex = newValue } }
    }
    /// 0-based ARIA column index (`El.columnIndex`, dumped 1-based, commit e565a1e39).
    public var columnIndex: Int? {
        get { _w1b?.columnIndex }
        set { if _w1b != nil || newValue != nil { ensureW1B().columnIndex = newValue } }
    }
    /// Number of rows a merged table cell covers (`El.rowSpan`, ARIA `aria-rowspan`, #2988).
    public var rowSpan: Int? {
        get { _w1b?.rowSpan }
        set { if _w1b != nil || newValue != nil { ensureW1B().rowSpan = newValue } }
    }
    /// Number of columns a merged table cell covers (`El.columnSpan`, ARIA `aria-colspan`, #2988).
    public var columnSpan: Int? {
        get { _w1b?.columnSpan }
        set { if _w1b != nil || newValue != nil { ensureW1B().columnSpan = newValue } }
    }
    /// Resolved target IDs for ARIA `aria-controls` (`El.controls`, commit 23493b069).
    public var controls: [String] {
        get { _w1b?.controls ?? [] }
        set { if _w1b != nil || !newValue.isEmpty { ensureW1B().controls = newValue } }
    }
    /// Resolved target IDs for ARIA `aria-owns` (`El.owns`, commit 23493b069).
    public var owns: [String] {
        get { _w1b?.owns ?? [] }
        set { if _w1b != nil || !newValue.isEmpty { ensureW1B().owns = newValue } }
    }
    /// ARIA `aria-haspopup` (`El.hasPopup`, commit 23493b069).
    public var hasPopup: HasPopup? {
        get { _w1b?.hasPopup }
        set { if _w1b != nil || newValue != nil { ensureW1B().hasPopup = newValue } }
    }
    /// ARIA `aria-orientation` (`El.orientation`, commit 23493b069).
    public var orientation: Orientation? {
        get { _w1b?.orientation }
        set { if _w1b != nil || newValue != nil { ensureW1B().orientation = newValue } }
    }
    /// ARIA `aria-autocomplete` (`El.autoComplete`, commit 2de04de14).
    public var autoComplete: AutoComplete? {
        get { _w1b?.autoComplete }
        set { if _w1b != nil || newValue != nil { ensureW1B().autoComplete = newValue } }
    }
    /// ARIA `aria-current` (`El.current`, commit bab759549).
    public var current: Current? {
        get { _w1b?.current }
        set { if _w1b != nil || newValue != nil { ensureW1B().current = newValue } }
    }
    /// Virtual keyboard input mode (`El.inputMode`).
    public var inputMode: InputMode? {
        get { _w1b?.inputMode }
        set { if _w1b != nil || newValue != nil { ensureW1B().inputMode = newValue } }
    }
    /// Autofill hint (`El.autofill`).
    public var autofill: Autofill? {
        get { _w1b?.autofill }
        set { if _w1b != nil || newValue != nil { ensureW1B().autofill = newValue } }
    }
    /// True when disabled via `El.ariaDisabled(true)` (focusable-but-disabled, commit 23493b069).
    public var isAriaDisabled: Bool {
        get { _w1b?.isAriaDisabled ?? false }
        set { if _w1b != nil || newValue { ensureW1B().isAriaDisabled = newValue } }
    }
    /// ARIA `aria-required` (`El.required`, commit 23493b069).
    public var isRequired: Bool {
        get { _w1b?.isRequired ?? false }
        set { if _w1b != nil || newValue { ensureW1B().isRequired = newValue } }
    }
    /// ARIA `aria-multiselectable` (`El.multiselectable`, commit 23493b069).
    public var isMultiselectable: Bool {
        get { _w1b?.isMultiselectable ?? false }
        set { if _w1b != nil || newValue { ensureW1B().isMultiselectable = newValue } }
    }
    /// True when live region is explicitly `LiveRegion.off` (commit 1a9fe6739) or muted after modal close (commit 41316d519).
    public var liveRegionOff: Bool {
        get { _w1b?.liveRegionOff ?? false }
        set { if _w1b != nil || newValue { ensureW1B().liveRegionOff = newValue } }
    }
    /// Named custom accessibility actions (`El.a11yAction` / `El.onA11yAction`, commit ca29ccaaa).
    public var customActions: [AccessibilityCustomAction] {
        get { _w1b?.customActions ?? [] }
        set { if _w1b != nil || !newValue.isEmpty { ensureW1B().customActions = newValue } }
    }
    /// Additional canonical dump action names beyond `AccessibilityAction` cases.
    public var extraActions: [String] {
        get { _w1b?.extraActions ?? [] }
        set { if _w1b != nil || !newValue.isEmpty { ensureW1B().extraActions = newValue } }
    }
    /// Root-level record of live regions pruned solely by an active modal `(identity -> spokenSig)`.
    internal var modalHiddenLiveRegions: [AccessibilityIdentity: UInt64] {
        get { _w1b?.modalHiddenLiveRegions ?? [:] }
        set { if _w1b != nil || !newValue.isEmpty { ensureW1B().modalHiddenLiveRegions = newValue } }
    }

    public static func == (lhs: AccessibilityNode, rhs: AccessibilityNode) -> Bool {
        let w1bEqual: Bool
        switch (lhs._w1b, rhs._w1b) {
        case (nil, nil): w1bEqual = true
        case (let a?, nil): w1bEqual = a.isDefault
        case (nil, let b?): w1bEqual = b.isDefault
        case (let a?, let b?): w1bEqual = a == b
        }
        guard w1bEqual, lhs.proxyFlags == rhs.proxyFlags else { return false }
        #if os(macOS) && canImport(AppKit)
        if lhs.fieldLayout != rhs.fieldLayout { return false }
        #endif
        return lhs.id == rhs.id &&
            lhs.runtimePath == rhs.runtimePath &&
            lhs.webDocument == rhs.webDocument &&
            lhs.role == rhs.role &&
            lhs.label == rhs.label &&
            lhs.value == rhs.value &&
            lhs.help == rhs.help &&
            lhs.placeholder == rhs.placeholder &&
            lhs.range == rhs.range &&
            lhs.frame == rhs.frame &&
            lhs.isFocused == rhs.isFocused &&
            lhs.isFocusable == rhs.isFocusable &&
            lhs.isSelected == rhs.isSelected &&
            lhs.selectedState == rhs.selectedState &&
            lhs.isExpanded == rhs.isExpanded &&
            lhs.level == rhs.level &&
            lhs.positionInSet == rhs.positionInSet &&
            lhs.sizeOfSet == rhs.sizeOfSet &&
            lhs.keyboardShortcut == rhs.keyboardShortcut &&
            lhs.url == rhs.url &&
            lhs.activeDescendantKey == rhs.activeDescendantKey &&
            lhs.sortAscending == rhs.sortAscending &&
            lhs.isDisabled == rhs.isDisabled &&
            lhs.isReadOnly == rhs.isReadOnly &&
            lhs.isInvalid == rhs.isInvalid &&
            lhs.isBusy == rhs.isBusy &&
            lhs.toggled == rhs.toggled &&
            lhs.liveRegion == rhs.liveRegion &&
            lhs.clipsChildren == rhs.clipsChildren &&
            lhs.scrollX == rhs.scrollX &&
            lhs.scrollY == rhs.scrollY &&
            lhs.scrollYMax == rhs.scrollYMax &&
            lhs.textSelection == rhs.textSelection &&
            lhs.characterCount == rhs.characterCount &&
            lhs.characterLengths == rhs.characterLengths &&
            lhs.characterPositions == rhs.characterPositions &&
            lhs.characterWidths == rhs.characterWidths &&
            lhs.wordStarts == rhs.wordStarts &&
            lhs.isModal == rhs.isModal &&
            lhs.isSecure == rhs.isSecure &&
            lhs.actions == rhs.actions &&
            lhs.children == rhs.children &&
            lhs.keepsControlContent == rhs.keepsControlContent
    }

    /// Effective live-region value including explicit `.off` (`LiveRegion.off`).
    public var effectiveLiveRegion: LiveRegion? {
        if liveRegionOff { return .off }
        guard let liveRegion else { return nil }
        return liveRegion == .assertive ? .assertive : .polite
    }

    public init(
        id: String,
        role: ElementRole,
        roleNameOverride: String? = nil,
        roleDescription: String? = nil,
        label: String? = nil,
        value: String? = nil,
        help: String? = nil,
        placeholder: String? = nil,
        range: A11yRange? = nil,
        frame: MotionRect = .zero,
        isFocused: Bool = false,
        isFocusable: Bool = false,
        isSelected: Bool = false,
        selectedState: Bool? = nil,
        isExpanded: Bool? = nil,
        level: Int? = nil,
        positionInSet: Int? = nil,
        sizeOfSet: Int? = nil,
        listStyle: AccessibilityListStyle? = nil,
        listStart: UInt64? = nil,
        rowCount: Int? = nil,
        columnCount: Int? = nil,
        rowIndex: Int? = nil,
        columnIndex: Int? = nil,
        rowSpan: Int? = nil,
        columnSpan: Int? = nil,
        keyboardShortcut: String? = nil,
        url: String? = nil,
        activeDescendant: String? = nil,
        controls: [String] = [],
        owns: [String] = [],
        hasPopup: HasPopup? = nil,
        orientation: Orientation? = nil,
        autoComplete: AutoComplete? = nil,
        current: Current? = nil,
        inputMode: InputMode? = nil,
        autofill: Autofill? = nil,
        sortAscending: Bool? = nil,
        isDisabled: Bool = false,
        isAriaDisabled: Bool = false,
        isReadOnly: Bool = false,
        isRequired: Bool = false,
        isMultiselectable: Bool = false,
        isInvalid: Bool = false,
        isBusy: Bool = false,
        toggled: A11yChecked? = nil,
        liveRegion: LiveRegionPoliteness? = nil,
        liveRegionOff: Bool = false,
        clipsChildren: Bool = false,
        scrollX: Float? = nil,
        scrollY: Float? = nil,
        scrollYMax: Float? = nil,
        textSelection: [Int]? = nil,
        characterCount: Int? = nil,
        characterLengths: [UInt8]? = nil,
        characterPositions: [Float]? = nil,
        characterWidths: [Float]? = nil,
        wordStarts: [UInt8]? = nil,
        isModal: Bool = false,
        isSecure: Bool = false,
        actions: [AccessibilityAction] = [],
        customActions: [AccessibilityCustomAction] = [],
        extraActions: [String] = [],
        children: [AccessibilityNode] = []
    ) {
        self.id = id
        self.role = role
        self.label = label
        self.value = value
        self.help = help
        self.placeholder = placeholder
        self.range = range
        self.frame = frame
        self.isFocused = isFocused
        self.isFocusable = isFocusable
        self.isSelected = isSelected
        self.selectedState = selectedState
        self.isExpanded = isExpanded
        self.level = level
        self.positionInSet = positionInSet
        self.sizeOfSet = sizeOfSet
        self.keyboardShortcut = keyboardShortcut
        self.url = url
        self.activeDescendantKey = activeDescendant.map(TextUTF8Key.init)
        self.sortAscending = sortAscending
        self.isDisabled = isDisabled
        self.isReadOnly = isReadOnly
        self.isInvalid = isInvalid
        self.isBusy = isBusy
        self.toggled = toggled
        self.liveRegion = liveRegion
        self.clipsChildren = clipsChildren
        self.scrollX = scrollX
        self.scrollY = scrollY
        self.scrollYMax = scrollYMax
        self.textSelection = textSelection
        self.characterCount = characterCount
        self.characterLengths = characterLengths
        self.characterPositions = characterPositions
        self.characterWidths = characterWidths
        self.wordStarts = wordStarts
        self.isModal = isModal
        self.isSecure = isSecure
        self.actions = actions
        self.children = children
        if !children.isEmpty { refreshProxyChildren() }
        if roleNameOverride != nil || roleDescription != nil || listStyle != nil || listStart != nil ||
            rowCount != nil || columnCount != nil || rowIndex != nil || columnIndex != nil ||
            rowSpan != nil || columnSpan != nil ||
            !controls.isEmpty || !owns.isEmpty || hasPopup != nil || orientation != nil ||
            autoComplete != nil || current != nil || inputMode != nil || autofill != nil ||
            isAriaDisabled || isRequired || isMultiselectable || liveRegionOff ||
            !customActions.isEmpty || !extraActions.isEmpty {
            let box = AccessibilityNodeWave1BStorage()
            box.roleNameOverride = roleNameOverride
            box.roleDescription = roleDescription
            box.listStyle = listStyle
            box.listStart = listStart
            box.rowCount = rowCount
            box.columnCount = columnCount
            box.rowIndex = rowIndex
            box.columnIndex = columnIndex
            box.rowSpan = rowSpan
            box.columnSpan = columnSpan
            box.controls = controls
            box.owns = owns
            box.hasPopup = hasPopup
            box.orientation = orientation
            box.autoComplete = autoComplete
            box.current = current
            box.inputMode = inputMode
            box.autofill = autofill
            box.isAriaDisabled = isAriaDisabled
            box.isRequired = isRequired
            box.isMultiselectable = isMultiselectable
            box.liveRegionOff = liveRegionOff
            box.customActions = customActions
            box.extraActions = extraActions
            self._w1b = box
        }
    }
}

/// Projects a laid-out `El<State>` tree into a semantic `AccessibilityNode` tree.
public enum AccessibilityTreeBuilder {
    /// Suppress parts repeating a control's spoken name while retaining meaningful descendants.
    internal static func controlChildren(
        _ children: [AccessibilityNode], role: ElementRole, name: String?
    ) -> [AccessibilityNode] {
        guard AccessibilityRoleRules.isLeafControl(role),
              let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return children }
        func append(_ child: AccessibilityNode, to kept: inout [AccessibilityNode]) {
            // Scrolling a part into view does not make it an independently operable control.
            guard !child.keepsControlContent, !child.isFocusable, !child.actions.contains(where: { $0 != .scrollIntoView }), !child.isSecure,
                  child.role != .textInput, child.role != .multilineTextInput,
                  child.role != .passwordInput, child.role != .link, child.role != .button, child.role != .grid,
                  child.characterLengths == nil else {
                kept.append(child)
                return
            }
            let words = (child.value ?? child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let repeated = child.role == .text ? !words.isEmpty && name.contains(words) : words.isEmpty || name.contains(words)
            if repeated {
                for part in child.children { append(part, to: &kept) }
            } else {
                kept.append(child)
            }
        }
        var kept: [AccessibilityNode] = []
        for child in children { append(child, to: &kept) }
        return kept
    }

    private static func words<State>(of element: El<State>) -> String? {
        AccessibilityNameSource.words(of: element, source: { AccessibilityNameSource($0) }, children: { $0.children })
    }

    private static func contentWords<State>(of element: El<State>) -> String? {
        AccessibilityNameSource.contentWords(of: element, source: { AccessibilityNameSource($0) }, children: { $0.children })
    }

    private static func relatedWords<State>(key: String?, ancestors: [El<State>]) -> String? {
        guard let key else { return nil }
        func findFirst(in scope: El<State>) -> El<State>? {
            for child in scope.children {
                if matchesAuthoredKey(child.keyId, key) {
                    return child
                }
                if let hit = findFirst(in: child) {
                    return hit
                }
            }
            return nil
        }
        for scope in ancestors.reversed() {
            if let target = findFirst(in: scope) {
                if let name = words(of: target) { return name }
            }
        }
        return nil
    }

    private static func relatedTargetKey<State>(
        key: String?,
        selfEl: El<State>,
        ancestors: [El<State>],
        root: El<State>
    ) -> String? {
        guard let key, !key.isEmpty else { return nil }
        func isUsable(_ el: El<State>) -> Bool {
            guard !el.isA11yHidden, el.opacity > 0.01 else { return false }
            return AccessibilityRoleRules.projectedRole(for: el, takesFocus: el.focusable, keyboardTarget: el.focusable && !el.isA11yEffectivelyDisabled) != nil
        }
        func findFirst(in scope: El<State>, skipSelf: Bool) -> El<State>? {
            for child in scope.children {
                if !child.isA11yHidden, child.opacity > 0.01, !child.isSecure {
                    if matchesAuthoredKey(child.keyId, key), isUsable(child) {
                        return child
                    }
                    if let hit = findFirst(in: child, skipSelf: false) {
                        return hit
                    }
                }
            }
            _ = skipSelf
            return nil
        }
        // Own subtree first, then enclosing ancestors, then root fallback; never self.
        if let hit = findFirst(in: selfEl, skipSelf: true), !matchesAuthoredKey(selfEl.keyId, hit.keyId) {
            return hit.keyId
        }
        for scope in ancestors.reversed() {
            if let hit = findFirst(in: scope, skipSelf: false), !matchesAuthoredKey(selfEl.keyId, hit.keyId) {
                return hit.keyId
            }
        }
        if let hit = findFirst(in: root, skipSelf: false), !matchesAuthoredKey(selfEl.keyId, hit.keyId) {
            return hit.keyId
        }
        return nil
    }

    public static func project<State>(
        element: El<State>,
        layout: LayoutEngine.ResultNode,
        state: State? = nil,
        origin: Vec2 = .zero,
        focusedKey: String? = nil,
        path: String = "root"
    ) -> AccessibilityNode? {
        // Only the last modal, its descendants and the elements that contain it are exposed.
        func routeToModal(_ el: El<State>) -> [Int]? {
            for i in el.children.indices.reversed() {
                if let route = routeToModal(el.children[i]) { return [i] + route }
            }
            return el.isModal ? [] : nil
        }
        var roots: [AccessibilityNode] = []
        let keptRoot = appendNode(
            element: element,
            layout: layout,
            state: state,
            origin: origin,
            focusedKey: focusedKey,
            path: path,
            root: element,
            ancestors: [],
            inheritedInert: false,
            inheritedDisabled: false,
            inheritedHardDisabled: false,
            inheritedSecure: false,
            inheritedDelegatedA11y: false,
            parentRole: .group,
            parentListStart: nil,
            modalRoute: routeToModal(element)?[...],
            to: &roots
        )
        let implicitWindow = !keptRoot && element.role == .group && !element.isA11yHidden && element.opacity > 0.01
        if roots.count <= 1 && !implicitWindow { return roots.first?.resolvingProxies() }
        let frame = layout.layout.localRect
        return AccessibilityNode(id: path, role: .group, frame: MotionRect.fromXYWH(
            origin.x + frame.x, origin.y + frame.y, frame.width, frame.height
        ), children: roots).resolvingProxies()
    }

    @discardableResult
    private static func appendNode<State>(
        element: El<State>,
        layout: LayoutEngine.ResultNode,
        state: State?,
        origin: Vec2,
        focusedKey: String?,
        path: String,
        root: El<State>,
        ancestors: [El<State>],
        inheritedInert: Bool,
        inheritedDisabled: Bool,
        inheritedHardDisabled: Bool,
        inheritedSecure: Bool,
        inheritedDelegatedA11y: Bool,
        parentRole: ElementRole,
        parentListStart: UInt64?,
        modalRoute: ArraySlice<Int>?,
        to nodes: inout [AccessibilityNode]
    ) -> Bool {
        guard !inheritedSecure, !element.layout.displayNone, !element.isA11yHidden, element.opacity > 0.01 else { return false }
        let inert = inheritedInert || element.isInert
        let allowed = modalRoute?.isEmpty != false
        let isAriaDisabled = element.isAriaDisabled
        let hardDisabled = inheritedHardDisabled || element.a11yDisabled
        let effectivelyDisabled = inheritedDisabled || element.isA11yEffectivelyDisabled

        let nodeId = element.keyId ?? path
        let absRect = MotionRect.fromXYWH(
            origin.x + layout.layout.localRect.x,
            origin.y + layout.layout.localRect.y,
            layout.layout.localRect.width,
            layout.layout.localRect.height
        )

        var value: String? = element.a11yValue ?? element.a11ySelected
        var fieldSelection: [Int]?
        var isSecure = element.isSecure
        var multiline = element.isMultilineField
        if let state, let editLens = element.handlers.editLens {
            // The field's view-only concealed/replaced ranges (`El.conceal` / `El.replaceRanges`).
            let edit = element.withEditDisplayOverrides(editLens.get(state))
            multiline = edit.multiline
            isSecure = isSecure || edit.isSecure
            if isSecure {
                value = nil
                fieldSelection = nil
            } else {
                let hasReplaced = A11ySpokenText.hasReplacedLabels(pills: element.pillChips)
                if hasReplaced && edit.preedit == nil, let spoken = A11ySpokenText.spokenText(for: element) {
                    value = spoken
                } else if edit.hasDisplayTransforms {
                    // Only the visible text, with selection offsets mapped onto it (`a11y/text.rs`, 226090a5e).
                    value = edit.displayPlain()
                } else {
                    value = edit.text
                }
                fieldSelection = [0, edit.displayIndex(forUTF8Offset: edit.anchor), 0, edit.displayIndex(forUTF8Offset: edit.cursor)]
            }
        }

        let enabled = !effectivelyDisabled && !inert && allowed
        let focusAllowed = !hardDisabled && !inert && allowed
        let keyboardTarget = focusAllowed && element.focusable && (element.role != .presentation || element.explicitlyFocusable)
        let childDelegatedA11y: Bool = {
            if !allowed || inert { return false }
            if !effectivelyDisabled && element.a11yActionDelegate != nil { return true }
            return inheritedDelegatedA11y
        }()

        func appendChildren(
            to children: inout [AccessibilityNode],
            nextParentRole: ElementRole,
            nextParentListStart: UInt64?
        ) {
            guard !isSecure else { return }
            let childOrigin = Vec2(absRect.x, absRect.y)
            let childAncestors = ancestors + [element]
            for i in 0..<min(element.children.count, layout.children.count) {
                if let next = modalRoute?.first, i != next { continue }
                appendNode(
                    element: element.children[i],
                    layout: layout.children[i],
                    state: state,
                    origin: childOrigin,
                    focusedKey: focusedKey,
                    path: "\(element.storageKeyId ?? path)/#\(i)",
                    root: root,
                    ancestors: childAncestors,
                    inheritedInert: inert,
                    inheritedDisabled: effectivelyDisabled,
                    inheritedHardDisabled: hardDisabled,
                    inheritedSecure: isSecure,
                    inheritedDelegatedA11y: childDelegatedA11y,
                    parentRole: nextParentRole,
                    parentListStart: nextParentListStart,
                    modalRoute: modalRoute?.isEmpty == false ? modalRoute?.dropFirst() : nil,
                    to: &children
                )
            }
        }

        guard let semanticRole = AccessibilityRoleRules.projectedRole(
            for: element,
            takesFocus: element.focusable && !hardDisabled,
            keyboardTarget: keyboardTarget
        ) else {
            appendChildren(to: &nodes, nextParentRole: parentRole, nextParentListStart: parentListStart)
            return false
        }

        let isTextField = element.handlers.editLens != nil
            || ((element.role == .textInput || element.role == .searchbox || element.role == .combobox || element.role == .spinbutton)
                && (isSecure || multiline))
        let resolvedRole: ElementRole = isTextField
            ? AccessibilityTreeBuilder.textFieldRole(secure: isSecure, multiline: multiline, authoredRole: element.role)
            : semanticRole
        let roleOverride = AccessibilityRoleRules.roleNameOverride(
            rawRole: element.a11yRawRole,
            resolvedRole: resolvedRole,
            isInput: element.hasEditLens,
            isSecure: isSecure
        )

        var projectedChildren: [AccessibilityNode] = []
        appendChildren(
            to: &projectedChildren,
            nextParentRole: resolvedRole,
            nextParentListStart: resolvedRole == .list ? element._cold?.a11yListStart : nil
        )

        let effectiveRange = element.effectiveA11yRange
        let inheritedReadOnly = ancestors.contains(where: { $0.a11yReadOnly })
        let isReadOnly = element.a11yReadOnly || inheritedReadOnly || (element.hasEditLens && !element.hasEditAccess)
        let customActionList = element.resolvedCustomA11yActions.map(\.action)

        var actions: [AccessibilityAction] = []
        var extraActions: [String] = []
        // `El.ariaDisabled` keeps focusability and advertises `.focus` while gating activation actions.
        if focusAllowed && element.focusable {
            actions.append(.focus)
        }
        if enabled {
            let handlers = element.handlers
            let pressable = handlers.hasPress
            if pressable || element.hasEditLens || (inheritedDelegatedA11y && AccessibilityRoleRules.compositeItem(resolvedRole)) {
                appendAction(.press, to: &actions)
            }
            if handlers.onSecondaryClick != nil || element._cold?.imageMenu != nil {
                appendAction(.showContextMenu, to: &actions)
            }
            if !customActionList.isEmpty {
                extraActions.append("custom-action")
            }
            if let disclosure = AccessibilityAction.disclosure(expanded: element.a11yExpanded, pressable: pressable) {
                appendAction(disclosure, to: &actions)
            }
            if element.role == .slider || handlers.onStep != nil {
                appendAction(.increment, to: &actions)
                appendAction(.decrement, to: &actions)
            }
            if AccessibilityTreeBuilder.offersSetValue(
                enabled: enabled,
                editable: element.hasEditAccess,
                readOnly: isReadOnly,
                steps: handlers.onStep != nil,
                setsValue: handlers.onSetValue != nil,
                range: effectiveRange
            ) {
                appendAction(.setValue, to: &actions)
            }
            if element.hasEditAccess {
                if !isReadOnly { extraActions.append("replace-selected-text") }
                if !isSecure { extraActions.append("set-text-selection") }
            }
            if !element.layout.scrollAxes.isEmpty {
                if element.layout.scrollAxes.contains(.vertical) {
                    extraActions.append("scroll-up")
                    extraActions.append("scroll-down")
                }
                if element.layout.scrollAxes.contains(.horizontal) {
                    extraActions.append("scroll-left")
                    extraActions.append("scroll-right")
                }
                extraActions.append("set-scroll-offset")
            }
        }
        if allowed && ancestors.contains(where: { !$0.layout.scrollAxes.isEmpty }) {
            appendAction(.scrollIntoView, to: &actions)
        }

        let labelledByText = relatedWords(key: element.a11yLabelledBy, ancestors: ancestors)
        let describedByText = relatedWords(key: element.a11yDescribedBy, ancestors: ancestors)
        let givenName = AccessibilityNameSource.nonblank(element.a11yLabel) ?? labelledByText
        let spokenOwnText = isSecure ? nil : A11ySpokenText.spokenText(for: element)
        let spokenNonBlank = AccessibilityNameSource.nonblank(spokenOwnText)
        let isFocusableNode = focusAllowed && element.focusable
        let focusSelected = element.itemSelected || element.isFocusSelected
        let controlName = AccessibilityRoleRules.controlName(
            given: givenName, role: resolvedRole, isDefaultButton: element.isDefaultButton, secure: isSecure,
            focusable: isFocusableNode, selected: focusSelected,
            words: words(of: element)
        )
        let contentNameForHelp: String? = (givenName == nil && spokenNonBlank == nil
            && (AccessibilityRoleRules.isNamedByAccessKit(resolvedRole)
                || AccessibilityRoleRules.isReadThroughListItem(role: resolvedRole, focusable: isFocusableNode, selected: focusSelected))
            && !isSecure)
            ? contentWords(of: element)
            : nil
        let existingName = controlName ?? spokenNonBlank ?? contentNameForHelp
        let helpAsName: String? = existingName == nil
            ? AccessibilityNameSource.helpName(help: element.a11yHelp, helpWhenTruncated: element.isHelpWhenTruncated)
            : nil
        let effectiveControlName = controlName ?? helpAsName
        let label = effectiveControlName ?? (isSecure ? nil : (element.hasEditLens ? nil : spokenOwnText))
        let helpDescription = helpAsName != nil
            ? nil
            : AccessibilityNameSource.helpDescription(
                help: element.a11yHelp,
                helpWhenTruncated: element.isHelpWhenTruncated,
                textCut: false,
                name: existingName
            )
        let resolvedHelp = AccessibilityNameSource.nonblank(element.a11yDescription) ?? describedByText ?? helpDescription
        let resolvedRoleDescription = AccessibilityRoleRules.effectiveRoleDescription(
            authoredRole: element.role,
            rawRole: element.a11yRawRole,
            resolvedRole: resolvedRole,
            explicitGroup: element.a11yExplicitGroup,
            hasInput: element.hasEditLens,
            authoredDescription: element.a11yRoleDescription
        )
        let isFocused = focusAllowed && matchesAuthoredKey(element.keyId, focusedKey)
        let selectableRole = [.listItem, .option, .tab, .treeItem, .gridCell, .row].contains(resolvedRole)
        let inFocusGroup = ancestors.contains(where: { $0.focusGroup })
        let rawChecked: A11yChecked? = element.a11yChecked
            ?? (resolvedRole == .radio ? (focusSelected ? .trueState : .falseState) : nil)
        var selectedState: Bool? = (selectableRole && (focusSelected || inFocusGroup))
            ? focusSelected
            : (element.itemSelected ? true : nil)
        let resolvedToggled: A11yChecked?
        if let checked = rawChecked {
            if AccessibilityRoleRules.checkedAsSelected(resolvedRole) {
                selectedState = (checked == .trueState)
                resolvedToggled = nil
            } else {
                resolvedToggled = checked
            }
        } else {
            resolvedToggled = nil
        }
        let resolvedIsSelected = selectedState ?? false

        var projectedSelection = isSecure ? nil : fieldSelection
        if !isSecure, let grid = element.terminalGridPayload {
            let projected = Self.projectTerminalGrid(grid, nodeId: nodeId, bounds: absRect)
            projectedChildren.append(contentsOf: projected.children)
            projectedSelection = projected.selection
        }
        // `positionedText` pages publish AccessKit-style text runs (`a11y/text/positioned.rs`, 4713dca96).
        if !isSecure, let runs = projectPositionedText(element, nodeId: nodeId, rect: absRect) {
            projectedChildren.append(contentsOf: runs)
        }
        if value == nil, !isSecure, let ptValue = positionedTextValue(element) {
            value = ptValue
        }
        // Named bare inline icons (`InlineIcon.label`) expose as `.image` children.
        if !isSecure && element.a11yRawRole != "list-marker" {
            for (k, chip) in element.pillChips.enumerated() where chip.isBare && chip.inlineImage == nil {
                guard let iconLabel = AccessibilityNameSource.nonblank(chip.label) else { continue }
                let iconHelp = AccessibilityNameSource.nonblank(chip.help).flatMap { $0 == iconLabel ? nil : $0 }
                projectedChildren.append(AccessibilityNode(
                    id: "\(nodeId)#icon-\(k)",
                    role: .image,
                    label: iconLabel,
                    help: iconHelp,
                    frame: absRect
                ))
            }
        }

        let effLive = element.effectiveA11yLiveRegion
        let resolvedControls: [String] = {
            guard !isSecure, let target = relatedTargetKey(key: element._cold?.a11yControls, selfEl: element, ancestors: ancestors, root: root) else { return [] }
            return [target]
        }()
        let resolvedOwns: [String] = {
            guard !isSecure, let target = relatedTargetKey(key: element._cold?.a11yOwns, selfEl: element, ancestors: ancestors, root: root) else { return [] }
            return [target]
        }()
        let resolvedListStyle: AccessibilityListStyle? =
            (resolvedRole == .listItem && parentRole == .list && parentListStart != nil) ? .numeric : nil
        // Only `dialog` and `alertdialog` carry modal state; popup widgets omit modal state (commit 31a075f99).
        let exposedModal = element.isModal && (resolvedRole == .dialog || resolvedRole == .alertDialog)

        var node = AccessibilityNode(
            id: nodeId,
            role: resolvedRole,
            roleNameOverride: roleOverride,
            roleDescription: resolvedRoleDescription,
            label: label,
            value: isSecure ? nil : value,
            help: resolvedHelp,
            placeholder: element.placeholder,
            range: effectiveRange,
            frame: absRect,
            isFocused: isFocused,
            isFocusable: isFocusableNode,
            isSelected: resolvedIsSelected,
            selectedState: selectedState,
            isExpanded: element.a11yExpanded,
            level: element.a11yLevel.map { max(0, $0 - 1) },
            positionInSet: element.a11yPosInSet.map { max(1, $0.position) - 1 },
            sizeOfSet: element.a11yPosInSet?.size,
            listStyle: resolvedListStyle,
            listStart: element._cold?.a11yListStart,
            rowCount: element._cold?.a11yRowCount,
            columnCount: element._cold?.a11yColumnCount,
            rowIndex: element._cold?.a11yRowIndex.map { max(1, $0) - 1 },
            columnIndex: element._cold?.a11yColumnIndex.map { max(1, $0) - 1 },
            rowSpan: element.a11yRowSpanValue,
            columnSpan: element.a11yColumnSpanValue,
            keyboardShortcut: element.a11yShortcutHint,
            url: element.a11yHref,
            activeDescendant: isSecure ? nil : element.a11yActiveDescendant,
            controls: resolvedControls,
            owns: resolvedOwns,
            hasPopup: isSecure ? nil : element._cold?.a11yHasPopup,
            orientation: element._cold?.a11yOrientation,
            autoComplete: isSecure ? nil : element._cold?.a11yAutoComplete,
            current: element._cold?.a11yCurrent,
            inputMode: element._cold?.inputMode,
            autofill: element._cold?.autofill,
            sortAscending: element.a11ySorted,
            isDisabled: effectivelyDisabled || inert,
            isAriaDisabled: isAriaDisabled,
            isReadOnly: isReadOnly,
            isRequired: element._cold?.a11yRequired ?? false,
            isMultiselectable: element._cold?.a11yMultiselectable ?? false,
            isInvalid: element.a11yInvalid,
            isBusy: element.a11yBusy,
            toggled: resolvedToggled,
            liveRegion: effLive?.politeness,
            liveRegionOff: effLive == .off,
            clipsChildren: element.layout.clipOverflow || !element.layout.scrollAxes.isEmpty,
            textSelection: projectedSelection,
            isModal: exposedModal,
            isSecure: isSecure,
            actions: actions,
            customActions: enabled ? customActionList : [],
            extraActions: extraActions,
            children: controlChildren(projectedChildren, role: resolvedRole, name: isSecure ? nil : effectiveControlName)
        )
        node.keepsControlContent = element.keepsControlContent
        if let proxy = element._cold?.a11yProxy {
            node.applyProxy(proxy, allowed: allowed && !inert, delegated: inheritedDelegatedA11y,
                            scrolls: !element.layout.scrollAxes.isEmpty, checked: rawChecked)
        }
        node.testId = element.a11yTestId
        nodes.append(node)
        return true
    }

    internal static func projectTerminalGrid(
        _ grid: TerminalGrid,
        nodeId: String,
        bounds: MotionRect
    ) -> (children: [AccessibilityNode], selection: [Int]?) {
        let cw = grid.cellSize.x
        let ch = grid.cellSize.y
        let shown = min(grid.rows.count, max(0, Int(ceil(Double(bounds.height / max(ch, 1.0))))))
        var children: [AccessibilityNode] = []
        children.reserveCapacity(shown)
        var selection: [Int]? = nil
        for k in 0..<shown {
            let row = grid.rows[k]
            let y = bounds.y + Float(k) * ch
            var (rowText, places) = row.readingText()
            let readCount = places.count
            let end = places.last.map { $0.column + max($0.width, 1) } ?? 0
            if !row.wraps && k + 1 < shown {
                rowText.append("\n")
                places.append((column: end, width: 0))
            }
            if row.wraps && end < grid.columns {
                rowText.append(String(repeating: " ", count: grid.columns - end))
                for col in end..<grid.columns {
                    places.append((column: col, width: 1))
                }
            }
            let caret = grid.caret.flatMap { caret in
                caret.row == k ? TerminalGridRow.charAt(columnPlaces: Array(places.prefix(readCount)), column: caret.column) : nil
            }
            let lengths = rowText.unicodeScalars.map { UInt8($0.utf8.count) }
            let (visible, cells) = A11yPositionedText.stripTrailingBreak(rowText, lengths)
            var words = TextSegmenter.wordStartsForLengths(visible, lengths: cells)
            if !children.isEmpty, visible.unicodeScalars.first?.properties.isWhitespace == false,
               words.first != 0 { words.insert(0, at: 0) }
            let line = PositionedA11yRun(range: 0..<rowText.utf8.count,
                rect: [bounds.x, y, Float(grid.columns) * cw, ch], lengths: lengths,
                positions: places.map { Float($0.column) * cw }, widths: places.map { Float($0.width) * cw },
                wordStarts: words, continuesLine: false)
            var offset = 0
            line.forEachChunk(value: rowText) { chunk, value, _, more in
                let index = children.count
                guard index < PositionedA11yRun.maxRuns else { return }
                let next = more && index + 1 < PositionedA11yRun.maxRuns
                func id(_ i: Int) -> String { "\(nodeId)/line:\(i)" }
                var run = AccessibilityNode(id: id(index), role: .text, value: value,
                    frame: MotionRect.fromXYWH(chunk.rect[0], y, chunk.rect[2], ch),
                    characterLengths: chunk.lengths, characterPositions: chunk.positions,
                    characterWidths: chunk.widths, wordStarts: chunk.wordStarts)
                run.roleNameOverride = "text-run"
                run.runMap = .init(range: chunk.range, rawOffsets: nil,
                    previous: chunk.continuesLine ? id(index - 1) : nil, next: next ? id(index + 1) : nil, rtl: false)
                children.append(run)
                let end = offset + chunk.lengths.count
                if let caret, selection == nil, caret < end || !next {
                    let col = min(caret - offset, chunk.lengths.count)
                    selection = [index, col, index, col]
                }
                offset = end
            }
            if children.count == PositionedA11yRun.maxRuns { break }
        }
        return (children, selection)
    }
}

#if os(macOS)
/// Builds an AppKit `NSAccessibilityElement` hierarchy from a projected `AccessibilityNode`.
public enum AppKitAccessibilityMapper {
    static func subrole(_ role: ElementRole) -> NSAccessibility.Subrole? {
        let name: String
        switch role {
        case .dialog, .alertDialog: return .dialog
        case .searchbox: return .searchField
        case .article: name = "AXDocumentArticle"
        case .document: name = "AXDocument"
        case .banner: name = "AXLandmarkBanner"
        case .complementary: name = "AXLandmarkComplementary"
        case .contentInfo: name = "AXLandmarkContentInfo"
        case .form: name = "AXLandmarkForm"
        case .main: name = "AXLandmarkMain"
        case .navigation: name = "AXLandmarkNavigation"
        case .region: name = "AXLandmarkRegion"
        case .search: name = "AXLandmarkSearch"
        default: return nil
        }
        return NSAccessibility.Subrole(rawValue: name)
    }

    public static func nsRole(for role: ElementRole, roleNameOverride: String? = nil) -> NSAccessibility.Role {
        if let override = roleNameOverride {
            switch override {
            case "scroll-bar", "scrollbar": return .scrollBar
            case "editable-combo-box": return .comboBox
            case "list-marker": return .staticText
            case "feed", "log": return .group
            default: break
            }
        }
        switch role {
        case .scrollView: return .scrollArea
        case .presentation, .group, .figure, .article, .document, .tabPanel, .rowGroup,
             .term, .definition, .note: return .group
        case .timer: return .staticText
        case .meter: return NSAccessibility.Role(rawValue: "AXLevelIndicator")
        case .text: return .staticText
        case .button: return .button
        case .checkbox: return .checkBox
        case .switchControl: return .checkBox
        case .radio: return .radioButton
        case .tab: return .radioButton
        case .textInput, .passwordInput, .searchbox: return .textField
        case .multilineTextInput, .terminal: return .textArea
        case .slider: return .slider
        case .spinbutton: return .incrementor
        case .progress: return .progressIndicator
        case .listItem: return .row
        case .heading: return NSAccessibility.Role(rawValue: AccessibilityHeading.macRoleName)
        case .window, .dialog, .alertDialog: return .window
        case .menuBar: return .menuBar
        case .menu: return .menu
        case .menuItem: return .menuItem
        case .image, .icon, .canvas: return .image
        case .separator: return .splitter
        case .combobox: return .comboBox
        case .listbox: return .list
        case .option: return .menuItem
        case .tree: return .outline
        case .treeItem: return .row
        case .grid, .treeGrid: return .table
        case .row: return .row
        case .cell, .gridCell, .rowHeader, .columnHeader: return .cell
        case .radiogroup: return .radioGroup
        case .tabList: return .tabGroup
        case .tooltip: return .helpTag
        case .alert, .region, .main, .status, .blockquote, .navigation, .banner,
             .complementary, .contentInfo, .form, .search: return .group
        case .link: return .link
        case .toolbar: return .toolbar
        case .splitter: return .splitter
        case .list, .descriptionList: return .list
        case .menuItemCheckbox, .menuItemRadio: return .menuItem
        case .mark, .code: return .staticText
        case .table: return .table
        }
    }

    @MainActor
    public static func buildElement(
        from node: AccessibilityNode,
        parent: AnyObject? = nil,
        onAction: (@Sendable (String, AccessibilityAction) -> Void)? = nil,
        onSelectText: (@Sendable (String, Range<Int>) -> Void)? = nil,
        onSetValue: (@Sendable (String, AccessibilityActionValue) -> Void)? = nil,
        onCustomAction: (@Sendable (String, Int32) -> Void)? = nil
    ) -> RuneNSAccessibilityElement {
        let transform = (parent as? NSView).map(RuneAXTextField.viewToScreen) ?? .identity
        func build(_ node: AccessibilityNode, parent: AnyObject?) -> RuneNSAccessibilityElement {
            let el = makeElement(node, parent: parent, onAction: onAction, onSelectText: onSelectText,
                                 onSetValue: onSetValue, onCustomAction: onCustomAction, viewToScreen: transform)
            el.setAccessibilityChildren(node.children.map { build($0, parent: el) })
            return el
        }
        return build(node, parent: parent)
    }

    @MainActor
    internal static func makeElement(
        _ node: AccessibilityNode,
        parent: AnyObject?,
        onAction: (@Sendable (String, AccessibilityAction) -> Void)?,
        onSelectText: (@Sendable (String, Range<Int>) -> Void)?,
        onSetValue: (@Sendable (String, AccessibilityActionValue) -> Void)?,
        onCustomAction: (@Sendable (String, Int32) -> Void)? = nil,
        reusing existing: RuneNSAccessibilityElement? = nil,
        viewToScreen: @autoclosure () -> CGAffineTransform = .identity
    ) -> RuneNSAccessibilityElement {
        let supportsTextRanges = !node.isSecure
            && (node.role == .textInput || node.role == .multilineTextInput || node.role == .searchbox
                || node.role == .combobox || node.role == .spinbutton)
        if supportsTextRanges,
           let text = node.value, let selection = node.textSelection,
           selection.count == 4, selection[0] == 0, selection[2] == 0 {
            let canSelect = node.actions.contains(.setValue) || node.extraActions.contains("set-text-selection")
            let snapshot = RuneAXTextField.Snapshot(text: text, anchor: selection[1], focus: selection[3],
                                                    layout: node.fieldLayout, viewToScreen: viewToScreen(),
                                                    target: node.runtimePath ?? node.id,
                                                    spelling: node.nativeSpellingOffsets(.utf16),
                                                    select: canSelect ? onSelectText : nil)
            if let field = existing as? RuneAXTextField, field.nodeId.utf8.elementsEqual(node.id.utf8) {
                field.replaceSnapshot(snapshot)
                field.update(node: node, parent: parent, onAction: onAction, onSetValue: onSetValue, onCustomAction: onCustomAction)
                return field
            }
            return RuneAXTextField(node: node, parent: parent, snapshot: snapshot,
                                   onAction: onAction, onSetValue: onSetValue, onCustomAction: onCustomAction)
        }
        if let existing, !(existing is RuneAXTextField), existing.nodeId.utf8.elementsEqual(node.id.utf8) {
            existing.update(node: node, parent: parent, onAction: onAction, onSetValue: onSetValue, onCustomAction: onCustomAction)
            return existing
        }
        return RuneNSAccessibilityElement(node: node, parent: parent, onAction: onAction, onSetValue: onSetValue, onCustomAction: onCustomAction)
    }
}

/// Concrete `NSAccessibilityElement` backing a projected `AccessibilityNode` on macOS.
public class RuneNSAccessibilityElement: NSAccessibilityElement {
    public let nodeId: String
    private struct Actions {
        let supported: [AccessibilityAction]
        let customActions: [AccessibilityCustomAction]
        let target: String
        let perform: (@Sendable (String, AccessibilityAction) -> Void)?
        let setValue: (@Sendable (String, AccessibilityActionValue) -> Void)?
        let performCustomAction: (@Sendable (String, Int32) -> Void)?
        let isReadOnly: Bool
        let isAriaDisabled: Bool
        let ariaCurrent: String?
        let hasPopup: String?
        let autoComplete: String?
        let role: ElementRole
        let rowIndex: Int?
        let columnIndex: Int?
        let rowSpan: Int?
        let columnSpan: Int?
    }

    /// The native host resolves direct children on the first AppKit query. A client can
    /// keep this proxy and ask again after the mounted child list has changed.
    private var childrenProvider: (@MainActor @Sendable () -> [Any])?
    private var resolvedChildren: [Any]?

    internal func resolveChildren(using provider: (@MainActor @Sendable () -> [Any])?) {
        actionsLock.withLock {
            childrenProvider = provider
            resolvedChildren = nil
        }
    }

    internal func cacheChildren(_ value: [Any]?) {
        actionsLock.withLock { resolvedChildren = value }
    }

    public override func accessibilityChildren() -> [Any]? {
        noteAccessibilityRead()
        let (cached, provider) = actionsLock.withLock { (resolvedChildren, childrenProvider) }
        if let cached { return cached }
        guard let provider else { return super.accessibilityChildren() }
        if Thread.isMainThread {
            return MainActor.assumeIsolated { MacOSUnsafeSendableBox(provider()) }.value
        }
        return DispatchQueue.main.sync { MacOSUnsafeSendableBox(provider()) }.value
    }

    private let actionsLock = NSLock()
    private var actionState: Actions
    private var queryClock: AccessibilityQueryClock?
    internal func trackAccessibilityReads(using clock: AccessibilityQueryClock?) {
        actionsLock.withLock { queryClock = clock }
    }
    internal func noteAccessibilityRead() {
        let tracker = actionsLock.withLock { queryClock }
        tracker?.note()
    }
    private var actions: Actions {
        let (current, tracker) = actionsLock.withLock { (actionState, queryClock) }
        tracker?.note()
        return current
    }
    public var supportedActions: [AccessibilityAction] { actions.supported }
    /// WAI-ARIA `aria-current` token (`AXARIACurrent`, commit bab759549).
    public var ariaCurrentValue: String? { actions.ariaCurrent }
    /// WAI-ARIA `aria-haspopup` token (`AXHasPopup`, commit 23493b069).
    public var hasPopupValue: String? { actions.hasPopup }
    /// WAI-ARIA `aria-autocomplete` token (`AXAutoComplete`, commit 2de04de14).
    public var autoCompleteValue: String? { actions.autoComplete }
    /// True when disabled via `El.ariaDisabled(true)`.
    public var isAriaDisabledElement: Bool { actions.isAriaDisabled }
    /// Registered custom accessibility action descriptors (`El.a11yAction`).
    public var customActionDescriptors: [AccessibilityCustomAction] { actions.customActions }

    /// Resolves custom AX attributes exposed beyond `NSAccessibilityElement` setters
    /// (`AXARIACurrent`, `AXHasPopup`, `AXAutoComplete`).
    public func accessibilityCustomAttributeValue(_ attribute: String) -> Any? {
        let current = actions
        switch attribute {
        case "AXARIACurrent": return current.ariaCurrent
        case "AXHasPopup": return current.hasPopup
        case "AXAutoComplete": return current.autoComplete
        default: return nil
        }
    }

    public init(
        node: AccessibilityNode,
        parent: AnyObject?,
        onAction: (@Sendable (String, AccessibilityAction) -> Void)?,
        onSetValue: (@Sendable (String, AccessibilityActionValue) -> Void)? = nil,
        onCustomAction: (@Sendable (String, Int32) -> Void)? = nil
    ) {
        self.nodeId = node.id
        self.actionState = Actions(
            supported: node.platformScrollActions,
            customActions: node.isDisabled ? [] : node.customActions,
            target: node.runtimePath ?? node.id,
            perform: onAction,
            setValue: onSetValue,
            performCustomAction: onCustomAction,
            isReadOnly: node.isReadOnly,
            isAriaDisabled: node.isAriaDisabled,
            ariaCurrent: node.current?.rawValue,
            hasPopup: node.isSecure ? nil : node.hasPopup?.rawValue,
            autoComplete: node.isSecure ? nil : node.autoComplete?.rawValue,
            role: node.role,
            rowIndex: node.rowIndex,
            columnIndex: node.columnIndex,
            rowSpan: node.rowSpan,
            columnSpan: node.columnSpan
        )
        super.init()
        update(node: node, parent: parent, onAction: onAction, onSetValue: onSetValue, onCustomAction: onCustomAction)
    }

    internal func update(
        node: AccessibilityNode, parent: AnyObject?,
        onAction: (@Sendable (String, AccessibilityAction) -> Void)?,
        onSetValue: (@Sendable (String, AccessibilityActionValue) -> Void)?,
        onCustomAction: (@Sendable (String, Int32) -> Void)? = nil
    ) {
        actionsLock.withLock {
            actionState = Actions(
                supported: node.platformScrollActions,
                customActions: node.isDisabled ? [] : node.customActions,
                target: node.runtimePath ?? node.id,
                perform: onAction,
                setValue: onSetValue,
                performCustomAction: onCustomAction,
                isReadOnly: node.isReadOnly,
                isAriaDisabled: node.isAriaDisabled,
                ariaCurrent: node.current?.rawValue,
                hasPopup: node.isSecure ? nil : node.hasPopup?.rawValue,
                autoComplete: node.isSecure ? nil : node.autoComplete?.rawValue,
                role: node.role,
                rowIndex: node.rowIndex,
                columnIndex: node.columnIndex,
                rowSpan: node.rowSpan,
                columnSpan: node.columnSpan
            )
        }

        setAccessibilityRole(AppKitAccessibilityMapper.nsRole(for: node.role, roleNameOverride: node.roleNameOverride))
        setAccessibilityRoleDescription(node.roleDescription)
        setAccessibilitySubrole(node.isSecure ? .secureTextField : AppKitAccessibilityMapper.subrole(node.role))
        if node.isModal || isAccessibilityModal() { setAccessibilityModal(node.isModal) }
        setAccessibilityParent(parent)
        setAccessibilityIdentifier(node.id)
        setAccessibilityEnabled(!node.isDisabled && !node.isAriaDisabled)
        setAccessibilityRequired(node.isRequired)
        if let orientation = node.orientation {
            setAccessibilityOrientation(orientation == .horizontal ? .horizontal : .vertical)
        } else if accessibilityOrientation() != .unknown {
            setAccessibilityOrientation(.unknown)
        }
        setAccessibilityLabel(node.label)
        if node.role == .heading {
            // A heading's value is its level, as WebKit and Chromium give VoiceOver
            // (`vendor/accesskit_macos.patch`, #975), checked before the text value.
            super.setAccessibilityValue(NSNumber(value: AccessibilityHeading.macLevelValue(level: node.level)))
        } else if !(self is RuneAXTextField) {
            if let value = node.isSecure ? nil : node.value {
                super.setAccessibilityValue(value)
            } else if let range = node.nativeRange {
                super.setAccessibilityValue(NSNumber(value: range.value))
            } else {
                super.setAccessibilityValue(nil)
            }
        }
        setAccessibilityHelp(node.help)
        setAccessibilityFrame(CGRect(
            x: CGFloat(node.frame.x),
            y: CGFloat(node.frame.y),
            width: CGFloat(node.frame.width),
            height: CGFloat(node.frame.height)
        ))
        setAccessibilityFocused(node.isFocused)
        setAccessibilitySelected(node.isSelected)
        if node.isExpanded != nil || isAccessibilityExpanded() {
            setAccessibilityExpanded(node.isExpanded ?? false)
        }
    }

    /// A client may keep its handle after the underlying node is gone.
    internal func invalidate() {
        trackAccessibilityReads(using: nil)
        update(node: AccessibilityNode(id: nodeId, role: .presentation), parent: nil, onAction: nil, onSetValue: nil, onCustomAction: nil)
        resolveChildren(using: nil)
        setAccessibilityChildren([])
        setAccessibilityElement(false)
    }

    private func perform(_ action: AccessibilityAction) -> Bool {
        let current = actions
        guard current.supported.contains(action) else { return false }
        current.perform?(current.target, action)
        return true
    }

    public override func accessibilityPerformPress() -> Bool { perform(.press) }
    public override func accessibilityPerformShowMenu() -> Bool { perform(.showContextMenu) }
    public override func accessibilityPerformIncrement() -> Bool { perform(.increment) }
    public override func accessibilityPerformDecrement() -> Bool { perform(.decrement) }

    /// Exposes `El.a11yAction` custom actions to VoiceOver's Actions rotor (`vendor/accesskit_macos.patch`, commit ca29ccaaa).
    public override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let current = actions
        guard !current.customActions.isEmpty else { return nil }
        return current.customActions.map { ca in
            let target = current.target
            let actionID = ca.id
            let handler = current.performCustomAction
            return NSAccessibilityCustomAction(name: ca.description) {
                guard let handler else { return false }
                handler(target, actionID)
                return true
            }
        }
    }

    // VoiceOver also uses the old informal names on systems predating
    // AppKit's public constants. Keep AXScrollToVisible on descendants.
    private static let scrollActions: [(AccessibilityAction, NSAccessibility.Action)] = [
        (.scrollIntoView, NSAccessibility.Action(rawValue: "AXScrollToVisible")),
        (.scrollUp, NSAccessibility.Action(rawValue: "AXScrollUpByPage")),
        (.scrollDown, NSAccessibility.Action(rawValue: "AXScrollDownByPage")),
        (.scrollLeft, NSAccessibility.Action(rawValue: "AXScrollLeftByPage")),
        (.scrollRight, NSAccessibility.Action(rawValue: "AXScrollRightByPage")),
    ]

    public override func accessibilityActionNames() -> [NSAccessibility.Action] {
        let supported = supportedActions
        return Self.scrollActions.compactMap { supported.contains($0.0) ? $0.1 : nil }
    }

    public override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        if let (mapped, _) = Self.scrollActions.first(where: { $0.1 == action }) { _ = perform(mapped) }
    }

    private func cellRange(row: Bool) -> NSRange? {
        let current = actions
        let parentElem = accessibilityParent() as? RuneNSAccessibilityElement
        let parentActions = parentElem?.actions
        guard let range = AccessibilityTableCell.macIndexRange(
            role: current.role,
            rowIndex: current.rowIndex,
            parentRole: parentActions?.role,
            parentRowIndex: parentActions?.rowIndex,
            columnIndex: current.columnIndex,
            rowSpan: current.rowSpan,
            columnSpan: current.columnSpan,
            row: row
        ) else {
            return nil
        }
        return NSRange(location: range.location, length: range.length)
    }

    /// Table cell row place and span (`AXRowIndexRange`, `vendor/accesskit_macos.patch`, #2988).
    public override func accessibilityRowIndexRange() -> NSRange {
        cellRange(row: true) ?? NSRange(location: 0, length: 0)
    }

    /// Table cell column place and span (`AXColumnIndexRange`, `vendor/accesskit_macos.patch`, #2988).
    public override func accessibilityColumnIndexRange() -> NSRange {
        cellRange(row: false) ?? NSRange(location: 0, length: 0)
    }

    /// VoiceOver may set the value only where the node offers `SetValue` and is not read-only;
    /// `accessibilityCustomActions` is allowed only when custom actions are present;
    /// `accessibilityRowIndexRange` / `accessibilityColumnIndexRange` are allowed only on table cells with indices.
    public override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        noteAccessibilityRead()
        if selector == #selector(NSAccessibilityElement.setAccessibilityValue(_:)) {
            let current = actions
            return current.supported.contains(.setValue) && current.setValue != nil && !current.isReadOnly
        }
        if selector == #selector(NSAccessibilityElement.accessibilityCustomActions) {
            return !actions.customActions.isEmpty
        }
        if selector == #selector(NSAccessibilityElement.accessibilityRowIndexRange) {
            return cellRange(row: true) != nil
        }
        if selector == #selector(NSAccessibilityElement.accessibilityColumnIndexRange) {
            return cellRange(row: false) != nil
        }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    /// An assistive client setting the value: AccessKit's macOS adapter turns this into
    /// `ActionRequest { action: SetValue, data: Value(..) / NumericValue(..) }`.
    public override func setAccessibilityValue(_ accessibilityValue: Any?) {
        let current = actions
        guard current.supported.contains(.setValue), !current.isReadOnly, let setValueHandler = current.setValue else {
            super.setAccessibilityValue(accessibilityValue)
            return
        }
        switch accessibilityValue {
        case let text as String:
            setValueHandler(current.target, .text(text))
        case let attributed as NSAttributedString:
            setValueHandler(current.target, .text(attributed.string))
        case let number as NSNumber:
            setValueHandler(current.target, .number(number.doubleValue))
        default:
            break
        }
    }
}
#elseif canImport(UIKit) && !os(watchOS)
/// Builds a UIKit `UIAccessibilityElement` hierarchy from a projected `AccessibilityNode`.
public enum UIKitAccessibilityMapper {
    public static func traits(for role: ElementRole) -> UIAccessibilityTraits {
        switch role {
        case .button, .menuItem, .menuItemCheckbox, .menuItemRadio: return .button
        case .text, .listItem, .dialog, .alertDialog, .menu, .separator, .figure: return .staticText
        case .presentation, .scrollView, .menuBar, .toolbar, .list, .textInput, .passwordInput, .multilineTextInput,
             .group, .listbox, .tree, .table, .grid, .treeGrid, .row, .cell, .gridCell, .rowHeader, .columnHeader,
             .navigation, .banner, .complementary, .contentInfo, .form, .main, .region, .search,
             .article, .term, .definition, .descriptionList, .terminal, .document, .window, .rowGroup, .tabPanel: return .none
        case .searchbox: return .searchField
        case .splitter, .slider, .spinbutton: return .adjustable
        case .status, .progress, .timer, .meter: return [.staticText, .updatesFrequently]
        case .heading: return .header
        case .image, .icon, .canvas: return .image
        case .checkbox, .switchControl, .radio, .tab: return .button
        case .combobox, .option, .link: return .button
        case .treeItem, .radiogroup, .tabList, .tooltip, .alert, .mark, .code, .note, .blockquote:
            return .staticText
        }
    }

    @MainActor
    public static func buildElements(
        from node: AccessibilityNode,
        container: Any,
        onAction: (@Sendable (String, AccessibilityAction) -> Void)? = nil
    ) -> [RuneUIAccessibilityElement] {
        var cache: [AccessibilityIdentity: RuneUIAccessibilityElement] = [:]
        return updateElements(from: node, container: container, cache: &cache, routingByPath: false, onAction: onAction)
    }

    fileprivate static func containerType(for role: ElementRole) -> UIAccessibilityContainerType {
        switch role {
        case .table, .grid, .treeGrid: return .dataTable
        case .list, .descriptionList, .listbox, .tree: return .list
        case .banner, .complementary, .contentInfo, .form, .main, .navigation, .region, .search: return .landmark
        case .group, .article, .document, .window, .tabPanel, .rowGroup, .term, .definition, .note, .terminal: return .semanticGroup
        default: return .none
        }
    }

    private static func hasOwnControl(_ node: AccessibilityNode) -> Bool {
        node.isFocusable || node.toggled != nil || node.value != nil || node.range != nil ||
            node.actions.contains { $0 != .scrollIntoView }
    }

    fileprivate static func isElement(_ node: AccessibilityNode) -> Bool {
        guard !node.children.isEmpty else {
            return node.role != .group || hasOwnControl(node) || node.label != nil || node.help != nil
        }
        // A focusable tree can retain keyboard focus while VoiceOver visits its active row.
        // UIKit ignores the descendants of any object marked as an accessibility element.
        if node.activeDescendant != nil || node.role == .row { return false }
        switch containerType(for: node.role) {
        case .dataTable, .list: return false
        default: break
        }
        if hasOwnControl(node) { return true }
        if node.role == .group { return false }
        switch node.role {
        case .cell, .gridCell, .columnHeader, .rowHeader:
            // A RuneKit cell takes its name from its text. The cell is the table navigation target.
            if node.label != nil && node.children.allSatisfy({ $0.role == .text && !hasOwnControl($0) && $0.children.isEmpty }) {
                return true
            }
        default: break
        }
        return !node.children.contains {
            !$0.children.isEmpty || hasOwnControl($0) || $0.label != nil || $0.help != nil
        }
    }

    @MainActor
    internal static func updateElements(
        from root: AccessibilityNode, container: Any,
        cache: inout [AccessibilityIdentity: RuneUIAccessibilityElement],
        routingByPath: Bool = true,
        onAction: (@Sendable (String, AccessibilityAction) -> Void)?
    ) -> [RuneUIAccessibilityElement] {
        var next: [AccessibilityIdentity: RuneUIAccessibilityElement] = [:]
        let hostView = (container as? UIView) ?? (container as? RuneUIAccessibilityElement)?.hostView
        func build(_ node: AccessibilityNode, parentID: AccessibilityIdentity?, in owner: Any,
                   origin: CGPoint, occurrences: inout [TextUTF8Key: Int]) -> RuneUIAccessibilityElement {
            let identity = AccessibilityIdentity(node, parent: parentID, occurrences: &occurrences)
            let element = cache[identity] ?? RuneUIAccessibilityElement(container: owner, onAction: onAction)
            element.accessibilityContainer = owner as AnyObject
            element.hostView = hostView
            element.update(node, origin: origin)
            if routingByPath { element.actionTarget = node.runtimePath ?? node.id }
            next[identity] = element
            if element.isAccessibilityElement || node.children.isEmpty {
                element.accessibilityElements = nil
            } else {
                var children: [TextUTF8Key: Int] = [:]
                let childOrigin = CGPoint(x: CGFloat(node.frame.x), y: CGFloat(node.frame.y))
                element.accessibilityElements = node.children.map {
                    build($0, parentID: identity, in: element, origin: childOrigin, occurrences: &children)
                }
            }
            if element.accessibilityContainerType == .dataTable {
                element.tableData = UIKitAccessibilityTable(element: element)
            }
            return element
        }
        var roots: [TextUTF8Key: Int] = [:]
        let element = build(root, parentID: nil, in: container, origin: .zero, occurrences: &roots)
        for (id, old) in cache where next[id] == nil { old.detach() }
        cache = next
        return [element]
    }
}

/// Concrete `UIAccessibilityElement` backing a projected `AccessibilityNode` on iOS/iPadOS/visionOS.
@MainActor
public final class RuneUIAccessibilityElement: UIAccessibilityElement {
    public private(set) var nodeId: String = ""
    public private(set) var supportedActions: [AccessibilityAction] = []
    internal private(set) var isRuneFocused = false
    internal private(set) var semanticRole: ElementRole = .group
    internal private(set) var setPosition: Int?
    internal private(set) var setSize: Int?
    internal var tableData: UIKitAccessibilityTable?
    internal var tableRow: Int?
    internal var tableColumn: Int?
    fileprivate weak var hostView: UIView?
    private var frameInHost = CGRect.zero
    private var nativeChildren: [Any]?
    private var indexInParent = NSNotFound
    internal var actionTarget = ""
    #if os(iOS)
    internal weak var iosHost: (any IOSAccessibilityElementHost)?
    #endif
    private let actionHandler: (@Sendable (String, AccessibilityAction) -> Void)?

    public convenience init(
        node: AccessibilityNode,
        container: Any,
        onAction: (@Sendable (String, AccessibilityAction) -> Void)?
    ) {
        self.init(container: container, onAction: onAction)
        var occurrences: [TextUTF8Key: Int] = [:]
        let identity = AccessibilityIdentity(node, parent: nil, occurrences: &occurrences)
        var cache = [identity: self]
        _ = UIKitAccessibilityMapper.updateElements(from: node, container: container, cache: &cache,
                                                    routingByPath: false, onAction: onAction)
    }

    fileprivate init(container: Any, onAction: (@Sendable (String, AccessibilityAction) -> Void)?) {
        self.actionHandler = onAction
        super.init(accessibilityContainer: container)
    }

    internal func detach() {
        #if os(iOS)
        iosHost = nil
        #endif
        accessibilityContainer = nil
        hostView = nil
        frameInHost = .zero
        accessibilityElements = nil
        isAccessibilityElement = false
        isRuneFocused = false
        supportedActions = []
        accessibilityCustomActions = nil
        tableData = nil
        tableRow = nil
        tableColumn = nil
    }

    fileprivate func update(_ node: AccessibilityNode, origin: CGPoint) {
        nodeId = node.id
        semanticRole = node.role
        setPosition = node.positionInSet
        setSize = node.sizeOfSet
        tableData = nil
        tableRow = nil
        tableColumn = nil
        isRuneFocused = node.isFocused
        actionTarget = node.runtimePath ?? node.id
        #if os(iOS)
        iosHost = nil
        accessibilityUserInputLabels = nil
        #endif
        supportedActions = node.actions
        if !node.isDisabled && node.actions.contains(.showContextMenu) {
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: NSLocalizedString("Show menu", comment: "Accessibility action")) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.supportedActions.contains(.showContextMenu), let handler = self.actionHandler else { return false }
                    handler(self.actionTarget, .showContextMenu)
                    return true
                }
            }]
        } else {
            accessibilityCustomActions = nil
        }
        self.isAccessibilityElement = UIKitAccessibilityMapper.isElement(node)
        self.accessibilityIdentifier = node.id
        self.accessibilityLabel = node.label
        self.accessibilityValue = node.value
        self.accessibilityHint = node.help
        self.accessibilityViewIsModal = node.isModal
        accessibilityContainerType = UIKitAccessibilityMapper.containerType(for: node.role)
        var traits = UIKitAccessibilityMapper.traits(for: node.role)
        if node.isSelected { traits.insert(.selected) }
        if node.isDisabled { traits.insert(.notEnabled) }
        self.accessibilityTraits = traits
        frameInHost = CGRect(
            x: CGFloat(node.frame.x),
            y: CGFloat(node.frame.y),
            width: CGFloat(node.frame.width),
            height: CGFloat(node.frame.height)
        )
        accessibilityFrameInContainerSpace = frameInHost.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    public override var accessibilityFrame: CGRect {
        get {
            // UIKit cannot convert the bounds of a nested, viewless accessibility container.
            guard let hostView else { return super.accessibilityFrame }
            return UIAccessibility.convertToScreenCoordinates(frameInHost, in: hostView)
        }
        set { super.accessibilityFrame = newValue }
    }

    public override var accessibilityElements: [Any]? {
        get { nativeChildren }
        set {
            nativeChildren = newValue
            if let children = newValue {
                for (index, element) in children.enumerated() {
                    (element as? RuneUIAccessibilityElement)?.indexInParent = index
                }
            }
        }
    }

    public override func accessibilityElementCount() -> Int { nativeChildren?.count ?? 0 }

    public override func accessibilityElement(at index: Int) -> Any? {
        guard let children = nativeChildren, children.indices.contains(index) else { return nil }
        return children[index]
    }

    public override func index(ofAccessibilityElement element: Any) -> Int {
        guard let children = nativeChildren else { return NSNotFound }
        if let native = element as? RuneUIAccessibilityElement {
            let index = native.indexInParent
            return children.indices.contains(index) && (children[index] as AnyObject) === native ? index : NSNotFound
        }
        return children.firstIndex { ($0 as AnyObject) === (element as AnyObject) } ?? NSNotFound
    }

    #if os(iOS)
    public override func accessibilityPerformMagicTap() -> Bool {
        iosHost?.accessibilityPerformMagicTap(node: actionTarget) ?? false
    }

    public override func accessibilityElementDidLoseFocus() {
        iosHost?.accessibilityElementDidLoseFocus(node: actionTarget)
    }

    public override func accessibilityElementDidBecomeFocused() {
        iosHost?.accessibilityElementDidBecomeFocused(node: actionTarget)
    }

    public override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        iosHost?.accessibilityScroll(node: actionTarget, rawDirection: direction.rawValue) ?? false
    }

    public override func accessibilityPerformEscape() -> Bool {
        iosHost?.accessibilityPerformEscape() ?? false
    }
    #endif

    public override func accessibilityActivate() -> Bool {
        #if os(iOS)
        if let iosHost { return iosHost.accessibilityActivate(node: actionTarget) }
        #endif
        guard supportedActions.contains(.press) else { return false }
        actionHandler?(actionTarget, .press)
        return true
    }

    public override func accessibilityIncrement() {
        #if os(iOS)
        if let iosHost { iosHost.accessibilityIncrement(node: actionTarget); return }
        #endif
        guard supportedActions.contains(.increment) else { return }
        actionHandler?(actionTarget, .increment)
    }

    public override func accessibilityDecrement() {
        #if os(iOS)
        if let iosHost { iosHost.accessibilityDecrement(node: actionTarget); return }
        #endif
        guard supportedActions.contains(.decrement) else { return }
        actionHandler?(actionTarget, .decrement)
    }
}
#endif

// MARK: - Spellcheck (`rune::spell`)

/// Spellcheck backend interface (`rune::spell::platform`).
public protocol SpellCheckBackend: Sendable {
    func misspelledUTF8Ranges(in text: String) -> [Range<Int>]
    func suggestions(for word: String) -> [String]
    func learnWord(_ word: String)
    func ignoreWord(_ word: String)
}

protocol DictionarySpellCheckBackend: SpellCheckBackend {
    var installedLanguages: [String] { get }
    func selectLanguages(_ tags: [String])
}

/// Deterministic in-memory spellcheck backend for headless tests and cross-platform fallback.
public final class CustomDictionarySpellChecker: SpellCheckBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var dictionary: Set<String>
    private var ignored: Set<String> = []

    public static let defaultWords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "can", "code", "color",
        "do", "does", "edit", "editor", "element", "file", "for", "from", "good", "grid",
        "hello", "help", "in", "input", "is", "it", "key", "layout", "line", "list",
        "macos", "menu", "message", "more", "new", "no", "not", "of", "on", "or", "quick",
        "read", "red", "right", "row", "rune", "run", "save", "search", "select", "set",
        "shortcut", "spell", "spellcheck", "swift", "test", "text", "the", "this", "to",
        "tree", "type", "ui", "undo", "user", "view", "virtual", "window", "with", "word",
        "world", "write", "yes", "you"
    ]

    public init(words: Set<String> = CustomDictionarySpellChecker.defaultWords) {
        self.dictionary = Set(words.map { $0.lowercased() })
    }

    public func misspelledUTF8Ranges(in text: String) -> [Range<Int>] {
        lock.lock()
        let dict = dictionary
        let ign = ignored
        lock.unlock()

        var ranges: [Range<Int>] = []
        var idx = text.startIndex
        while idx < text.endIndex {
            if text[idx].isLetter {
                let start = idx
                while idx < text.endIndex && (text[idx].isLetter || text[idx] == "'") {
                    idx = text.index(after: idx)
                }
                let word = String(text[start..<idx]).lowercased()
                if !word.isEmpty && !dict.contains(word) && !ign.contains(word) {
                    let lo = text.utf8.distance(from: text.utf8.startIndex, to: start.samePosition(in: text.utf8)!)
                    let hi = text.utf8.distance(from: text.utf8.startIndex, to: idx.samePosition(in: text.utf8)!)
                    ranges.append(lo..<hi)
                }
            } else {
                idx = text.index(after: idx)
            }
        }
        return ranges
    }

    public func suggestions(for word: String) -> [String] {
        lock.lock()
        let dict = dictionary
        lock.unlock()

        let target = word.lowercased()
        if dict.contains(target) { return [] }
        let scored = dict.compactMap { candidate -> (String, Int)? in
            let d = Self.levenshtein(target, candidate)
            return d <= 2 ? (candidate, d) : nil
        }
        return scored
            .sorted { a, b in a.1 != b.1 ? a.1 < b.1 : a.0 < b.0 }
            .prefix(5)
            .map(\.0)
    }

    public func learnWord(_ word: String) {
        lock.lock()
        defer { lock.unlock() }
        dictionary.insert(word.lowercased())
    }

    public func ignoreWord(_ word: String) {
        lock.lock()
        defer { lock.unlock() }
        ignored.insert(word.lowercased())
    }

    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        if aChars.isEmpty { return bChars.count }
        if bChars.isEmpty { return aChars.count }
        var prev = Array(0...bChars.count)
        for i in 1...aChars.count {
            var curr = Array(repeating: 0, count: bChars.count + 1)
            curr[0] = i
            for j in 1...bChars.count {
                let cost = aChars[i - 1] == bChars[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = curr
        }
        return prev[bChars.count]
    }
}

#if os(macOS)
/// AppKit `NSSpellChecker` backend on macOS (`rune::spell::macos`).
public final class MacOSSpellChecker: DictionarySpellCheckBackend, @unchecked Sendable {
    // AppKit detects a field's languages automatically. There is no per-field dictionary chooser.
    var installedLanguages: [String] { [] }
    func selectLanguages(_ tags: [String]) {}

    private let lock = NSLock()
    private var ignored: Set<String> = []
    private let documentTag: Int
    private let sentences = SpellSentenceSession(latestOnly: true)
    private var generation: UInt64 = 0
    private struct Languages: Equatable {
        var current: String
        var preferred: [String]
        var automatic: Bool
    }
    private var cachedLanguages: Languages?
    private var cache = SpellRangeCache<TextUTF8Key>()
    private let cacheMemory = SpellCacheMemory()
    private var cachedBytes = 0
    private var observers: [NSObjectProtocol] = []

    public init() {
        self.documentTag = NSSpellChecker.uniqueSpellDocumentTag()
        // AppKit has no learned-word notification; recheck external dictionary changes when
        // the user returns to the app or changes spelling/language preferences.
        let tag = documentTag
        sentences.setDispatcher { [weak sentences] request, text, _ in
            guard let sentences, text.utf16.count <= Int(Int32.max) else { return false }
            let length = text.utf16.count
            let check = { @MainActor [weak sentences] in
                guard let sentences else { return }
                _ = NSSpellChecker.shared.requestChecking(
                    of: text, range: NSRange(location: 0, length: length),
                    types: NSTextCheckingResult.CheckingType.spelling.rawValue,
                    options: nil, inSpellDocumentWithTag: tag
                ) { [weak sentences] _, results, _, _ in
                    guard let sentences else { return }
                    let spans = results.compactMap { item -> RawAndroidSpan? in
                        let range = item.range
                        guard item.resultType.contains(.spelling), range.location >= 0,
                              range.location < length, range.length > 0,
                              range.length <= length - range.location else { return nil }
                        return RawAndroidSpan(offsetUTF16: Int32(range.location), lengthUTF16: Int32(range.length))
                    }
                    sentences.deliver(request, spans: spans)
                }
            }
            if Thread.isMainThread { MainActor.assumeIsolated { check() } }
            else { DispatchQueue.main.async(execute: check) }
            return true
        }
        let center = NotificationCenter.default
        let changes = [NSApplication.didBecomeActiveNotification, NSLocale.currentLocaleDidChangeNotification,
                       UserDefaults.didChangeNotification, NSSpellChecker.didChangeAutomaticSpellingCorrectionNotification]
        observers = changes.map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in self?.invalidateRanges() }
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        NSSpellChecker.shared.closeSpellDocument(withTag: documentTag)
    }

    private func invalidateRanges() {
        lock.withLock { resetRanges() }
    }

    func request(_ text: String, wake: SpellArrival) -> [Range<Int>] {
        sentences.request(text, wake: wake)
    }

    private func resetRanges() {
        sentences.invalidate()
        generation &+= 1
        cache.reset()
        cacheMemory.sync(0)
        cachedBytes = 0
    }

    public func misspelledUTF8Ranges(in text: String) -> [Range<Int>] {
        guard !text.isEmpty else { return [] }
        let key = TextUTF8Key(text)
        let checker = NSSpellChecker.shared
        let languages = Languages(current: checker.language(), preferred: checker.userPreferredLanguages,
                                  automatic: checker.automaticallyIdentifiesLanguages)
        let (checkedGeneration, ign, cached) = lock.withLock {
            if cachedLanguages != languages {
                cachedLanguages = languages
                resetRanges()
            }
            return (generation, ignored, cache[key])
        }
        if let cached { return cached }
        let nsString = text as NSString
        let length = nsString.length
        var found: [Range<Int>] = []
        var start = 0

        while start < length {
            let range = checker.checkSpelling(of: text, startingAt: start)
            if range.location == NSNotFound || range.length == 0 || range.location < start {
                break
            }
            let word = nsString.substring(with: range)
            if !ign.contains(word.lowercased()), let swiftRange = Range(range, in: text) {
                let lo = text.utf8.distance(from: text.utf8.startIndex, to: swiftRange.lowerBound.samePosition(in: text.utf8)!)
                let hi = text.utf8.distance(from: text.utf8.startIndex, to: swiftRange.upperBound.samePosition(in: text.utf8)!)
                found.append(lo..<hi)
            }
            start = range.location + range.length
        }
        lock.withLock {
            guard checkedGeneration == generation, cache[key] == nil else { return }
            // Most recently edited drafts share this bounded cache across frame draws.
            if cache.count >= 256 || cachedBytes + text.utf8.count > 1_048_576 {
                cache.reset()
                cachedBytes = 0
            }
            cache.insert(found, for: key, keyBytes: TextMemory.stringBytes(text))
            cachedBytes += text.utf8.count
            cacheMemory.sync(cache.bytes)
        }
        return found
    }

    public func suggestions(for word: String) -> [String] {
        guard !word.isEmpty else { return [] }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let guesses = NSSpellChecker.shared.guesses(
            forWordRange: range,
            in: word,
            language: nil,
            inSpellDocumentWithTag: documentTag
        ) ?? []
        return Array(guesses.prefix(5))
    }

    public func learnWord(_ word: String) {
        NSSpellChecker.shared.learnWord(word)
        invalidateRanges()
    }

    public func ignoreWord(_ word: String) {
        lock.lock()
        ignored.insert(word.lowercased())
        lock.unlock()
        NSSpellChecker.shared.ignoreWord(word, inSpellDocumentWithTag: documentTag)
        invalidateRanges()
    }
}
#elseif canImport(UIKit) && !os(watchOS)
/// UIKit `UITextChecker` backend on iOS/iPadOS/visionOS (`rune::spell::ios`).
public final class UIKitSpellChecker: SpellCheckBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var ignored: Set<String> = []
    private var learned: Set<String> = []

    public init() {}

    private static var defaultLanguage: String {
        Locale.current.language.languageCode?.identifier ?? "en_US"
    }

    private static func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T {
        if Thread.isMainThread {
            return MainActor.assumeIsolated(body)
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated(body)
        }
    }

    public func misspelledUTF8Ranges(in text: String) -> [Range<Int>] {
        guard !text.isEmpty else { return [] }
        let lang = Self.defaultLanguage

        lock.lock()
        let ign = ignored
        let lrn = learned
        lock.unlock()

        return Self.onMain {
            let nsString = text as NSString
            let length = nsString.length
            var found: [Range<Int>] = []
            var start = 0
            let checker = UITextChecker()
            while start < length {
                let range = checker.rangeOfMisspelledWord(
                    in: text,
                    range: NSRange(location: 0, length: length),
                    startingAt: start,
                    wrap: false,
                    language: lang
                )
                if range.location == NSNotFound || range.length == 0 || range.location < start {
                    break
                }
                let word = nsString.substring(with: range).lowercased()
                if !ign.contains(word), !lrn.contains(word), let swiftRange = Range(range, in: text) {
                    let lo = text.utf8.distance(from: text.utf8.startIndex, to: swiftRange.lowerBound.samePosition(in: text.utf8)!)
                    let hi = text.utf8.distance(from: text.utf8.startIndex, to: swiftRange.upperBound.samePosition(in: text.utf8)!)
                    found.append(lo..<hi)
                }
                start = range.location + range.length
            }
            return found
        }
    }

    public func suggestions(for word: String) -> [String] {
        guard !word.isEmpty else { return [] }
        let lang = Self.defaultLanguage
        return Self.onMain {
            let range = NSRange(location: 0, length: (word as NSString).length)
            let guesses = UITextChecker().guesses(
                forWordRange: range,
                in: word,
                language: lang
            ) ?? []
            return Array(guesses.prefix(5))
        }
    }

    public func learnWord(_ word: String) {
        lock.lock()
        learned.insert(word.lowercased())
        lock.unlock()
        Self.onMain {
            UITextChecker.learnWord(word)
        }
    }

    public func ignoreWord(_ word: String) {
        lock.lock()
        ignored.insert(word.lowercased())
        lock.unlock()
    }
}
#endif

/// Facade for spellchecking, language selection, and word learning (`rune::spell`).
public final class SpellChecker: @unchecked Sendable {
    public static let shared = SpellChecker(backend: platformBackend())

    static func platformBackend() -> any SpellCheckBackend {
        #if os(macOS)
        return MacOSSpellChecker()
        #elseif os(Android)
        return AndroidSpellChecker.shared
        #elseif canImport(UIKit) && !os(watchOS)
        return UIKitSpellChecker()
        #elseif os(Windows) || os(Linux)
        return DesktopSpellChecker()
        #elseif os(WASI) && RUNE_BROWSER_TEXT
        return BrowserSpellChecker()
        #else
        return CustomDictionarySpellChecker()
        #endif
    }

    private static let dialects: [String: String] = [
        "ar-001": "Modern Standard Arabic",
        "de-AT": "Austrian German",
        "de-CH": "Swiss High German",
        "en-AU": "Australian English",
        "en-CA": "Canadian English",
        "en-GB": "British English",
        "en-US": "American English",
        "es-419": "Latin American Spanish",
        "es-ES": "European Spanish",
        "es-MX": "Mexican Spanish",
        "fa-AF": "Dari",
        "fr-CA": "Canadian French",
        "fr-CH": "Swiss French",
        "nl-BE": "Flemish",
        "pt-BR": "Brazilian Portuguese",
        "pt-PT": "European Portuguese",
        "ro-MD": "Moldavian",
        "sw-CD": "Congo Swahili",
        "zh-Hans": "Simplified Chinese",
        "zh-Hant": "Traditional Chinese"
    ]

    private let lock = NSLock()
    private var backend: any SpellCheckBackend
    private var chosenLanguages: [String] = []
    private var dictionariesDeferred = false
    #if os(Linux) || os(Windows)
    private let worker = SpellWorker()
    #endif
    private var availableList: [String] = ["en-US", "en-GB", "de-DE", "fr-FR", "es-ES", "ja-JP", "zh-Hans"]

    public static let maxSuggestions = 5

    public init(backend: any SpellCheckBackend) {
        self.backend = backend
        adoptDictionaries()
    }

    public func setBackend(_ backend: any SpellCheckBackend) {
        lock.lock()
        let old = self.backend
        self.backend = backend
        adoptDictionaries()
        invalidateWorker()
        lock.unlock()
        withExtendedLifetime(old) {}
    }

    public func setLanguages(_ tags: [String]) {
        lock.lock()
        defer { lock.unlock() }
        if chosenLanguages != tags {
            chosenLanguages = tags
            if !dictionariesDeferred {
                (backend as? any DictionarySpellCheckBackend)?.selectLanguages(selectedLanguages())
            }
            invalidateWorker()
        }
    }

    public func setAvailableLanguages(_ tags: [String]) {
        lock.lock()
        defer { lock.unlock() }
        dictionariesDeferred = false
        invalidateWorker()
        availableList = tags
        (backend as? any DictionarySpellCheckBackend)?.selectLanguages(selectedLanguages())
    }

    #if os(WASI) && RUNE_BROWSER_TEXT
    /// The page provides each advertised tag as `spell/<tag>.aff` and `spell/<tag>.dic`.
    /// The selected dictionaries are fetched lazily when a field first checks its text.
    public func setWebDictionaries(_ tags: [String]) {
        setAvailableLanguages(tags)
    }
    #endif

    /// Available system spellcheck language tags (`rune::spell::available_languages`).
    public func availableLanguages() -> [String] {
        prepareDesktop()
        lock.lock()
        defer { lock.unlock() }
        #if os(WASI) && RUNE_BROWSER_TEXT
        if backend is BrowserSpellChecker {
            return availableList.sorted { languageName(for: $0) < languageName(for: $1) }
        }
        #endif
        return availableList
    }

    /// Active spellcheck languages (`chosen ∩ available`, else locale defaults + `en-US`) (`rune::spell::languages`).
    public func languages() -> [String] {
        prepareDesktop()
        lock.lock()
        defer { lock.unlock() }
        return selectedLanguages()
    }

    private func invalidateWorker() {
        Spell.noteChange()
        #if os(Linux) || os(Windows)
        worker.invalidate()
        #endif
    }

    private func prepareDesktop() {
        #if os(Linux) || os(Windows)
        guard let desktop = lock.withLock({ dictionariesDeferred ? backend as? DesktopSpellChecker : nil }) else { return }
        // The platform may run callbacks while enumerating dictionaries. A
        // user-supplied selection or backend switch during that call wins.
        let installed = desktop.installedLanguages
        lock.withLock {
            guard dictionariesDeferred, let current = backend as? DesktopSpellChecker, current === desktop else { return }
            dictionariesDeferred = false
            availableList = installed
            desktop.selectLanguages(selectedLanguages())
        }
        #endif
    }

    private func adoptDictionaries() {
        #if os(Linux) || os(Windows)
        dictionariesDeferred = backend is DesktopSpellChecker
        if dictionariesDeferred {
            availableList = []
            return
        }
        #endif
        if let dictionaries = backend as? any DictionarySpellCheckBackend {
            availableList = dictionaries.installedLanguages
            dictionaries.selectLanguages(selectedLanguages())
        }
    }

    /// Primary language subtag of a BCP 47 / POSIX tag (`en-AU` and `en_AU` both yield `en`, `#1222`).
    internal static func baseLanguage(_ tag: String) -> Substring {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? trimmed[...]
    }

    /// Exact tag equality ignoring ASCII case and `-` vs `_` separators (`#1222`).
    internal static func tagsMatch(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let bBytes = Array(b.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard aBytes.count == bBytes.count else { return false }
        @inline(__always) func norm(_ c: UInt8) -> UInt8 {
            if c == UInt8(ascii: "_") { return UInt8(ascii: "-") }
            if c >= UInt8(ascii: "A") && c <= UInt8(ascii: "Z") { return c + 32 }
            return c
        }
        for i in aBytes.indices where norm(aBytes[i]) != norm(bBytes[i]) { return false }
        return true
    }

    /// Finds the best available dictionary for `requested`: exact match (case/`_`-insensitive),
    /// then bare base-language dictionary (`de`), then any regional dictionary sharing the exact
    /// primary language subtag (`de-DE`), never matching unrelated languages by prefix (`#1222`).
    internal static func matchTag(in available: [String], requested: String) -> String? {
        let base = baseLanguage(requested)
        guard !base.isEmpty else { return nil }
        let baseStr = String(base)
        return available.first(where: { tagsMatch($0, requested) })
            ?? available.first(where: { tagsMatch($0, baseStr) })
            ?? available.first(where: { baseLanguage($0).caseInsensitiveCompare(baseStr) == .orderedSame })
    }

    /// Default dictionaries for `preferred` locales plus `en-US` when none is English (`#1222`).
    internal static func defaultLanguages(available: [String], preferred: [String]) -> [String] {
        var found: [String] = []
        for tag in preferred {
            if let language = matchTag(in: available, requested: tag) {
                let langBase = String(baseLanguage(language))
                if !found.contains(where: { baseLanguage($0).caseInsensitiveCompare(langBase) == .orderedSame }) {
                    found.append(language)
                }
            }
        }
        if found.contains(where: { baseLanguage($0).caseInsensitiveCompare("en") == .orderedSame }) {
            return found
        }
        if let us = available.first(where: { tagsMatch($0, "en-US") }) {
            found.append(us)
        }
        return found
    }

    /// Resolves active dictionaries from explicit `chosen` overrides, falling back to `preferred` (`#1222`).
    internal static func resolveLanguages(available: [String], chosen: [String], preferred: [String]) -> [String] {
        var resolved: [String] = []
        for tag in chosen {
            if let matched = matchTag(in: available, requested: tag),
               !resolved.contains(where: { tagsMatch($0, matched) }) {
                resolved.append(matched)
            }
        }
        if !resolved.isEmpty {
            return resolved
        }
        return defaultLanguages(available: available, preferred: preferred)
    }

    private func selectedLanguages() -> [String] {
        #if os(WASI) && RUNE_BROWSER_TEXT
        if let browser = backend as? BrowserSpellChecker {
            return Self.resolveLanguages(available: availableList, chosen: chosenLanguages, preferred: browser.preferredLanguages)
        }
        #endif
        return Self.resolveLanguages(available: availableList, chosen: chosenLanguages, preferred: RuneI18n.systemLanguages())
    }

    public func languageName(for tag: String) -> String {
        Self.englishName(for: tag)
    }

    static func englishName(for tag: String) -> String {
        for (k, v) in Self.dialects where Self.tagsMatch(k, tag) {
            return v
        }
        #if os(Windows) || os(Linux)
        return Locale(identifier: "en").localizedString(forIdentifier: tag) ?? tag
        #else
        return tag
        #endif
    }

    /// The locale's full dialect name from Windows ICU, when available.
    public func languageName(for tag: String, in locale: String) -> String? {
        #if os(Windows)
        return DesktopSpellChecker.displayName(tag, locale: locale)
        #else
        return nil
        #endif
    }

    /// Stable ordering of dictionary labels and their associated values.
    public func sortNames<Value>(_ items: inout [(String, Value)], in locale: String) {
        let names = items.map(\.0)
        #if os(Windows)
        if let order = DesktopSpellChecker.localeOrder(names, locale: locale) {
            items = order.map { items[$0] }
            return
        }
        #endif
        let keys = names.map { $0.lowercased() }
        items = keys.indices.sorted { keys[$0] < keys[$1] }.map { items[$0] }
    }

    /// Synchronous lookup for applications that explicitly request an answer.
    public func misspelledUTF8Ranges(in text: String) -> [Range<Int>] {
        if let override = Spell.testRanges(text) { return override }
        guard SpellWords.hasCheckableWord(text) else { return [] }
        prepareDesktop()
        let current = lock.withLock { backend }
        return current.misspelledUTF8Ranges(in: text)
    }

    /// Desktop paints can reuse known marks while the dictionary processes
    /// new words. Preserve synchronous custom checkers and mobile/web APIs.
    func misspelledUTF8Ranges(in text: String, wake: SpellArrival) -> [Range<Int>] {
        if let override = Spell.testRanges(text) { return override }
        #if os(macOS)
        if let checker = lock.withLock({ backend as? MacOSSpellChecker }) {
            return checker.request(text, wake: wake)
        }
        #endif
        if let checker = lock.withLock({ backend as? AndroidSpellChecker }) {
            return checker.request(text, wake: wake)
        }
        #if os(Linux) || os(Windows)
        if lock.withLock({ backend is DesktopSpellChecker }) {
            return worker.request(text, wake: wake) { [weak self] batch in
                guard let self else { return [] }
                self.prepareDesktop()
                let checker = self.lock.withLock { self.backend as? DesktopSpellChecker }
                return checker?.checkBatch(batch) ?? []
            }
        }
        #endif
        return misspelledUTF8Ranges(in: text)
    }

    /// Returns the UTF-8 spelling range at a byte offset, including a caret
    /// immediately following the misspelled word.
    public func misspelledAt(_ text: String, at offset: Int) -> Range<Int>? {
        guard offset >= 0, offset <= text.utf8.count else { return nil }
        return misspelledUTF8Ranges(in: text).first { $0.lowerBound <= offset && offset <= $0.upperBound }
    }

    public func suggestions(for word: String) -> [String] {
        guard SpellWords.hasCheckableWord(word) else { return [] }
        prepareDesktop()
        let current = lock.withLock { backend }
        return Array(current.suggestions(for: word).lazy.filter { $0 != word }.prefix(Self.maxSuggestions))
    }

    public func learnWord(_ word: String) {
        guard !SpellWords.blank(word) else { return }
        prepareDesktop()
        let current = lock.withLock { backend }
        if !Spell.hasTestOverride { current.learnWord(word) }
        Spell.noteLearned()
        invalidateWorker()
    }

    public func ignoreWord(_ word: String) {
        guard !SpellWords.blank(word) else { return }
        prepareDesktop()
        let current = lock.withLock { backend }
        if !Spell.hasTestOverride { current.ignoreWord(word) }
        invalidateWorker()
    }
}

// MARK: - Shortcuts, Chords & Global/Scoped Registry (`rune::shortcuts`)

/// Scope in which a shortcut registration is active.
public enum ShortcutScope: Sendable, Hashable {
    case global
    case window(String)
    case context(String)
}

/// A sequence of one or more `Chord`s (e.g. `Cmd+K` then `Cmd+S`).
public struct ShortcutSequence: Sendable, Hashable {
    public var chords: [Chord]

    public init(_ chords: [Chord]) {
        self.chords = chords
    }

    public init?(parsing spec: String) {
        let parts = spec
            .split(separator: ",")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        var parsed: [Chord] = []
        for part in parts {
            guard let chord = Chord(parsing: part) else { return nil }
            parsed.append(chord)
        }
        self.chords = parsed
    }

    /// Parses a single accelerator with explicit `KeyPlatform` resolution (`shortcuts/parse.rs:29`).
    public static func parseOn(_ input: String, platform: KeyPlatform) throws -> ParsedShortcut {
        try ParsedShortcut.parseOn(input, platform: platform)
    }

    /// Formats a chord in compact macOS symbol style (`⌘⇧P`) or cross-platform style (`Ctrl+Shift+P`).
    public static func formatDisplay(_ chord: Chord, macOSSymbols: Bool = true) -> String {
        if macOSSymbols {
            var prefix = ""
            if chord.mods.ctrl { prefix += "⌃" }
            if chord.mods.alt { prefix += "⌥" }
            if chord.mods.shift { prefix += "⇧" }
            if chord.mods.cmd || chord.mods.logo { prefix += "⌘" }
            return prefix + keyDisplay(chord.key, mods: chord.mods, macOSSymbols: true)
        }
        return chord.description
    }

    public static func formatDisplay(_ sequence: ShortcutSequence, macOSSymbols: Bool = true) -> String {
        sequence.chords
            .map { formatDisplay($0, macOSSymbols: macOSSymbols) }
            .joined(separator: " ")
    }

    private static func keyDisplay(_ key: Key, mods: Mods, macOSSymbols: Bool) -> String {
        switch key {
        case .command(let ch):
            if macOSSymbols, KeyPlatform.current.isMac,
               let name = MacOSCarbonKeyMap.carbonKeyName(for: .char(ch)),
               let lbl = MacOSCarbonKeyMap.displayLabel(for: name, modifiers: MacOSCarbonKeyMap.carbonModifiers(for: mods)) {
                return lbl.uppercased()
            }
            return String(ch).uppercased()
        case .text(let s):
            if macOSSymbols, KeyPlatform.current.isMac, s.count == 1, let ch = s.first,
               let name = MacOSCarbonKeyMap.carbonKeyName(for: .char(ch)),
               let lbl = MacOSCarbonKeyMap.displayLabel(for: name, modifiers: MacOSCarbonKeyMap.carbonModifiers(for: mods)) {
                return lbl.uppercased()
            }
            return s.uppercased()
        case .enter: return macOSSymbols ? "↩" : "Enter"
        case .tab: return macOSSymbols ? "⇥" : "Tab"
        case .escape: return macOSSymbols ? "⎋" : "Esc"
        case .backspace: return macOSSymbols ? "⌫" : "Backspace"
        case .delete: return macOSSymbols ? "⌦" : "Delete"
        case .insert: return "Insert"
        case .space: return macOSSymbols ? "Space" : "Space"
        case .arrowLeft: return macOSSymbols ? "←" : "Left"
        case .arrowRight: return macOSSymbols ? "→" : "Right"
        case .arrowUp: return macOSSymbols ? "↑" : "Up"
        case .arrowDown: return macOSSymbols ? "↓" : "Down"
        case .home: return macOSSymbols ? "↖" : "Home"
        case .end: return macOSSymbols ? "↘" : "End"
        case .pageUp: return macOSSymbols ? "⇞" : "PageUp"
        case .pageDown: return macOSSymbols ? "⇟" : "PageDown"
        case .f(let n): return "F\(n)"
        case .contextMenu: return "Menu"
        case .printScreen: return "Print Screen"
        case .capsLock: return macOSSymbols ? "⇪" : "Caps Lock"
        case .numLock: return "Num Lock"
        case .scrollLock: return "Scroll Lock"
        case .modeChange: return "Mode Change"
        case .groupNext: return "Group Next"
        case .browserBack: return "Back"
        case .browserForward: return "Forward"
        case .media(let key): return macOSSymbols ? key.keycapLabel : key.transportLabel
        case .pause: return "Pause"
        case .modifier: return ""
        }
    }
}

/// Shortcut registration errors (`rune::shortcuts::ShortcutError`).
public enum ShortcutError: Error, Sendable, Equatable {
    case conflict(existingId: String)
    case invalidAccelerator(String)
    case unknownId(String)
    case unmodifiedDisallowed
    case alreadyInUse(owner: String?)
    case rejectedByOS(String)
    case unsupported
    case permissionDenied
    case notRunning
}

/// Outcome of dispatching a `KeyEvent` through `ShortcutRegistry`.
public enum ShortcutDispatchResult: Sendable, Equatable {
    case handled(id: String)
    case pendingChord
    case unhandled
}

/// Global and scoped shortcut registry with chord-sequence support, conflict detection, and display formatting.
public final class ShortcutRegistry: @unchecked Sendable {
    public struct Entry: Sendable {
        public let id: String
        public let sequence: ShortcutSequence
        public let scope: ShortcutScope
        public let label: String
        public let handler: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var pendingEvents: [KeyEvent] = []
    public var allowUnmodifiedGlobal: Bool = false

    public init() {}

    @discardableResult
    public func register(
        id: String,
        accelerator: String,
        scope: ShortcutScope = .global,
        label: String = "",
        allowUnmodified: Bool = false,
        handler: @escaping @Sendable () -> Void
    ) -> Result<String, ShortcutError> {
        guard let sequence = ShortcutSequence(parsing: accelerator) else {
            return .failure(.invalidAccelerator(accelerator))
        }

        lock.lock()
        defer { lock.unlock() }

        if scope == .global && !allowUnmodified && !allowUnmodifiedGlobal {
            if let first = sequence.chords.first, !Self.isModifiedOrFunction(first) {
                return .failure(.unmodifiedDisallowed)
            }
        }

        if let conflict = entries.first(where: { $0.scope == scope && $0.sequence == sequence }) {
            return .failure(.conflict(existingId: conflict.id))
        }

        entries.append(Entry(
            id: id,
            sequence: sequence,
            scope: scope,
            label: label.isEmpty ? id : label,
            handler: handler
        ))
        return .success(id)
    }

    @discardableResult
    public func unregister(id: String) -> Result<Void, ShortcutError> {
        lock.lock()
        defer { lock.unlock() }
        guard let idx = entries.firstIndex(where: { $0.id == id }) else {
            return .failure(.unknownId(id))
        }
        entries.remove(at: idx)
        return .success(())
    }

    public func registeredEntries(in scope: ShortcutScope? = nil) -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        if let scope {
            return entries.filter { $0.scope == scope }
        }
        return entries
    }

    public func resetPendingSequence() {
        lock.lock()
        defer { lock.unlock() }
        pendingEvents.removeAll()
    }

    /// Dispatches `event` against active scopes (in priority order), advancing or completing multi-chord sequences.
    public func dispatch(
        _ event: KeyEvent,
        activeScopes: [ShortcutScope] = [.global]
    ) -> ShortcutDispatchResult {
        // Standalone modifier key press/release never advances or cancels a multi-chord sequence.
        if case .modifier = event.key {
            return .unhandled
        }

        lock.lock()
        let candidateEvents = pendingEvents + [event]

        var matchedEntry: Entry? = nil
        var hasPrefixMatch = false

        for scope in activeScopes {
            for entry in entries where entry.scope == scope {
                let target = entry.sequence.chords
                if target.count == candidateEvents.count &&
                    zip(target, candidateEvents).allSatisfy({ $0.matches($1) }) {
                    matchedEntry = entry
                    break
                }
                if target.count > candidateEvents.count &&
                    zip(target.prefix(candidateEvents.count), candidateEvents).allSatisfy({ $0.matches($1) }) {
                    hasPrefixMatch = true
                }
            }
            if matchedEntry != nil { break }
        }

        if let matched = matchedEntry {
            pendingEvents.removeAll()
            lock.unlock()
            matched.handler()
            return .handled(id: matched.id)
        }

        if hasPrefixMatch {
            pendingEvents = candidateEvents
            lock.unlock()
            return .pendingChord
        }

        pendingEvents.removeAll()
        lock.unlock()
        return .unhandled
    }

    private static func isModifiedOrFunction(_ chord: Chord) -> Bool {
        if chord.mods.cmd || chord.mods.ctrl || chord.mods.alt || chord.mods.logo {
            return true
        }
        if case .f = chord.key {
            return true
        }
        return false
    }
}

// MARK: - Shortcut::parse_on & Bindings State Machine (crates/rune/src/shortcuts/parse.rs, service/machine.rs)

/// Validated, layout-independent global accelerator (`rune::shortcuts::Shortcut`, `parse.rs:17`).
public struct ParsedShortcut: Sendable, Hashable, CustomStringConvertible {
    public static let ctrlBit: UInt8 = 1
    public static let altBit: UInt8 = 2
    public static let shiftBit: UInt8 = 4
    public static let superBit: UInt8 = 8
    private static let primaryNameBit: UInt8 = 16

    public var mods: UInt8
    public var keyName: String

    public init(mods: UInt8, keyName: String) {
        self.mods = mods
        self.keyName = keyName
    }

    private func modifierKeycaps(on platform: KeyPlatform) -> [String] {
        var out: [String] = []
        if (mods & Self.ctrlBit) != 0 { out.append(platform.isMac ? "⌃" : "Ctrl") }
        if (mods & Self.altBit) != 0 { out.append(platform.isMac ? "⌥" : "Alt") }
        if (mods & Self.shiftBit) != 0 { out.append(platform.isMac ? "⇧" : "Shift") }
        if (mods & Self.superBit) != 0 {
            switch platform {
            case .mac: out.append("⌘")
            case .windows: out.append("Win")
            case .linux: out.append("Super")
            }
        }
        return out
    }

    private static func usOrNamedKeycap(_ name: String, platform: KeyPlatform) -> String {
        let mac = platform.isMac
        switch name {
        case "escape": return mac ? "⎋" : "Esc"
        case "enter": return mac ? "↩" : "Return"
        case "space": return "Space"
        case "tab": return mac ? "⇥" : "Tab"
        case "backspace": return mac ? "⌫" : "Backspace"
        case "delete": return mac ? "⌦" : "Delete"
        case "insert": return "Insert"
        case "home": return mac ? "↖" : "Home"
        case "end": return mac ? "↘" : "End"
        case "pageup": return mac ? "⇞" : "Page Up"
        case "pagedown": return mac ? "⇟" : "Page Down"
        case "left": return "←"
        case "right": return "→"
        case "up": return "↑"
        case "down": return "↓"
        case "printscreen": return "Print Screen"
        case "minus": return "-"
        case "equal": return "="
        case "comma": return ","
        case "period": return "."
        case "slash": return "/"
        case "semicolon": return ";"
        case "quote": return "'"
        case "bracketleft": return "["
        case "bracketright": return "]"
        case "backslash": return "\\"
        case "backquote": return "`"
        default: return name.uppercased()
        }
    }

    private var carbonLayoutMods: UInt32 {
        var mask: UInt32 = 0
        if (mods & Self.superBit) != 0 { mask |= MacOSKeyboardLayout.cmdKeyMask }
        if (mods & Self.ctrlBit) != 0 { mask |= MacOSKeyboardLayout.controlKeyMask }
        return mask
    }

    /// Physical-position keycaps using the active macOS keyboard layout (`shortcuts/keys.rs:77`).
    public func keycaps(on platform: KeyPlatform = .current) -> [String] {
        var labels = modifierKeycaps(on: platform)
        let namedKeys: Set<String> = [
            "escape", "enter", "space", "tab", "backspace", "delete", "insert",
            "home", "end", "pageup", "pagedown", "left", "right", "up", "down", "printscreen"
        ]
        if namedKeys.contains(keyName) || keyName.hasPrefix("f") && Int(keyName.dropFirst()) != nil {
            labels.append(Self.usOrNamedKeycap(keyName, platform: platform))
            return labels
        }
        if platform.isMac,
           let label = MacOSCarbonKeyMap.displayLabel(for: keyName, modifiers: carbonLayoutMods) {
            labels.append(label.uppercased())
        } else {
            labels.append(Self.usOrNamedKeycap(keyName, platform: platform))
        }
        return labels
    }

    /// Menu-style keycaps using the character/accelerator name on every layout (`shortcuts/keys.rs:88`).
    public func menuKeycaps(on platform: KeyPlatform = .current) -> [String] {
        var labels = modifierKeycaps(on: platform)
        labels.append(Self.usOrNamedKeycap(keyName, platform: platform))
        return labels
    }

    public var description: String {
        var out = ""
        for (bit, name) in [
            (Self.ctrlBit, "ctrl"),
            (Self.altBit, "alt"),
            (Self.shiftBit, "shift"),
            (Self.superBit, "super"),
        ] {
            if (mods & bit) != 0 {
                out += name + "+"
            }
        }
        out += keyName
        return out
    }

    /// Whether this shortcut carries Ctrl/Alt/Super or is a standalone F1–F24 or Print Screen key.
    public var hasBindingModifier: Bool {
        if keyName == "printscreen" { return true }
        if (mods & (Self.ctrlBit | Self.altBit | Self.superBit)) != 0 { return true }
        guard keyName.hasPrefix("f"), keyName.count > 1, let num = Int(keyName.dropFirst()) else {
            return false
        }
        return (1...24).contains(num)
    }

    /// Parses an accelerator resolving `"mod"`/`"primary"` for `platform` (`parse.rs:29`).
    public static func parseOn(_ input: String, platform: KeyPlatform = .current) throws -> ParsedShortcut {
        var mods: UInt8 = 0
        var named: UInt8 = 0
        var key: String? = nil

        for rawPart in input.split(separator: "+", omittingEmptySubsequences: false) {
            let part = rawPart.trimmingCharacters(in: .whitespaces).lowercased()
            let (nameBit, modBit): (UInt8, UInt8)
            switch part {
            case "ctrl", "control":
                (nameBit, modBit) = (ctrlBit, ctrlBit)
            case "alt", "option", "opt":
                (nameBit, modBit) = (altBit, altBit)
            case "shift":
                (nameBit, modBit) = (shiftBit, shiftBit)
            case "cmd", "command", "super", "meta", "logo", "win":
                (nameBit, modBit) = (superBit, superBit)
            case "mod", "primary":
                (nameBit, modBit) = (primaryNameBit, platform == .mac ? superBit : ctrlBit)
            default:
                (nameBit, modBit) = (0, 0)
            }

            if modBit != 0 {
                if key != nil || (named & nameBit) != 0 {
                    throw ShortcutError.invalidAccelerator(input)
                }
                named |= nameBit
                mods |= modBit
            } else {
                if key != nil {
                    throw ShortcutError.invalidAccelerator(input)
                }
                let normalized = normalizeKeyName(part)
                guard isKnownPhysicalKeyName(normalized) else {
                    throw ShortcutError.invalidAccelerator(input)
                }
                key = normalized
            }
        }

        guard let resolvedKey = key else {
            throw ShortcutError.invalidAccelerator(input)
        }
        return ParsedShortcut(mods: mods, keyName: resolvedKey)
    }

    private static func normalizeKeyName(_ part: String) -> String {
        switch part {
        case "esc": return "escape"
        case "return", "numpadenter": return "enter"
        case "spacebar": return "space"
        case "arrowleft": return "left"
        case "arrowright": return "right"
        case "arrowup": return "up"
        case "arrowdown": return "down"
        case "del": return "delete"
        case "ins": return "insert"
        case "pgup": return "pageup"
        case "pgdn": return "pagedown"
        case "print", "prtsc": return "printscreen"
        case "-": return "minus"
        case "=", "plus": return "equal"
        case ",": return "comma"
        case ".": return "period"
        case "/": return "slash"
        case ";": return "semicolon"
        case "'": return "quote"
        case "[": return "bracketleft"
        case "]": return "bracketright"
        case "\\": return "backslash"
        case "`": return "backquote"
        default:
            if part.hasPrefix("key"), part.count == 4, let c = part.last, c.isASCII, c.isLowercase {
                return String(c)
            }
            if part.hasPrefix("digit"), part.count == 6, let c = part.last, c.isASCII, c.isNumber {
                return String(c)
            }
            return part
        }
    }

    private static let physicalKeyPairs: [(PhysicalKeyCode, String)] = [
        (.keyA, "a"), (.keyB, "b"), (.keyC, "c"), (.keyD, "d"), (.keyE, "e"), (.keyF, "f"), (.keyG, "g"), (.keyH, "h"),
        (.keyI, "i"), (.keyJ, "j"), (.keyK, "k"), (.keyL, "l"), (.keyM, "m"), (.keyN, "n"), (.keyO, "o"), (.keyP, "p"),
        (.keyQ, "q"), (.keyR, "r"), (.keyS, "s"), (.keyT, "t"), (.keyU, "u"), (.keyV, "v"), (.keyW, "w"), (.keyX, "x"),
        (.keyY, "y"), (.keyZ, "z"),
        (.digit0, "0"), (.digit1, "1"), (.digit2, "2"), (.digit3, "3"), (.digit4, "4"),
        (.digit5, "5"), (.digit6, "6"), (.digit7, "7"), (.digit8, "8"), (.digit9, "9"),
        (.f1, "f1"), (.f2, "f2"), (.f3, "f3"), (.f4, "f4"), (.f5, "f5"), (.f6, "f6"), (.f7, "f7"), (.f8, "f8"),
        (.f9, "f9"), (.f10, "f10"), (.f11, "f11"), (.f12, "f12"), (.f13, "f13"), (.f14, "f14"), (.f15, "f15"), (.f16, "f16"),
        (.f17, "f17"), (.f18, "f18"), (.f19, "f19"), (.f20, "f20"), (.f21, "f21"), (.f22, "f22"), (.f23, "f23"), (.f24, "f24"),
        (.escape, "escape"), (.enter, "enter"), (.space, "space"), (.tab, "tab"), (.backspace, "backspace"), (.delete, "delete"), (.insert, "insert"),
        (.home, "home"), (.end, "end"), (.pageUp, "pageup"), (.pageDown, "pagedown"),
        (.arrowLeft, "left"), (.arrowRight, "right"), (.arrowUp, "up"), (.arrowDown, "down"),
        (.printScreen, "printscreen"),
        (.minus, "minus"), (.equal, "equal"), (.comma, "comma"), (.period, "period"), (.slash, "slash"),
        (.semicolon, "semicolon"), (.quote, "quote"), (.bracketLeft, "bracketleft"), (.bracketRight, "bracketright"),
        (.backslash, "backslash"), (.backquote, "backquote"),
    ]

    private static let physicalKeyByName: [String: PhysicalKeyCode] = Dictionary(
        uniqueKeysWithValues: physicalKeyPairs.map { ($0.1, $0.0) }
    )
    private static let nameByPhysicalKey: [PhysicalKeyCode: String] = Dictionary(
        uniqueKeysWithValues: physicalKeyPairs.map { ($0.0, $0.1) }
    )

    /// Builds a shortcut from a hardware key code and modifier flags (`shortcuts/keys.rs:28`).
    public static func fromPhysicalKey(
        _ key: PhysicalKeyCode,
        mods: Mods = .none,
        platform: KeyPlatform = .current
    ) throws -> ParsedShortcut {
        guard let name = nameByPhysicalKey[key] else {
            throw ShortcutError.invalidAccelerator("\(key)")
        }
        var bits: UInt8 = 0
        if mods.ctrl || (!platform.isMac && mods.cmd) { bits |= ctrlBit }
        if mods.alt { bits |= altBit }
        if mods.shift { bits |= shiftBit }
        if mods.logo || (platform.isMac && mods.cmd) { bits |= superBit }
        return ParsedShortcut(mods: bits, keyName: name)
    }

    /// The physical hardware key corresponding to this shortcut (`shortcuts/keys.rs:38`).
    public var physicalKey: PhysicalKeyCode? {
        Self.physicalKeyByName[keyName]
    }

    /// Modifiers represented as logical `Mods` (`shortcuts/keys.rs:50`).
    public func modifiers(on platform: KeyPlatform = .current) -> Mods {
        Mods(
            shift: (mods & Self.shiftBit) != 0,
            ctrl: (mods & Self.ctrlBit) != 0,
            alt: (mods & Self.altBit) != 0,
            cmd: (mods & (platform.isMac ? Self.superBit : Self.ctrlBit)) != 0,
            logo: (mods & Self.superBit) != 0
        )
    }

    /// Refuses bare shortcuts without ⌘/⌃/⌥ (or Ctrl/Alt/Super) unless F1–F24 (`shortcuts/keys.rs:43`).
    public func requireModifier(on platform: KeyPlatform = .current) throws {
        if hasBindingModifier { return }
        let names = platform.isMac ? "⌘, ⌃ or ⌥" : "Ctrl, Alt or Super"
        throw ShortcutError.invalidAccelerator("\(self) needs \(names)")
    }

    private static func isKnownPhysicalKeyName(_ name: String) -> Bool {
        physicalKeyByName[name] != nil
    }
}

public protocol ShortcutBackendDriver: AnyObject {
    func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError>
    func unregister(id: UInt32) -> Result<Void, ShortcutError>
}

public enum ShortcutBindingsState<Backend> {
    case virtual([UInt32: ParsedShortcut])
    case disconnected
    case connected(native: Backend, registrations: [UInt32: ParsedShortcut])

    public func find(_ shortcut: ParsedShortcut) -> UInt32? {
        switch self {
        case .virtual(let regs), .connected(_, let regs):
            return regs.first(where: { $0.value == shortcut })?.key
        case .disconnected:
            return nil
        }
    }
}

public enum ShortcutBindEvent<Backend> {
    case register(id: UInt32, shortcut: ParsedShortcut, claimed: Bool)
    case opened(native: Backend, id: UInt32, shortcut: ParsedShortcut)
    case bound(id: UInt32, shortcut: ParsedShortcut)
    case rejected(ShortcutError)
    case unregister(UInt32)
    case unbound(UInt32)
    case release
}

public enum ShortcutBindEffect<Backend> {
    case refuse(ShortcutError)
    case connect(id: UInt32, shortcut: ParsedShortcut)
    case bind(id: UInt32, shortcut: ParsedShortcut)
    case unbind(UInt32)
    case claim(id: UInt32, shortcut: ParsedShortcut)
    case disclaim(UInt32)
    case disclaimAll([UInt32: ParsedShortcut])
    case disconnect(Backend)
}

/// Pure shortcut-bindings state machine (`shortcuts/service/machine.rs:133`).
public func stepShortcutBindings<Backend>(
    _ state: inout ShortcutBindingsState<Backend>,
    event: ShortcutBindEvent<Backend>
) -> [ShortcutBindEffect<Backend>] {
    switch event {
    case .register(let id, let shortcut, let claimed):
        switch state {
        case .virtual(var regs):
            if regs.values.contains(shortcut) {
                return [.refuse(.alreadyInUse(owner: nil))]
            }
            regs[id] = shortcut
            state = .virtual(regs)
            return []
        case .disconnected:
            if claimed {
                return [.refuse(.alreadyInUse(owner: nil))]
            }
            return [.connect(id: id, shortcut: shortcut)]
        case .connected(let native, let regs):
            if claimed || regs.values.contains(shortcut) {
                return [.refuse(.alreadyInUse(owner: nil))]
            }
            _ = native
            return [.bind(id: id, shortcut: shortcut)]
        }

    case .opened(let native, let id, let shortcut):
        state = .connected(native: native, registrations: [:])
        return [.bind(id: id, shortcut: shortcut)]

    case .bound(let id, let shortcut):
        guard case .connected(let native, var regs) = state else { return [] }
        regs[id] = shortcut
        state = .connected(native: native, registrations: regs)
        return [.claim(id: id, shortcut: shortcut)]

    case .rejected(let error):
        var out: [ShortcutBindEffect<Backend>] = []
        if let disc = disconnectBindingsIfEmpty(&state) {
            out.append(disc)
        }
        out.append(.refuse(error))
        return out

    case .unregister(let id):
        switch state {
        case .virtual(var regs):
            if regs.removeValue(forKey: id) != nil {
                state = .virtual(regs)
                return []
            }
            return [.refuse(.unknownId("\(id)"))]
        case .connected(_, let regs) where regs[id] != nil:
            return [.unbind(id)]
        default:
            return [.refuse(.unknownId("\(id)"))]
        }

    case .unbound(let id):
        guard case .connected(let native, var regs) = state else { return [] }
        regs.removeValue(forKey: id)
        state = .connected(native: native, registrations: regs)
        var out: [ShortcutBindEffect<Backend>] = []
        if let disc = disconnectBindingsIfEmpty(&state) {
            out.append(disc)
        }
        out.append(.disclaim(id))
        return out

    case .release:
        switch state {
        case .virtual(var regs):
            regs.removeAll()
            state = .virtual(regs)
            return []
        case .disconnected:
            return []
        case .connected(let native, let regs):
            state = .disconnected
            return [.disconnect(native), .disclaimAll(regs)]
        }
    }
}

private func disconnectBindingsIfEmpty<Backend>(_ state: inout ShortcutBindingsState<Backend>) -> ShortcutBindEffect<Backend>? {
    guard case .connected(let native, let regs) = state, regs.isEmpty else { return nil }
    state = .disconnected
    return .disconnect(native)
}

/// Process-wide shortcut ownership registry so same-process engines reject duplicates with owner app title (`service.rs:377`).
public final class ShortcutProcessClaims: @unchecked Sendable {
    public static let shared = ShortcutProcessClaims()

    private let lock = NSLock()
    private var claims: [ParsedShortcut: (engineID: ObjectIdentifier, regID: UInt32, owner: String)] = [:]

    public init() {}

    public func owner(of shortcut: ParsedShortcut) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return claims[shortcut]?.owner
    }

    public func isClaimed(_ shortcut: ParsedShortcut) -> Bool {
        owner(of: shortcut) != nil
    }

    public func claim(shortcut: ParsedShortcut, engineID: ObjectIdentifier, regID: UInt32, owner: String) {
        lock.lock()
        claims[shortcut] = (engineID, regID, owner)
        lock.unlock()
    }

    public func disclaim(engineID: ObjectIdentifier, regID: UInt32) {
        lock.lock()
        claims = claims.filter { !($0.value.engineID == engineID && $0.value.regID == regID) }
        lock.unlock()
    }

    public func disclaimAll(engineID: ObjectIdentifier) {
        lock.lock()
        claims = claims.filter { $0.value.engineID != engineID }
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return claims.count
    }

    /// The registration ids on record for `shortcut` (the process claim list, filtered by chord).
    internal func claimedIDs(for shortcut: ParsedShortcut) -> [UInt32] {
        lock.lock()
        defer { lock.unlock() }
        return claims[shortcut].map { [$0.regID] } ?? []
    }
}

/// Coordinates `ShortcutBindingsState`, backend connect/bind/unbind, and process-wide claim names (`shortcuts/service.rs:377`).
public final class ShortcutEngine {
    public let title: String
    public var bindings: ShortcutBindingsState<any ShortcutBackendDriver>
    public let claims: ShortcutProcessClaims
    public var allowUnmodified: Bool
    private let connect: () -> Result<any ShortcutBackendDriver, ShortcutError>

    public init(
        title: String,
        bindings: ShortcutBindingsState<any ShortcutBackendDriver> = .disconnected,
        claims: ShortcutProcessClaims = .shared,
        allowUnmodified: Bool = false,
        connect: @escaping () -> Result<any ShortcutBackendDriver, ShortcutError> = { .failure(.rejectedByOS("unsupported")) }
    ) {
        self.title = title
        self.bindings = bindings
        self.claims = claims
        self.allowUnmodified = allowUnmodified
        self.connect = connect
    }

    deinit {
        release()
    }

    private var engineID: ObjectIdentifier { ObjectIdentifier(self) }

    public func owner(of shortcut: ParsedShortcut) -> String? {
        if let inProcess = claims.owner(of: shortcut) {
            return inProcess
        }
        if bindings.find(shortcut) != nil {
            return title
        }
        return nil
    }

    @discardableResult
    public func register(id: UInt32, shortcut: ParsedShortcut) -> Result<Void, ShortcutError> {
        if !allowUnmodified && !shortcut.hasBindingModifier {
            return .failure(.unmodifiedDisallowed)
        }
        let alreadyClaimed = claims.isClaimed(shortcut)
        let effects = stepShortcutBindings(&bindings, event: .register(id: id, shortcut: shortcut, claimed: alreadyClaimed))
        for effect in effects {
            switch effect {
            case .refuse(let err):
                if case .alreadyInUse = err {
                    return .failure(.alreadyInUse(owner: claims.owner(of: shortcut)))
                }
                return .failure(err)
            case .connect(let cid, let cs):
                switch connect() {
                case .success(let driver):
                    return applyBind(driver: driver, id: cid, shortcut: cs, fromOpened: true)
                case .failure(let err):
                    return .failure(err)
                }
            case .bind(let bid, let bs):
                if case .connected(let driver, _) = bindings {
                    return applyBind(driver: driver, id: bid, shortcut: bs, fromOpened: false)
                }
            default:
                break
            }
        }
        return .success(())
    }

    private func applyBind(
        driver: any ShortcutBackendDriver,
        id: UInt32,
        shortcut: ParsedShortcut,
        fromOpened: Bool
    ) -> Result<Void, ShortcutError> {
        if fromOpened {
            _ = stepShortcutBindings(&bindings, event: .opened(native: driver, id: id, shortcut: shortcut))
        }
        switch driver.register(id: id, shortcut: shortcut) {
        case .success:
            for eff in stepShortcutBindings(&bindings, event: .bound(id: id, shortcut: shortcut)) {
                if case .claim(let cid, let cs) = eff {
                    claims.claim(shortcut: cs, engineID: engineID, regID: cid, owner: title)
                }
            }
            return .success(())
        case .failure(let err):
            _ = stepShortcutBindings(&bindings, event: .rejected(err))
            return .failure(err)
        }
    }

    @discardableResult
    public func unregister(id: UInt32) -> Result<Void, ShortcutError> {
        let effects = stepShortcutBindings(&bindings, event: .unregister(id))
        for effect in effects {
            switch effect {
            case .refuse(let err):
                return .failure(err)
            case .unbind(let uid):
                guard case .connected(let driver, _) = bindings else { return .failure(.unknownId("\(uid)")) }
                switch driver.unregister(id: uid) {
                case .success:
                    for eff in stepShortcutBindings(&bindings, event: .unbound(uid)) {
                        if case .disclaim(let did) = eff {
                            claims.disclaim(engineID: engineID, regID: did)
                        }
                    }
                    return .success(())
                case .failure(let err):
                    return .failure(err)
                }
            default:
                break
            }
        }
        return .success(())
    }

    public func release() {
        let effects = stepShortcutBindings(&bindings, event: .release)
        for effect in effects {
            if case .disclaimAll = effect {
                claims.disclaimAll(engineID: engineID)
            }
        }
    }
}
