import Foundation

// MARK: - 1. Accessibility Link Surface Adapter (`rune::a11y::AccessibilityLink`)

/// Surface-level accessibility adapter coordinating activation, pending actions, and incremental tree diffs (`a11y/mod.rs`).
public final class AccessibilityLink: @unchecked Sendable {
    public private(set) var isActive: Bool = false
    private let lock = NSLock()
    private var pendingActivate: Bool?
    private var pendingActions: [(id: String, action: AccessibilityAction, value: String?)] = []
    private var treeState = AccessibilityTreeState()

    public init() {}

    public func activate() {
        lock.lock()
        pendingActivate = true
        lock.unlock()
    }

    public func deactivate() {
        lock.lock()
        pendingActivate = false
        lock.unlock()
    }

    public func enqueueAction(nodeID: String, action: AccessibilityAction, value: String? = nil) {
        lock.lock()
        // Prevent queued step stacking when repeated numeric SetValue requests arrive before a frame (commit 5b4bf76d9).
        if action == .setValue, let value, Double(value) != nil {
            pendingActions.removeAll { $0.id == nodeID && ($0.action == .setValue || $0.action == .increment || $0.action == .decrement) }
        }
        pendingActions.append((nodeID, action, value))
        lock.unlock()
    }

    /// Enqueues a numeric `SetValue` request, replacing any earlier queued step or numeric `SetValue`
    /// requests on the same `nodeID` so repeated requests before a frame do not stack (commit 5b4bf76d9).
    public func enqueueNumericSetValue(nodeID: String, value: Double) {
        guard value.isFinite else { return }
        lock.lock()
        pendingActions.removeAll { $0.id == nodeID && ($0.action == .setValue || $0.action == .increment || $0.action == .decrement) }
        pendingActions.append((nodeID, .setValue, String(value)))
        lock.unlock()
    }

    /// Services queued activation/actions against `rootNode` and returns an incremental `AccessibilityTreeUpdate` if changed.
    /// `announcement`: `Tx::announce`'s window live region (the root's announcer child), held back
    /// from a whole tree when said in the last moments (#980); see `needsFollowUp`.
    public func service(
        rootNode: AccessibilityNode?,
        windowTitle: String,
        announcement: AccessibilityAnnouncement? = nil,
        now: Double = AccessibilityAnnouncement.clock(),
        actionHandler: ((String, AccessibilityAction, String?) -> Bool)? = nil
    ) -> AccessibilityTreeUpdate? {
        lock.lock()
        let act = pendingActivate
        pendingActivate = nil
        let queued = pendingActions
        pendingActions.removeAll()
        lock.unlock()

        if let act {
            isActive = act
            if act {
                treeState.forceFullUpdate()
            } else {
                treeState.reset()
            }
        }

        if let handler = actionHandler {
            for req in queued {
                _ = handler(req.id, req.action, req.value)
            }
        }

        guard isActive, let rootNode else { return nil }
        return treeState.diff(root: rootNode, windowTitle: windowTitle, announcement: announcement, now: now)
    }

    /// The last whole tree held the announcer's words back: the host must update again (the
    /// runtime stays dirty) so they go out as a change (`a11y_update`'s `self.dirty = true`).
    public var needsFollowUp: Bool { treeState.held }
}

// MARK: - 2. Incremental Tree Diffing (`rune::a11y::tree`)

/// Change flags returned after computing an incremental accessibility update (`a11y::tree::Changes`).
public struct AccessibilityChanges: Equatable, Sendable {
    public var structure: Bool
    public var moved: Bool

    public init(structure: Bool = false, moved: Bool = false) {
        self.structure = structure
        self.moved = moved
    }
}

/// Incremental accessibility update emitted when a node mounts, mutates, or moves (`TreeUpdate`).
public struct AccessibilityTreeUpdate: Equatable, Sendable {
    public var windowTitle: String
    public var isFullTree: Bool
    public var updatedNodes: [AccessibilityNode]
    /// Authored IDs that left the tree, or the exact runtime path of a removed namesake.
    public var removedIDs: [String]
    public var changes: AccessibilityChanges

    public init(
        windowTitle: String,
        isFullTree: Bool,
        updatedNodes: [AccessibilityNode],
        removedIDs: [String],
        changes: AccessibilityChanges
    ) {
        self.windowTitle = windowTitle
        self.isFullTree = isFullTree
        self.updatedNodes = updatedNodes
        self.removedIDs = removedIDs
        self.changes = changes
    }
}

/// Cache identity for a mounted node, or for an explicitly constructed tree without runtime paths.
internal enum AccessibilityIdentity: Hashable {
    case runtime(String)
    indirect case scoped(parent: Self?, id: String, occurrence: Int)

    init(_ node: AccessibilityNode, parent: Self?, occurrences: inout [String: Int]) {
        if let path = node.runtimePath {
            self = .runtime(path)
        } else {
            let occurrence = occurrences[node.id, default: 0]
            occurrences[node.id] = occurrence + 1
            self = .scoped(parent: parent, id: node.id, occurrence: occurrence)
        }
    }

    static func walk(_ root: AccessibilityNode, _ visit: (AccessibilityNode, Self) -> Void) {
        func walkNode(_ node: AccessibilityNode, parent: Self?, occurrences: inout [String: Int]) {
            let id = Self(node, parent: parent, occurrences: &occurrences)
            visit(node, id)
            var children: [String: Int] = [:]
            for child in node.children { walkNode(child, parent: id, occurrences: &children) }
        }
        var roots: [String: Int] = [:]
        walkNode(root, parent: nil, occurrences: &roots)
    }
}

/// Tracks previously emitted accessibility fingerprints so idle frames cost zero allocations (`A11yTree`).
public final class AccessibilityTreeState {
    /// `Tx::announce`'s live region, the root's last child (`a11y/tree.rs` `ANNOUNCER`).
    public static let announcerID = "__rune_announcer"

    /// A live region temporarily suppressed across a modal open/close cycle so platform adapters
    /// do not re-announce unchanged text when background nodes return to the tree (commit 41316d519).
    internal enum ModalLiveState: Equatable {
        /// Currently pruned behind an open modal; holds the spoken-content signature last sent.
        case hidden(UInt64)
        /// Returned unchanged after the modal closed; sent with `liveRegionOff = true` until signature moves.
        case muted(UInt64)
    }

    private struct CachedNode {
        let id: String
        let fingerprint: UInt64
        let frame: MotionRect
        let liveSig: UInt64?
    }
    private var previous: [AccessibilityIdentity: CachedNode] = [:]
    private var liveModal: [AccessibilityIdentity: ModalLiveState] = [:]
    private var needsFullTree: Bool = true
    /// The last whole tree held back the announcer's words: an adapter raises no events for the
    /// tree it starts from, so words said as a reader attached (a request arriving as it starts)
    /// would never be spoken. The next update sends them as a change (#980).
    public private(set) var held: Bool = false
    public private(set) var lastChanges = AccessibilityChanges()

    public init() {}

    public func forceFullUpdate() {
        needsFullTree = true
    }

    public func reset() {
        previous.removeAll()
        liveModal.removeAll()
        needsFullTree = true
        held = false
        lastChanges = AccessibilityChanges()
    }

    /// True when the live region at `runtimePath` is currently muted after returning unchanged from behind a closed modal.
    public func isLiveMuted(runtimePath: String) -> Bool {
        if case .muted = liveModal[.runtime(runtimePath)] { return true }
        return false
    }

    /// Deterministic 64-bit FNV-1a signature of a live region's spoken content and politeness,
    /// independent of layout geometry (`a11y/node.rs::a11y_live_sig`, commit 41316d519).
    internal static func computeLiveSignature(
        politeness: LiveRegionPoliteness,
        isSecure: Bool,
        label: String?,
        value: String?,
        descendantText: String?,
        rangeValue: Double?
    ) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func feed(_ byte: UInt8) {
            h ^= UInt64(byte)
            h = h &* 0x0000_0100_0000_01b3
        }
        @inline(__always) func feedUInt64(_ v: UInt64) {
            var x = v
            for _ in 0..<8 {
                feed(UInt8(truncatingIfNeeded: x))
                x >>= 8
            }
        }
        @inline(__always) func feedStr(_ s: String?) {
            if let s {
                feed(1)
                for b in s.utf8 { feed(b) }
                feed(0xff)
            } else {
                feed(0)
            }
        }
        feed(politeness == .assertive ? 2 : 1)
        feed(isSecure ? 1 : 0)
        // Normalize spoken words so leaf live regions and container live regions match
        // identically between modal-hidden raw nodes and visible projected nodes.
        var parts: [String] = []
        if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(label.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !isSecure, let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let tv = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.last != tv { parts.append(tv) }
        }
        if !isSecure, let desc = descendantText, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let td = desc.trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.last != td { parts.append(td) }
        }
        feedStr(parts.isEmpty ? nil : parts.joined(separator: " "))
        if let rangeValue {
            feed(1)
            feedUInt64(rangeValue.bitPattern)
        } else {
            feed(0)
        }
        return h
    }

    /// Spoken-content signature for a visible `AccessibilityNode` if it is an active live root.
    internal static func liveSignature(of node: AccessibilityNode) -> UInt64? {
        guard !node.liveRegionOff, let live = node.liveRegion else { return nil }
        var descParts: [String] = []
        func collect(_ children: [AccessibilityNode]) {
            for c in children {
                if c.isSecure || c.roleNameOverride == "list-marker" { continue }
                let own = (c.label ?? c.value)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let own, !own.isEmpty {
                    descParts.append(own)
                } else {
                    collect(c.children)
                }
            }
        }
        if !node.isSecure { collect(node.children) }
        let desc = descParts.isEmpty ? nil : descParts.joined(separator: " ")
        return computeLiveSignature(
            politeness: live,
            isSecure: node.isSecure,
            label: node.label,
            value: node.isSecure ? nil : node.value,
            descendantText: desc,
            rangeValue: node.range?.value
        )
    }

    /// Synchronizes `liveModal` across modal open/close cycles (`a11y/tree.rs::sync_modal_live`, commit 41316d519).
    internal static func syncModalLiveState(
        liveModal: inout [AccessibilityIdentity: ModalLiveState],
        previousLiveSigs: [AccessibilityIdentity: UInt64],
        currentVisibleLive: [AccessibilityIdentity: UInt64],
        modalHiddenLive: [AccessibilityIdentity: UInt64],
        isFullTree: Bool
    ) {
        if isFullTree {
            liveModal.removeAll()
            for (id, sig) in modalHiddenLive {
                liveModal[id] = .hidden(sig)
            }
            return
        }
        var keep = Set<AccessibilityIdentity>()
        for (id, _) in modalHiddenLive {
            switch liveModal[id] {
            case .hidden?:
                keep.insert(id)
            case .muted(let sig)?:
                liveModal[id] = .hidden(sig)
                keep.insert(id)
            case nil:
                if let prevSig = previousLiveSigs[id] {
                    liveModal[id] = .hidden(prevSig)
                    keep.insert(id)
                }
            }
        }
        for (id, curSig) in currentVisibleLive {
            guard let entry = liveModal[id] else { continue }
            switch entry {
            case .hidden(let prevSig) where curSig == prevSig && previousLiveSigs[id] == nil:
                liveModal[id] = .muted(prevSig)
                keep.insert(id)
            case .muted(let prevSig) where curSig == prevSig:
                keep.insert(id)
            default:
                break
            }
        }
        liveModal = liveModal.filter { keep.contains($0.key) }
    }

    /// The announcer node: always there, so its first words are a change a reader announces,
    /// not a node that appeared. `holdWords`: it goes without its words for now.
    public static func announcerNode(_ announcement: AccessibilityAnnouncement, holdWords: Bool) -> AccessibilityNode {
        var label: String? = nil
        if let words = announcement.words, !words.text.isEmpty, !holdWords { label = words.text }
        return AccessibilityNode(
            id: announcerID,
            role: .status,
            label: label,
            frame: MotionRect.fromXYWH(0, 0, 1, 1),
            liveRegion: announcement.politeness == .assertive ? .assertive : .polite
        )
    }

    public func diff(
        root: AccessibilityNode,
        windowTitle: String,
        announcement: AccessibilityAnnouncement? = nil,
        now: Double = AccessibilityAnnouncement.clock()
    ) -> AccessibilityTreeUpdate? {
        let full = needsFullTree
        // A whole tree with words said in the last moments: they go out without them now.
        let hold = full && (announcement?.recent(now: now) ?? false)
        // Held words go out with the root, whose node carries the announcer.
        let wasHeld = held
        let modalHiddenLive = root.modalHiddenLiveRegions
        var root = root
        if let announcement {
            root.children.append(Self.announcerNode(announcement, holdWords: hold))
        }

        // Sync modal-live suppression state before diffing (commit 41316d519).
        var currentVisibleLive: [AccessibilityIdentity: UInt64] = [:]
        AccessibilityIdentity.walk(root) { node, identity in
            if node.id != Self.announcerID, let sig = Self.liveSignature(of: node) {
                currentVisibleLive[identity] = sig
            }
        }
        var previousLiveSigs: [AccessibilityIdentity: UInt64] = [:]
        for (id, cached) in previous {
            if let sig = cached.liveSig { previousLiveSigs[id] = sig }
        }
        Self.syncModalLiveState(
            liveModal: &liveModal,
            previousLiveSigs: previousLiveSigs,
            currentVisibleLive: currentVisibleLive,
            modalHiddenLive: modalHiddenLive,
            isFullTree: full
        )

        var next: [AccessibilityIdentity: CachedNode] = [:]
        var updated: [AccessibilityNode] = []
        var structureChanged = full
        var moved = false
        AccessibilityIdentity.walk(root) { rawNode, identity in
            var node = rawNode
            let muted: Bool
            if case .muted = liveModal[identity] {
                muted = true
                node.liveRegion = nil
                node.liveRegionOff = true
            } else {
                muted = false
            }
            var fp = fingerprint(node)
            if muted { fp ^= 0x9e37_79b9_7f4a_7c15 }
            let prior = previous[identity]
            let carriesHeldWords = wasHeld && (next.isEmpty || node.id == Self.announcerID)
            next[identity] = CachedNode(id: node.id, fingerprint: fp, frame: node.frame, liveSig: currentVisibleLive[identity])
            if full || carriesHeldWords || prior?.fingerprint != fp {
                updated.append(node)
                if !full, let prior, prior.frame != node.frame { moved = true }
            }
            if prior == nil { structureChanged = true }
        }

        let missing = previous.filter { next[$0.key] == nil }
        var removed = Set<String>()
        if !missing.isEmpty {
            structureChanged = true
            let remaining = Set(next.values.map(\.id))
            let counts = Dictionary(previous.values.map { ($0.id, 1) }, uniquingKeysWith: +)
            for (identity, old) in missing {
                // A surviving namesake must remain addressable. A runtime node also has its
                // precise path; manually constructed trees expose the supplied IDs alone.
                if case .runtime(let path) = identity, remaining.contains(old.id) || counts[old.id, default: 0] > 1 {
                    removed.insert(path)
                } else if !remaining.contains(old.id) {
                    removed.insert(old.id)
                }
            }
        }

        previous = next
        needsFullTree = false
        held = hold
        lastChanges = AccessibilityChanges(structure: structureChanged, moved: moved)

        if !full && updated.isEmpty && missing.isEmpty {
            return nil
        }
        return AccessibilityTreeUpdate(
            windowTitle: windowTitle,
            isFullTree: full,
            updatedNodes: updated,
            removedIDs: removed.sorted(),
            changes: lastChanges
        )
    }

    private func fingerprint(_ node: AccessibilityNode) -> UInt64 {
        var h = Hasher()
        h.combine(node.id)
        h.combine(node.role)
        h.combine(node.roleNameOverride)
        h.combine(node.roleDescription)
        h.combine(node.label)
        h.combine(node.value)
        h.combine(node.help)
        h.combine(node.isFocused)
        h.combine(node.isFocusable)
        h.combine(node.isSelected)
        h.combine(node.isExpanded)
        h.combine(node.level)
        h.combine(node.placeholder)
        h.combine(node.range?.value.bitPattern)
        h.combine(node.range?.min.bitPattern)
        h.combine(node.range?.max.bitPattern)
        h.combine(node.range?.step?.bitPattern)
        h.combine(node.positionInSet)
        h.combine(node.sizeOfSet)
        h.combine(node.listStyle)
        h.combine(node.listStart)
        h.combine(node.rowCount)
        h.combine(node.columnCount)
        h.combine(node.rowIndex)
        h.combine(node.columnIndex)
        h.combine(node.rowSpan)
        h.combine(node.columnSpan)
        h.combine(node.keyboardShortcut)
        h.combine(node.url)
        h.combine(node.activeDescendantKey)
        h.combine(node.controls)
        h.combine(node.owns)
        h.combine(node.hasPopup)
        h.combine(node.orientation)
        h.combine(node.autoComplete)
        h.combine(node.current)
        h.combine(node.inputMode)
        h.combine(node.autofill)
        h.combine(node.sortAscending)
        h.combine(node.isDisabled)
        h.combine(node.isAriaDisabled)
        h.combine(node.isReadOnly)
        h.combine(node.isRequired)
        h.combine(node.isMultiselectable)
        h.combine(node.isInvalid)
        h.combine(node.isBusy)
        h.combine(node.toggled)
        h.combine(node.selectedState)
        h.combine(node.liveRegion)
        h.combine(node.liveRegionOff)
        h.combine(node.clipsChildren)
        h.combine(node.scrollX)
        h.combine(node.scrollY)
        h.combine(node.scrollYMax)
        h.combine(node.textSelection)
        h.combine(node.characterCount)
        h.combine(node.isModal)
        h.combine(node.isSecure)
        h.combine(node.frame)
        h.combine(node.actions)
        h.combine(node.customActions)
        h.combine(node.extraActions)
        for child in node.children { h.combine(child.runtimePath ?? child.id) }
        return UInt64(bitPattern: Int64(h.finalize()))
    }
}

// MARK: - 3. Nested Accessibility JSON Dump (`rune::a11y::dump`)

enum AccessibilityDumpField: String, CodingKey {
    case key, role, roleDescription, bounds, path, name, value, description, placeholder, actions, customActions, states, busy, focusable
    case range, level, position, setSize, listStyle, rowCount, columnCount, rowIndex, columnIndex, rowSpan, columnSpan
    case shortcut, url, activeDescendant, controls, owns, hasPopup, orientation, autoComplete, current
    case sort, scroll, selection, chars
    case anchor, selectable, documentText, inlineStart, inlineEnd, pageScrollX, pageContentWidth, font
    case family, size, weight, lineHeight, tracking, italic, align
    case testId
}

protocol AccessibilityDumpFields {
    associatedtype Failure: Error
    mutating func set(_ field: AccessibilityDumpField, _ value: String) throws(Failure)
    mutating func set(_ field: AccessibilityDumpField, _ value: Bool) throws(Failure)
    mutating func set(_ field: AccessibilityDumpField, _ value: Int) throws(Failure)
    mutating func set(_ field: AccessibilityDumpField, _ value: Float) throws(Failure)
    mutating func set(_ field: AccessibilityDumpField, _ value: [String]) throws(Failure)
    mutating func set(_ field: AccessibilityDumpField, _ value: [Double]) throws(Failure)
    mutating func set(_ field: AccessibilityDumpField, _ value: [Int]) throws(Failure)
    mutating func setRange(_ range: A11yRange) throws(Failure)
    mutating func setFont(_ font: WebDocumentAccessibilityNode.Font) throws(Failure)
    mutating func setCustomActions(_ actions: [AccessibilityCustomAction]) throws(Failure)
}

extension AccessibilityDumpFields {
    /// Default no-op implementation so browser patch writers that do not override custom actions still compile cleanly.
    mutating func setCustomActions(_ actions: [AccessibilityCustomAction]) throws(Failure) {}
}

private struct AccessibilityDictionaryFields: AccessibilityDumpFields {
    var values: [String: Any] = [:]

    mutating func set(_ field: AccessibilityDumpField, _ value: String) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: Bool) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: Int) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: Float) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: [String]) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: [Double]) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: [Int]) { values[field.rawValue] = value }

    mutating func setRange(_ range: A11yRange) {
        values["range"] = [range.value, range.min, range.max, range.step as Any? ?? NSNull()]
    }

    mutating func setFont(_ font: WebDocumentAccessibilityNode.Font) {
        var fields = Self()
        font.write(to: &fields)
        values["font"] = fields.values
    }

    mutating func setCustomActions(_ actions: [AccessibilityCustomAction]) {
        values["customActions"] = actions.map {
            ["id": Int($0.id), "description": $0.description] as [String: Any]
        }
    }
}

/// Nested JSON dump of a projected `AccessibilityNode` tree (`a11y/dump.rs`).
public enum AccessibilityDump {
    /// Complete canonical action table matching `crates/rune/src/a11y/dump.rs::ACTIONS`
    /// (including `custom-action` and `scroll-right`, commits d270a8b17 & ca29ccaaa).
    public static let canonicalActions: [String] = [
        "click", "focus", "context-menu", "custom-action",
        "expand", "collapse", "increment", "decrement",
        "set-value", "replace-selected-text", "set-text-selection",
        "scroll-into-view", "scroll-up", "scroll-down", "scroll-left", "scroll-right",
        "set-scroll-offset",
    ]

    public static func dictionary(from node: AccessibilityNode, isRoot: Bool = true) -> [String: Any] {
        dictionary(from: node, isRoot: isRoot, forBrowser: false)
    }

    internal static func dictionary(
        from node: AccessibilityNode, isRoot: Bool, forBrowser: Bool, syntheticPath: String? = nil
    ) -> [String: Any] {
        var fields = AccessibilityDictionaryFields()
        fields.values["bounds"] = [
            round1(node.frame.x), round1(node.frame.y), round1(node.frame.width), round1(node.frame.height)
        ]
        writeShallow(node, isRoot: isRoot, forBrowser: forBrowser, syntheticPath: syntheticPath, to: &fields)
        if !node.children.isEmpty {
            fields.values["children"] = node.children.enumerated().map { index, child in
                // Terminal lines and other derived children can share author IDs in separate subtrees.
                let path = forBrowser && child.runtimePath == nil
                    ? "\(node.runtimePath ?? syntheticPath ?? node.id)#a11y-\(index)" : nil
                return dictionary(from: child, isRoot: false, forBrowser: forBrowser, syntheticPath: path)
            }
        }
        return fields.values
    }

    /// Write the shared native dump and browser patch schema to their concrete representations.
    static func writeShallow<Fields: AccessibilityDumpFields>(
        _ node: AccessibilityNode, isRoot: Bool, forBrowser: Bool, syntheticPath: String?, to fields: inout Fields
    ) throws(Fields.Failure) {
        let defaultRole: String
        if node.isSecure && (node.role == .textInput || node.role == .searchbox || node.role == .combobox || node.role == .spinbutton) {
            defaultRole = ElementRole.passwordInput.rawValue
        } else {
            defaultRole = node.roleNameOverride ?? node.role.rawValue
        }
        let resolvedRole = (forBrowser ? node.webDocument?.role : nil) ?? defaultRole
        try fields.set(.key, node.id)
        try fields.set(.role, resolvedRole)
        // `El.testId` (320e59160): the web mirror writes it under `App.testIdAttribute`.
        if let ti = node.testId, !ti.isEmpty { try fields.set(.testId, ti) }
        if let rd = node.roleDescription {
            try fields.set(.roleDescription, rd)
        }
        if let name = resolvedName(for: node) {
            try fields.set(.name, name)
        }
        if forBrowser {
            try node.webDocument?.write(to: &fields)
            try fields.set(.path, node.runtimePath ?? syntheticPath ?? node.id)
            if node.isBusy { try fields.set(.busy, true) }
            if node.isFocusable { try fields.set(.focusable, true) }
        }
        // Static text nodes carry their content in `name` (`Role::Label`); never emit `value` for `.text` or secure fields (`dump.rs:51`).
        if node.role != .text && !node.isSecure, let val = node.value {
            try fields.set(.value, val)
        }
        if let help = node.help, help != node.label { try fields.set(.description, help) }
        if let placeholder = node.placeholder { try fields.set(.placeholder, placeholder) }
        if let range = node.range {
            try fields.setRange(range)
        }
        if let heading = node.level { try fields.set(.level, heading + 1) }
        if let pos = node.positionInSet { try fields.set(.position, pos + 1) }
        if let size = node.sizeOfSet { try fields.set(.setSize, size) }
        if let ls = node.listStyle { try fields.set(.listStyle, ls.rawValue) }
        if let rc = node.rowCount { try fields.set(.rowCount, rc) }
        if let cc = node.columnCount { try fields.set(.columnCount, cc) }
        if let ri = node.rowIndex { try fields.set(.rowIndex, ri + 1) }
        if let ci = node.columnIndex { try fields.set(.columnIndex, ci + 1) }
        if let rs = node.rowSpan { try fields.set(.rowSpan, rs) }
        if let cs = node.columnSpan { try fields.set(.columnSpan, cs) }
        if let shortcut = node.keyboardShortcut { try fields.set(.shortcut, shortcut) }
        if let url = node.url { try fields.set(.url, url) }
        if !node.isSecure, let active = node.activeDescendant { try fields.set(.activeDescendant, active) }
        if !node.isSecure, !node.controls.isEmpty { try fields.set(.controls, node.controls) }
        if !node.isSecure, !node.owns.isEmpty { try fields.set(.owns, node.owns) }
        if !node.isSecure, let hp = node.hasPopup { try fields.set(.hasPopup, hp.rawValue) }
        if let orient = node.orientation { try fields.set(.orientation, orient.rawValue) }
        if !node.isSecure, let ac = node.autoComplete { try fields.set(.autoComplete, ac.rawValue) }
        if let cur = node.current { try fields.set(.current, cur.rawValue) }
        if let sortAsc = node.sortAscending {
            try fields.set(.sort, sortAsc ? "ascending" : "descending")
        }

        var states: [String] = []
        if node.isFocused && (!isRoot || forBrowser) { states.append("focused") }
        if node.isDisabled { states.append("disabled") }
        if node.isReadOnly { states.append("read-only") }
        if node.isRequired { states.append("required") }
        if node.isMultiselectable { states.append("multiselectable") }
        if node.isInvalid { states.append("invalid") }
        if node.isModal { states.append("modal") }
        if let toggled = node.toggled {
            switch toggled {
            case .trueState: states.append("checked")
            case .falseState: states.append("unchecked")
            case .mixed: states.append("mixed")
            }
        }
        if let exp = node.isExpanded { states.append(exp ? "expanded" : "collapsed") }
        if let sel = node.selectedState {
            states.append(sel ? "selected" : "unselected")
        } else if node.isSelected {
            states.append("selected")
        }
        if !node.liveRegionOff, let live = node.liveRegion {
            states.append(live == .assertive ? "live-assertive" : "live-polite")
        }
        if node.clipsChildren { states.append("clips") }
        if !states.isEmpty { try fields.set(.states, states) }

        var emittedActions = node.actions.map(\.rawValue)
        for extra in node.extraActions where !emittedActions.contains(extra) {
            emittedActions.append(extra)
        }
        if !node.customActions.isEmpty && !emittedActions.contains("custom-action") {
            emittedActions.append("custom-action")
        }
        if !emittedActions.isEmpty { try fields.set(.actions, emittedActions) }
        if !node.customActions.isEmpty { try fields.setCustomActions(node.customActions) }
        if let sy = node.scrollY {
            try fields.set(.scroll, [round1(node.scrollX ?? 0), round1(sy), round1(node.scrollYMax ?? 0)])
        }
        if !node.isSecure, let sel = node.textSelection, sel.count == 4 {
            try fields.set(.selection, sel)
        }
        if let chars = node.characterCount {
            try fields.set(.chars, chars)
        }
    }

    /// The computed accessible name shared by native providers and the JSON tree.
    internal static func resolvedName(for node: AccessibilityNode) -> String? {
        if let label = node.label { return label }
        if node.role == .text {
            return node.isSecure ? nil : node.value
        }
        if namedByContainerContent(node.role) {
            if AccessibilityRoleRules.isReadThroughListItem(
                role: node.role,
                focusable: node.isFocusable,
                selected: node.isSelected || node.selectedState == true
            ) {
                return nil
            }
            var parts: [String] = []
            collectDescendantLabels(in: node.children, out: &parts)
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        }
        return nil
    }

    private static func namedByContainerContent(_ role: ElementRole) -> Bool {
        switch role {
        case .button, .checkbox, .link, .menuItem, .menuItemCheckbox, .menuItemRadio, .radio, .switchControl, .tab,
             .listItem, .option, .treeItem, .row, .gridCell, .cell, .rowHeader, .columnHeader, .heading, .alert, .status:
            return true
        default:
            return false
        }
    }

    private static func collectDescendantLabels(in children: [AccessibilityNode], out: inout [String]) {
        for child in children {
            if child.roleNameOverride == "list-marker" { continue }
            switch child.role {
            case .text:
                if let text = child.isSecure ? nil : (child.label ?? child.value), !text.isEmpty {
                    out.append(text)
                }
            case .image, .icon:
                if let label = child.label, !label.isEmpty {
                    out.append(label)
                }
            case .group:
                collectDescendantLabels(in: child.children, out: &out)
            default:
                break
            }
        }
    }

    public static func jsonString(from node: AccessibilityNode, pretty: Bool = false) -> String {
        let obj = dictionary(from: node)
        var opts: JSONSerialization.WritingOptions = [.sortedKeys]
        if pretty { opts.insert(.prettyPrinted) }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: opts),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func round1(_ v: Float) -> Double {
        Double((v * 10.0).rounded() / 10.0)
    }
}
