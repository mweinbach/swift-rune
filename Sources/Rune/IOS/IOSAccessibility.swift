import Foundation
import RuneMotion

// MARK: - iOS accessibility (`a11y/ios.rs`, upstream f64ce275d)
//
// Pure, cross-platform conversion from Rune's projected `AccessibilityNode` tree into UIKit-ready
// `IOSAccessibilityElement` descriptors for VoiceOver, Switch Control and Voice Control: semantic
// `IOSAccessibilityTraits`, clean labels / values / hints, Voice Control input labels, custom
// actions, increment / decrement, three-finger scroll routing, view-space frames with clipping,
// live-region announcements and focus / modal notification diffing. Everything here compiles and
// is unit tested on every host; the UIKit bridge lives in `IOSAccessibilityUIKit.swift`.

/// `UIAccessibilityScrollDirection` raw values (`UI_ACCESSIBILITY_SCROLL_DIRECTION_*`).
public enum IOSAccessibilityScrollDirection {
    /// Three-finger swipe right: reveals content to the left.
    public static let right = 1
    /// Three-finger swipe left: reveals content to the right.
    public static let left = 2
    /// Three-finger swipe up: reveals lower content.
    public static let up = 3
    /// Three-finger swipe down: reveals upper content.
    public static let down = 4
    /// Advance one page.
    public static let next = 5
    /// Retreat one page.
    public static let previous = 6
}

/// Portable mirror of UIKit's `UIAccessibilityTraits` (`IosTraits`). Each bit carries the same raw
/// value as the matching `UIAccessibilityTrait*` constant, so the UIKit bridge converts losslessly.
public struct IOSAccessibilityTraits: OptionSet, Sendable, Hashable, CustomStringConvertible {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }

    public static let none: IOSAccessibilityTraits = []
    public static let button = IOSAccessibilityTraits(rawValue: 0x1)
    public static let link = IOSAccessibilityTraits(rawValue: 0x2)
    public static let image = IOSAccessibilityTraits(rawValue: 0x4)
    public static let selected = IOSAccessibilityTraits(rawValue: 0x8)
    public static let staticText = IOSAccessibilityTraits(rawValue: 0x40)
    public static let notEnabled = IOSAccessibilityTraits(rawValue: 0x100)
    public static let updatesFrequently = IOSAccessibilityTraits(rawValue: 0x200)
    public static let searchField = IOSAccessibilityTraits(rawValue: 0x400)
    public static let adjustable = IOSAccessibilityTraits(rawValue: 0x1000)
    public static let allowsDirectInteraction = IOSAccessibilityTraits(rawValue: 0x2000)
    public static let tabBar = IOSAccessibilityTraits(rawValue: 0x8000)
    public static let header = IOSAccessibilityTraits(rawValue: 0x10000)

    public var description: String {
        let names: [(IOSAccessibilityTraits, String)] = [
            (.button, "button"), (.link, "link"), (.image, "image"), (.selected, "selected"),
            (.staticText, "staticText"), (.notEnabled, "notEnabled"), (.updatesFrequently, "updatesFrequently"),
            (.searchField, "searchField"), (.adjustable, "adjustable"),
            (.allowsDirectInteraction, "allowsDirectInteraction"), (.tabBar, "tabBar"), (.header, "header"),
        ]
        let parts = names.filter { contains($0.0) }.map(\.1)
        return parts.isEmpty ? "none" : parts.joined(separator: "|")
    }
}

/// Element frame in the host view's logical point space (`IosFrame`,
/// `accessibilityFrameInContainerSpace`).
public struct IOSAccessibilityFrame: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    /// Non-finite origins collapse to zero, non-finite or negative sizes to empty.
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x.isFinite ? x : 0
        self.y = y.isFinite ? y : 0
        self.width = width.isFinite && width > 0 ? width : 0
        self.height = height.isFinite && height > 0 ? height : 0
    }

    public init(_ rect: MotionRect) {
        self.init(x: Double(rect.x), y: Double(rect.y), width: Double(rect.width), height: Double(rect.height))
    }

    public static let zero = IOSAccessibilityFrame(x: 0, y: 0, width: 0, height: 0)

    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    /// The intersection of `self` and `other`, or an empty frame when disjoint.
    public func intersect(_ other: IOSAccessibilityFrame) -> IOSAccessibilityFrame {
        let x0 = max(x, other.x)
        let y0 = max(y, other.y)
        let x1 = min(x + width, other.x + other.width)
        let y1 = min(y + height, other.y + other.height)
        return IOSAccessibilityFrame(x: x0, y: y0, width: max(x1 - x0, 0), height: max(y1 - y0, 0))
    }

    /// Translates this view-local frame into screen points given the view's origin on screen.
    public func toScreenRect(viewOrigin: (x: Double, y: Double)) -> IOSAccessibilityFrame {
        let ox = viewOrigin.x.isFinite ? viewOrigin.x : 0
        let oy = viewOrigin.y.isFinite ? viewOrigin.y : 0
        return IOSAccessibilityFrame(x: x + ox, y: y + oy, width: width, height: height)
    }
}

/// One VoiceOver Actions-rotor / Switch Control custom action (`IosCustomAction`).
public struct IOSAccessibilityCustomAction: Sendable, Equatable, Hashable {
    public var id: Int32
    public var name: String
    public init(id: Int32, name: String) {
        self.id = id
        self.name = name
    }
}

/// Flattened, UIKit-ready descriptor for one `UIAccessibilityElement` inside the host view (`IosElement`).
public struct IOSAccessibilityElement: Sendable, Equatable {
    /// Canonical runtime target (`runtimePath`, falling back to the node id).
    public var nodeID: String
    public var role: ElementRole
    /// Stable identifier (author key / Rune element id) for Accessibility Inspector and UI tests.
    public var identifier: String?
    /// Primary spoken label (`accessibilityLabel`), kept clean for Voice Control matching.
    public var label: String?
    /// Current state / value (`accessibilityValue`).
    public var value: String?
    /// Secondary help / description (`accessibilityHint`).
    public var hint: String?
    /// Speakable names for Voice Control (`accessibilityUserInputLabels`).
    public var userInputLabels: [String]
    /// Semantic UIKit traits (`accessibilityTraits`).
    public var traits: IOSAccessibilityTraits
    /// Logical point frame relative to the host view (`accessibilityFrameInContainerSpace`).
    public var frame: IOSAccessibilityFrame
    /// Whether `accessibilityActivate` dispatches an action on this element.
    public var activatable: Bool
    /// Whether `accessibilityIncrement` / `accessibilityDecrement` are supported.
    public var adjustable: Bool
    /// Custom actions exposed to VoiceOver's Actions rotor and Switch Control.
    public var customActions: [IOSAccessibilityCustomAction]
    /// A separate semantic action so authored custom identifiers never collide with it.
    public var showsContextMenu: Bool = false
    /// Nearest enclosing scrollable container, for three-finger `accessibilityScroll:`.
    public var scrollContainer: String?
    /// Supported scroll axes of `scrollContainer`.
    public var scrollAxes: (vertical: Bool, horizontal: Bool)
    /// Whether this element sits inside an active modal dialog.
    public var inModal: Bool
    /// Whether this element currently holds Rune focus.
    public var focused: Bool

    public static func == (a: Self, b: Self) -> Bool {
        func equal(_ x: String?, _ y: String?) -> Bool {
            switch (x, y) {
            case (nil, nil): true
            case let (x?, y?): TextUTF8Key.equalBytes(x, y)
            default: false
            }
        }
        return TextUTF8Key.equalBytes(a.nodeID, b.nodeID) && a.role == b.role &&
            equal(a.identifier, b.identifier) && equal(a.label, b.label) &&
            equal(a.value, b.value) && equal(a.hint, b.hint) &&
            a.userInputLabels.elementsEqual(b.userInputLabels, by: TextUTF8Key.equalBytes) &&
            a.traits == b.traits && a.frame == b.frame && a.activatable == b.activatable &&
            a.adjustable == b.adjustable && a.customActions == b.customActions && a.showsContextMenu == b.showsContextMenu &&
            equal(a.scrollContainer, b.scrollContainer) && a.scrollAxes == b.scrollAxes &&
            a.inModal == b.inModal && a.focused == b.focused
    }
}

/// `UIAccessibilityPostNotification` event emitted after applying a tree update (`IosNotification`).
public enum IOSAccessibilityNotification: Sendable, Equatable {
    /// `UIAccessibilityAnnouncementNotification` (`Tx.announce` or live regions).
    case announcement(String)
    /// `UIAccessibilityLayoutChangedNotification`, optionally moving focus.
    case layoutChanged(focus: String?)
    /// `UIAccessibilityScreenChangedNotification` (modal open / close), optionally moving focus.
    case screenChanged(focus: String?)
}

/// Result of applying one tree snapshot to `IOSAccessibilityTreeState` (`IosUpdateOutcome`).
public struct IOSAccessibilityUpdateOutcome: Sendable, Equatable {
    /// True when the exported element list changed and UIKit's cached array must rebuild.
    public var changed = false
    /// Ordered notifications to post after the host releases its own state.
    public var notifications: [IOSAccessibilityNotification] = []
    public init(changed: Bool = false, notifications: [IOSAccessibilityNotification] = []) {
        self.changed = changed
        self.notifications = notifications
    }
}

/// Outcome of a frame, immediate-query or wake sync turn on `IOSAccessibilityAdapter` (`IosSyncOutcome`).
public struct IOSAccessibilitySyncOutcome: Sendable, Equatable {
    public var changed = false
    public var notifications: [IOSAccessibilityNotification] = []
    /// Delayed scroll-throttle flush to schedule on the main queue (`attempt`, seconds).
    public var wakeAfter: (attempt: AttemptToken, delay: Double)?
    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.changed == b.changed && a.notifications == b.notifications &&
            a.wakeAfter?.attempt == b.wakeAfter?.attempt && a.wakeAfter?.delay == b.wakeAfter?.delay
    }
}

/// Page-scroll direction of an AccessKit scroll action (`Action::Scroll{Up,Down,Left,Right}`).
public enum IOSAccessibilityScrollAction: String, Sendable, Equatable {
    case scrollUp, scrollDown, scrollLeft, scrollRight

    /// Upstream `A11yAct::Scroll { x, y }` unit vector (positive y reveals lower content).
    public var unit: (x: Int, y: Int) {
        switch self {
        case .scrollUp: return (0, -1)
        case .scrollDown: return (0, 1)
        case .scrollLeft: return (-1, 0)
        case .scrollRight: return (1, 0)
        }
    }
}

/// Action an iOS assistive client asks of one element (`accesskit::ActionRequest` subset).
public enum IOSAccessibilityRequestAction: Sendable, Equatable {
    case press
    case expand
    case collapse
    case focus
    case increment
    case decrement
    case scrollIntoView
    case showContextMenu
    case customAction(Int32)
    /// Page scroll of a scroll container (`ActionData::ScrollUnit(ScrollUnit::Page)`).
    case scrollPage(IOSAccessibilityScrollAction)
}

/// One synthesized request: the runtime target plus what to do there.
public struct IOSAccessibilityRequest: Sendable, Equatable {
    public var target: String
    public var action: IOSAccessibilityRequestAction
    public init(target: String, action: IOSAccessibilityRequestAction) {
        self.target = target
        self.action = action
    }
}

/// Maps `UIAccessibilityScrollDirection` to Rune's scroll action (`scroll_direction_to_action`).
///
/// A three-finger swipe **up** reveals content further **down** (`.scrollDown`), swipe **down**
/// reveals content further **up**, swipe **left** reveals content to the **right**, swipe
/// **right** reveals content to the **left**. Next / previous prefer the vertical axis.
public func iosScrollDirectionToAction(_ rawDirection: Int, canScrollY: Bool, canScrollX: Bool) -> IOSAccessibilityScrollAction? {
    switch rawDirection {
    case IOSAccessibilityScrollDirection.up where canScrollY: return .scrollDown
    case IOSAccessibilityScrollDirection.down where canScrollY: return .scrollUp
    case IOSAccessibilityScrollDirection.left where canScrollX: return .scrollRight
    case IOSAccessibilityScrollDirection.right where canScrollX: return .scrollLeft
    case IOSAccessibilityScrollDirection.next:
        return canScrollY ? .scrollDown : (canScrollX ? .scrollRight : nil)
    case IOSAccessibilityScrollDirection.previous:
        return canScrollY ? .scrollUp : (canScrollX ? .scrollLeft : nil)
    default: return nil
    }
}

// MARK: - Role classification

/// AccessKit roles the iOS projection distinguishes, recovered from `ElementRole` plus
/// `roleNameOverride` (Swift folds some AccessKit roles into overrides).
internal enum IOSAKRole: Equatable {
    case window, genericContainer, group, scrollView, label, paragraph, listMarker
    case button, defaultButton, checkBox, switchControl, radioButton, tab, listBoxOption
    case menuItem, menuItemCheckBox, menuItemRadio, comboBox, editableComboBox, colorWell
    case link, image, canvas, svgRoot, figure, heading, columnHeader, rowHeader
    case textInput, multilineTextInput, searchInput, passwordInput, emailInput, numberInput
    case phoneNumberInput, urlInput, slider, spinButton, scrollBar, terminal
    case progressIndicator, meter, timer, tabList
    case code, note, blockquote, tooltip, status, alert, log
    case listItem, treeItem, row, cell, gridCell, article
    case dialog, alertDialog
    case other

    init(_ node: AccessibilityNode) {
        if let override = node.roleNameOverride?.lowercased() {
            switch override {
            case "log": self = .log; return
            case "note": self = .note; return
            case "timer": self = .timer; return
            case "meter": self = .meter; return
            case "color-well", "colorwell": self = .colorWell; return
            case "editable-combo-box": self = .editableComboBox; return
            case "scroll-bar", "scrollbar": self = .scrollBar; return
            case "canvas": self = .canvas; return
            case "svg-root": self = .svgRoot; return
            case "paragraph": self = .paragraph; return
            case "default-button": self = .defaultButton; return
            case "list-marker": self = .listMarker; return
            case "email-input": self = .emailInput; return
            case "number-input": self = .numberInput; return
            case "phone-number-input": self = .phoneNumberInput; return
            case "url-input": self = .urlInput; return
            case "window": self = .window; return
            default: break
            }
        }
        switch node.role {
        case .presentation: self = .genericContainer
        case .group: self = .group
        case .scrollView: self = .scrollView
        case .text, .mark: self = .label
        case .button: self = .button
        case .checkbox: self = .checkBox
        case .switchControl: self = .switchControl
        case .radio: self = .radioButton
        case .tab: self = .tab
        case .textInput: self = .textInput
        case .slider: self = .slider
        case .progress: self = .progressIndicator
        case .listItem: self = .listItem
        case .heading: self = .heading
        case .dialog: self = .dialog
        case .alertDialog: self = .alertDialog
        case .menuItem: self = .menuItem
        case .image, .icon: self = .image
        case .figure: self = .figure
        case .combobox: self = .comboBox
        case .option: self = .listBoxOption
        case .treeItem: self = .treeItem
        case .row: self = .row
        case .gridCell: self = .gridCell
        case .cell: self = .cell
        case .rowHeader: self = .rowHeader
        case .columnHeader: self = .columnHeader
        case .tabList: self = .tabList
        case .tooltip: self = .tooltip
        case .alert: self = .alert
        case .link: self = .link
        case .status: self = .status
        case .menuItemCheckbox: self = .menuItemCheckBox
        case .menuItemRadio: self = .menuItemRadio
        case .passwordInput: self = .passwordInput
        case .multilineTextInput: self = .multilineTextInput
        case .code: self = .code
        case .note: self = .note
        case .blockquote: self = .blockquote
        case .searchbox: self = .searchInput
        case .spinbutton: self = .spinButton
        case .article: self = .article
        case .window: self = .window
        case .canvas: self = .canvas
        case .meter: self = .meter
        case .timer: self = .timer
        case .document, .rowGroup, .tabPanel: self = .group
        case .terminal: self = .terminal
        case .menuBar, .menu, .separator, .listbox, .tree, .grid, .treeGrid, .radiogroup, .region, .main,
             .navigation, .banner, .complementary, .form, .search, .contentInfo, .toolbar, .splitter, .list,
             .descriptionList, .term, .definition, .table:
            self = .other
        }
    }

    var isTextInput: Bool {
        switch self {
        case .textInput, .multilineTextInput, .searchInput, .emailInput, .numberInput, .passwordInput,
             .phoneNumberInput, .urlInput, .editableComboBox:
            return true
        default: return false
        }
    }

    /// `roles::leaf_control`: controls a reader hears as one thing.
    var isLeafControl: Bool {
        switch self {
        case .button, .defaultButton, .checkBox, .switchControl, .radioButton, .link, .tab, .listBoxOption,
             .menuItem, .menuItemCheckBox, .menuItemRadio:
            return true
        default: return false
        }
    }

    var isAtomicControl: Bool {
        if isLeafControl || isTextInput { return true }
        switch self {
        case .slider, .spinButton, .scrollBar, .comboBox, .colorWell, .terminal: return true
        default: return false
        }
    }

    var isItemOrTextContainer: Bool {
        switch self {
        case .listItem, .treeItem, .row, .cell, .gridCell, .columnHeader, .rowHeader, .paragraph, .article: return true
        default: return false
        }
    }

    var isStatusOrMeter: Bool {
        switch self {
        case .status, .alert, .tooltip, .progressIndicator, .meter, .timer, .log, .note, .code, .blockquote: return true
        default: return false
        }
    }

    /// Roles `resolve_label` names from descendant text (`named_from_content` / `named_by_accesskit` + extras).
    var namedFromContent: Bool {
        switch self {
        case .button, .defaultButton, .checkBox, .switchControl, .radioButton, .link, .tab, .listBoxOption,
             .listItem, .treeItem, .menuItem, .menuItemCheckBox, .menuItemRadio, .row, .gridCell, .cell,
             .columnHeader, .rowHeader, .tooltip, .status, .alert, .heading, .paragraph, .article, .note,
             .code, .blockquote:
            return true
        default: return false
        }
    }
}

// MARK: - Node predicates (`a11y/ios.rs` helpers over `AccessibilityNode`)

internal extension AccessibilityNode {
    var iosRole: IOSAKRole { IOSAKRole(self) }
    /// Canonical runtime target of this node.
    var iosTarget: String { runtimePath ?? id }
    var iosDisabled: Bool { isDisabled || isAriaDisabled }
    var iosSupportsPress: Bool { actions.contains(.press) }
    var iosSupportsFocus: Bool { actions.contains(.focus) }
    var iosSupportsStep: Bool { actions.contains(.increment) || actions.contains(.decrement) }
    var iosSupportsCustomAction: Bool { !customActions.isEmpty || actions.contains(.showContextMenu) }
    var iosScrollAxes: (vertical: Bool, horizontal: Bool) {
        let extras = extraActions
        return (extras.contains("scroll-up") || extras.contains("scroll-down"),
                extras.contains("scroll-left") || extras.contains("scroll-right"))
    }

    func iosSupports(_ scroll: IOSAccessibilityScrollAction) -> Bool {
        switch scroll {
        case .scrollUp: return extraActions.contains("scroll-up")
        case .scrollDown: return extraActions.contains("scroll-down")
        case .scrollLeft: return extraActions.contains("scroll-left")
        case .scrollRight: return extraActions.contains("scroll-right")
        }
    }

    /// `is_scroll_container`.
    var iosIsScrollContainer: Bool {
        let axes = iosScrollAxes
        return role == .scrollView || axes.vertical || axes.horizontal
    }

    /// `supports_activate`.
    var iosSupportsActivate: Bool {
        iosSupportsPress || actions.contains(.expand) || actions.contains(.collapse) ||
            (iosRole.isTextInput && iosSupportsFocus)
    }

    /// `is_node_actionable`.
    func iosIsActionable(focused: Bool) -> Bool {
        if role == .scrollView { return false }
        return iosSupportsPress || iosSupportsFocus || iosSupportsStep || iosSupportsCustomAction ||
            actions.contains(.expand) || actions.contains(.collapse) || iosRole.isTextInput || focused
    }

    /// `is_modal() && role in {Dialog, AlertDialog}`.
    var iosIsModalDialog: Bool { isModal && (role == .dialog || role == .alertDialog) }
}

@inline(__always)
internal func iosNonBlank(_ s: String?) -> Bool {
    guard let s else { return false }
    return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
}

/// `clean_announcement`: strips Rune's alternating zero-width-space suffix and trims.
internal func iosCleanAnnouncement(_ raw: String) -> String {
    raw.replacingOccurrences(of: "\u{200B}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// `format_number`: integers without a fraction, otherwise up to two trimmed decimals.
internal func iosFormatNumber(_ value: Double) -> String {
    if abs(value - value.rounded()) < 1e-6 {
        return String(Int64(value.rounded()))
    }
    var s = String(format: "%.2f", value)
    while s.hasSuffix("0") { s.removeLast() }
    if s.hasSuffix(".") { s.removeLast() }
    return s
}

/// Maps a node's role and states to semantic traits (`traits_for_node`).
public func iosTraits(for node: AccessibilityNode) -> IOSAccessibilityTraits {
    let role = node.iosRole
    var traits: IOSAccessibilityTraits
    switch role {
    case .button, .defaultButton, .checkBox, .switchControl, .radioButton, .tab, .listBoxOption, .menuItem,
         .menuItemCheckBox, .menuItemRadio, .comboBox, .colorWell:
        traits = .button
    case .link: traits = .link
    case .image, .canvas, .svgRoot, .figure: traits = .image
    case .heading, .columnHeader, .rowHeader: traits = .header
    case .searchInput: traits = .searchField
    case .tabList: traits = .tabBar
    case .progressIndicator, .meter, .timer: traits = [.staticText, .updatesFrequently]
    case .label, .code, .note, .paragraph, .blockquote, .tooltip, .status, .alert, .log: traits = .staticText
    case .terminal: traits = .allowsDirectInteraction
    case .listItem, .treeItem, .row, .cell, .gridCell:
        traits = node.iosSupportsPress ? .button : .none
    default:
        traits = node.iosSupportsPress && !role.isTextInput ? .button : .none
    }
    let disabled = node.iosDisabled
    if disabled { traits.insert(.notEnabled) }
    if !disabled && node.iosSupportsStep { traits.insert(.adjustable) }
    if node.isSelected || node.selectedState == true || node.current != nil ||
        (node.toggled == .trueState && role != .switchControl) {
        traits.insert(.selected)
    }
    if node.isBusy { traits.insert(.updatesFrequently) }
    return traits
}

/// `resolve_value`: the spoken state of `node`, never a secure field's text.
internal func iosResolveValue(_ node: AccessibilityNode, label: String?) -> String? {
    let role = node.iosRole
    if role == .passwordInput || node.isSecure { return nil }
    if role == .label {
        if iosNonBlank(node.label), let v = node.value, iosNonBlank(v), v != label { return v }
        return nil
    }
    // Toggle roles speak their state words; Swift may mirror the toggle into a raw "true"/"false".
    let rawToggleWord = node.toggled != nil && ["true", "false", "mixed"].contains(node.value ?? "")
    if let v = node.value, !v.isEmpty, !rawToggleWord, role.isTextInput || v != label {
        return v
    }
    if let toggled = node.toggled {
        let word: String?
        switch (role, toggled) {
        case (.checkBox, .trueState), (.menuItemCheckBox, .trueState): word = "checked"
        case (.checkBox, .falseState), (.menuItemCheckBox, .falseState): word = "unchecked"
        case (.checkBox, .mixed), (.menuItemCheckBox, .mixed): word = "mixed"
        case (.switchControl, .trueState), (.button, .trueState), (.defaultButton, .trueState): word = "on"
        case (.switchControl, .falseState), (.button, .falseState), (.defaultButton, .falseState): word = "off"
        case (.switchControl, .mixed), (.button, .mixed), (.defaultButton, .mixed): word = "mixed"
        default: word = nil
        }
        if let word { return word }
    }
    if let range = node.nativeRange {
        if role == .progressIndicator || role == .meter, range.max > range.min {
            let pct = Int64((((range.value - range.min) / (range.max - range.min)) * 100).clamped(0, 100).rounded())
            return "\(pct)%"
        }
        return iosFormatNumber(range.value)
    }
    if let expanded = node.isExpanded {
        return expanded ? "expanded" : "collapsed"
    }
    return nil
}

/// `resolve_hint`: description, then placeholder (only without a value), then role description.
internal func iosResolveHint(_ node: AccessibilityNode, label: String?, value: String?) -> String? {
    var parts: [String] = []
    func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
    if let desc = trimmed(node.help), desc != label { parts.append(desc) }
    if value == nil, let ph = trimmed(node.placeholder), ph != label, !parts.contains(ph) { parts.append(ph) }
    if let rd = trimmed(node.roleDescription), rd != label, !parts.contains(rd) { parts.append(rd) }
    return parts.isEmpty ? nil : parts.joined(separator: ". ")
}

private extension Double {
    func clamped(_ lo: Double, _ hi: Double) -> Double { Swift.min(Swift.max(self, lo), hi) }
}
