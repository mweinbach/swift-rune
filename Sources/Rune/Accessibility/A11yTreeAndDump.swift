import Foundation

// MARK: - Incremental Tree Diffing (`rune::a11y::tree`)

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
    public internal(set) var revision: SemanticRevision = .none
    public var isFullTree: Bool
    /// A changed viewport carries its children in current window coordinates.
    /// Descendants translated only by scrolling are not repeated as changes.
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
    case mounted(TextUTF8Key)
    static func runtime(_ path: String) -> Self { .mounted(TextUTF8Key(path)) }
    indirect case scoped(parent: Self?, id: TextUTF8Key, occurrence: Int)

    init(_ node: AccessibilityNode, parent: Self?, occurrences: inout [TextUTF8Key: Int]) {
        if let path = node.runtimePath {
            self = .runtime(path)
        } else {
            let key = TextUTF8Key(node.id)
            let occurrence = occurrences[key, default: 0]
            occurrences[key] = occurrence + 1
            self = .scoped(parent: parent, id: key, occurrence: occurrence)
        }
    }

    static func walk(_ root: AccessibilityNode, _ visit: (AccessibilityNode, Self) -> Void) {
        walkContent(root) { node, identity, _ in visit(node, identity) }
    }

    /// Swift adapters consume window-space rectangles. Compare them in
    /// scroll-content space so moving a viewport only changes its own record,
    /// pinned descendants, clipped bounds and independently anchored content.
    static func walkContent(_ root: AccessibilityNode, _ visit: (AccessibilityNode, Self, Vec2) -> Void) {
        func walkNode(_ node: AccessibilityNode, parent: Self?, occurrences: inout [TextUTF8Key: Int], shift: Vec2) {
            let id = Self(node, parent: parent, occurrences: &occurrences)
            visit(node, id, shift)
            var content = shift
            if let own = node.viewportScroll?.contentShift {
                content.x += own.x
                content.y += own.y
            }
            var children: [TextUTF8Key: Int] = [:]
            for child in node.children { walkNode(child, parent: id, occurrences: &children, shift: content) }
        }
        var roots: [TextUTF8Key: Int] = [:]
        walkNode(root, parent: nil, occurrences: &roots, shift: .zero)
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
        var fingerprint: UInt64
        let order: Int
        let children: Int
        let geometry: Int
        let shift: Vec2
    }
    private var previous: [AccessibilityIdentity: CachedNode] = [:]
    private var liveModal: [AccessibilityIdentity: ModalLiveState] = [:]
    private var previousLiveSigs: [AccessibilityIdentity: UInt64] = [:]
    private var needsFullTree: Bool = true
    internal var lastFrame: AccessibilityFrameStamp?
    private var redirectsFocus = false
    private(set) var memory = RuntimeCacheGauge()
    private var sentPayloadBytes = 0

    /// Swift adapters keep independent sent tables. Projection templates
    /// shared by those readers have their own lease on the same heap gauge.
    var estimatedBytes: Int {
        PaintKeep.bytes(previous) + PaintKeep.bytes(liveModal)
            + PaintKeep.bytes(previousLiveSigs) + sentPayloadBytes
    }

    var sentCapacity: Int { previous.capacity }

    func rest() {
        AccessibilityBufferTrim.dictionary(&previous, floor: 64)
        AccessibilityBufferTrim.dictionary(&liveModal, floor: 16)
        AccessibilityBufferTrim.dictionary(&previousLiveSigs, floor: 16)
        memory.set(RuntimeCacheGauge.accessibility, estimatedBytes)
    }

    internal func alreadyPublished(_ stamp: AccessibilityFrameStamp?) -> Bool {
        guard !needsFullTree, !held, let stamp, stamp == lastFrame else { return false }
        lastChanges = AccessibilityChanges()
        return true
    }
    /// Swift publishes focus on the nodes themselves. For a move between
    /// ordinary leaves, update only those two records in the original tree order.
    /// Proxies, composite controls, links and editors require full resolution.
    internal func focusUpdate<State>(_ stamp: AccessibilityFrameStamp?, runtime: Runtime<State>,
                                     windowTitle: String) -> AccessibilityTreeUpdate? {
        guard !needsFullTree, !held, !redirectsFocus, liveModal.isEmpty,
              let stamp, let lastFrame, stamp.focus != lastFrame.focus,
              stamp.source === lastFrame.source, stamp.content == lastFrame.content,
              stamp.presentation == lastFrame.presentation, stamp.link == nil, lastFrame.link == nil,
              runtime.a11yModalGatePath == nil, runtime.nodeByPath.count == runtime.flatNodes.count,
              let cache = runtime.accessibilityProjectionCache else { return nil }

        var changed: [(AccessibilityIdentity, Int, AccessibilityNode)] = []
        for path in [lastFrame.focus, stamp.focus].compactMap({ $0 }) {
            let id = AccessibilityIdentity.mounted(path)
            guard let prior = previous[id], let index = runtime.nodeByPath[path.source],
                  !runtime.scene.isExiting(runtime.flatNodes[index].nodeId),
                  var leaf = cache.focusLeaf(at: index, path: path) else { return nil }
            // A second reader can have sampled a different secure tree or a
            // deferred web branch. Only apply the move to the exact published leaf.
            leaf.isFocused = path == lastFrame.focus
            guard prior.fingerprint == fingerprint(leaf, windowTitle: prior.order == 0 ? windowTitle : nil),
                  prior.geometry == Self.geometry(of: leaf, shift: prior.shift) else { return nil }
            leaf.isFocused.toggle()
            changed.append((id, prior.order, leaf))
        }
        changed.sort { $0.1 < $1.1 }
        for (id, order, leaf) in changed {
            previous[id]?.fingerprint = fingerprint(leaf, windowTitle: order == 0 ? windowTitle : nil)
        }
        self.lastFrame = stamp
        lastChanges = AccessibilityChanges()
        revision.advance()
        var update = AccessibilityTreeUpdate(windowTitle: windowTitle, isFullTree: false,
                                              updatedNodes: changed.map { $0.2 }, removedIDs: [], changes: lastChanges)
        update.revision = revision
        return update
    }

    private var revision: SemanticRevision = .none

    internal func published(path: String) -> Bool {
        !needsFullTree && previous[.runtime(path)] != nil
    }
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
        lastFrame = nil
        liveModal.removeAll()
        previousLiveSigs.removeAll()
        sentPayloadBytes = 0
        memory.release()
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
            if parts.last.map({ TextUTF8Key.equalBytes($0, tv) }) != true { parts.append(tv) }
        }
        if !isSecure, let desc = descendantText, !desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let td = desc.trimmingCharacters(in: .whitespacesAndNewlines)
            if parts.last.map({ TextUTF8Key.equalBytes($0, td) }) != true { parts.append(td) }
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
        diffProjected(root: root, windowTitle: windowTitle, announcement: announcement, now: now,
                      cache: nil, byPath: [:])
    }

    /// Only the runtime that just produced the tree can certify retained
    /// semantics. Caller-supplied nodes always get independent fingerprints.
    internal func diffProjected(root: AccessibilityNode, windowTitle: String,
                                announcement: AccessibilityAnnouncement?, now: Double,
                                cache: AccessibilityProjectionCache?, byPath: [String: Int]) -> AccessibilityTreeUpdate? {
        lastFrame = nil
        let full = needsFullTree
        redirectsFocus = root.proxyFlags.contains(.focusInSubtree)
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
        Self.syncModalLiveState(
            liveModal: &liveModal,
            previousLiveSigs: previousLiveSigs,
            currentVisibleLive: currentVisibleLive,
            modalHiddenLive: modalHiddenLive,
            isFullTree: full
        )

        previousLiveSigs = currentVisibleLive
        // Proxy clipping can alter text positions after a template was
        // emitted. Focus proxies can also rewrite otherwise ordinary leaves.
        let templates = redirectsFocus || root.proxyFlags.contains(.geometryInSubtree) ? nil : cache
        var next: [AccessibilityIdentity: CachedNode] = [:]
        next.reserveCapacity(previous.count)
        var payloadBytes = 0
        var updated: [AccessibilityNode] = []
        var structureChanged = full
        var moved = false
        AccessibilityIdentity.walkContent(root) { rawNode, identity, shift in
            var node = rawNode
            let muted: Bool
            if case .muted = liveModal[identity] {
                muted = true
                node.liveRegion = nil
                node.liveRegionOff = true
            } else {
                muted = false
            }
            let children = Self.childOrder(of: node)
            let geometry = Self.geometry(of: node, shift: shift)
            var fp: UInt64
            if !next.isEmpty, !muted, let templates, let path = node.runtimePath, let i = byPath[path] {
                fp = templates.contentFingerprint(at: i, path: path, focused: node.isFocused) {
                    fingerprint(node, windowTitle: nil)
                }
            } else {
                fp = fingerprint(node, windowTitle: next.isEmpty ? windowTitle : nil)
            }
            if muted { fp ^= 0x9e37_79b9_7f4a_7c15 }
            // A scoped identity owns one indirect box. Ancestor references
            // and the source path of a mounted identity share their storage.
            if case .scoped = identity {
                payloadBytes += MemoryLayout<(AccessibilityIdentity?, TextUTF8Key, Int)>.stride
            }
            if node.id.utf8.count >= MemoryLayout<String>.size { payloadBytes += node.id.utf8.count }
            let prior = previous[identity]
            let carriesHeldWords = wasHeld && (next.isEmpty || node.id == Self.announcerID)
            next[identity] = CachedNode(id: node.id, fingerprint: fp, order: next.count, children: children,
                                        geometry: geometry, shift: shift)
            let reordered = prior?.children != children
            let repositioned = prior.map { $0.geometry != geometry } ?? false
            if full || carriesHeldWords || prior?.fingerprint != fp || reordered || repositioned {
                updated.append(node)
            }
            if reordered { structureChanged = true }
            if !full && repositioned { moved = true }
        }

        let missing = previous.filter { next[$0.key] == nil }
        var removed = Set<TextUTF8Key>()
        if !missing.isEmpty {
            structureChanged = true
            let remaining = Set(next.values.map { TextUTF8Key($0.id) })
            let counts = Dictionary(previous.values.map { (TextUTF8Key($0.id), 1) }, uniquingKeysWith: +)
            for (identity, old) in missing {
                // A surviving namesake must remain addressable. A runtime node also has its
                // precise path; manually constructed trees expose the supplied IDs alone.
                let key = TextUTF8Key(old.id)
                if case .mounted(let path) = identity, remaining.contains(key) || counts[key, default: 0] > 1 {
                    removed.insert(path)
                } else if !remaining.contains(key) {
                    removed.insert(key)
                }
            }
        }

        previous = next
        sentPayloadBytes = payloadBytes
        if AccessibilityBufferTrim.oversized(previous.capacity, previous.count)
            || AccessibilityBufferTrim.oversized(liveModal.capacity, liveModal.count) {
            rest()
        } else {
            memory.set(RuntimeCacheGauge.accessibility, estimatedBytes)
        }
        needsFullTree = false
        held = hold
        lastChanges = AccessibilityChanges(structure: structureChanged, moved: moved)

        if !full && updated.isEmpty && missing.isEmpty {
            return nil
        }
        revision.advance()
        var update = AccessibilityTreeUpdate(
            windowTitle: windowTitle,
            isFullTree: full,
            updatedNodes: updated,
            removedIDs: removed.map(\.source).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) },
            changes: lastChanges
        )
        update.revision = revision
        return update
    }

    /// Keep enough metadata to distinguish a reordered child list from moved bounds
    /// or a changed label without retaining a second copy of the reader tree.
    private static func childOrder(of node: AccessibilityNode) -> Int {
        guard !node.children.isEmpty else { return 0 }
        var h = Hasher()
        h.combine(node.children.count)
        for child in node.children {
            h.combine(child.runtimePath != nil)
            h.combine(TextUTF8Key(child.runtimePath ?? child.id))
        }
        return h.finalize()
    }

    private static func geometry(of node: AccessibilityNode, shift: Vec2) -> Int {
        var h = Hasher()
        h.combine(node.bounds?.translated(shift))
        h.combine(node.viewportScroll?.contentShift)
        // The viewport's origin transforms its descendants. Caller-owned proxy
        // metrics alone do not imply a translation.
        h.combine(node.viewportScroll?.x?.offset)
        h.combine(node.viewportScroll?.y.offset)
        return h.finalize()
    }

    private func fingerprint(_ node: AccessibilityNode, windowTitle: String?) -> UInt64 {
        var h = Hasher()
        h.combine(windowTitle.map(TextUTF8Key.init))
        h.combine(TextUTF8Key(node.id))
        h.combine(node.testId.map(TextUTF8Key.init))
        h.combine(node.role)
        h.combine(node.roleNameOverride.map(TextUTF8Key.init))
        h.combine(node.roleDescription.map(TextUTF8Key.init))
        h.combine(node.label.map(TextUTF8Key.init))
        h.combine(node.value.map(TextUTF8Key.init))
        h.combine(node.help.map(TextUTF8Key.init))
        h.combine(node.isFocused)
        h.combine(node.isFocusable)
        h.combine(node.isSelected)
        h.combine(node.isExpanded)
        h.combine(node.level)
        h.combine(node.placeholder.map(TextUTF8Key.init))
        h.combine(node.range?.value)
        h.combine(node.range?.min)
        h.combine(node.range?.max)
        h.combine(node.range?.step)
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
        h.combine(node.keyboardShortcut.map(TextUTF8Key.init))
        h.combine(node.url.map(TextUTF8Key.init))
        h.combine(node.activeDescendantKey)
        h.combine(node.controls.count)
        for id in node.controls { h.combine(TextUTF8Key(id)) }
        h.combine(node.owns.count)
        for id in node.owns { h.combine(TextUTF8Key(id)) }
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
        h.combine(node.documentSelection)
        h.combine(node.characterCount)
        h.combine(node.isModal)
        h.combine(node.isSecure)
        h.combine(node.proxyScroll)
        h.combine(node.viewportScroll)
        h.combine(node.runMap)
        h.combine(node.drawnLines)
        h.combine(node.characterLengths)
        h.combine(node.characterPositions)
        h.combine(node.characterWidths)
        h.combine(node.wordStarts)
        h.combine(node.isRightToLeft)
        h.combine(node.proxyFlags.contains(.explicitActions))
        h.combine(node.actions)
        h.combine(node.customActions.count)
        for custom in node.customActions {
            h.combine(custom.id)
            h.combine(TextUTF8Key(custom.name))
            h.combine(TextUTF8Key(custom.description))
        }
        h.combine(node.extraActions)
        if let selection = node.documentSelection {
            h.combine(TextUTF8Key(selection.anchor.path))
            h.combine(TextUTF8Key(selection.focus.path))
            h.combine(TextUTF8Key(selection.focusText))
        }
        return UInt64(bitPattern: Int64(h.finalize()))
    }
}

// MARK: - 3. Nested Accessibility JSON Dump (`rune::a11y::dump`)

enum AccessibilityDumpField: String, CodingKey {
    case key, role, roleDescription, bounds, path, name, value, description, placeholder, actions, customActions, states, busy, focusable
    case range, level, position, setSize, listStyle, ordered, listStart, rowCount, columnCount, rowIndex, columnIndex, rowSpan, columnSpan
    case shortcut, url, activeDescendant, controls, owns, hasPopup, orientation, autoComplete, current
    case sort, scroll, selection, chars, selectionPaths, selectionUTF16, caretText
    case anchor, selectable, documentText, inlineStart, inlineEnd, inlineHref, pageScrollX, pageContentWidth, font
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
    var forBrowser = false

    mutating func set(_ field: AccessibilityDumpField, _ value: String) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: Bool) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: Int) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: Float) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: [String]) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: [Double]) { values[field.rawValue] = value }
    mutating func set(_ field: AccessibilityDumpField, _ value: [Int]) { values[field.rawValue] = value }

    mutating func setRange(_ range: A11yRange) {
        // A mixed range has a textual value and no numeric current value.
        // Preserve any usable bounds and step instead of failing the tree.
        // The browser delta protocol handles malformed numbers by resyncing.
        func number(_ value: Double?) -> Any {
            guard let value, value.isFinite || forBrowser else { return NSNull() }
            return value
        }
        values["range"] = [number(range.value), number(range.min), number(range.max), number(range.step)]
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
        project(node, isRoot: isRoot, forBrowser: forBrowser, syntheticPath: syntheticPath, tooling: false)
    }

    /// Unlike native adapters, inspection always has a window above the
    /// mounted nodes, even if only one node survives semantic projection.
    static func toolingWindow(
        content: AccessibilityNode, title: String?, viewport: Vec2,
        tooltip: (text: String, rect: SIMD4<Float>)?, announcement: AccessibilityAnnouncement
    ) -> [String: Any] {
        let wrapped = content.runtimePath == nil && content.id == "root" && content.role == .group
        var children = wrapped ? content.children : [content]
        if let (text, rect) = tooltip {
            children.append(AccessibilityNode(
                id: "", role: .tooltip, label: text,
                frame: .fromXYWH(rect.x, rect.y, rect.z, rect.w)
            ))
        }
        children.append(AccessibilityTreeState.announcerNode(announcement, holdWords: false))
        return toolingDictionary(from: AccessibilityNode(
            id: "", role: .window, label: title?.isEmpty == false ? title : nil,
            frame: .fromXYWH(0, 0, viewport.x, viewport.y), children: children
        ))
    }

    /// AccessKit emits the kebab-case name of its resolved role. Native
    /// and browser projections keep the Swift and ARIA names respectively.
    private static func toolingRole(_ role: String) -> String {
        switch role {
        case "text", "mark": "label"
        case "img", "icon": "image"
        case "checkbox": "check-box"
        case "radio": "radio-button"
        case "radiogroup": "radio-group"
        case "textbox": "text-input"
        case "searchbox": "search-input"
        case "combobox": "combo-box"
        case "spinbutton": "spin-button"
        case "progressbar": "progress-indicator"
        case "separator": "splitter"
        case "option": "list-box-option"
        case "listitem": "list-item"
        case "listbox": "list-box"
        case "treeitem": "tree-item"
        case "treegrid": "tree-grid"
        case "gridcell": "grid-cell"
        case "columnheader": "column-header"
        case "rowheader": "row-header"
        case "rowgroup": "row-group"
        case "menuitem": "menu-item"
        case "menubar": "menu-bar"
        case "tablist": "tab-list"
        case "tabpanel": "tab-panel"
        case "alertdialog": "alert-dialog"
        case "contentinfo": "content-info"
        default: role
        }
    }

    /// Command-line trees use AccessKit's action names and stable order.
    /// Direct Swift and browser callers retain the native `press` spelling.
    static func toolingDictionary(from node: AccessibilityNode) -> [String: Any] {
        project(node, isRoot: true, forBrowser: false, syntheticPath: nil, tooling: true)
    }

    private static func project(
        _ node: AccessibilityNode, isRoot: Bool, forBrowser: Bool, syntheticPath: String?, tooling: Bool,
        protectedAncestor: Bool = false
    ) -> [String: Any] {
        var fields = AccessibilityDictionaryFields(forBrowser: forBrowser)
        if let rect = node.bounds {
            let bounds = [rect.x, rect.y, rect.width, rect.height]
            fields.values["bounds"] = tooling ? bounds.map(toolingCoordinate) : bounds.map(round1)
        }
        writeShallow(node, isRoot: isRoot, forBrowser: forBrowser, syntheticPath: syntheticPath, to: &fields)
        if tooling {
            if let role = fields.values["role"] as? String { fields.values["role"] = toolingRole(role) }
            // Runtime paths identify unkeyed targets for event dispatch.
            // The diagnostic key field contains only author IDs.
            if node.id == node.runtimePath || (node.id.isEmpty && node.runtimePath == nil) {
                fields.values.removeValue(forKey: "key")
            }
        }
        // Native clients can announce a secure control's own label. Diagnostics
        // must omit that text, along with text from synthetic children and portals.
        let redact = tooling && (protectedAncestor || node.isSecure)
        if redact {
            for key in ["name", "value", "description", "placeholder", "url", "selection",
                        "selectionPaths", "selectionUTF16", "caretText", "chars", "spellingErrors"] {
                fields.values.removeValue(forKey: key)
            }
        }
        if !redact, !forBrowser {
            let words = node.spellingErrors
            if !words.isEmpty { fields.values["spellingErrors"] = words }
        }
        if redact, let states = fields.values["states"] as? [String] {
            let kept = states.filter { $0 != "spelling-error" }
            fields.values["states"] = kept.isEmpty ? nil : kept
        }
        if tooling, let actions = fields.values["actions"] as? [String] {
            let names = actions.map { $0 == AccessibilityAction.press.rawValue ? "click" : $0 }
            let supported = Set(names)
            var ordered = canonicalActions.filter { supported.contains($0) }
            for name in names where !ordered.contains(name) { ordered.append(name) }
            fields.values["actions"] = ordered
        }
        if !node.children.isEmpty {
            fields.values["children"] = node.children.enumerated().map { index, child in
                // Terminal lines and other derived children can share author IDs in separate subtrees.
                let path = forBrowser && child.runtimePath == nil
                    ? "\(node.runtimePath ?? syntheticPath ?? node.id)#a11y-\(index)" : nil
                return project(child, isRoot: false, forBrowser: forBrowser, syntheticPath: path,
                               tooling: tooling, protectedAncestor: redact)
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
        // The live announcer needs a stable browser ID, but has no author_id
        // in the native dump. A mounted status may use the same authored key.
        if forBrowser || node.role != .status || node.runtimePath != nil || node.id != AccessibilityTreeState.announcerID {
            try fields.set(.key, node.id)
        }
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
            if resolvedRole == "list", let start = node.listStart {
                try fields.set(.ordered, true)
                if start != 1 { try fields.set(.listStart, Int(clamping: start)) }
            }
        }
        // Static text nodes carry their content in `name` (`Role::Label`); never emit `value` for `.text` or secure fields (`dump.rs:51`).
        if node.role != .text && !node.isSecure, let val = node.value {
            try fields.set(.value, val)
        }
        if let help = node.help, help != node.label { try fields.set(.description, help) }
        if let placeholder = node.placeholder { try fields.set(.placeholder, placeholder) }
        // A mixed slider has no current numeric value. Keep its description
        // and actions in browser mirrors, omitting numeric attributes.
        if let range = node.range, !forBrowser || !range.value.isNaN {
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
        if let rs = node.rowSpan, !forBrowser || rs > 1 { try fields.set(.rowSpan, rs) }
        if let cs = node.columnSpan, !forBrowser || cs > 1 { try fields.set(.columnSpan, cs) }
        if let raw = node.keyboardShortcut, let shortcut = forBrowser ? WebAccessibilityShortcuts.normalize(raw) : raw {
            try fields.set(.shortcut, shortcut)
        }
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
        if node.isBusy { states.append("busy") }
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
        if node.isSpellingError { states.append("spelling-error") }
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
        if let range = node.verticalScroll {
            func rounded(_ value: Double) -> Double {
                let scaled = value * 10
                return scaled.isFinite ? scaled.rounded() / 10 : value
            }
            let x = node.horizontalScroll?.offset ?? Double(node.scrollX ?? 0)
            try fields.set(.scroll, [rounded(x), rounded(range.offset), rounded(range.max)])
        }
        if !node.isSecure, let sel = node.textSelection, sel.count == 4 {
            try fields.set(.selection, sel)
            if let document = node.documentSelection {
                try fields.set(.selectionPaths, [document.anchor.path, document.focus.path])
                try fields.set(.selectionUTF16, [document.anchorUTF16, document.focusUTF16])
                try fields.set(.caretText, document.focusText)
            }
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

    // tree.rs snaps AccessKit bounds to 1/32 point before dump.rs
    // rounds to a single decimal in double precision.
    private static func toolingCoordinate(_ v: Float) -> Double {
        let snapped = (Double(v) * 32).rounded() / 32
        return (snapped * 10).rounded() / 10
    }

    private static func round1(_ v: Float) -> Double {
        Double((v * 10.0).rounded() / 10.0)
    }
}
