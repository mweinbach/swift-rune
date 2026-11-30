import Foundation
import RuneMotion

/// Android virtual IDs survive reordering and are retired when the element unmounts.
final class AndroidSemanticTree {
    struct Node: Encodable, Equatable {
        let id: Int32
        let parent: Int32
        let role, name: String
        let value, help: String?
        let rect: [Int32]
        let focused, focusable, disabled, selected, secure, readOnly: Bool
        let checked: String?
        let range: A11yRange?
        let selection: [Int]?
        let liveRegion: LiveRegionPoliteness?
        let actions: [AccessibilityAction]
        let busy: Bool
        let invalid: Bool
        let expanded: Bool?
        let heading: Bool
        let screenReaderFocusable: Bool
    }

    private var ids: [AccessibilityIdentity: Int32] = [:]
    private var nextID: Int32 = 1
    private(set) var targets: [Int32: String] = [:]

    func project(_ root: AccessibilityNode, viewport: MotionRect, scale: Float) -> [Node] {
        var updated: [AccessibilityIdentity: Int32] = [:]
        var paths: [Int32: String] = [:]
        var result: [Node] = []
        func pixel(_ point: Float) -> Int32 {
            let value = (Double(point) * Double(scale)).rounded()
            return value.isFinite ? Int32(min(Double(Int32.max), max(Double(Int32.min), value))) : 0
        }
        func add(_ node: AccessibilityNode, identity: AccessibilityIdentity, parent: Int32, clip: MotionRect, inGroup: Bool) {
            let id: Int32
            if let existing = ids[identity] { id = existing }
            else {
                guard nextID < Int32.max else { return }
                id = nextID
                nextID += 1
            }
            updated[identity] = id
            paths[id] = node.runtimePath ?? node.id
            let rect = MotionRect(left: max(clip.left, node.frame.left), top: max(clip.top, node.frame.top),
                                  right: min(clip.right, node.frame.right), bottom: min(clip.bottom, node.frame.bottom))
            let checked = node.toggled?.rawValue ?? ([ElementRole.checkbox, .switchControl, .radio, .menuItemCheckbox, .menuItemRadio].contains(node.role)
                ? (node.value == "mixed" ? "mixed" : (node.value == "true" || node.isSelected ? "true" : "false")) : nil)
            var selection: [Int]?
            if !node.isSecure, [.textInput, .multilineTextInput, .searchbox].contains(node.role), let value = node.value,
               let range = node.textSelection, range.count == 4 {
                selection = [range[1], range[3]].map { ImeUTF16Bridge.utf16Offset(in: value, fromUTF8Offset: $0) }
            }
            let a11yRole = AndroidA11yRole(elementRole: node.role)
            let isRootNode = parent == -1
            let resolvedName = AccessibilityDump.resolvedName(for: node) ?? ""
            let isActionable = node.isFocusable
                || node.actions.contains(.press)
                || node.actions.contains(.increment)
                || node.actions.contains(.decrement)
                || AndroidA11yTreeIndex.isTextInput(a11yRole)
            let isHeading = a11yRole == .heading
            let hasSpoken = !resolvedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || (!node.isSecure && !(node.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let srf: Bool
            if isRootNode || a11yRole == .window {
                srf = false
            } else if AndroidA11yTreeIndex.isGroupingRole(a11yRole) {
                srf = !isActionable && (hasSpoken || !node.children.isEmpty)
            } else if a11yRole == .label {
                srf = !inGroup && !isActionable && hasSpoken
            } else if a11yRole == .image {
                srf = !inGroup && !isActionable && node.children.isEmpty && hasSpoken
            } else {
                srf = false
            }
            result.append(Node(id: id, parent: parent, role: node.role.rawValue,
                               name: resolvedName, value: node.isSecure ? nil : node.value,
                               help: node.help ?? node.placeholder, rect: [pixel(rect.left), pixel(rect.top), pixel(rect.right), pixel(rect.bottom)],
                               focused: node.isFocused, focusable: node.isFocusable, disabled: node.isDisabled,
                               selected: node.isSelected, secure: node.isSecure, readOnly: node.isReadOnly,
                               checked: checked, range: node.range, selection: selection,
                               liveRegion: node.liveRegion, actions: node.actions,
                               busy: node.isBusy, invalid: node.isInvalid, expanded: node.isExpanded,
                               heading: isHeading, screenReaderFocusable: srf))
            let childInGroup: Bool
            if isRootNode || AndroidA11yTreeIndex.resetsGroupingScope(a11yRole) {
                childInGroup = false
            } else if AndroidA11yTreeIndex.isGroupingRole(a11yRole) || AndroidA11yTreeIndex.isLeafControl(a11yRole) {
                childInGroup = true
            } else {
                childInGroup = inGroup
            }
            var occurrences: [String: Int] = [:]
            for child in node.children {
                add(child, identity: AccessibilityIdentity(child, parent: identity, occurrences: &occurrences),
                    parent: id, clip: node.clipsChildren ? rect : clip, inGroup: childInGroup)
            }
        }
        var occurrences: [String: Int] = [:]
        add(root, identity: AccessibilityIdentity(root, parent: nil, occurrences: &occurrences), parent: -1, clip: viewport, inGroup: false)
        ids = updated
        targets = paths
        return result
    }
}

extension TextEdit {
    /// Android deletes on either side of the selection and preserves that selection. Keep secure
    /// model bytes in Swift while respecting Android's two distinct definitions of a character.
    mutating func deleteAndroidSurrounding(before: Int, after: Int, codePoints: Bool) {
        guard before >= 0, after >= 0 else { return }
        let original = text
        let selected = selectedUTF8Range
        let left = original.utf8.index(original.utf8.startIndex, offsetBy: selected.lowerBound)
        let right = original.utf8.index(original.utf8.startIndex, offsetBy: selected.upperBound)
        let from: Int, to: Int
        if codePoints {
            let units = original.unicodeScalars
            let lower = units.index(left, offsetBy: -before, limitedBy: units.startIndex) ?? units.startIndex
            let upper = units.index(right, offsetBy: after, limitedBy: units.endIndex) ?? units.endIndex
            from = original.utf8.distance(from: original.startIndex, to: lower)
            to = original.utf8.distance(from: original.startIndex, to: upper)
        } else {
            let units = original.utf16
            let lower = units.distance(from: units.startIndex, to: left)
            let upper = units.distance(from: units.startIndex, to: right)
            from = ImeUTF16Bridge.utf8Offset(in: original, fromUTF16Offset: lower - min(before, lower))
            let end = upper + min(after, units.count - upper)
            var boundary = units.index(units.startIndex, offsetBy: end)
            if boundary.samePosition(in: original.unicodeScalars) == nil { units.formIndex(after: &boundary) }
            to = original.utf8.distance(from: original.startIndex, to: boundary)
        }
        guard from != selected.lowerBound || to != selected.upperBound else { return }
        let reversed = anchor > cursor
        let preserved = String(original[left..<right])
        setSelectionRaw(anchor: from, cursor: to)
        insert(preserved)
        let end = from + preserved.utf8.count
        setSelectionRaw(anchor: reversed ? end : from, cursor: reversed ? from : end)
    }
}

#if os(Android)
import CRuneAndroid

@MainActor
private final class AndroidSemanticActions {
    var perform: ((String, Int32, Data) -> Bool)?
}

@MainActor
final class AndroidSemanticBridge<State> {
    // Android IMEs address the full document in UTF-16. Passwords publish no model context.
    private struct Mirror: Encodable, Equatable {
        let key, text: String
        let secure: Bool
        let anchor, focus: Int
        static func == (a: Self, b: Self) -> Bool {
            a.key == b.key && a.secure == b.secure && a.anchor == b.anchor && a.focus == b.focus
                && a.text.utf8.elementsEqual(b.text.utf8)
        }
    }
    private struct Field: Encodable, Equatable {
        var mirror: Mirror?
        var multiline = false
    }
    private struct Snapshot: Encodable, Equatable {
        let nodes: [AndroidSemanticTree.Node]
        let announcement: String?
        let announcementCount: UInt32
    }
    private struct Edit: Decodable {
        var key: String?
        var text: String?
        var expected: String?
        var base: Int?
        var anchor: Int?
        var focus: Int?
        var number: Double?
        var before, after: Int?
        var points: Bool?
    }

    private let runtime: Runtime<State>
    private let receiver = AndroidSemanticActions()
    private let tree = AndroidSemanticTree()
    private var peer: OpaquePointer?
    private var previousTree: Snapshot?
    private var previousField: Field?
    private var wasObserved = false

    init(activity: UnsafeMutableRawPointer, runtime: Runtime<State>) {
        self.runtime = runtime
        receiver.perform = { [weak self] in self?.perform($0, id: $1, data: $2) ?? false }
        peer = rune_android_semantics_open(activity, Unmanaged.passUnretained(receiver).toOpaque()) { box, name, id, bytes, size in
            guard let box, let name else { return 0 }
            let owner = Unmanaged<AndroidSemanticActions>.fromOpaque(box).takeUnretainedValue()
            let data = bytes.map { Data(bytes: $0, count: Int(size)) } ?? Data()
            return MainActor.assumeIsolated { owner.perform?(String(cString: name), id, data) == true ? 1 : 0 }
        }
    }

    var isAttached: Bool { peer != nil }

    func close() {
        rune_android_semantics_close(peer)
        peer = nil
    }

    private func publish<T: Encodable>(_ value: T, tree: Bool) {
        guard let bytes = try? JSONEncoder().encode(value), let count = Int32(exactly: bytes.count) else { return }
        bytes.withUnsafeBytes { raw in rune_android_semantics_publish(peer, tree ? 1 : 0, raw.bindMemory(to: UInt8.self).baseAddress, count) }
    }

    private func field() -> Field {
        guard let key = runtime.focusedPath, let el = runtime.focusedInputElement(at: key), el.hasEditAccess,
              let lens = el.handlers.editLens else { return Field() }
        let edit = lens.get(runtime.state)
        let secure = el.isSecure || edit.isSecure
        let mirror = Mirror(key: key, text: secure ? "" : edit.text, secure: secure,
                            anchor: secure ? 0 : ImeUTF16Bridge.utf16Offset(in: edit.text, fromUTF8Offset: edit.anchor),
                            focus: secure ? 0 : ImeUTF16Bridge.utf16Offset(in: edit.text, fromUTF8Offset: edit.cursor))
        return Field(mirror: mirror, multiline: edit.multiline)
    }

    func refresh() {
        guard peer != nil else { return }
        let field = field()
        if field != previousField {
            previousField = field
            publish(field, tree: false)
        }
        let observed = rune_android_semantics_reader(peer) != 0
        defer { wasObserved = observed }
        guard observed else { previousTree = nil; return }
        let root = runtime.nativeAccessibilitySnapshot()
        let nodes = tree.project(root, viewport: .fromXYWH(0, 0, runtime.viewport.x, runtime.viewport.y), scale: runtime.pixelScale)
        let announcement = runtime.a11yAnnouncement
        let snapshot = Snapshot(nodes: nodes, announcement: announcement.spokenText, announcementCount: announcement.count)
        if !wasObserved || previousTree != snapshot {
            previousTree = snapshot
            publish(snapshot, tree: true)
        }
    }

    private func perform(_ operation: String, id: Int32, data: Data) -> Bool {
        if operation == "refresh" {
            previousField = nil
            refresh()
            return true
        }
        guard let edit = data.isEmpty ? Edit() : try? JSONDecoder().decode(Edit.self, from: data) else { return false }
        let t = runtime.currentTime
        defer { runtime.waker.wake() }
        if let target = tree.targets[id] {
            if let action = AccessibilityAction(rawValue: operation) {
                let value = edit.number.map(AccessibilityActionValue.number) ?? edit.text.map(AccessibilityActionValue.text)
                return runtime.accessibilityAction(target, action, value: value, at: t)
            }
            if operation == "selectText", let el = runtime.a11yTargetIndex(target).map({ runtime.flatNodes[$0].el }),
               el.hasEditAccess, let value = el.handlers.editLens?.get(runtime.state), !value.isSecure, !el.isSecure,
               let anchor = edit.anchor, let focus = edit.focus, anchor >= 0, focus >= 0,
               max(anchor, focus) <= value.text.utf16.count {
                let lo = ImeUTF16Bridge.utf8Offset(in: value.text, fromUTF16Offset: min(anchor, focus))
                let hi = ImeUTF16Bridge.utf8Offset(in: value.text, fromUTF16Offset: max(anchor, focus))
                return runtime.accessibilitySelectText(target, range: lo..<hi, at: t)
            }
            return false
        }
        guard id == -1, let key = edit.key, key == runtime.focusedPath,
              let el = runtime.focusedInputElement(at: key), el.hasEditAccess,
              let value = el.handlers.editLens?.get(runtime.state) else { return false }
        let secure = el.isSecure || value.isSecure
        switch operation {
        case "return": return runtime.keyDown(KeyEvent(key: .enter), at: t)
        case "secureInsert" where secure:
            guard let text = edit.text, !text.isEmpty else { return false }
            return runtime.keyDown(KeyEvent(key: .text(text)), at: t)
        case "secureDelete" where secure:
            guard let lens = el.handlers.editLens, let before = edit.before, let after = edit.after,
                  before >= 0, after >= 0 else { return false }
            var changed = value
            changed.deleteAndroidSurrounding(before: before, after: after, codePoints: edit.points == true)
            if value != changed { runtime.deliverInputEdit(el: el, previousEdit: value, newEdit: changed, editLens: lens, at: t) }
            return true
        case "preedit" where !secure:
            let text = edit.text ?? ""
            let cursor = ImeUTF16Bridge.utf8Offset(in: text, fromUTF16Offset: edit.focus ?? text.utf16.count)
            return runtime.dispatchImeEvent(.preedit(text, cursorUTF8: cursor..<cursor, clauses: []), at: t)
        case "edit", "selection":
            guard !secure, let expected = edit.expected, let base = edit.base,
                  let anchor = edit.anchor, let focus = edit.focus else { return false }
            if value.preedit != nil { _ = runtime.dispatchImeEvent(.preedit("", cursorUTF8: nil, clauses: []), at: t) }
            return runtime.applyNativeFieldChange(key: key, base: base, expected: expected,
                text: operation == "edit" ? edit.text : nil, anchor: anchor, focus: focus, at: t)
        default: return false
        }
    }
}
#endif


// MARK: - Android TalkBack Focusability & Grouping Policy (a11y/android/focusable.rs)

/// Bitflags returned to `RuneView` for API 28+ `AccessibilityNodeInfo` presentation overrides
/// (`a11y::android::focusable::FLAG_*`).
public enum AndroidA11yFlags {
    /// `AccessibilityNodeInfo.setScreenReaderFocusable(true)`.
    public static let screenReaderFocusable: Int32 = 1 << 0
    /// `AccessibilityNodeInfo.setHeading(true)`.
    public static let heading: Int32 = 1 << 1
}

/// Per-node Android accessibility presentation overrides computed from a tree
/// (`a11y::android::focusable::AndroidNodeProps`).
public struct AndroidA11yNodeProps: Equatable, Sendable {
    /// API 28+ `AccessibilityNodeInfo.setScreenReaderFocusable(true)`.
    public var screenReaderFocusable: Bool
    /// API 28+ `AccessibilityNodeInfo.setHeading(true)`.
    public var heading: Bool

    public init(screenReaderFocusable: Bool = false, heading: Bool = false) {
        self.screenReaderFocusable = screenReaderFocusable
        self.heading = heading
    }

    public func toFlags() -> Int32 {
        var flags: Int32 = 0
        if screenReaderFocusable { flags |= AndroidA11yFlags.screenReaderFocusable }
        if heading { flags |= AndroidA11yFlags.heading }
        return flags
    }
}

/// AccessKit-aligned role enum for Android TalkBack classification (`a11y/android/focusable.rs`).
public enum AndroidA11yRole: Hashable, Sendable {
    case window
    case dialog
    case alertDialog
    case scrollView
    case genericContainer
    case textRun
    case label
    case image
    case canvas
    case svgRoot
    case listItem
    case article
    case heading
    case paragraph
    case button
    case defaultButton
    case checkBox
    case radioButton
    case radioGroup
    case switchControl
    case link
    case tab
    case tabList
    case listBox
    case listBoxOption
    case menuItem
    case menuItemCheckBox
    case menuItemRadio
    case textInput
    case multilineTextInput
    case searchInput
    case emailInput
    case numberInput
    case passwordInput
    case phoneNumberInput
    case urlInput
    case slider
    case meter
    case progressIndicator
    case colorWell
    case comboBox
    case editableComboBox
    case dateInput
    case dateTimeInput
    case weekInput
    case monthInput
    case timeInput
    case grid
    case table
    case treeGrid
    case descriptionList
    case list
    case rootWebArea
    case pdfActionableHighlight
    case group
    case region
    case other

    public init(elementRole: ElementRole) {
        switch elementRole {
        case .presentation: self = .genericContainer
        case .group: self = .group
        case .scrollView: self = .scrollView
        case .text, .mark, .code, .blockquote: self = .label
        case .button: self = .button
        case .checkbox: self = .checkBox
        case .switchControl: self = .switchControl
        case .radio: self = .radioButton
        case .tab: self = .tab
        case .textInput, .terminal: self = .textInput
        case .multilineTextInput: self = .multilineTextInput
        case .passwordInput: self = .passwordInput
        case .searchbox: self = .searchInput
        case .slider, .spinbutton: self = .slider
        case .progress: self = .progressIndicator
        case .listItem: self = .listItem
        case .heading: self = .heading
        case .dialog: self = .dialog
        case .alertDialog: self = .alertDialog
        case .menuItem: self = .menuItem
        case .menuItemCheckbox: self = .menuItemCheckBox
        case .menuItemRadio: self = .menuItemRadio
        case .image, .figure, .icon: self = .image
        case .combobox: self = .comboBox
        case .listbox: self = .listBox
        case .option: self = .listBoxOption
        case .grid: self = .grid
        case .treeGrid: self = .treeGrid
        case .table: self = .table
        case .radiogroup: self = .radioGroup
        case .tabList: self = .tabList
        case .link: self = .link
        case .list: self = .list
        case .article: self = .article
        case .region, .main, .navigation, .banner, .complementary, .form, .search, .contentInfo:
            self = .region
        default:
            self = .other
        }
    }
}

/// Supported AccessKit actions relevant to Android focusability classification.
public enum AndroidA11yAction: Hashable, Sendable {
    case focus
    case click
    case increment
    case decrement
    case setValue
    case scrollUp
    case scrollDown
    case scrollLeft
    case scrollRight
}

/// 2D affine matrix `[a, b, c, d, tx, ty]` matching `accesskit::Affine`.
public struct AndroidA11yAffine: Equatable, Sendable {
    public var c0, c1, c2, c3, c4, c5: Double

    public static let identity = AndroidA11yAffine(1, 0, 0, 1, 0, 0)

    public init(_ c0: Double, _ c1: Double, _ c2: Double, _ c3: Double, _ c4: Double, _ c5: Double) {
        self.c0 = c0
        self.c1 = c1
        self.c2 = c2
        self.c3 = c3
        self.c4 = c4
        self.c5 = c5
    }

    public static func translate(dx: Double, dy: Double) -> AndroidA11yAffine {
        AndroidA11yAffine(1, 0, 0, 1, dx, dy)
    }

    public static func scale(_ s: Double) -> AndroidA11yAffine {
        AndroidA11yAffine(s, 0, 0, s, 0, 0)
    }

    public func multiplied(by b: AndroidA11yAffine) -> AndroidA11yAffine {
        AndroidA11yAffine(
            c0 * b.c0 + c2 * b.c1,
            c1 * b.c0 + c3 * b.c1,
            c0 * b.c2 + c2 * b.c3,
            c1 * b.c2 + c3 * b.c3,
            c0 * b.c4 + c2 * b.c5 + c4,
            c1 * b.c4 + c3 * b.c5 + c5
        )
    }

    public func transformRectPx(_ r: AndroidA11yRect) -> [Int32] {
        func xform(_ x: Double, _ y: Double) -> (Double, Double) {
            (c0 * x + c2 * y + c4, c1 * x + c3 * y + c5)
        }
        let p0 = xform(r.x0, r.y0)
        let p1 = xform(r.x1, r.y0)
        let p2 = xform(r.x0, r.y1)
        let p3 = xform(r.x1, r.y1)
        let x0 = min(min(p0.0, p1.0), min(p2.0, p3.0))
        let y0 = min(min(p0.1, p1.1), min(p2.1, p3.1))
        let x1 = max(max(p0.0, p1.0), max(p2.0, p3.0))
        let y1 = max(max(p0.1, p1.1), max(p2.1, p3.1))
        return [Int32(x0), Int32(y0), Int32(x1), Int32(y1)]
    }
}

/// Axis-aligned rectangle matching `accesskit::Rect`.
public struct AndroidA11yRect: Equatable, Sendable {
    public var x0, y0, x1, y1: Double

    public init(x0: Double, y0: Double, x1: Double, y1: Double) {
        self.x0 = x0
        self.y0 = y0
        self.x1 = x1
        self.y1 = y1
    }
}

/// Mirror node payload fed into `AndroidA11yTreeIndex` (`accesskit::Node` subset).
public struct AndroidA11yNodeData: Equatable, Sendable {
    public var role: AndroidA11yRole
    public var label: String?
    public var value: String?
    public var children: [UInt64]
    public var labelledBy: [UInt64]
    public var bounds: AndroidA11yRect?
    public var transform: AndroidA11yAffine?
    public var isHidden: Bool
    public var toggled: Bool?
    public var actions: Set<AndroidA11yAction>

    public init(
        role: AndroidA11yRole,
        label: String? = nil,
        value: String? = nil,
        children: [UInt64] = [],
        labelledBy: [UInt64] = [],
        bounds: AndroidA11yRect? = nil,
        transform: AndroidA11yAffine? = nil,
        isHidden: Bool = false,
        toggled: Bool? = nil,
        actions: Set<AndroidA11yAction> = []
    ) {
        self.role = role
        self.label = label
        self.value = value
        self.children = children
        self.labelledBy = labelledBy
        self.bounds = bounds
        self.transform = transform
        self.isHidden = isHidden
        self.toggled = toggled
        self.actions = actions
    }
}

/// Full or incremental accessibility tree update (`accesskit::TreeUpdate` subset).
public struct AndroidA11yTreeUpdate: Equatable, Sendable {
    public var root: UInt64?
    public var focus: UInt64
    public var nodes: [(UInt64, AndroidA11yNodeData)]

    public init(root: UInt64? = nil, focus: UInt64, nodes: [(UInt64, AndroidA11yNodeData)]) {
        self.root = root
        self.focus = focus
        self.nodes = nodes
    }

    public static func == (lhs: AndroidA11yTreeUpdate, rhs: AndroidA11yTreeUpdate) -> Bool {
        guard lhs.root == rhs.root, lhs.focus == rhs.focus, lhs.nodes.count == rhs.nodes.count else {
            return false
        }
        for (a, b) in zip(lhs.nodes, rhs.nodes) {
            if a.0 != b.0 || a.1 != b.1 { return false }
        }
        return true
    }
}

/// Lookup key extracted from an Android `AccessibilityNodeInfo` (`a11y::android::focusable::NodeQuery`).
public struct AndroidA11yNodeQuery: Equatable, Sendable {
    public var className: String
    public var boundsPx: [Int32]?
    public var contentDescription: String?
    public var text: String?
    public var childCount: Int
    public var focusable: Bool
    public var clickable: Bool

    public init(
        className: String,
        boundsPx: [Int32]? = nil,
        contentDescription: String? = nil,
        text: String? = nil,
        childCount: Int = 0,
        focusable: Bool = false,
        clickable: Bool = false
    ) {
        self.className = className
        self.boundsPx = boundsPx
        self.contentDescription = contentDescription
        self.text = text
        self.childCount = childCount
        self.focusable = focusable
        self.clickable = clickable
    }
}

/// Live mirror of the active accessibility tree used to compute per-role `screenReaderFocusable`
/// and `isHeading` flags (`a11y::android::focusable::AndroidTreeIndex`).
public struct AndroidA11yTreeIndex: Sendable {
    private struct IndexedNode: Sendable {
        let id: UInt64
        let className: String
        let boundsPx: [Int32]?
        let contentDescription: String?
        let text: String?
        let childCount: Int
        let focusable: Bool
        let clickable: Bool
        let props: AndroidA11yNodeProps
    }

    private var root: UInt64? = nil
    private var focus: UInt64? = nil
    private var nodes: [UInt64: AndroidA11yNodeData] = [:]
    private var dirty: Bool = false
    private var propsById: [UInt64: AndroidA11yNodeProps] = [:]
    private var entries: [IndexedNode] = []

    public init() {}

    /// Roles that group plain-text descendants into a single TalkBack swipe stop.
    public static func isGroupingRole(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .listItem, .article, .heading, .paragraph: return true
        default: return false
        }
    }

    public static func isTextInput(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .textInput, .multilineTextInput, .searchInput, .emailInput,
             .numberInput, .passwordInput, .phoneNumberInput, .urlInput:
            return true
        default:
            return false
        }
    }

    public static func resetsGroupingScope(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .window, .dialog, .alertDialog, .scrollView: return true
        default: return false
        }
    }

    /// Controls a screen reader announces as a single leaf (`a11y::roles::leaf_control`).
    public static func isLeafControl(_ role: AndroidA11yRole) -> Bool {
        switch role {
        case .button, .defaultButton, .checkBox, .switchControl, .radioButton,
             .link, .tab, .listBoxOption, .menuItem, .menuItemCheckBox, .menuItemRadio:
            return true
        default:
            return false
        }
    }

    /// Whether `className` can ever carry Android `screenReaderFocusable` or `isHeading` overrides.
    public static func needsFlagLookup(_ className: String) -> Bool {
        className == "android.widget.TextView"
            || className == "android.view.View"
            || className == "android.widget.ImageView"
    }

    /// Android class name matching `accesskit_android::node::NodeWrapper::class_name`.
    public static func androidClassName(for node: AndroidA11yNodeData) -> String {
        switch node.role {
        case .textInput, .multilineTextInput, .searchInput, .emailInput,
             .numberInput, .passwordInput, .phoneNumberInput, .urlInput:
            return "android.widget.EditText"
        case .slider:
            return "android.widget.SeekBar"
        case .colorWell, .comboBox, .editableComboBox, .dateInput, .dateTimeInput,
             .weekInput, .monthInput, .timeInput:
            return "android.widget.Spinner"
        case .button:
            return node.toggled != nil ? "android.widget.ToggleButton" : "android.widget.Button"
        case .pdfActionableHighlight:
            return "android.widget.Button"
        case .checkBox:
            return "android.widget.CheckBox"
        case .radioButton:
            return "android.widget.RadioButton"
        case .radioGroup:
            return "android.widget.RadioGroup"
        case .switchControl:
            return "android.widget.ToggleButton"
        case .canvas, .image, .svgRoot:
            return "android.widget.ImageView"
        case .meter, .progressIndicator:
            return "android.widget.ProgressBar"
        case .tabList:
            return "android.widget.TabWidget"
        case .grid, .table, .treeGrid:
            return "android.widget.GridView"
        case .descriptionList, .list, .listBox, .scrollView:
            return "android.widget.ListView"
        case .dialog:
            return "android.app.Dialog"
        case .rootWebArea:
            return "android.webkit.WebView"
        case .menuItem, .menuItemCheckBox, .menuItemRadio:
            return "android.view.MenuItem"
        case .label:
            return "android.widget.TextView"
        default:
            return "android.view.View"
        }
    }

    /// Applies an incremental or full `AndroidA11yTreeUpdate` to the mirrored tree.
    public mutating func applyUpdate(_ update: AndroidA11yTreeUpdate) {
        if let newRoot = update.root {
            nodes.removeAll(keepingCapacity: true)
            root = newRoot
        }
        focus = update.focus
        for (id, node) in update.nodes {
            nodes[id] = node
        }
        dirty = true
    }

    /// True before the first tree update or while keyboard focus sits on the root `Window` node.
    public var focusIsRoot: Bool {
        guard let root, let focus else { return true }
        return root == focus
    }

    /// Direct per-node classification lookup.
    public mutating func propsForNode(_ id: UInt64) -> AndroidA11yNodeProps {
        ensureIndexed()
        return propsById[id] ?? AndroidA11yNodeProps()
    }

    /// Resolves `FLAG_SCREEN_READER_FOCUSABLE | FLAG_HEADING` for an `AccessibilityNodeInfo` query.
    public mutating func flagsForQuery(_ query: AndroidA11yNodeQuery) -> Int32 {
        guard Self.needsFlagLookup(query.className) else { return 0 }
        ensureIndexed()
        return lookupProps(query).toFlags()
    }

    /// Returns the indexed pixel bounds for `id` (for host tests and diagnostics).
    public mutating func indexedBounds(for id: UInt64) -> [Int32]? {
        ensureIndexed()
        return entries.first(where: { $0.id == id })?.boundsPx
    }

    /// Classifies every node in a full `AndroidA11yTreeUpdate`.
    public static func classifyTree(_ update: AndroidA11yTreeUpdate) -> [UInt64: AndroidA11yNodeProps] {
        var index = AndroidA11yTreeIndex()
        index.applyUpdate(update)
        index.ensureIndexed()
        return index.propsById
    }

    private func lookupProps(_ query: AndroidA11yNodeQuery) -> AndroidA11yNodeProps {
        var exact: AndroidA11yNodeProps? = nil
        for entry in entries {
            guard entry.className == query.className,
                  entry.focusable == query.focusable,
                  entry.clickable == query.clickable,
                  entry.childCount == query.childCount,
                  entry.contentDescription == query.contentDescription,
                  entry.text == query.text,
                  Self.boundsMatch(entry.boundsPx, query.boundsPx) else {
                continue
            }
            if let prev = exact {
                if prev == entry.props { continue }
                return prev
            }
            exact = entry.props
        }
        if let exact { return exact }

        // Fallback when clipped offscreen children inside a scroll container reduced childCount.
        var relaxed: AndroidA11yNodeProps? = nil
        for entry in entries {
            guard entry.className == query.className,
                  entry.focusable == query.focusable,
                  entry.clickable == query.clickable,
                  entry.contentDescription == query.contentDescription,
                  entry.text == query.text,
                  Self.boundsMatch(entry.boundsPx, query.boundsPx) else {
                continue
            }
            if let prev = relaxed {
                if prev != entry.props { return AndroidA11yNodeProps() }
            } else {
                relaxed = entry.props
            }
        }
        return relaxed ?? AndroidA11yNodeProps()
    }

    private mutating func ensureIndexed() {
        guard dirty else { return }
        dirty = false
        propsById.removeAll(keepingCapacity: true)
        entries.removeAll(keepingCapacity: true)
        guard let root else { return }
        var visited = Set<UInt64>()
        walk(id: root, parentTransform: .identity, inGroup: false, isRoot: true, visited: &visited)
    }

    private mutating func walk(
        id: UInt64,
        parentTransform: AndroidA11yAffine,
        inGroup: Bool,
        isRoot: Bool,
        visited: inout Set<UInt64>
    ) {
        guard visited.insert(id).inserted else { return }
        guard let node = nodes[id] else { return }
        let isFocused = focus == id
        if !isRoot && !isFocused && node.isHidden {
            return
        }

        let transform = node.transform.map { parentTransform.multiplied(by: $0) } ?? parentTransform
        let role = node.role
        if !isRoot && (role == .genericContainer || role == .textRun) {
            for child in node.children {
                walk(id: child, parentTransform: transform, inGroup: inGroup, isRoot: false, visited: &visited)
            }
            return
        }

        let filteredChildren = filteredChildren(of: node)
        let focusable = (node.actions.contains(.focus) || (isFocused && !isRoot)) && role != .scrollView
        let clickable = node.actions.contains(.click)
        let rangeControl = node.actions.contains(.increment) || node.actions.contains(.decrement)
        let actionable = focusable || clickable || rangeControl || Self.isTextInput(role)

        let contentDescription = androidContentDescription(of: node)
        let text = androidText(of: node)
        let hasOwnSpoken = contentDescription.map(Self.nonBlank) == true
            || text.map(Self.nonBlank) == true

        let props: AndroidA11yNodeProps
        if isRoot || role == .window {
            props = AndroidA11yNodeProps()
        } else if Self.isGroupingRole(role) {
            let srf: Bool
            if actionable {
                srf = false
            } else if filteredChildren.isEmpty {
                srf = hasOwnSpoken
            } else if hasUngroupedSpeakingDescendant(in: filteredChildren) {
                srf = true
            } else if hasOwnSpoken && !hasGroupingDescendant(in: filteredChildren) {
                let ownCandidate = (contentDescription.flatMap { Self.nonBlank($0) ? $0 : nil })
                    ?? (text.flatMap { Self.nonBlank($0) ? $0 : nil })
                    ?? ""
                let own = ownCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
                let childWords = actionableDescendantWords(in: filteredChildren)
                srf = !own.isEmpty && own != childWords
            } else {
                srf = false
            }
            props = AndroidA11yNodeProps(screenReaderFocusable: srf, heading: role == .heading)
        } else if role == .label {
            props = AndroidA11yNodeProps(
                screenReaderFocusable: !inGroup && !actionable && hasOwnSpoken,
                heading: false
            )
        } else if role == .image {
            props = AndroidA11yNodeProps(
                screenReaderFocusable: !inGroup && !actionable && filteredChildren.isEmpty && hasOwnSpoken,
                heading: false
            )
        } else {
            props = AndroidA11yNodeProps()
        }

        propsById[id] = props

        let className = Self.androidClassName(for: node)
        if !isRoot && Self.needsFlagLookup(className) {
            let boundsPx = node.bounds.map { transform.transformRectPx($0) }
            let androidClickable = clickable || (focusable && !isFocused && !rangeControl)
            entries.append(IndexedNode(
                id: id,
                className: className,
                boundsPx: boundsPx,
                contentDescription: contentDescription,
                text: text,
                childCount: filteredChildren.count,
                focusable: focusable,
                clickable: androidClickable,
                props: props
            ))
        }

        let childInGroup: Bool
        if isRoot || Self.resetsGroupingScope(role) {
            childInGroup = false
        } else if Self.isGroupingRole(role) || Self.isLeafControl(role) {
            childInGroup = true
        } else {
            childInGroup = inGroup
        }

        for child in node.children {
            walk(id: child, parentTransform: transform, inGroup: childInGroup, isRoot: false, visited: &visited)
        }
    }

    private func filteredChildren(of node: AndroidA11yNodeData) -> [UInt64] {
        var out: [UInt64] = []
        for child in node.children {
            collectFiltered(id: child, out: &out)
        }
        return out
    }

    private func collectFiltered(id: UInt64, out: inout [UInt64]) {
        guard let node = nodes[id] else { return }
        let isFocused = focus == id
        if !isFocused && node.isHidden { return }
        if node.role == .genericContainer || node.role == .textRun {
            for child in node.children {
                collectFiltered(id: child, out: &out)
            }
            return
        }
        out.append(id)
    }

    private func isNodeActionable(id: UInt64, node: AndroidA11yNodeData) -> Bool {
        let role = node.role
        let isFocused = focus == id
        let isRoot = root == id
        let focusable = (node.actions.contains(.focus) || (isFocused && !isRoot)) && role != .scrollView
        let clickable = node.actions.contains(.click)
        let range = node.actions.contains(.increment) || node.actions.contains(.decrement)
        return focusable || clickable || range || Self.isTextInput(role)
    }

    private func hasUngroupedSpeakingDescendant(in children: [UInt64]) -> Bool {
        for cid in children {
            guard let child = nodes[cid] else { continue }
            let role = child.role
            if Self.isGroupingRole(role)
                || Self.resetsGroupingScope(role)
                || Self.isLeafControl(role)
                || isNodeActionable(id: cid, node: child) {
                continue
            }
            if role == .label {
                if androidContentDescription(of: child).map(Self.nonBlank) == true
                    || androidText(of: child).map(Self.nonBlank) == true {
                    return true
                }
                continue
            }
            if role == .image {
                let grand = filteredChildren(of: child)
                if grand.isEmpty && androidContentDescription(of: child).map(Self.nonBlank) == true {
                    return true
                }
                continue
            }
            let grand = filteredChildren(of: child)
            if hasUngroupedSpeakingDescendant(in: grand) {
                return true
            }
        }
        return false
    }

    private func hasGroupingDescendant(in children: [UInt64]) -> Bool {
        for cid in children {
            guard let child = nodes[cid] else { continue }
            let role = child.role
            if Self.isGroupingRole(role) { return true }
            if Self.resetsGroupingScope(role) || Self.isLeafControl(role) { continue }
            let grand = filteredChildren(of: child)
            if hasGroupingDescendant(in: grand) { return true }
        }
        return false
    }

    private func actionableDescendantWords(in children: [UInt64]) -> String {
        var words: [String] = []
        collectActionableWords(in: children, out: &words)
        return words.joined(separator: " ")
    }

    private func collectActionableWords(in children: [UInt64], out: inout [String]) {
        for cid in children {
            guard let child = nodes[cid] else { continue }
            let role = child.role
            if Self.isGroupingRole(role) || Self.resetsGroupingScope(role) { continue }
            if isNodeActionable(id: cid, node: child) {
                if let raw = androidContentDescription(of: child) ?? androidText(of: child) {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { out.append(trimmed) }
                }
                continue
            }
            let grand = filteredChildren(of: child)
            collectActionableWords(in: grand, out: &out)
        }
    }

    private func nodeLabel(of node: AndroidA11yNodeData) -> String? {
        if let label = node.label { return label }
        var out = ""
        for refId in node.labelledBy {
            guard let other = nodes[refId] else { continue }
            let piece = other.role == .label ? other.value : other.label
            if let p = piece {
                if !out.isEmpty { out.append(" ") }
                out.append(p)
            }
        }
        return out.isEmpty ? nil : out
    }

    private func textRunsText(of node: AndroidA11yNodeData) -> String? {
        var out = ""
        var any = false
        for cid in node.children {
            if let child = nodes[cid], child.role == .textRun {
                any = true
                if let v = child.value { out.append(v) }
            }
        }
        return any ? out : nil
    }

    private func androidContentDescription(of node: AndroidA11yNodeData) -> String? {
        if node.role == .label {
            return node.value ?? textRunsText(of: node)
        }
        return nodeLabel(of: node)
    }

    private func androidText(of node: AndroidA11yNodeData) -> String? {
        if node.role != .label, let value = node.value {
            return value
        }
        return textRunsText(of: node)
    }

    @inline(__always)
    private static func nonBlank(_ s: String) -> Bool {
        !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @inline(__always)
    private static func boundsMatch(_ entry: [Int32]?, _ query: [Int32]?) -> Bool {
        switch (entry, query) {
        case (.some(let a), .some(let b)):
            return a == b
        case (.none, .none):
            return true
        case (.some(let a), .none) where a == [0, 0, 0, 0]:
            return true
        default:
            return false
        }
    }
}

// MARK: - Android Accessibility Scroll-Pacing Throttle (a11y/android/throttle.rs)

/// Scroll-pacing state machine for Android accessibility tree updates (`a11y/android/throttle.rs`).
///
/// At rest every frame's tree changes sync immediately. While a scroll viewport is actively
/// moving, syncs are paced to at most once per `scrollSyncIntervalSeconds` (100 ms), then flushed
/// at once on the first resting frame (or when the scheduled wake fires if frames stop).
public enum AndroidA11yThrottle {
    /// Minimum spacing between Android accessibility tree syncs while a viewport scrolls (100 ms).
    public static let scrollSyncIntervalSeconds: Double = 0.1

    /// Mode of the Android accessibility scroll pacer (`throttle::State`).
    public enum State: Equatable, Sendable {
        /// At rest: every frame's changes sync immediately.
        case rest
        /// Synced while scrolling at `lastSync`; no held update is waiting yet.
        case cooldown(lastSync: Double)
        /// A scroll frame arrived inside the cooldown window; one sync is held until `due`
        /// or until scrolling rests.
        case holding(attempt: AttemptToken, due: Double)
    }

    /// Inputs to `AndroidA11yThrottle.step` (`throttle::Event`).
    public enum Event: Equatable, Sendable {
        /// End of a UI frame. `scrolling` is true while any viewport has active scroll motion.
        case frame(now: Double, scrolling: Bool)
        /// The host's delayed wake fired for `attempt`.
        case wake(attempt: AttemptToken, now: Double, scrolling: Bool)
        /// Host paused, surface detached, or shut down: drop any held sync timer.
        case reset
    }

    /// Actions the Android host carries out after `AndroidA11yThrottle.step` (`throttle::Effect`).
    public enum Effect: Equatable, Sendable {
        /// Pull pending tree changes from the runtime and push them to Android TalkBack.
        case syncNow
        /// Schedule a delayed wake for `attempt` after `delay` seconds so held scroll changes
        /// flush even if Choreographer frames stop.
        case wakeAfter(attempt: AttemptToken, delay: Double)
    }

    /// Pure transition for `AndroidA11yThrottle.State` (`throttle::step`).
    public static func step(
        seq: inout Seq,
        state: inout State,
        event: Event
    ) -> Effects<Effect> {
        switch event {
        case .reset:
            state = .rest
            return .none

        case .frame(_, scrolling: false):
            state = .rest
            return .one(.syncNow)

        case .frame(let now, scrolling: true):
            switch state {
            case .rest:
                state = .cooldown(lastSync: now)
                return .one(.syncNow)
            case .cooldown(let lastSync):
                let due = lastSync + scrollSyncIntervalSeconds
                if now >= due {
                    state = .cooldown(lastSync: now)
                    return .one(.syncNow)
                } else {
                    let attempt = seq.nextAttempt()
                    let delay = max(0.0, due - now)
                    state = .holding(attempt: attempt, due: due)
                    return .one(.wakeAfter(attempt: attempt, delay: delay))
                }
            case .holding(_, let due):
                if now >= due {
                    state = .cooldown(lastSync: now)
                    return .one(.syncNow)
                } else {
                    return .none
                }
            }

        case .wake(let attempt, let now, let scrolling):
            guard case .holding(let expected, let due) = state, attempt == expected else {
                return .none
            }
            if scrolling && now < due {
                let next = seq.nextAttempt()
                let delay = max(0.0, due - now)
                state = .holding(attempt: next, due: due)
                return .one(.wakeAfter(attempt: next, delay: delay))
            } else {
                state = scrolling ? .cooldown(lastSync: now) : .rest
                return .one(.syncNow)
            }
        }
    }
}
