import Foundation

#if os(macOS) && canImport(AppKit)
import AppKit
#endif

// MARK: - Cross-Platform Runtime Accessibility Projection & Action Dispatch

/// Physical parentage remains available for geometry and labelled-by references. During
/// projection a presentational container passes its descendants to the semantic parent,
/// while skipping a hidden container discards its entire subtree.
internal struct AccessibilityTreeEdges {
    enum Projection {
        case node(ElementRole)
        case descendants(scrolls: Bool)
        case hidden
    }

    var roots: [Int] = []
    private var childOffsets: [Int] = []
    private var childSlots: [Int] = []

    init(count: Int, parent: (Int) -> Int?) {
        rebuild(count: count, parent: parent)
    }

    mutating func rebuild(count: Int, parent: (Int) -> Int?) {
        roots.removeAll(keepingCapacity: true)
        childOffsets.removeAll(keepingCapacity: true)
        childOffsets.append(contentsOf: repeatElement(0, count: count + 1))
        var totalChildren = 0
        for index in 0..<count {
            if let p = parent(index), p != index, p >= 0, p < count {
                childOffsets[p + 1] += 1
                totalChildren += 1
            } else {
                roots.append(index)
            }
        }
        for i in 0..<count {
            childOffsets[i + 1] += childOffsets[i]
        }
        childSlots.removeAll(keepingCapacity: true)
        childSlots.append(contentsOf: repeatElement(0, count: totalChildren))
        if totalChildren > 0 {
            var cursor = childOffsets
            for index in 0..<count {
                if let p = parent(index), p != index, p >= 0, p < count {
                    let pos = cursor[p]
                    childSlots[pos] = index
                    cursor[p] = pos + 1
                }
            }
        }
    }

    var estimatedBytes: Int {
        PaintKeep.bytes(roots) + PaintKeep.bytes(childOffsets) + PaintKeep.bytes(childSlots)
    }

    var oversized: Bool {
        AccessibilityBufferTrim.oversized(childOffsets.capacity, childOffsets.count)
            || AccessibilityBufferTrim.oversized(childSlots.capacity, childSlots.count)
            || AccessibilityBufferTrim.oversized(roots.capacity, roots.count)
    }

    mutating func rest(valid: Bool) {
        if valid {
            AccessibilityBufferTrim.array(&roots, floor: 64)
            AccessibilityBufferTrim.array(&childOffsets, floor: 64)
            AccessibilityBufferTrim.array(&childSlots, floor: 64)
        } else {
            roots = []
            childOffsets = []
            childSlots = []
        }
    }

    @inline(__always)
    func children(of index: Int) -> ArraySlice<Int> {
        childSlots[childOffsets[index]..<childOffsets[index + 1]]
    }

    static func hasAncestorOrSelf(_ index: Int, count: Int, parent: (Int) -> Int?, matching: (Int) -> Bool) -> Bool {
        var i: Int? = index
        for _ in 0..<count {
            guard let j = i, (0..<count).contains(j) else { break }
            if matching(j) { return true }
            i = parent(j)
        }
        return false
    }

    func project<Indices: Collection>(_ indices: Indices, insideScroll: Bool, projection: (Int) -> Projection,
                 build: (Int, Bool, ElementRole) -> AccessibilityNode) -> [AccessibilityNode] where Indices.Element == Int {
        var nodes: [AccessibilityNode] = []
        nodes.reserveCapacity(indices.count)
        func append(_ range: ArraySlice<Int>, insideScroll: Bool) {
            for i in range {
                switch projection(i) {
                case let .node(role): nodes.append(build(i, insideScroll, role))
                case let .descendants(scrolls): append(children(of: i), insideScroll: insideScroll || scrolls)
                case .hidden: continue
                }
            }
        }
        for i in indices {
            switch projection(i) {
            case let .node(role): nodes.append(build(i, insideScroll, role))
            case let .descendants(scrolls): append(children(of: i), insideScroll: insideScroll || scrolls)
            case .hidden: continue
            }
        }
        return nodes
    }
}

/// Counts actual work rather than elapsed time when testing incremental projections.
struct AccessibilityProjectionStats {
    var nodesBuilt = 0
    var nodesReused = 0
    var subtreesReused = 0
    var fingerprintsReused = 0
    var geometryReads = 0
}

// Allocate arrays on the first accessibility read. Across commits only move
// complete spans with unchanged authoring, topology and inherited state.
final class AccessibilityProjectionCache {
    var stats: AccessibilityProjectionStats { current.stats }
    var retainedNodeCapacity: Int { current.mounts.capacity }
    let frameIndex = AccessibilityFrameIndex()
    private var current = AccessibilityProjectionRead()
    fileprivate private(set) var generation: UInt64 = 0

    private(set) var memory = RuntimeCacheGauge()
    var estimatedBytes: Int { frameIndex.estimatedBytes + current.estimatedBytes }

    func syncGauge() {
        guard !current.inUse else { return }
        memory.set(RuntimeCacheGauge.accessibility, estimatedBytes)
    }

    func rest() {
        guard !current.inUse else { return }
        current.rest()
        frameIndex.rest()
        syncGauge()
    }

    // A mirror's last stamp should never keep the old projection alive
    // after deactivation or a synchronous editor-triggered replacement.
    fileprivate final class ReadIdentity {}

    struct ReadStamp: Equatable {
        fileprivate let storage: ReadIdentity
        fileprivate let snapshot: UInt64

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.storage === rhs.storage && lhs.snapshot == rhs.snapshot
        }
    }

    /// A mirror may reuse semantic work only if it observed the immediately preceding read.
    var completedRead: ReadStamp? {
        current.inUse ? nil : ReadStamp(storage: current.identity, snapshot: current.snapshot)
    }

    /// A focus-only publication must not mutate the projection cache. Another
    /// reader may still use that snapshot or hold its child arrays.
    func focusLeaf(at index: Int, path: TextUTF8Key) -> AccessibilityNode? {
        guard !current.inUse, current.slots.indices.contains(index),
              let template = current.slots[index].template, template.snapshot == current.snapshot,
              template.node.children.isEmpty, template.node.isFocusable,
              template.node.activeDescendant == nil, template.node.proxyFlags.isEmpty,
              let source = template.node.runtimePath, TextUTF8Key.equalBytes(source, path.source)
        else { return nil }
        return template.node
    }

    /// The mounted template owns the semantic fields. Paint can update its
    /// bounds or focus without invalidating its authoring. The diff compares
    /// geometry and child order separately, and only the root uses the title.
    func contentFingerprint(at index: Int, path: String, focused: Bool, build: () -> UInt64) -> UInt64 {
        guard !current.inUse, current.slots.indices.contains(index),
              let template = current.slots[index].template, template.snapshot == current.snapshot,
              !template.dependsOnChildren, template.node.isFocused == focused,
              let source = template.node.runtimePath, TextUTF8Key.equalBytes(source, path)
        else { return build() }
        if let saved = template.fingerprint, saved.focused == focused {
            current.stats.fingerprintsReused += 1
            return saved.value
        }
        let value = build()
        template.fingerprint = (focused, value)
        return value
    }

    fileprivate func beginRead() -> AccessibilityProjectionRead {
        let read = current.inUse ? AccessibilityProjectionRead() : current
        read.inUse = true
        return read
    }

    fileprivate func finishRead(_ read: AccessibilityProjectionRead) {
        read.inUse = false
        guard current === read else { return }
        read.finishRead()
        if read.oversized { read.rest() }
        syncGauge()
    }

    func committed<State>(from old: [Runtime<State>.FlatNode], to new: [Runtime<State>.FlatNode],
                          byID: [NodeId: Int], reusing memo: [AccessibilitySubtreeReuse.Span]) {
        generation &+= 1
        if current.inUse {
            // A field getter may commit or query the runtime while a read is in progress.
            current = AccessibilityProjectionRead()
        } else if !current.hasSnapshot(count: old.count) {
            current.committed(reusing: [])
        } else {
            current.committed(reusing: AccessibilitySubtreeReuse.ranges(from: old, to: new, byID: byID, memo: memo))
        }
        syncGauge()
    }
}

extension Runtime {
    func trimAccessibilityStorage() {
        accessibilityActivity.session?.tree.rest()
        accessibilityProjectionCache?.rest()
    }
}

private final class AccessibilityProjectionRead {
    lazy var identity = AccessibilityProjectionCache.ReadIdentity()
    var inUse = false
    var stats = AccessibilityProjectionStats()

    func hasSnapshot(count: Int) -> Bool {
        pending == nil && !slots.isEmpty && slots.count == count && edgesValid
    }

    fileprivate final class Template {
        var node: AccessibilityNode
        var snapshot: UInt64
        let controlName: String?
        let insideScroll: Bool
        let dependsOnChildren: Bool
        var branch: Branch?
        var fingerprint: (focused: Bool, value: UInt64)?

        var estimatedBytes: Int {
            // Children are values in a shared sibling array. Their own
            // templates account for deeper arrays, so never recurse here.
            typealias Fields = (AccessibilityNode, UInt64, String?, Bool, Bool, Branch?, (Bool, UInt64)?)
            var bytes = MemoryLayout<Fields>.stride + PaintKeep.bytes(node.children)
            bytes += PaintKeep.bytes(node.actions) + PaintKeep.bytes(node.customActions)
            bytes += PaintKeep.bytes(node.extraActions)
            if let branch { bytes += PaintKeep.bytes(branch.semanticOffsets) }
            // Labels and values usually share the element's backing strings.
            // The template holds their inline references, not a second copy.
            return bytes
        }

        init(node: AccessibilityNode, controlName: String?, insideScroll: Bool,
             dependsOnChildren: Bool, snapshot: UInt64) {
            self.dependsOnChildren = dependsOnChildren
            self.node = node
            self.snapshot = snapshot
            self.controlName = controlName
            self.insideScroll = insideScroll
        }
    }

    /// Physical indices relative to the retained root, in the projected tree's preorder.
    /// A control may have folded a decorative raw child into its accessible name.
    fileprivate struct Branch {
        let rawCount: Int
        let semanticOffsets: [Int]
    }

    fileprivate struct VirtualIndex {
        let places: VirtualRowPlaces<String>
        let mounted: Range<Int>
        /// `El.virtualRowSetPos` / eager `virtualize` set placement (upstream 42b15002b).
        let setSource: VirtualA11ySetSource

        init(_ list: RuntimeVirtualListState) {
            places = list.rowPlaces
            mounted = list.lastMountedRange
            setSource = list.a11ySetSource
        }

        func position(path: String, key: String?) -> Int? {
            var end = path.endIndex
            while end > path.startIndex {
                let previous = path.index(before: end)
                guard path[previous] == "/" else { break }
                end = previous
            }
            let prefix = path[..<end]
            let start = prefix.lastIndex(of: "/").map { prefix.index(after: $0) } ?? prefix.startIndex
            let segment = prefix[start...]
            if segment.first == "@", let i = places.index(of: String(segment.dropFirst())), mounted.contains(i) { return i }
            return key.flatMap { places.index(ofAuthoredKey: $0) }
        }
    }

    // These fields last for one mounted layout. Retained semantic nodes can refresh
    // their current presentation without copying the generic FlatNode or its element.
    fileprivate struct Mount {
        let parent: Int?
        let id: NodeId
        let path: String
        let rect: MotionRect
        let inert: Bool
    }
    fileprivate var mounts: [Mount] = []

    fileprivate struct Slot {
        var projection: AccessibilityTreeEdges.Projection?
        var inert = false
        var template: Template?
        var textRuns: AccessibilityRunCache?
    }

    fileprivate var slots: [Slot] = []
    fileprivate var retainedRanges: [(current: Range<Int>, previous: Range<Int>)] = []
    fileprivate var snapshot: UInt64 = 0
    fileprivate var relations: AccessibilityKeyIndex?
    private var edgesValid = false
    private var edges = AccessibilityTreeEdges(count: 0) { _ in nil }
    private var previousWebFocus: Bool?
    private var pending: [(current: Range<Int>, previous: Range<Int>)]?

    // Recount retained payloads on structural changes only. A geometry-
    // or focus-only pass can keep the entire semantic tree unchanged.
    fileprivate var payloadsChanged = false
    private var payloadBytes = 0

    var estimatedBytes: Int {
        var bytes = PaintKeep.bytes(mounts) + PaintKeep.bytes(slots) + edges.estimatedBytes
        bytes += PaintKeep.bytes(retainedRanges) + payloadBytes + (relations?.estimatedBytes ?? 0)
        if let pending { bytes += PaintKeep.bytes(pending) }
        return bytes
    }

    func finishRead() {
        guard payloadsChanged else { return }
        var bytes = 0
        for slot in slots {
            bytes += slot.template?.estimatedBytes ?? 0
            bytes += slot.textRuns?.estimatedBytes ?? 0
        }
        payloadBytes = bytes
        payloadsChanged = false
    }

    /// Walk temporaries are scoped locals. Only the reusable topology
    /// buffers can retain an unusually large previous frame.
    var oversized: Bool {
        edges.oversized || AccessibilityBufferTrim.oversized(mounts.capacity, mounts.count)
            || AccessibilityBufferTrim.oversized(slots.capacity, slots.count)
    }

    func rest() {
        if !edgesValid { mounts = [] }
        else { AccessibilityBufferTrim.array(&mounts, floor: 64) }
        edges.rest(valid: edgesValid)
        AccessibilityBufferTrim.array(&slots, floor: 64)
        AccessibilityBufferTrim.array(&retainedRanges, floor: 16)
        if pending != nil { AccessibilityBufferTrim.array(&pending!, floor: 16) }
    }

    func committed(reusing ranges: [(current: Range<Int>, previous: Range<Int>)]) {
        // Multiple commits may occur between accessibility reads, including memo settles.
        if pending != nil || ranges.isEmpty {
            slots = []
            payloadBytes = 0
        }
        pending = ranges
        relations = nil
        edgesValid = false
    }

    fileprivate func prepare(count: Int, webFocus: Bool, mount: (Int) -> Mount) -> AccessibilityTreeEdges {
        if pending != nil || slots.count != count || previousWebFocus != webFocus {
            payloadsChanged = true
            var next = [Slot](repeating: Slot(), count: count)
            retainedRanges = []
            if let pending, previousWebFocus == webFocus, !slots.isEmpty {
                retainedRanges = pending
                for span in pending {
                    next.replaceSubrange(span.current, with: slots[span.previous])
                }
            }
            slots = next
            pending = nil
            previousWebFocus = webFocus
        }
        if edgesValid {
            // Focus, live text, scrolling or an independent adapter can read
            // the same layout again, including trees without any memo spans.
            retainedRanges = [(0..<count, 0..<count)]
            return edges
        }
        mounts.removeAll(keepingCapacity: true)
        mounts.reserveCapacity(count)
        for i in 0..<count { mounts.append(mount(i)) }
        edges.rebuild(count: count) { mounts[$0].parent }
        edgesValid = true
        return edges
    }
}

public extension AccessibilityTreeBuilder {
    /// Projects a flattened `[ElementInfo]` array from `Runtime.elements()` into a nested `AccessibilityNode` tree.
    /// Secure text fields (`securePaths.contains(path)` or `role == .textInput && text == nil`) never leak `value`.
    static func project(
        elements: [ElementInfo],
        focusedPath: String?,
        viewport: Vec2,
        securePaths: Set<String> = []
    ) -> AccessibilityNode {
        let edges = AccessibilityTreeEdges(count: elements.count) { elements[$0].parentIndex }
        var keyIndex: AccessibilityKeyIndex?
        func relations() -> AccessibilityKeyIndex {
            if let keyIndex { return keyIndex }
            let built = AccessibilityKeyIndex(count: elements.count, roots: edges.roots, children: edges.children) {
                (elements[$0].parentIndex, elements[$0].key, elements[$0].path)
            }
            keyIndex = built
            return built
        }
        func isElementSecure(_ i: Int) -> Bool {
            let info = elements[i]
            return info.secure || securePaths.contains(info.path) || (info.a11yInput?.isInput == true && info.text == nil)
        }
        func isElementReadOnly(_ i: Int) -> Bool {
            var walk: Int? = i
            while let cur = walk, elements.indices.contains(cur) {
                if elements[cur].a11yInput?.readOnly == true { return true }
                walk = elements[cur].parentIndex
            }
            return false
        }
        func isElementDisabled(_ i: Int) -> Bool {
            var walk: Int? = i
            while let cur = walk, elements.indices.contains(cur) {
                let info = elements[cur]
                if info.disabled || info.a11yInput?.ariaDisabled == true { return true }
                walk = info.parentIndex
            }
            return false
        }
        func isElementHardDisabled(_ i: Int) -> Bool {
            var walk: Int? = i
            while let cur = walk, elements.indices.contains(cur) {
                if elements[cur].disabled { return true }
                walk = elements[cur].parentIndex
            }
            return false
        }
        func hasSecureAncestor(_ i: Int) -> Bool {
            var walk = elements[i].parentIndex
            while let p = walk, elements.indices.contains(p) {
                if isElementSecure(p) { return true }
                walk = elements[p].parentIndex
            }
            return false
        }
        func projection(_ i: Int) -> AccessibilityTreeEdges.Projection {
            let info = elements[i]
            if info.a11yHidden || info.a11yInput?.hidden == true || info.exiting || info.opacity <= 0.01 || hasSecureAncestor(i) { return .hidden }
            if info.a11yInput?.modalMember == false && !info.modalAncestor { return .hidden }
            let input = info.a11yInput
            let takesFocus = info.focusable && !isElementHardDisabled(i)
            let keyboardTarget = takesFocus && !info.inert &&
                (info.role != .presentation || input?.explicitFocus == true)
            let role = AccessibilityRoleRules.projectedRole(
                info.role,
                keyed: info.key != nil || info.testId != nil || (info.role == .group && input?.proxy?.viewport == true),
                labelled: AccessibilityNameSource.nonblank(info.label) != nil,
                pressable: input?.rolePressable == true,
                takesFocus: takesFocus,
                keyboardTarget: keyboardTarget,
                input: input?.isInput == true,
                modal: input?.isModal == true,
                scrolls: input?.scrolls == true,
                hasText: AccessibilityNameSource.nonblank(info.text) != nil,
                hasImage: input?.hasImage == true,
                terminal: input?.hasTerminalGrid == true,
                rawRole: input?.rawRole,
                explicitGroup: input?.explicitGroup == true,
                hasRoleDescription: AccessibilityNameSource.nonblank(input?.roleDescription) != nil,
                hasCustomActions: input?.customActions.isEmpty == false,
                secure: isElementSecure(i),
                multiline: input?.multiline == true
            )
            guard let role else { return .descendants(scrolls: input?.scrolls == true) }
            return .node(role)
        }

        func words(_ index: Int) -> String? {
            AccessibilityNameSource.words(of: index, source: { AccessibilityNameSource(elements[$0], securePaths: securePaths) },
                                           children: { edges.children(of: $0) })
        }

        func contentWords(_ index: Int) -> String? {
            AccessibilityNameSource.contentWords(of: index, source: { AccessibilityNameSource(elements[$0], securePaths: securePaths) },
                                                  children: { edges.children(of: $0) })
        }

        func inTree(_ j: Int) -> Bool {
            var walk: Int? = j
            while let cur = walk, elements.indices.contains(cur) {
                let info = elements[cur]
                if info.a11yHidden || info.a11yInput?.hidden == true || info.exiting || info.opacity <= 0.01 { return false }
                if cur != j && isElementSecure(cur) { return false }
                if info.a11yInput?.modalMember == false && !info.modalAncestor { return false }
                walk = info.parentIndex
            }
            if case .node = projection(j) { return true }
            return false
        }

        func hasDelegatedAncestor(_ i: Int) -> Bool {
            guard !isElementDisabled(i) else { return false }
            var walk = elements[i].parentIndex
            while let p = walk, elements.indices.contains(p) {
                let info = elements[p]
                if info.inert || info.exiting || info.a11yInput?.modalMember == false { return false }
                if !isElementDisabled(p) && info.a11yInput?.hasActionDelegate == true {
                    return true
                }
                walk = info.parentIndex
            }
            return false
        }

        func build(_ idx: Int, insideScroll: Bool, semanticRole: ElementRole) -> AccessibilityNode {
            let info = elements[idx]
            let isSecure = isElementSecure(idx)
            let input = info.a11yInput
            let outsideModal = input?.modalMember == false
            let inert = outsideModal
                ? AccessibilityTreeEdges.hasAncestorOrSelf(idx, count: elements.count, parent: { elements[$0].parentIndex }, matching: { elements[$0].a11yInput?.explicitInert == true })
                : info.inert
            let isAriaDisabled = input?.ariaDisabled == true
            let effectivelyDisabled = isElementDisabled(idx)
            let allowed = !outsideModal && !inert
            let enabled = !effectivelyDisabled && allowed
            let focusAllowed = !isElementHardDisabled(idx) && allowed
            let isReadOnly = isElementReadOnly(idx) || (input?.isInput == true && input?.editable == false)

            let isTextField = input?.isInput == true
                || (isSecure && (info.role == .textInput || info.role == .searchbox || info.role == .combobox || info.role == .spinbutton))
            let resolvedRole = isTextField
                ? AccessibilityTreeBuilder.textFieldRole(secure: isSecure, multiline: input?.multiline == true, authoredRole: info.role)
                : semanticRole
            let roleOverride = AccessibilityRoleRules.roleNameOverride(
                rawRole: input?.rawRole,
                resolvedRole: resolvedRole,
                isInput: input?.isInput == true,
                isSecure: isSecure
            )

            var actions: [AccessibilityAction] = []
            var extraActions: [String] = []
            if focusAllowed && info.focusable {
                actions.append(.focus)
            }
            if enabled {
                let delegated = hasDelegatedAncestor(idx) && AccessibilityRoleRules.compositeItem(resolvedRole)
                if Self.roleActivation(info.role, focusable: info.focusable) ||
                    input?.pressable == true || input?.isInput == true || delegated {
                    AccessibilityTreeBuilder.appendAction(.press, to: &actions)
                }
                if input?.hasSecondaryPress == true {
                    AccessibilityTreeBuilder.appendAction(.showContextMenu, to: &actions)
                }
                if let custom = input?.customActions, !custom.isEmpty {
                    extraActions.append("custom-action")
                }
                if let disclosure = AccessibilityAction.disclosure(expanded: info.expanded, pressable: input?.pressable == true) {
                    AccessibilityTreeBuilder.appendAction(disclosure, to: &actions)
                }
                if info.role == .slider || input?.steps == true {
                    AccessibilityTreeBuilder.appendAction(.increment, to: &actions)
                    AccessibilityTreeBuilder.appendAction(.decrement, to: &actions)
                }
                if AccessibilityTreeBuilder.offersSetValue(
                    enabled: enabled,
                    editable: input?.editable ?? false,
                    readOnly: isReadOnly,
                    steps: input?.steps ?? false,
                    setsValue: input?.setsValue ?? false,
                    range: input?.range
                ) {
                    AccessibilityTreeBuilder.appendAction(.setValue, to: &actions)
                }
                if input?.editable == true {
                    if !isReadOnly { extraActions.append("replace-selected-text") }
                    if !isSecure { extraActions.append("set-text-selection") }
                }
                if let scrollAxes = input?.scrollAxes, !scrollAxes.isEmpty {
                    if scrollAxes.contains(.vertical) {
                        extraActions.append("scroll-up")
                        extraActions.append("scroll-down")
                    }
                    if scrollAxes.contains(.horizontal) {
                        extraActions.append("scroll-left")
                        extraActions.append("scroll-right")
                    }
                    extraActions.append("set-scroll-offset")
                }
            }

            if !outsideModal && insideScroll { AccessibilityTreeBuilder.appendAction(.scrollIntoView, to: &actions) }
            let rect = MotionRect.fromXYWH(info.rect)

            let projectedValue: String? = isSecure ? nil : info.text
            func relatedWords(_ key: String?) -> String? {
                guard let key else { return nil }
                return relations().resolve(key, from: idx, as: .label) { i in
                    !AccessibilityTreeEdges.hasAncestorOrSelf(
                        i, count: elements.count, parent: { elements[$0].parentIndex },
                        matching: { elements[$0].exiting || elements[$0].a11yInput?.hidden == true })
                }.flatMap(words)
            }
            func relatedTarget(_ key: String?) -> [String] {
                guard !isSecure, let key, !key.isEmpty,
                      let target = relations().resolve(key, from: idx, as: .target, usable: inTree)
                else { return [] }
                return [relations().targetID(target)]
            }

            let givenName = AccessibilityNameSource.nonblank(info.label) ?? relatedWords(input?.labelledBy)
            let isFocusableNode = focusAllowed && info.focusable
            let controlName = AccessibilityRoleRules.controlName(
                given: givenName, role: resolvedRole, isDefaultButton: input?.isDefaultButton == true, secure: isSecure,
                focusable: isFocusableNode, selected: info.itemSelected,
                words: words(idx)
            )
            let spokenNonBlank = isSecure ? nil : AccessibilityNameSource.nonblank(info.text)
            let contentNameForHelp: String? = (givenName == nil && spokenNonBlank == nil
                && (AccessibilityRoleRules.isNamedByAccessKit(resolvedRole)
                    || AccessibilityRoleRules.isReadThroughListItem(role: resolvedRole, focusable: isFocusableNode, selected: info.itemSelected))
                && !isSecure)
                ? contentWords(idx)
                : nil
            let existingName = controlName ?? spokenNonBlank ?? contentNameForHelp
            let helpAsName: String? = existingName == nil
                ? AccessibilityNameSource.helpName(help: info.help, helpWhenTruncated: input?.helpWhenTruncated == true)
                : nil
            let effectiveControlName = controlName ?? helpAsName
            // Element keys identify targets. A keyed, unnamed part inside a button does
            // not contribute words; older flat records carry only their fallback key.
            let fallback = input == nil ? info.key : (info.role == .text ? info.text : nil)
            let projectedLabel = effectiveControlName ?? (isSecure ? nil : fallback)
            let helpDesc = helpAsName != nil
                ? nil
                : AccessibilityNameSource.helpDescription(
                    help: info.help,
                    helpWhenTruncated: input?.helpWhenTruncated == true,
                    textCut: info.textCut,
                    name: existingName
                )
            let resolvedHelp = AccessibilityNameSource.nonblank(input?.description) ?? relatedWords(input?.describedBy) ?? helpDesc
            let resolvedRoleDescription = AccessibilityRoleRules.effectiveRoleDescription(
                authoredRole: info.role,
                rawRole: input?.rawRole,
                resolvedRole: resolvedRole,
                explicitGroup: input?.explicitGroup == true,
                hasInput: input?.isInput == true,
                authoredDescription: input?.roleDescription
            )
            let nodeId = info.key ?? info.path

            let parentListStart: UInt64? = info.parentIndex.flatMap { p in
                elements.indices.contains(p) && elements[p].role == .list ? elements[p].a11yInput?.listStart : nil
            }
            let resolvedListStyle: AccessibilityListStyle? =
                (resolvedRole == .listItem && parentListStart != nil) ? .numeric : nil
            let exposedModal = input?.isModal == true && (resolvedRole == .dialog || resolvedRole == .alertDialog)

            let childNodes: [AccessibilityNode] = isSecure ? [] : edges.project(
                edges.children(of: idx),
                insideScroll: insideScroll || input?.scrolls == true,
                projection: projection,
                build: build
            )

            var projected = AccessibilityNode(
                id: nodeId,
                role: resolvedRole,
                roleNameOverride: roleOverride,
                roleDescription: resolvedRoleDescription,
                label: projectedLabel,
                value: projectedValue,
                help: resolvedHelp,
                range: input?.range,
                frame: rect,
                isFocused: focusAllowed && (focusedPath.map { info.path == $0 } ?? info.focused),
                isFocusable: isFocusableNode,
                isSelected: info.itemSelected,
                isExpanded: info.expanded,
                level: info.level.map { max(0, $0 - 1) },
                positionInSet: input?.positionInSet,
                sizeOfSet: input?.sizeOfSet,
                listStyle: resolvedListStyle,
                listStart: input?.listStart,
                rowCount: input?.rowCount,
                columnCount: input?.columnCount,
                rowIndex: input?.rowIndex,
                columnIndex: input?.columnIndex,
                rowSpan: input?.rowSpan,
                columnSpan: input?.columnSpan,
                controls: relatedTarget(input?.controls),
                owns: relatedTarget(input?.owns),
                hasPopup: isSecure ? nil : input?.hasPopup,
                orientation: input?.orientation,
                autoComplete: isSecure ? nil : input?.autoComplete,
                current: input?.current,
                inputMode: input?.inputMode,
                autofill: input?.autofill,
                isDisabled: effectivelyDisabled || inert,
                isAriaDisabled: isAriaDisabled,
                isReadOnly: isReadOnly,
                isRequired: input?.required == true,
                isMultiselectable: input?.multiselectable == true,
                liveRegion: input?.liveRegion,
                liveRegionOff: input?.liveRegionOff == true,
                isModal: exposedModal,
                isSecure: isSecure,
                actions: actions,
                customActions: enabled ? (input?.customActions ?? []) : [],
                extraActions: extraActions,
                children: controlChildren(childNodes, role: resolvedRole, name: isSecure ? nil : effectiveControlName)
            )
            projected.runtimePath = info.path
            projected.testId = info.testId
            projected.keepsControlContent = input?.keepsControlContent == true
            if let proxy = input?.proxy {
                projected.applyProxy(proxy, allowed: allowed, delegated: hasDelegatedAncestor(idx),
                                     scrolls: input?.scrolls == true)
            }
            return projected
        }

        let builtRoots = edges.project(edges.roots, insideScroll: false, projection: projection, build: build)
        if builtRoots.count == 1 {
            let root = builtRoots[0]
            let implicitWindow = edges.roots.count == 1 && edges.roots.first.map {
                elements[$0].role == .group && elements[$0].path != root.runtimePath
            } == true
            if !implicitWindow { return root.resolvingProxies() }
        }
        return AccessibilityNode(
            id: "root",
            role: .group,
            label: nil,
            value: nil,
            frame: MotionRect.fromXYWH(0, 0, viewport.x, viewport.y),
            children: builtRoots
        ).resolvingProxies()
    }

    /// Computes live-region and modal/dialog announcements when transitioning between snapshots.
    /// Secure fields and explicitly `off` / muted live regions are strictly excluded.
    static func liveAnnouncements(
        previous: AccessibilityNode?,
        current: AccessibilityNode
    ) -> [AccessibilityAnnouncement] {
        var prevMap: [AccessibilityIdentity: AccessibilityNode] = [:]
        if let previous {
            AccessibilityIdentity.walk(previous) { node, id in prevMap[id] = node }
        }

        var announcements: [AccessibilityAnnouncement] = []
        AccessibilityIdentity.walk(current) { node, id in
            if let announcement = liveAnnouncement(previous: prevMap[id], current: node) { announcements.append(announcement) }
        }
        return announcements
    }

    internal static func liveAnnouncement(previous: AccessibilityNode?, current: AccessibilityNode) -> AccessibilityAnnouncement? {
        let modal = current.role == .dialog || current.role == .alertDialog || current.isModal
        guard !current.isSecure, modal || (current.liveRegion != nil && !current.liveRegionOff) else { return nil }
        let words = [current.label, current.value].compactMap { $0 }.joined(separator: " ")
        guard !words.isEmpty else { return nil }
        let previousWords = previous.map { [$0.label, $0.value].compactMap { $0 }.joined(separator: " ") }
        if modal { return words == previousWords ? nil : AccessibilityAnnouncement(text: words, politeness: .assertive) }
        guard let live = current.liveRegion, words != previousWords || previous?.liveRegion != live else { return nil }
        return AccessibilityAnnouncement(text: words, politeness: live)
    }
}

/// Parent semantic context tracked during `Runtime.accessibilitySnapshot`.
private struct A11yParentContext {
    var role: ElementRole = .group
    var rawRole: String? = nil
    var elementIdx: Int? = nil
    var listStart: UInt64? = nil
    var delegatedA11y: Bool = false
}

public extension Runtime {
    /// Visibility shared by host accessibility snapshots and element role queries.
    internal func a11yVisibleMask(isExiting: (NodeId) -> Bool) -> [Bool]? {
        guard a11yModalGateActive, !flatNodes.isEmpty else { return nil }
        let flatNodes = self.flatNodes
        let webFocus = cxSettings.viewDefaults.webFocus
        let modalMemberPaths = a11yModalMemberPaths
        // Compute anchored popup modal visibility mask (`a11y/node.rs::a11y_modal_mask`, commit 31a075f99).
        // Modal dialogs keep only their members and ancestors; anchored popup modals (`menu`,
        // `listbox`, `tree`, `grid`, `treegrid`) also keep their anchor trigger subtrees and
        // enclosing outer modals readable (inert to actions).
        let n = flatNodes.count
        var included = [Bool](repeating: false, count: n)
        for i in 0..<n where modalMemberPaths.contains(flatNodes[i].path) {
            included[i] = true
        }
        let modalIndices = ([self.activeModalPath].compactMap { $0 } + modalScopeState.layers.map(\.modalPath))
            .compactMap { nodeByPath[$0] }
        if !modalIndices.isEmpty {
            func isAnchoredPopupModal(_ idx: Int) -> Bool {
                let el = flatNodes[idx].el
                guard el.anchor != nil || enclosingPortalOwnerIndex(idx) != nil else { return false }
                let takesFocus = nodeTakesFocus(el, webFocus: webFocus)
                let keyboardTarget = takesFocus && !flatNodes[idx].effectiveInert && (el.role != .presentation || el.explicitlyFocusable)
                guard let role = AccessibilityRoleRules.projectedRole(for: el, takesFocus: takesFocus, keyboardTarget: keyboardTarget) else {
                    return false
                }
                return AccessibilityRoleRules.popupModal(role)
            }
            var queue = modalIndices.filter(isAnchoredPopupModal)
            if !queue.isEmpty {
                var followed = [Bool](repeating: false, count: n)
                var steps = 0
                let maxAnchorChain = 16
                while let overlay = queue.popLast() {
                    if followed[overlay] || steps >= maxAnchorChain { continue }
                    followed[overlay] = true
                    steps += 1
                    let anchor = flatNodes[overlay].el.anchor.flatMap { anchor in
                        flatNodes.firstIndex {
                            selectsElementSelector(anchor.key, path: $0.path, key: $0.key) && !isExiting($0.nodeId)
                        }
                    }
                    guard let anchorIdx = anchor ?? enclosingPortalOwnerIndex(overlay) else { continue }
                    included[anchorIdx] = true
                    var j = anchorIdx + 1
                    while j < n {
                        if AccessibilityTreeEdges.hasAncestorOrSelf(
                            j, count: n, parent: { flatNodes[$0].parentIndex }, matching: { $0 == anchorIdx }
                        ) {
                            included[j] = true
                            j += 1
                        } else {
                            break
                        }
                    }
                    // Walk anchor's strict ancestors to keep enclosing outer modals & follow chained anchored popups.
                    var p = flatNodes[anchorIdx].parentIndex
                    while let anc = p, anc >= 0, anc < n {
                        let anEl = flatNodes[anc].el
                        if (anEl.anchor != nil || anEl.portalMeta != nil) && !followed[anc] && (!anEl.isModal || isAnchoredPopupModal(anc)) {
                            queue.append(anc)
                        }
                        p = flatNodes[anc].parentIndex
                    }
                }
            }
        }
        var ancestor = [Bool](repeating: false, count: n)
        for i in 0..<n where included[i] {
            var p = flatNodes[i].parentIndex
            while let anc = p, anc >= 0, anc < n, !ancestor[anc] {
                ancestor[anc] = true
                p = flatNodes[anc].parentIndex
            }
        }
        var vis = [Bool](repeating: false, count: n)
        for i in 0..<n { vis[i] = included[i] || ancestor[i] }
        return vis
    }

    /// Returns the current accessibility tree snapshot built from live runtime nodes.
    func accessibilitySnapshot(securePaths: Set<String> = []) -> AccessibilityNode {
        accessibilitySnapshot(securePaths: securePaths, deferredBranch: nil)
    }

    /// An incremental web mirror can sample the exact current geometry of a certified
    /// subtree directly. Native snapshots always materialize their complete node frames.
    internal func accessibilitySnapshot(securePaths: Set<String>,
                                       webPortalControls: Bool = false,
                                       deferredBranch: ((String, Int, Int, [Int]) -> Bool)?) -> AccessibilityNode {
        let flatNodes = self.flatNodes
        if flatNodes.isEmpty {
            return AccessibilityTreeBuilder.project(
                elements: elements(),
                focusedPath: self.focusedPath,
                viewport: self.viewport,
                securePaths: securePaths
            )
        }

        let cache = accessibilityProjectionCache ?? AccessibilityProjectionCache()
        accessibilityProjectionCache = cache
        let storage = cache.beginRead()
        let generation = cache.generation
        storage.stats = AccessibilityProjectionStats()
        defer { cache.finishRead(storage) }

        // Keep one mounted frame, including its geometry and focus, through synchronous
        // editor reads. A callback can publish another frame before this traversal returns.
        let presentedRectByPath = self.presentedRectByPath
        let presentedSlots = presentedRectByPath.indexedValues(at: layoutCommitGen)
        let focusedPath = self.focusedPath, focusedLinkIndex = self.focusedLinkIndex
        let documentSelection = mountedCaretSelection(securePaths: securePaths)
        // `El.modalScope` layers gate a11y like a window modal (e8ce021c5).
        let activeModalPath = self.a11yModalGatePath
        let modalMemberPaths = self.a11yModalMemberPaths, modalAncestorPaths = self.modalAncestorPaths
        let scrollOffsets = self.scrollOffsets, scrollMaxExtents = self.scrollMaxExtents
        let scrollCommands = self.scrollCommands, wideScrollLayouts = self.wideScrollLayouts
        let linkBoxesByPath = self.linkBoxesByPath, viewport = self.viewport
        let nodeTextLayouts = self.nodeTextLayouts
        let presentedScales = self.presentedScales
        let presentedHits = self.hitGeometryByPath
        let inputScroll = self.inputScroll
        let readPixelScale = self.pixelScale
        let webFocus = cxSettings.viewDefaults.webFocus
        let edges = flatNodes.withUnsafeBufferPointer { nodes in
            storage.prepare(count: nodes.count, webFocus: webFocus) { i in
                .init(parent: nodes[i].parentIndex, id: nodes[i].nodeId, path: nodes[i].path,
                      rect: nodes[i].targetRect, inert: nodes[i].effectiveInert)
            }
        }
        let mounts = storage.mounts
        @inline(__always) func currentRect(_ index: Int) -> MotionRect {
            // Projection already rejected hidden or transparent ancestors.
            storage.stats.geometryReads += 1
            let mount = mounts[index]
            if let presentedSlots { return presentedSlots[index] ?? mount.rect }
            return presentedRectByPath[mount.path] ?? mount.rect
        }
        // A caller can request a different secure or modal projection without applying a layout.
        let reuseSemantic = securePaths.isEmpty && activeModalPath == nil
        let previousSnapshot = storage.snapshot
        storage.snapshot &+= 1
        let currentSnapshot = storage.snapshot
        var changes = 0
        var virtualAt: [Int: AccessibilityProjectionRead.VirtualIndex] = [:]
        if nodeByPath.count == flatNodes.count {
            for (path, list) in virtualLists {
                if let i = nodeByPath[path] { virtualAt[i] = .init(list) }
            }
        } else if !virtualLists.isEmpty {
            // Distinct authored byte paths may compare equal as a Swift String.
            for i in flatNodes.indices {
                if let list = virtualLists[flatNodes[i].path] { virtualAt[i] = .init(list) }
            }
        }
        // Bind one value receiver for a read-only projection. An editor invokes authored
        // code and may change the runtime mid-read, so query its live scene at each lookup.
        let isExiting: (NodeId) -> Bool
        let hasEditors = layoutObservers.authored.contains { $0.contains(.secureOrEditable) }
        let inputState: State? = hasEditors ? .some(state) : nil
        // A field getter can publish a different layout while we build this
        // tree. Capture conditional tooltips from the same drawn frame.
        var capturedHelp: [Int: String] = [:]
        if hasEditors {
            for index in flatNodes.indices where flatNodes[index].el.isHelpWhenTruncated {
                capturedHelp[index] = nodeHelpText(index, geometry: presentedHits)
            }
        }
        let initialPresence = scene.isExiting
        if hasEditors {
            isExiting = { id in
                cache.generation == generation ? self.scene.isExiting(id) : initialPresence(id)
            }
        } else {
            isExiting = initialPresence
        }

        let modalVisible = a11yVisibleMask(isExiting: isExiting)

        // Precompute nodes inside a secure ancestor so secure containers never leak descendants (commit 23f83d636).
        // Do not call `editLens.get` here: an authored edit getter must be invoked at most once per snapshot.
        let hasSecureAncestor: [Bool] = {
            let n = flatNodes.count
            var under = [Bool](repeating: false, count: n)
            var selfSecure = [Bool](repeating: false, count: n)
            for i in 0..<n {
                let p = mounts[i].parent
                let parentSec = p.map { selfSecure[$0] || under[$0] } ?? false
                under[i] = parentSec || flatNodes[i].el.inheritsSecureText
                let el = flatNodes[i].el
                selfSecure[i] = el.isSecure || securePaths.contains(mounts[i].path)
            }
            return under
        }()

        let (nodeDisabled, nodeHardDisabled): ([Bool], [Bool]) = {
            let n = flatNodes.count
            var disabled = [Bool](repeating: false, count: n)
            var hardDisabled = [Bool](repeating: false, count: n)
            for i in 0..<n {
                let p = mounts[i].parent
                let parentDisabled = p.map { $0 < i ? disabled[$0] : false } ?? false
                let parentHard = p.map { $0 < i ? hardDisabled[$0] : false } ?? false
                let el = flatNodes[i].el
                disabled[i] = parentDisabled || el.isA11yEffectivelyDisabled
                hardDisabled[i] = parentHard || el.a11yDisabled
            }
            return (disabled, hardDisabled)
        }()

        func projection(_ i: Int) -> AccessibilityTreeEdges.Projection {
            let mounted = mounts[i]
            if isExiting(mounted.id) {
                changes += 1
                return .hidden
            }
            if hasSecureAncestor[i] { return .hidden }
            if let modalVisible, !modalVisible[i] { return .hidden }
            if modalVisible == nil && activeModalPath != nil && !modalMemberPaths.contains(mounted.path) && !modalAncestorPaths.contains(mounted.path) {
                return .hidden
            }
            if reuseSemantic, !nodeHardDisabled[i], storage.slots[i].inert == mounted.inert, let cached = storage.slots[i].projection {
                return cached
            }
            return authoredProjection(i)
        }
        @inline(never) func authoredProjection(_ i: Int) -> AccessibilityTreeEdges.Projection {
            let result: AccessibilityTreeEdges.Projection
            let el = flatNodes[i].el
            if flatNodes[i].isHidden || el.isA11yHidden || el.opacity <= 0.01 || flatNodes[i].key == "__v_top_spacer" || flatNodes[i].key == "__v_bot_spacer" {
                result = .hidden
            } else {
                let takesFocus = nodeTakesFocus(el, webFocus: webFocus) && !nodeHardDisabled[i]
                let keyboardTarget = takesFocus && !flatNodes[i].effectiveInert && (el.role != .presentation || el.explicitlyFocusable)
                if let role = AccessibilityRoleRules.projectedRole(for: el, takesFocus: takesFocus, keyboardTarget: keyboardTarget) {
                    result = .node(role)
                } else {
                    result = .descendants(scrolls: !el.layout.scrollAxes.isEmpty)
                }
            }
            changes += 1
            // LiveText / liveRangeValue updates the flat element in place and can change role/value.
            if reuseSemantic, !nodeHardDisabled[i], el.liveText == nil, el._cold?.liveRangeValueBinding == nil {
                if storage.slots[i].template != nil || storage.slots[i].textRuns != nil {
                    storage.payloadsChanged = true
                }
                storage.slots[i] = .init(projection: result, inert: flatNodes[i].effectiveInert)
            }
            return result
        }

        func relations() -> AccessibilityKeyIndex {
            if let keys = storage.relations { return keys }
            let keys = AccessibilityKeyIndex(count: flatNodes.count, roots: edges.roots, children: edges.children) {
                (mounts[$0].parent, flatNodes[$0].key, mounts[$0].path)
            }
            storage.relations = keys
            storage.payloadsChanged = true
            return keys
        }

        func a11yKeyed(from idx: Int, key: String) -> Int? {
            relations().resolve(key, from: idx, as: .label) { index in
                !AccessibilityTreeEdges.hasAncestorOrSelf(
                    index, count: mounts.count, parent: { mounts[$0].parent },
                    matching: { isExiting(mounts[$0].id) || flatNodes[$0].isHidden })
            }
        }

        func a11yWords(_ idx: Int) -> String? {
            AccessibilityNameSource.words(of: idx, source: { index in
                AccessibilityNameSource(flatNodes[index].el, securePath: securePaths.contains(flatNodes[index].path))
            }, children: { edges.children(of: $0) })
        }

        func a11yContentWords(_ idx: Int) -> String? {
            AccessibilityNameSource.contentWords(of: idx, source: { index in
                AccessibilityNameSource(flatNodes[index].el, securePath: securePaths.contains(flatNodes[index].path))
            }, children: { edges.children(of: $0) })
        }

        func a11yInTree(_ j: Int) -> Bool {
            var walk: Int? = j
            while let cur = walk, flatNodes.indices.contains(cur) {
                let fn = flatNodes[cur]
                if fn.isHidden || fn.el.isA11yHidden || fn.el.opacity <= 0.01 || isExiting(fn.nodeId) || fn.key == "__v_top_spacer" || fn.key == "__v_bot_spacer" {
                    return false
                }
                if cur != j && (fn.el.isSecure || securePaths.contains(fn.path)) {
                    return false
                }
                walk = fn.parentIndex
            }
            if let modalVisible, !modalVisible[j] { return false }
            if case .node = projection(j) { return true }
            return false
        }

        func a11yRelatedTarget(from idx: Int, key: String?) -> [String] {
            guard let key, !key.isEmpty else { return [] }
            guard let target = relations().resolve(key, from: idx, as: .target, usable: a11yInTree)
            else { return [] }
            return [relations().targetID(target)]
        }

        // A portal may have a transparent layout root. Export the first
        // accessible item on each visible branch, never a parent or a child
        // already connected to the owner by the ordinary tree.
        let rootsByOwner = Dictionary(grouping: portalRoots) { i in
            flatNodes[i].el.portalMeta.map { TextUTF8Key($0.ownerPath) }
        }
        func appendPortals(of owner: Int, to targets: inout [String]) {
            guard let roots = rootsByOwner[TextUTF8Key(mounts[owner].path)] else { return }
            func visit(_ index: Int) {
                switch projection(index) {
                case .hidden: return
                case .descendants:
                    for child in edges.children(of: index) { visit(child) }
                case .node:
                    guard a11yInTree(index),
                          !AccessibilityTreeEdges.hasAncestorOrSelf(index, count: mounts.count,
                             parent: { mounts[$0].parent }, matching: { $0 == owner }),
                          !AccessibilityTreeEdges.hasAncestorOrSelf(owner, count: mounts.count,
                             parent: { mounts[$0].parent }, matching: { $0 == index }) else { return }
                    let id = relations().targetID(index)
                    if !targets.contains(where: { TextUTF8Key.equalBytes($0, id) }) {
                        targets.append(id)
                    }
                }
            }
            for root in roots where root != owner { visit(root) }
        }

        // Collect live regions hidden solely by an active modal (`a11y/tree.rs::modal_hidden_live`, commit 41316d519).
        var modalHiddenLive: [AccessibilityIdentity: UInt64] = [:]
        if let modalVisible {
            for i in flatNodes.indices where !modalVisible[i] && !hasSecureAncestor[i] {
                let fn = flatNodes[i]
                let el = fn.el
                guard let effLive = el.effectiveA11yLiveRegion, let politeness = effLive.politeness else { continue }
                // Skip if non-modal-hidden (a11yHidden, transparent, exiting, or ancestor non-modal-hidden).
                var nonModalHidden = false
                var walk: Int? = i
                while let cur = walk, flatNodes.indices.contains(cur) {
                    let cn = flatNodes[cur]
                    if cn.isHidden || cn.el.isA11yHidden || cn.el.opacity <= 0.01 || isExiting(cn.nodeId) {
                        nonModalHidden = true
                        break
                    }
                    walk = cn.parentIndex
                }
                if nonModalHidden { continue }
                let sec = el.isSecure || securePaths.contains(fn.path)
                let labelText = AccessibilityNameSource.nonblank(el.a11yLabel)
                    ?? el.a11yLabelledBy.flatMap { a11yKeyed(from: i, key: $0) }.flatMap(a11yWords)
                let editValue: String? = (!sec && el.hasEditLens) ? el.handlers.editLens?.get(inputState ?? state).text : nil
                let ownValue = sec ? nil : (editValue ?? el.a11yValue ?? el.a11ySelected ?? A11ySpokenText.spokenText(for: el))
                let descendantText = sec ? nil : a11yContentWords(i)
                let sig = AccessibilityTreeState.computeLiveSignature(
                    politeness: politeness,
                    isSecure: sec,
                    label: labelText,
                    value: ownValue,
                    descendantText: descendantText,
                    rangeValue: el.effectiveA11yRange?.value
                )
                modalHiddenLive[.runtime(fn.path)] = sig
            }
        }

        func hasDelegatedAncestor(_ idx: Int) -> Bool {
            guard !nodeDisabled[idx] else { return false }
            var walk = mounts[idx].parent
            while let p = walk, flatNodes.indices.contains(p) {
                let allowedP = !mounts[p].inert && (activeModalPath == nil || modalMemberPaths.contains(mounts[p].path)) && !isExiting(mounts[p].id)
                if !allowedP { return false }
                let pEl = flatNodes[p].el
                if !nodeDisabled[p] && pEl.a11yActionDelegate != nil { return true }
                walk = mounts[p].parent
            }
            return false
        }

        func semanticParentContext(for idx: Int) -> A11yParentContext {
            var walk = mounts[idx].parent
            while let p = walk, flatNodes.indices.contains(p) {
                if case let .node(pRole) = projection(p) {
                    let pEl = flatNodes[p].el
                    return A11yParentContext(
                        role: pRole,
                        rawRole: pEl.a11yRawRole,
                        elementIdx: p,
                        listStart: pRole == .list ? pEl._cold?.a11yListStart : nil,
                        delegatedA11y: hasDelegatedAncestor(idx)
                    )
                }
                walk = mounts[p].parent
            }
            return A11yParentContext(delegatedA11y: hasDelegatedAncestor(idx))
        }

        let selectableRoles: Set<ElementRole> = [.listItem, .option, .tab, .treeItem, .gridCell, .row]
        let canReuseBranches = reuseSemantic && nodeByPath.count == flatNodes.count
        var retainedIndex = 0
        func staticBranch(_ root: Int, through limit: Int, cached: AccessibilityProjectionRead.Template)
            -> AccessibilityProjectionRead.Branch? {
            var next = root
            func validate(_ i: Int, hidden: Bool) -> Bool {
                guard next == i, i < limit else { return false }
                next += 1
                var hiddenChildren = hidden
                if !hidden {
                    let slot = storage.slots[i]
                    guard slot.inert == mounts[i].inert, let projection = slot.projection else { return false }
                    switch projection {
                    case .hidden:
                        hiddenChildren = true
                    case .descendants(let scrolls):
                        if scrolls { return false }
                    case .node:
                        // Editors, links, grids, virtual positions and related labels
                        // deliberately have no reusable template.
                        guard let view = slot.template, view.snapshot == previousSnapshot else { return false }
                    }
                }
                for child in edges.children(of: i) {
                    if !validate(child, hidden: hiddenChildren) { return false }
                }
                return true
            }
            guard validate(root, hidden: false), next > root + 1 else { return nil }
            var offsets: [Int] = []
            func collect(_ node: AccessibilityNode) -> Bool {
                guard let path = node.runtimePath, let raw = nodeByPath[path], (root..<next).contains(raw) else { return false }
                offsets.append(raw - root)
                for child in node.children where !collect(child) { return false }
                return true
            }
            guard collect(cached.node), offsets.count > 1, offsets[0] == 0 else { return nil }
            return .init(rawCount: next - root, semanticOffsets: offsets)
        }

        func refreshStaticBranch(_ cached: AccessibilityProjectionRead.Template, at root: Int) -> AccessibilityNode? {
            guard canReuseBranches, generation == cache.generation,
                  cached.snapshot == previousSnapshot, !cached.node.children.isEmpty else { return nil }
            let ranges = storage.retainedRanges
            while retainedIndex < ranges.count, ranges[retainedIndex].current.upperBound <= root { retainedIndex += 1 }
            guard retainedIndex < ranges.count, ranges[retainedIndex].current.contains(root) else { return nil }
            let limit = ranges[retainedIndex].current.upperBound
            guard root + 1 < limit else { return nil }
            guard let branch = cached.branch ?? staticBranch(root, through: limit, cached: cached),
                  root + branch.rawCount <= limit else {
                return nil
            }
            if cached.branch == nil { storage.payloadsChanged = true }
            let covered = root..<(root + branch.rawCount)
            for i in covered {
                let slot = storage.slots[i]
                if virtualAt[i] != nil || isExiting(mounts[i].id) || (slot.projection != nil && slot.inert != mounts[i].inert) {
                    return nil
                }
            }
            storage.stats.subtreesReused += 1
            storage.stats.nodesReused += branch.rawCount
            // The span certifies immutable authoring and topology. Read each current
            // presented frame independently, including sticky, clipped and animated descendants.
            let span = ranges[retainedIndex]
            let previousRoot = span.previous.lowerBound + (root - span.current.lowerBound)
            if !hasEditors, deferredBranch?(mounts[root].path, root, previousRoot, branch.semanticOffsets) == true {
                cached.snapshot = currentSnapshot
                cached.branch = branch
                changes += 1
                return cached.node
            }
            var cursor = 0
            // Only write a path whose frame or focus actually changed. Taking
            // every child inout would copy all the published sibling arrays.
            func updated(_ node: AccessibilityNode) -> AccessibilityNode? {
                let index = root + branch.semanticOffsets[cursor]
                let mount = mounts[index]
                cursor += 1
                let frame = currentRect(index)
                let focused = !mount.inert && !nodeHardDisabled[index] && mount.path == focusedPath
                var result: AccessibilityNode?
                if node.frame != frame || node.isFocused != focused {
                    result = node
                    result?.frame = frame
                    result?.isFocused = focused
                    changes += 1
                }
                for i in node.children.indices {
                    if let child = updated(node.children[i]) {
                        if result == nil { result = node }
                        result?.children[i] = child
                    }
                }
                // Keep the individual templates current too. A later focus
                // move or a split of this retained span may start at a child.
                if index != root, let child = storage.slots[index].template {
                    if result != nil || child.snapshot != previousSnapshot { child.node = result ?? node }
                    child.snapshot = currentSnapshot
                }
                return result
            }
            if let next = updated(cached.node) { cached.node = next }
            cached.snapshot = currentSnapshot
            cached.branch = branch
            return cached.node
        }
        func build(_ idx: Int, insideScroll: Bool, semanticRole: ElementRole) -> AccessibilityNode {
            let mounted = mounts[idx]
            let rect = currentRect(idx)
            let virtualOwner = virtualAt[idx]
            let parentList = mounted.parent.flatMap { virtualAt[$0] }
            if reuseSemantic, virtualOwner == nil, parentList == nil,
               let cached = storage.slots[idx].template, cached.insideScroll == insideScroll,
               cached.node.isDisabled == (nodeDisabled[idx] || mounted.inert) {
                if !nodeDisabled[idx], let branch = refreshStaticBranch(cached, at: idx) { return branch }
                // A normal projection may filter or promote children in this subtree.
                if cached.branch != nil { storage.payloadsChanged = true }
                cached.branch = nil
                if cached.dependsOnChildren {
                    return authoredNode(idx, insideScroll: insideScroll, semanticRole: semanticRole,
                                        rect: rect, virtualOwner: virtualOwner, parentList: parentList)
                }
                storage.stats.nodesReused += 1
                let wasPublished = cached.snapshot == previousSnapshot
                let childRevision = changes
                if !edges.children(of: idx).isEmpty {
                    let children = edges.project(edges.children(of: idx), insideScroll: insideScroll, projection: projection, build: build)
                    if !wasPublished || changes != childRevision {
                        cached.node.children = AccessibilityTreeBuilder.controlChildren(children, role: cached.node.role, name: cached.controlName)
                        cached.node.refreshProxyChildren()
                    }
                }
                let focused = !mounted.inert && !nodeHardDisabled[idx] && mounted.path == focusedPath
                if !wasPublished || changes != childRevision || cached.node.frame != rect || cached.node.isFocused != focused {
                    cached.node.frame = rect
                    cached.node.isFocused = focused
                    changes += 1
                }
                cached.snapshot = currentSnapshot
                return cached.node
            }
            return authoredNode(idx, insideScroll: insideScroll, semanticRole: semanticRole,
                                rect: rect, virtualOwner: virtualOwner, parentList: parentList)
        }
        // Keep the recursive frame minimal so deep accessibility trees stay well under the
        // 512 KB Swift Testing worker-thread stack in debug builds; all heavy node construction
        // happens in the non-recursive `@inline(never)` `finishAuthoredNode` leaf below.
        @inline(never) func authoredNode(_ idx: Int, insideScroll: Bool, semanticRole: ElementRole,
                                         rect: MotionRect, virtualOwner: AccessibilityProjectionRead.VirtualIndex?,
                                         parentList: AccessibilityProjectionRead.VirtualIndex?) -> AccessibilityNode {
            storage.stats.nodesBuilt += 1
            let node = flatNodes[idx]
            let el = node.el
            let hasScroll = !el.layout.scrollAxes.isEmpty
            let editLens = el.hasEditLens ? el.handlers.editLens : nil
            let editSnapshot: TextEdit? = editLens.map { el.withEditDisplayOverrides($0.get(inputState ?? state)) }
            let isSecure = el.isSecure || el.inheritsSecureText || (editSnapshot?.isSecure == true) || securePaths.contains(node.path)
            let childNodes: [AccessibilityNode] = isSecure ? [] : edges.project(
                edges.children(of: idx),
                insideScroll: insideScroll || hasScroll,
                projection: projection,
                build: build
            )
            return finishAuthoredNode(
                idx,
                insideScroll: insideScroll,
                semanticRole: semanticRole,
                rect: rect,
                virtualOwner: virtualOwner,
                parentList: parentList,
                isSecure: isSecure,
                hasScroll: hasScroll,
                hasEditLens: editLens != nil,
                editSnapshot: editSnapshot,
                initialChildren: childNodes
            )
        }
        @inline(never) func finishAuthoredNode(_ idx: Int, insideScroll: Bool, semanticRole: ElementRole,
                                               rect: MotionRect, virtualOwner: AccessibilityProjectionRead.VirtualIndex?,
                                               parentList: AccessibilityProjectionRead.VirtualIndex?,
                                               isSecure: Bool, hasScroll: Bool,
                                               hasEditLens: Bool, editSnapshot: TextEdit?,
                                               initialChildren: [AccessibilityNode]) -> AccessibilityNode {
            let node = flatNodes[idx]
            let el = node.el
            let spokenPlain: String? = isSecure ? nil : A11ySpokenText.spokenText(for: el)
            var editText: String? = spokenPlain
            var editChars: Int? = nil
            var editSel: [Int]? = nil
            // `RoleCtx::multiline`: a field that is not single-line (`a11y/node.rs:31`).
            let editLens = hasEditLens ? el.handlers.editLens : nil
            var editMultiline = false
            if let edit = editSnapshot {
                editMultiline = edit.multiline
                if !isSecure {
                    let hasReplaced = A11ySpokenText.hasReplacedLabels(pills: el.pillChips)
                    if hasReplaced && edit.preedit == nil, let spoken = A11ySpokenText.spokenText(for: el) {
                        editText = spoken
                    } else {
                        editText = edit.a11yExposedText
                    }
                    editChars = editText?.count
                    editSel = edit.a11yExposedSelection
                } else {
                    editText = nil
                }
            }
            // `positionedText` reads its page text (`a11y_drawn_text`, 4713dca96).
            if editText == nil, !isSecure, let ptValue = AccessibilityTreeBuilder.positionedTextValue(el) { editText = ptValue }
            let nodeId = node.key ?? node.path

            let parentCtx = semanticParentContext(for: idx)
            let outsideModal = activeModalPath != nil && !modalMemberPaths.contains(node.path)
            let inert = outsideModal
                ? AccessibilityTreeEdges.hasAncestorOrSelf(idx, count: flatNodes.count, parent: { flatNodes[$0].parentIndex }, matching: { flatNodes[$0].el.isInert })
                : node.effectiveInert
            let allowed = !outsideModal && !inert
            let isAriaDisabled = el.isAriaDisabled
            let effectivelyDisabled = nodeDisabled[idx]
            let enabled = !effectivelyDisabled && allowed
            let focusAllowed = !nodeHardDisabled[idx] && allowed
            var nodeReadOnly = false
            var roWalk: Int? = idx
            while let cur = roWalk {
                if flatNodes[cur].el.a11yReadOnly { nodeReadOnly = true; break }
                roWalk = mounts[cur].parent
            }
            let isReadOnly = nodeReadOnly || el.isCaretBrowsingHost || (editLens != nil && !el.hasEditAccess)

            let isTextField = editLens != nil
                || (isSecure && (el.role == .textInput || el.role == .searchbox || el.role == .combobox || el.role == .spinbutton))
            let resolvedRole: ElementRole = isTextField
                ? AccessibilityTreeBuilder.textFieldRole(secure: isSecure, multiline: editMultiline, authoredRole: el.role)
                : semanticRole
            let roleOverride = AccessibilityRoleRules.roleNameOverride(
                rawRole: el.a11yRawRole,
                resolvedRole: resolvedRole,
                isInput: editLens != nil,
                isSecure: isSecure
            )

            var actions = a11yNodeActions(node, resolvedRole: resolvedRole, allowed: allowed, delegatedA11y: parentCtx.delegatedA11y, readOnly: nodeReadOnly)
            let extraActions = a11yNodeExtraActions(node, allowed: allowed, isSecure: isSecure,
                                                    readOnly: nodeReadOnly, xTravel: scrollMaxExtents[node.path]?.x)
            for name in extraActions {
                if let action = AccessibilityAction(rawValue: name), action.isViewportScroll { actions.append(action) }
            }
            if !outsideModal && insideScroll { AccessibilityTreeBuilder.appendAction(.scrollIntoView, to: &actions) }

            // Field selection indices refer to the editor's model, including when the element
            // also has a general-purpose value override.
            let value = editLens != nil ? editText : (el.a11yValue ?? el.a11ySelected ?? editText)
            let resolvedValue = isSecure ? nil : value
            let labelledByText = el.a11yLabelledBy.flatMap { a11yKeyed(from: idx, key: $0) }.flatMap(a11yWords)
            let describedByText = el.a11yDescribedBy.flatMap { a11yKeyed(from: idx, key: $0) }.flatMap(a11yWords)
            let hasLinks = !isSecure && el.a11yRawRole != "list-marker" && hasActiveTextLinks(el)
            let isFocusableNode = !hasLinks && focusAllowed && el.focusable
            let focusSelected = el.itemSelected || el.isFocusSelected
            let givenName = AccessibilityNameSource.nonblank(el.a11yLabel) ?? labelledByText
            let controlName = AccessibilityRoleRules.controlName(
                given: givenName, role: resolvedRole, isDefaultButton: el.isDefaultButton, secure: isSecure,
                focusable: isFocusableNode, selected: focusSelected,
                words: a11yWords(idx)
            )
            let spokenNonBlank = isSecure ? nil : AccessibilityNameSource.nonblank(spokenPlain)
            let contentNameForHelp: String? = (givenName == nil && spokenNonBlank == nil
                && (AccessibilityRoleRules.isNamedByAccessKit(resolvedRole)
                    || AccessibilityRoleRules.isReadThroughListItem(role: resolvedRole, focusable: isFocusableNode, selected: focusSelected))
                && !isSecure)
                ? a11yContentWords(idx)
                : nil
            let existingName = controlName ?? spokenNonBlank ?? contentNameForHelp
            let helpAsName: String? = existingName == nil
                ? AccessibilityNameSource.helpName(help: el.a11yHelp, helpWhenTruncated: el.isHelpWhenTruncated)
                : nil
            let effectiveControlName = controlName ?? helpAsName
            let isTextInputRole = (el.role == .textInput || el.role == .searchbox || editLens != nil)
            let resolvedLabel = effectiveControlName ?? (isSecure ? nil : (isTextInputRole ? nil : spokenPlain))
            let help = el.isHelpWhenTruncated
                ? (hasEditors ? capturedHelp[idx] : nodeHelpText(idx, geometry: presentedHits))
                : el.a11yHelp
            let helpDescription = helpAsName != nil
                ? nil
                : AccessibilityNameSource.helpDescription(
                    help: help,
                    helpWhenTruncated: el.isHelpWhenTruncated,
                    textCut: help != nil,
                    name: existingName
                )
            let resolvedHelp: String? = AccessibilityNameSource.nonblank(el.a11yDescription) ?? describedByText ?? helpDescription
            let resolvedRoleDescription = AccessibilityRoleRules.effectiveRoleDescription(
                authoredRole: el.role,
                rawRole: el.a11yRawRole,
                resolvedRole: resolvedRole,
                explicitGroup: el.a11yExplicitGroup,
                hasInput: editLens != nil,
                authoredDescription: el.a11yRoleDescription
            )
            let inFocusGroup = findFocusGroupAncestor(of: idx).map { $0 != idx } ?? false
            let rawChecked: A11yChecked? = el.a11yChecked
                ?? (resolvedRole == .radio ? (focusSelected ? .trueState : .falseState) : nil)
            var selectedState: Bool? = (selectableRoles.contains(resolvedRole) && (focusSelected || inFocusGroup))
                ? focusSelected
                : (el.itemSelected ? true : nil)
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

            let sOff = hasScroll ? (scrollOffsets[node.path] ?? .zero) : nil
            let sMax = hasScroll ? scrollMaxExtents[node.path] : nil

            var drawnLines: [PositionedA11yRun]?
            var builtChildren: [AccessibilityNode] = initialChildren
            if !isSecure, el.a11yRawRole != "list-marker", let grid = el.terminalGridPayload {
                let projected = AccessibilityTreeBuilder.projectTerminalGrid(grid, nodeId: nodeId, bounds: rect)
                builtChildren.append(contentsOf: projected.children)
                if editSel == nil {
                    editSel = projected.selection
                }
            }
            // `positionedText` text runs (`a11y/text/positioned.rs`, 4713dca96).
            if !isSecure, el._cold?.positionedTextPayload != nil,
               let runs = AccessibilityTreeBuilder.projectPositionedText(
                   el, nodeId: nodeId, rect: rect, liveScale: presentedScales[node.path],
                   inset: Self.textInsets(node, box: nodeTextLayouts[node.nodeId]?.box, pixelScale: readPixelScale)) {
                builtChildren.append(contentsOf: runs)
            } else if !isSecure, editSnapshot != nil || el.isSelectable {
                let layout = nodeTextLayouts[node.nodeId]?.box
                let scale = presentedScales[node.path] ?? Vec2(1, 1)
                // Layout ranges retained by a memo certify immutable authoring.
                // Editors and live bindings have their own mutable text.
                let cacheable = reuseSemantic && editSnapshot == nil && el.liveText == nil
                if cacheable, let layout,
                   let runs = storage.slots[idx].textRuns?.translated(
                       box: layout, nodeID: nodeId, to: rect, scale: scale, pixelScale: readPixelScale) {
                    builtChildren.append(contentsOf: runs)
                } else {
                    let runs = self.accessibilityReaderRuns(
                        node, id: nodeId, rect: rect, field: editSnapshot, layout: layout, scale: scale,
                        pixelScale: readPixelScale, scrollX: inputScroll[node.path] ?? 0,
                        readOnly: isReadOnly, drawn: &drawnLines)
                    if cacheable, let layout, !runs.isEmpty {
                        storage.payloadsChanged = true
                        storage.slots[idx].textRuns = AccessibilityRunCache(
                            box: layout, nodeID: nodeId, frame: rect, scale: scale, pixelScale: readPixelScale, nodes: runs)
                    }
                    builtChildren.append(contentsOf: runs)
                }
            }
            if hasLinks, let boxes = linkBoxesByPath[node.path], !boxes.isEmpty {
                let parentFocused = (node.path == focusedPath) && !node.el.isA11yHidden
                let activeIdx = focusedLinkIndex ?? 0
                for box in boxes {
                    let linkFocusable = focusAllowed && el.focusable && el.opacity > 0.001 && box.windowUnion.z > 0 && box.windowUnion.w > 0
                    let linkFocused = parentFocused && (activeIdx == box.linkIndex)
                    var linkActions: [AccessibilityAction] = enabled ? [.press] : []
                    if enabled, supportsLinkSecondary(node, link: box.link) { linkActions.append(.showContextMenu) }
                    if linkFocusable {
                        linkActions.append(.focus)
                    }
                    let spokenLinkSlice = A11ySpokenText.spokenSlice(for: el, range: box.link.byteRange)
                    let linkLabel = box.link.label ?? spokenLinkSlice
                    let linkURL = box.link.role == .link
                        ? A11ySpokenText.resolvedLinkHref(id: box.link.id, href: box.link.href, redacted: isSecure, policy: .relative)
                        : nil
                    var link = AccessibilityNode(
                        id: box.link.id,
                        role: box.link.role,
                        label: linkLabel,
                        help: box.link.help.map(runeHelpWords),
                        frame: MotionRect.fromXYWH(box.windowUnion.x, box.windowUnion.y, box.windowUnion.z, box.windowUnion.w),
                        isFocused: linkFocused,
                        isFocusable: linkFocusable,
                        url: linkURL,
                        isDisabled: !enabled,
                        actions: linkActions
                    )
                    link.runtimePath = "\(node.path)#link-\(box.linkIndex)"
                    builtChildren.append(link)
                }
            }
            // Named bare inline icons (`InlineIcon.label` / `help`, commit 07ed376ae) emit `.image` children.
            if !isSecure && el.a11yRawRole != "list-marker" && !el.pillChips.isEmpty {
                let iconQuads = nodeTextLayouts[node.nodeId]?.box.shaped.inlineIcons ?? []
                let padL = el.layout.padding.left
                let padT = el.layout.padding.top
                for (k, chip) in el.pillChips.enumerated() where chip.isBare && chip.inlineImage == nil {
                    guard !el.a11yReplacements.contains(where: { $0.range.overlaps(chip.range) }),
                          let iconLabel = AccessibilityNameSource.nonblank(chip.label) else { continue }
                    let iconHelp = AccessibilityNameSource.nonblank(chip.help).flatMap { $0 == iconLabel ? nil : $0 }
                    let iconRect: MotionRect
                    if let q = iconQuads.first(where: { $0.pillIndex == k }) {
                        iconRect = MotionRect.fromXYWH(
                            rect.x + padL + q.rect.x,
                            rect.y + padT + q.rect.y,
                            max(q.rect.z, 0),
                            max(q.rect.w, 0)
                        )
                    } else {
                        iconRect = rect
                    }
                    var iconNode = AccessibilityNode(
                        id: "\(nodeId)#icon-\(k)",
                        role: .image,
                        label: iconLabel,
                        help: iconHelp,
                        frame: iconRect
                    )
                    iconNode.runtimePath = "\(node.path)#icon-\(k)"
                    builtChildren.append(iconNode)
                }
            }

            // Virtual set positions, grid counts/indices, level set sizes, and ordered list style
            // (commits e565a1e39, 8a54a0a7c, 0ce3699cf, 6aa631952).
            let isSetItem = AccessibilityRoleRules.orderedSetItem(
                role: resolvedRole,
                inContainer: parentCtx.role,
                containerRawRole: parentCtx.rawRole
            )
            let isOrderedSetContainer = AccessibilityRoleRules.orderedSet(role: resolvedRole, rawRole: el.a11yRawRole)
            let isTableContainer = AccessibilityRoleRules.tableContainer(resolvedRole)
            let virtualPos = parentList?.position(path: node.path, key: node.key)
            // `a11y_virtual_set_pos` (upstream 42b15002b): `El.virtualRowSetPos` / eager `virtualize` filtering.
            let virtualSet = isSetItem ? virtualPos.flatMap {
                parentList?.setSource.setPos(rowIndex: $0, containerIsOrderedSet: AccessibilityRoleRules.orderedSet(role: parentCtx.role, rawRole: parentCtx.rawRole))
            } : nil

            let resolvedPosInSet = VirtualA11ySetResolver.positionInSet(explicit: el.a11yPosInSet?.position, virtual: virtualSet)

            // Propagate child `positionInSet(_, size)` up to ordered-set containers respecting level ordering
            // so deeper levelled items in a flat tree do not overwrite the top level's size.
            let containerPropagatedSetSize: Int? = {
                guard isOrderedSetContainer else { return nil }
                var bestSize: Int? = nil
                var bestLevel = Int.max
                for child in builtChildren {
                    if let sz = child.sizeOfSet {
                        let lvl = child.level ?? Int.max
                        if bestSize == nil || lvl <= bestLevel {
                            bestSize = sz
                            bestLevel = lvl
                        }
                    }
                }
                return bestSize
            }()

            let resolvedSizeOfSet: Int? = {
                if let explicit = el.a11yPosInSet?.size {
                    if !isSetItem { return explicit }
                    // Levelled items carry their own level's set size (commit 8a54a0a7c).
                    if el.a11yLevel != nil { return explicit }
                    // Items inside a non-set container (or root) carry their explicit size.
                    if parentCtx.elementIdx == nil || !AccessibilityRoleRules.orderedSet(role: parentCtx.role, rawRole: parentCtx.rawRole) {
                        return explicit
                    }
                    // Direct child of an ordered set keeps explicit size on itself only if container doesn't override,
                    // while container also receives it via `containerPropagatedSetSize`.
                    return explicit
                }
                if let containerSize = containerPropagatedSetSize { return containerSize }
                if isOrderedSetContainer, let ownerSize = virtualOwner?.setSource.containerSetSize(containerIsOrderedSet: true) {
                    return ownerSize
                }
                // Virtual list items carry `sizeOfSet` for both ordered-set containers (`list`/`listbox`)
                // and non-set containers (`article` in a virtual `log`/`region`/`scrollView`, commit 0ce3699cf).
                if let virtualSet { return virtualSet.size }
                return nil
            }()

            let resolvedRowCount: Int? = {
                if let explicit = el._cold?.a11yRowCount { return explicit }
                if isTableContainer, let ownerCount = virtualOwner?.places.keys.count {
                    return ownerCount
                }
                return nil
            }()
            let resolvedRowIndex: Int? = {
                if let explicit = el._cold?.a11yRowIndex { return max(1, explicit) - 1 }
                if resolvedRole == .row, AccessibilityRoleRules.tableContainer(parentCtx.role), let pos = virtualPos {
                    return pos
                }
                return nil
            }()
            let resolvedListStyle: AccessibilityListStyle? =
                (resolvedRole == .listItem && parentCtx.role == .list && parentCtx.listStart != nil) ? .numeric : nil

            let effLive = el.effectiveA11yLiveRegion
            let effectiveRange = el.effectiveA11yRange
            var resolvedControls = isSecure ? [] : a11yRelatedTarget(from: idx, key: el._cold?.a11yControls)
            var resolvedOwns = isSecure ? [] : a11yRelatedTarget(from: idx, key: el._cold?.a11yOwns)
            if !isSecure && el.ownsPortal {
                // A web portal is already mounted under its overlay target.
                // Keep authored ownership but avoid reparenting its DOM controls.
                if webPortalControls { appendPortals(of: idx, to: &resolvedControls) }
                else { appendPortals(of: idx, to: &resolvedOwns) }
            }
            let activeID: String? = isSecure ? nil : el.a11yActiveDescendant.flatMap { key in
                relations().resolve(key, from: idx, as: .activeDescendant, usable: a11yInTree)
                    .map(relations().targetID)
            }
            let exposedModal = el.isModal && !isScopedModalPath(node.path) && (resolvedRole == .dialog || resolvedRole == .alertDialog)
            let customActionList = enabled ? el.resolvedCustomA11yActions.map(\.action) : []

            var projected = AccessibilityNode(
                id: nodeId,
                role: resolvedRole,
                roleNameOverride: roleOverride,
                roleDescription: resolvedRoleDescription,
                label: resolvedLabel,
                value: resolvedValue,
                help: resolvedHelp,
                placeholder: el.placeholder,
                range: effectiveRange,
                frame: rect,
                isFocused: !hasLinks && focusAllowed && node.path == focusedPath,
                isFocusable: isFocusableNode,
                isSelected: resolvedIsSelected,
                selectedState: selectedState,
                isExpanded: el.a11yExpanded,
                level: el.a11yLevel.map { max(0, $0 - 1) },
                positionInSet: resolvedPosInSet,
                sizeOfSet: resolvedSizeOfSet,
                listStyle: resolvedListStyle,
                listStart: el._cold?.a11yListStart,
                rowCount: resolvedRowCount,
                columnCount: el._cold?.a11yColumnCount,
                rowIndex: resolvedRowIndex,
                columnIndex: el._cold?.a11yColumnIndex.map { max(1, $0) - 1 },
                rowSpan: el.a11yRowSpanValue,
                columnSpan: el.a11yColumnSpanValue,
                keyboardShortcut: el.a11yShortcutHint,
                url: el.a11yHref,
                activeDescendant: activeID,
                controls: resolvedControls,
                owns: resolvedOwns,
                hasPopup: isSecure ? nil : el._cold?.a11yHasPopup,
                orientation: el._cold?.a11yOrientation,
                autoComplete: isSecure ? nil : el._cold?.a11yAutoComplete,
                current: el._cold?.a11yCurrent,
                inputMode: el._cold?.inputMode,
                autofill: el._cold?.autofill,
                sortAscending: el.a11ySorted,
                isDisabled: effectivelyDisabled || inert,
                isAriaDisabled: isAriaDisabled,
                isReadOnly: isReadOnly,
                isRequired: el._cold?.a11yRequired ?? false,
                isMultiselectable: el._cold?.a11yMultiselectable ?? false,
                isInvalid: el.a11yInvalid,
                isBusy: el.a11yBusy,
                toggled: resolvedToggled,
                liveRegion: effLive?.politeness,
                liveRegionOff: effLive == .off,
                clipsChildren: hasScroll || el.layout.clipOverflow,
                scrollX: sOff?.x,
                scrollY: sOff?.y,
                scrollYMax: sMax?.y,
                textSelection: isSecure ? nil : editSel,
                characterCount: isSecure ? nil : editChars,
                isModal: exposedModal,
                isSecure: isSecure,
                actions: actions,
                customActions: customActionList,
                extraActions: extraActions,
                children: AccessibilityTreeBuilder.controlChildren(builtChildren, role: resolvedRole, name: isSecure ? nil : effectiveControlName)
            )
            projected.drawnLines = drawnLines
            #if os(macOS) && canImport(AppKit)
            if !isSecure, editLens != nil, let value = resolvedValue,
               let box = nodeTextLayouts[node.nodeId]?.box {
                let scale = presentedScales[node.path] ?? Vec2(1, 1)
                let scroll = inputScroll[node.path] ?? 0
                let origin = Vec2(rect.x + (el.layout.padding.left - scroll) * scale.x,
                                  rect.y + el.layout.padding.top * scale.y)
                let fieldRect = NSRect(x: CGFloat(rect.x), y: CGFloat(rect.y),
                                       width: CGFloat(rect.width), height: CGFloat(rect.height))
                let clipRect = NSRect(x: CGFloat(node.clipRect.x), y: CGFloat(node.clipRect.y),
                                      width: CGFloat(node.clipRect.width), height: CGFloat(node.clipRect.height))
                let visibleClip = clipRect.isEmpty ? fieldRect : fieldRect.intersection(clipRect)
                projected.fieldLayout = A11yFieldLayout(text: value, box: box, system: textSystem,
                                                        origin: origin, scale: scale, visibleClip: visibleClip)
            }
            #endif
            if let sOff {
                let maxExtent = sMax ?? .zero
                let logical = scrollCommands.offset(sOff, path: node.path)
                let maximum = wideScrollLayouts[node.path]?.maximum
                let y = maximum.flatMap { Float($0) == maxExtent.y ? $0 : nil } ?? Double(maxExtent.y)
                let shift = scrollInWindow(node.scrollShift, scale: presentedScales[node.path] ?? Vec2(1, 1),
                                           turn: presentedHits[node.path]?.turn)
                projected.viewportScroll = .init(offset: logical, maximum: SIMD2(Double(maxExtent.x), y),
                                                  contentShift: shift)
            }
            projected.runtimePath = node.path
            if !isSecure, enabled, let selection = documentSelection, selection.host == idx,
               projected.documentDescendantID(selection.payload.anchor.path) != nil,
               let target = projected.documentDescendantID(selection.payload.focus.path) {
                projected.documentSelection = selection.payload
                projected.textSelection = selection.positions
                if projected.activeDescendant == nil, let rowPath = selection.rowPath {
                    projected.activeDescendant = projected.documentDescendantID(rowPath) ?? target
                }
            }
            projected.testId = el.a11yTestId
            projected.keepsControlContent = el.keepsControlContent
            if let proxy = el._cold?.a11yProxy {
                projected.applyProxy(proxy, allowed: allowed, delegated: parentCtx.delegatedA11y,
                                     scrolls: hasScroll, checked: rawChecked)
            }
            // Bounds and focus are sampled from the current frame on every read. Fields,
            // links, grids, live bindings, relations, and custom/delegated actions depend on live state.
            changes += 1
            if reuseSemantic, el.liveText == nil, el._cold?.liveRangeValueBinding == nil,
               !hasScroll, !hasLinks, editLens == nil, !el.isCaretBrowsingHost, el.terminalGridPayload == nil,
               el._cold?.positionedTextPayload == nil, !el.isSelectable,
               el.a11yLabelledBy == nil, el.a11yDescribedBy == nil,
               el._cold?.a11yControls == nil, el._cold?.a11yOwns == nil,
               el.a11yActiveDescendant == nil, !el.ownsPortal,
               el.a11yActionDelegate == nil, !parentCtx.delegatedA11y,
               el.pillChips.isEmpty, !el.isHelpWhenTruncated,
               virtualOwner == nil, parentList == nil, !nodeHardDisabled[idx] {
                let dependsOnChildren = !edges.children(of: idx).isEmpty &&
                    ((resolvedRole != .group && givenName == nil) || isOrderedSetContainer)
                storage.payloadsChanged = true
                storage.slots[idx].template = .init(node: projected,
                    controlName: isSecure ? nil : effectiveControlName, insideScroll: insideScroll,
                    dependsOnChildren: dependsOnChildren, snapshot: currentSnapshot)
            }
            return projected
        }

        let builtRoots = edges.project(edges.roots, insideScroll: false, projection: projection, build: build)
        if builtRoots.count == 1 {
            var root = builtRoots[0]
            let implicitWindow = edges.roots.count == 1 && edges.roots.first.map {
                flatNodes[$0].el.role == .group && flatNodes[$0].path != root.runtimePath
            } == true
            if !implicitWindow {
                root.modalHiddenLiveRegions = modalHiddenLive
                return root.resolvingProxies()
            }
        }
        var wrapper = AccessibilityNode(
            id: "root",
            role: .group,
            label: nil,
            value: nil,
            frame: MotionRect.fromXYWH(0, 0, viewport.x, viewport.y),
            children: builtRoots
        )
        wrapper.modalHiddenLiveRegions = modalHiddenLive
        return wrapper.resolvingProxies()
    }

    /// Full semantic tree, including the window's live region. Platform adapters
    /// use accessibilitySnapshot() and manage their own delivery timing.
    func accessibilityTree(securePaths: Set<String> = []) -> AccessibilityNode {
        var tree = accessibilitySnapshot(securePaths: securePaths)
        tree.children.append(AccessibilityTreeState.announcerNode(a11yAnnouncement, holdWords: false))
        return tree
    }

    /// Returns the accessibility tree serialized as deterministic JSON (`Runtime::a11y_json` / `a11y::dump`).
    func accessibilityJSON(pretty: Bool = false, securePaths: Set<String> = []) -> String {
        AccessibilityDump.jsonString(from: accessibilityTree(securePaths: securePaths), pretty: pretty)
    }

    /// Dispatches an accessibility action by key/path (`Runtime::a11y_action` convenience).
    @discardableResult
    func accessibilityAction(
        _ id: String,
        _ action: AccessibilityAction,
        at now: Double = 0
    ) -> Bool {
        accessibilityAction(id, action, value: nil, at: now)
    }

    /// Dispatches an accessibility action onto an element identified by `id` (`key` or `path`).
    @discardableResult
    func performAccessibilityAction(
        _ id: String,
        action: AccessibilityAction,
        at now: Double
    ) -> Bool {
        let flatIdx = a11yTargetIndex(id)
        if let flatIdx, let actions = flatNodes[flatIdx].el._cold?.a11yProxy?.actions {
            guard actions.permits(action), !accessibilityActivity.viewChanged,
                  a11yAllowed(flatIdx), !isNodeDisabled(flatIdx), a11yProxyReachable(flatIdx) else { return false }
            return dispatchDelegatedA11yAction(for: flatIdx, action: action, at: now)
        }
        if action.isViewportScroll {
            return performAccessibilityScroll(id, action: action, value: nil, at: now)
        }
        if action == .scrollIntoView {
            guard let index = flatIdx, a11yAllowed(index) else { return false }
            var tx = makeTx(at: now, source: index)
            tx.scrollIntoView(flatNodes[index].path)
            applyTx(tx, at: now)
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        }
        if action == .setValue {
            // A new value needs the request's data (`ActionData::Value` / `NumericValue`).
            return performAccessibilitySetValue(id, value: nil, at: now)
        }
        // `a11y_action`: only an allowed node that can do what is asked (`actions.rs`);
        // unhandled actions fall back to ancestor `El.onA11yAction` delegation (commit 793c9eb0f).
        if let flatIdx {
            let flat = flatNodes[flatIdx]
            guard a11yAllowed(flatIdx) else { return false }
            if !a11yTakes(action, on: flat) {
                return dispatchDelegatedA11yAction(for: flatIdx, action: action, at: now)
            }
            // `(Click, None) if input => A11yAct::Focus(None)` → `set_focus(path, true)`.
            // `ariaDisabled` stays focusable for `.focus` (`!isNodeHardDisabled(flatIdx)`).
            if action == .focus || (action == .press && !a11yPressable(flat.el) && flat.el.handlers.editLens != nil) {
                guard !isNodeHardDisabled(flatIdx) else { return false }
                setFocus(path: flat.path, keyboard: true, at: now)
                focusedLinkIndex = nil
                dirtyCommit(at: now)
                return true
            }
            if action == .showContextMenu {
                let rect = presentedRectByPath[flat.path] ?? flat.targetRect
                let position = Vec2(rect.x, rect.y + rect.height)
                if let handler = flat.el.handlers.onSecondaryClick {
                    let press = PointerPress(window: position, local: Vec2(0, rect.height),
                                             elementSize: Vec2(rect.width, rect.height), button: .secondary,
                                             mods: .none, clicks: 1)
                    var tx = makeTx(at: now, button: .secondary, source: flatIdx)
                    invokeInputHandler(&tx, element: flatNodes[flatIdx].path) { state, tx in handler(&state, press, &tx) }
                    applyTx(tx, at: now)
                    return true
                }
                return openImageMenu(on: flatIdx, at: position, at: now)
            }
            if action == .press || action == .expand || action == .collapse {
                // Assistive clients address the node directly, including when it is clipped or covered.
                let rect = presentedRectByPath[flat.path] ?? flat.targetRect
                let center = Vec2(rect.width * 0.5, rect.height * 0.5)
                let press = PointerPress(window: Vec2(rect.x + center.x, rect.y + center.y), local: center,
                                         elementSize: Vec2(rect.width, rect.height), button: .primary, mods: .none, clicks: 1)
                return dispatchPointerClick(flat, press: press, at: now) != nil
            }
        } else {
            // Inline links share their text owner's focus path but receive actions by link index.
            let all = elements()
            let target = all.first(where: { $0.path == id }) ?? all.first(where: { matchesAuthoredKey($0.key, id) })
            guard let target, !target.inert, let parent = target.parentIndex, all.indices.contains(parent),
                  let owner = a11yTargetIndex(all[parent].path), a11yAllowed(owner), !isNodeHardDisabled(owner),
                  let box = linkBoxesByPath[all[parent].path]?.first(where: {
                      target.path == "\(all[parent].path)#link-\($0.linkIndex)"
                  }) else { return false }
            let text = flatNodes[owner]
            switch action {
            case .showContextMenu:
                return activateLinkSecondary(at: owner, linkIndex: box.linkIndex, at: now)
            case .focus where target.focusable:
                setFocus(path: text.path, keyboard: true, at: now, linkIndex: box.linkIndex)
                dirtyCommit(at: now)
            case .press:
                guard !isNodeDisabled(owner), let onLink = text.el.handlers.onLink else { return false }
                var tx = makeTx(at: now, source: owner)
                invokeInputHandler(&tx, element: text.path) { state, tx in onLink(&state, box.link.id, &tx) }
                applyTx(tx, at: now)
                dirtyCommit(at: now, why: CommitWhy.input)
            default:
                return false
            }
            return true
        }
        switch action {
        case .focus, .press, .expand, .collapse, .setValue, .scrollIntoView, .showContextMenu,
             .scrollUp, .scrollDown, .scrollLeft, .scrollRight, .setScrollOffset:
            return false
        case .increment, .decrement:
            guard let flatIdx, !isNodeDisabled(flatIdx),
                  let onStep = flatNodes[flatIdx].el.handlers.onStep else {
                return false
            }
            let delta = (action == .increment) ? 1 : -1
            if var updatedRange = flatNodes[flatIdx].el.effectiveA11yRange, let step = updatedRange.usableStep() {
                updatedRange.value = min(max(updatedRange.value + Double(delta) * step, updatedRange.min), updatedRange.max)
                flatNodes[flatIdx].el.a11yRange = updatedRange
            }
            var tx = makeTx(at: now, source: flatIdx)
            invokeInputHandler(&tx) { state, tx in onStep(&state, delta, &tx) }
            applyTx(tx, at: now)
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        }
    }
}

#if os(macOS) && canImport(AppKit)

/// Window hosts keep these callbacks for their lifetime. A client calling the public
/// update method with new callbacks gets a new snapshot for each actionable native element.
internal final class MacOSAccessibilityCallbacks: Sendable {
    typealias Action = @Sendable (String, AccessibilityAction) -> Void
    typealias SetValue = @Sendable (String, AccessibilityActionValue) -> Void
    typealias Select = @Sendable (String, Range<Int>) -> Void
    typealias CustomAction = @Sendable (String, Int32) -> Void
    let select: Select?
    let assign: SetValue?
    let perform: Action
    let performCustom: CustomAction?

    init(
        onSelectText: Select?,
        onSetValue: SetValue?,
        onCustomAction: CustomAction? = nil,
        onAction: @escaping Action
    ) {
        self.select = onSelectText
        self.assign = onSetValue
        self.performCustom = onCustomAction
        self.perform = onAction
    }
}

@MainActor
private final class AppKitAccessibilityEntry {
    let identity: AccessibilityIdentity
    var element: RuneNSAccessibilityElement?
    var node: AccessibilityNode
    weak var parent: AppKitAccessibilityEntry?
    var children: [AppKitAccessibilityEntry] = []
    var focused: AccessibilityIdentity?
    var pass: UInt64 = 0
    var usesCallbacks = false

    init(_ identity: AccessibilityIdentity, node: AccessibilityNode) {
        self.identity = identity
        self.node = node
    }
}

private extension AccessibilityNode {
    /// Values consumed by RuneNSAccessibilityElement.update. Field text, selections, and
    /// retained text layouts are synchronized by RuneAXTextField separately.
    func hasSameAppKitProperties(as old: Self) -> Bool {
        role == old.role && roleNameOverride == old.roleNameOverride &&
        roleDescription == old.roleDescription && isSecure == old.isSecure &&
        proxyFlags == old.proxyFlags && verticalScroll == old.verticalScroll &&
        horizontalScroll == old.horizontalScroll &&
        isModal == old.isModal && isDisabled == old.isDisabled &&
        isAriaDisabled == old.isAriaDisabled && isReadOnly == old.isReadOnly &&
        isRequired == old.isRequired && isMultiselectable == old.isMultiselectable &&
        hasPopup == old.hasPopup && orientation == old.orientation &&
        autoComplete == old.autoComplete && current == old.current &&
        isFocused == old.isFocused && isSelected == old.isSelected &&
        selectedState == old.selectedState &&
        isExpanded == old.isExpanded && level == old.level &&
        actions == old.actions && customActions == old.customActions &&
        range == old.range && listStyle == old.listStyle &&
        rowCount == old.rowCount && columnCount == old.columnCount &&
        rowIndex == old.rowIndex && columnIndex == old.columnIndex &&
        rowSpan == old.rowSpan && columnSpan == old.columnSpan &&
        controls.elementsEqual(old.controls, by: TextUTF8Key.equalBytes) &&
        owns.elementsEqual(old.owns, by: TextUTF8Key.equalBytes) &&
        Self.sameBytes(id, old.id) && Self.sameBytes(label, old.label) &&
        Self.sameBytes(value, old.value) && Self.sameBytes(help, old.help)
    }

    static func sameBytes(_ text: String?, _ other: String?) -> Bool {
        switch (text, other) {
        case let (lhs?, rhs?): return lhs.utf8.elementsEqual(rhs.utf8)
        case (nil, nil): return true
        default: return false
        }
    }

    func sharesChildren(with old: Self) -> Bool {
        guard children.count == old.children.count else { return false }
        if children.isEmpty { return true }
        return children.withUnsafeBufferPointer { current in
            old.children.withUnsafeBufferPointer { previous in current.baseAddress == previous.baseAddress }
        }
    }
}

/// Bridges `AccessibilityNode` trees and live-region announcements onto an AppKit `NSView` for VoiceOver.
@MainActor
public final class MacOSAccessibilityHost {
    private var previousTree: AccessibilityNode?
    private var lastFocusedId: AccessibilityIdentity?
    private weak var rootView: NSView?
    private var entries: [AccessibilityIdentity: AppKitAccessibilityEntry] = [:]
    private var roots: [AppKitAccessibilityEntry] = []
    private var pass: UInt64 = 0
    private var viewTransform: CGAffineTransform?
    private var inNativeFocus = false
    /// Live regions hidden behind an open modal or muted on unchanged return (commit 41316d519).
    private var liveModal: [AccessibilityIdentity: AccessibilityTreeState.ModalLiveState] = [:]
    private var sentLiveSigs: [AccessibilityIdentity: UInt64] = [:]
    private var runtimeStamp: AccessibilityFrameStamp?
    private var refreshedFrames = false
    private var geometryRecords: [(entry: AppKitAccessibilityEntry, index: Int)]?
    private var lastCallbacks: MacOSAccessibilityCallbacks?
    #if DEBUG
    internal private(set) var lastUpdatedElements = 0
    internal private(set) var lastVisitedNodes = 0
    internal private(set) var materializedCount = 0
    #endif
    /// The workspace's display options observer (`a11y/macos.rs` `Adapter(_, DisplayOptions)`),
    /// removed with the adapter.
    private var displayOptions: MacOSDisplayOptionsWatcher?
    /// The tree this adapter last sent (`A11yTree`): whole on its first update and again when an
    /// assistive client first asks for it, and whether that whole tree held the announcer's words.
    private var fullAnnouncement = true
    private var heldWords = false
    /// `Tx::announce`'s live region as the reader was last told it (nil: no words).
    private var announcerLabel: String?
    /// An assistive client has asked for this view's tree (AccessKit's activation).
    public private(set) var isActivated = false
    /// Called synchronously on the first reader query so a native host can supply its current tree.
    public var onActivate: (@MainActor () -> Void)?
    internal var onDeactivate: (@MainActor () -> Void)?
    private var applicationWindow: ApplicationAXRegistry.Window?
    private var directViewActive = false
    private var lease = DirectViewLease.inactive
    private let queryClock = AccessibilityQueryClock()
    internal var onReaderDeadlineChanged: (@MainActor () -> Void)?
    /// What the last update asked VoiceOver to say (`announcementRequested`), in order.
    public private(set) var lastSpoken: [(text: String, politeness: LiveRegionPoliteness)] = []
    /// How many times the announcer had been told to speak at the last update (the `Stamp`'s
    /// `announced: self.announcement.said()`, `a11y/tree.rs`).
    public private(set) var sentAnnouncementCount: UInt32 = 0

    /// `Tx::announce` was called since the last update: the stamp changed, so the tree goes out
    /// although the view did not re-commit (a `Tx::live_only()` handler's words, #980).
    public func announcementChanged(_ announcement: AccessibilityAnnouncement) -> Bool {
        announcement.count != sentAnnouncementCount
    }

    public init() {}

    /// Watches `NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification` for as long as
    /// this adapter lives, calling `onChange` on the main thread (#980).
    public func watchDisplayOptions(_ onChange: @escaping @MainActor () -> Void) {
        displayOptions = MacOSDisplayOptionsWatcher(onChange: onChange)
    }

    public var watchesDisplayOptions: Bool { displayOptions?.isWatching ?? false }

    /// AppKit requests screen rectangles, while the runtime paints in window coordinates.
    /// A pure scroll or moving window changes those rectangles between authored commits.
    @discardableResult
    internal func synchronize<State>(_ runtime: Runtime<State>, in view: NSView, force: Bool,
                                     callbacks: MacOSAccessibilityCallbacks) -> Bool {
        if directViewActive, let window = applicationWindow {
            let now = ProcessInfo.processInfo.systemUptime
            lease.activate(at: now)
            let expired = lease.expired(at: now, workspaceActive: AppKitAccessibilityActivation.workspaceActive,
                                        elapsed: queryClock.elapsed(at: now))
            runtime.accessibilityActivity.scheduleReaderIdle(lease.deadline, hostTime: now,
                                                             runtimeTime: runtime.currentTime)
            if expired {
                directViewActive = false
                if AppKitAccessibilityActivation.registry.expireDirectView(window) {
                    endDemand()
                    return false
                }
            }
        }
        guard runtime.shouldSyncDesktopAccessibility(heldWords: heldWords) else { return false }
        let projection = RuneExecutionContext.uptimeNanoseconds
        let announcement = runtime.nextNativeAnnouncement(held: heldWords)
        let stamp = runtime.accessibilityFrameStamp(title: runtime.windowTitle, announcement: announcement)
        let transform = RuneAXTextField.viewToScreen(view)
        if !force, !heldWords, let stamp, let previous = runtimeStamp, stamp.sameContent(as: previous),
           callbacks === lastCallbacks, !announcementChanged(announcement) {
            let moved = viewTransform != transform || previous.presentation != stamp.presentation
            let geometryStart = moved ? RuneExecutionContext.uptimeNanoseconds : 0
            if !moved || refreshGeometry(runtime, transform: transform) {
                if moved {
                    runtime.finishAccessibilityDispatch(projectingSince: projection, started: geometryStart)
                }
                runtimeStamp = stamp
                runtime.finishNativeAnnouncement()
                return false
            }
        }
        let tree = runtime.nativeAccessibilitySnapshot()
        let dispatch = RuneExecutionContext.uptimeNanoseconds
        let held = update(tree: tree, announcement: announcement, parentView: view, callbacks: callbacks, transform: transform)
        runtime.finishAccessibilityDispatch(projectingSince: projection, started: dispatch)
        runtime.finishNativeAnnouncement(held: held)
        runtimeStamp = stamp
        return held
    }

    private func refreshGeometry<State>(_ runtime: Runtime<State>, transform: CGAffineTransform) -> Bool {
        if geometryRecords == nil {
            var records: [(entry: AppKitAccessibilityEntry, index: Int)] = []
            records.reserveCapacity(entries.count)
            for entry in entries.values {
                if entry.node.proxyFlags.contains(.geometryInSubtree) { return false }
                guard let path = entry.node.runtimePath else {
                    // Only the window's invisible announcement has fixed geometry.
                    if entry.node.id == AccessibilityTreeState.announcerID { continue }
                    return false
                }
                // A text run/link or terminal cell can have bounds relative to a shaped line.
                guard let i = runtime.nodeByPath[path] else { return false }
                records.append((entry, i))
            }
            geometryRecords = records
        }
        guard let records = geometryRecords else { return false }
        let viewMoved = viewTransform != transform
        for (entry, index) in records {
            let flat = runtime.flatNodes[index]
            guard flat.path == entry.node.runtimePath else { return false }
            let frame = runtime.presentedRectByPath[flat.path] ?? flat.targetRect
            guard viewMoved || entry.node.frame != frame else { continue }
            // Rich text fields also need the new line layout's origin and transform.
            if entry.node.role == .textInput || entry.node.role == .multilineTextInput { return false }
            refreshedFrames = true
            entry.node.frame = frame
            entry.element?.setAccessibilityFrame(Self.screenFrame(frame, transform: transform))
        }
        viewTransform = transform
        return true
    }

    private static func screenFrame(_ frame: MotionRect, transform: CGAffineTransform) -> CGRect {
        CGRect(x: CGFloat(frame.left), y: CGFloat(frame.top), width: CGFloat(max(0, frame.width)),
               height: CGFloat(max(0, frame.height))).applying(transform)
    }

    /// AccessKit creates a platform node for a reader's request, including its native
    /// ancestors. Populating the semantic tree alone need not create any AppKit objects.
    private func materialize(_ entry: AppKitAccessibilityEntry) -> RuneNSAccessibilityElement {
        if let element = entry.element { return element }
        return refreshElement(entry)
    }

    @discardableResult
    private func refreshElement(_ entry: AppKitAccessibilityEntry) -> RuneNSAccessibilityElement {
        let node = entry.node
        let parent: AnyObject? = entry.parent.map { materialize($0) } ?? rootView
        let callbacks = lastCallbacks
        let transform = viewTransform ?? .identity
        let element = AppKitAccessibilityMapper.makeElement(node, parent: parent,
            onAction: node.actions.isEmpty ? nil : callbacks?.perform, onSelectText: callbacks?.select,
            onSetValue: node.actions.contains(.setValue) ? callbacks?.assign : nil,
            onCustomAction: node.customActions.isEmpty ? nil : callbacks?.performCustom,
            reusing: entry.element, viewToScreen: transform)
        if element !== entry.element {
            #if DEBUG
            if entry.element == nil { materializedCount += 1 }
            #endif
            if let old = entry.element {
                old.invalidate()
                entry.parent?.element?.cacheChildren(nil)
            }
            entry.element = element
            element.trackAccessibilityReads(using: queryClock)
            if !node.actions.isEmpty || !node.customActions.isEmpty {
                var ancestor: AppKitAccessibilityEntry? = entry
                while let current = ancestor, !current.usesCallbacks {
                    current.usesCallbacks = true
                    ancestor = current.parent
                }
            }
            element.resolveChildren { [weak self, weak entry] in
                guard let self, let entry, entries[entry.identity] === entry else { return [] }
                let children: [Any] = entry.children.map { materialize($0) }
                entry.element?.cacheChildren(children)
                return children
            }
        }
        element.setAccessibilityFrame(Self.screenFrame(node.frame, transform: transform))
        return element
    }

    /// Synchronizes retained native proxies and emits focus and VoiceOver announcements.
    ///
    /// `announcement`: `Tx::announce`'s window live region (`Runtime.a11yAnnouncement`), the
    /// root's announcer (`a11y/tree.rs` `ANNOUNCER`). A whole tree raises no events, as AccessKit
    /// diffs against the tree it starts from; words said in the last 1.5 s go out without them in
    /// that tree and as a change in the next update, so a reader that just attached hears them
    /// (#980). Returns `true` while words are held: the host keeps the runtime dirty and updates
    /// again (`a11y_update`'s `self.dirty = true`).
    @discardableResult
    public func update(
        tree: AccessibilityNode,
        announcement: AccessibilityAnnouncement? = nil,
        now: Double = AccessibilityAnnouncement.clock(),
        parentView: NSView,
        onSelectText: (@Sendable (String, Range<Int>) -> Void)? = nil,
        onSetValue: (@Sendable (String, AccessibilityActionValue) -> Void)? = nil,
        onCustomAction: (@Sendable (String, Int32) -> Void)? = nil,
        onAction: @escaping @Sendable (String, AccessibilityAction) -> Void
    ) -> Bool {
        update(tree: tree, announcement: announcement, now: now, parentView: parentView,
               callbacks: MacOSAccessibilityCallbacks(onSelectText: onSelectText, onSetValue: onSetValue,
                                                      onCustomAction: onCustomAction, onAction: onAction))
    }

    @discardableResult
    internal func update(tree: AccessibilityNode, announcement: AccessibilityAnnouncement? = nil,
                         now: Double = AccessibilityAnnouncement.clock(), parentView: NSView,
                         callbacks: MacOSAccessibilityCallbacks, transform suppliedTransform: CGAffineTransform? = nil) -> Bool {
        let revisitGeometry = refreshedFrames
        refreshedFrames = false
        pass &+= 1
        runtimeStamp = nil
        geometryRecords = nil
        #if DEBUG
        lastUpdatedElements = 0
        lastVisitedNodes = 0
        #endif
        let transform = suppliedTransform ?? RuneAXTextField.viewToScreen(parentView)
        let parentViewChanged = rootView !== parentView
        let movedView = viewTransform != transform || parentViewChanged
        viewTransform = transform
        rootView = parentView
        let callbacksChanged = callbacks !== lastCallbacks
        lastCallbacks = callbacks
        var changedFieldValues: [AppKitAccessibilityEntry] = []
        var changedSelections: [AppKitAccessibilityEntry] = []
        var replacedFocusedElement = false
        var destroyed: [RuneNSAccessibilityElement] = []
        var removed: [AppKitAccessibilityEntry] = []
        var spoken: [(text: String, politeness: LiveRegionPoliteness)] = []
        let speaksChanges = previousTree != nil || !isActivated

        // Sync modal-live muting state across modal open/close cycles (commit 41316d519).
        var currentVisibleLive: [AccessibilityIdentity: UInt64] = [:]
        AccessibilityIdentity.walk(tree) { node, id in
            if let sig = AccessibilityTreeState.liveSignature(of: node) {
                currentVisibleLive[id] = sig
            }
        }
        AccessibilityTreeState.syncModalLiveState(
            liveModal: &liveModal,
            previousLiveSigs: sentLiveSigs,
            currentVisibleLive: currentVisibleLive,
            modalHiddenLive: tree.modalHiddenLiveRegions,
            isFullTree: previousTree == nil
        )
        sentLiveSigs = currentVisibleLive

        func recordLive(_ old: AccessibilityNode?, _ node: AccessibilityNode, _ id: AccessibilityIdentity) {
            if case .muted = liveModal[id] { return }
            if speaksChanges, let announcement = AccessibilityTreeBuilder.liveAnnouncement(previous: old, current: node),
               let text = announcement.spokenText { spoken.append((text, announcement.politeness)) }
        }

        // A requested native child always materializes its ancestors. For an unread
        // branch without focus, refresh its absolute geometry and model in place while
        // the mounted identities and child order match. Event sources use the normal
        // reconciliation path so announcements and editor notifications remain exact.
        func advanceUnread(_ node: AccessibilityNode, _ entry: AppKitAccessibilityEntry) -> Bool {
            guard !node.isFocused, !node.isModal, node.liveRegion == nil, !node.liveRegionOff,
                  node.role != .dialog, node.role != .alertDialog,
                  node.role != .textInput, node.role != .multilineTextInput,
                  let path = node.runtimePath, entry.node.runtimePath == path,
                  node.children.count == entry.children.count else { return false }
            if !node.children.isEmpty, revisitGeometry || !node.sharesChildren(with: entry.node) {
                for i in node.children.indices {
                    if !advanceUnread(node.children[i], entry.children[i]) { return false }
                }
            }
            entry.pass = pass
            entry.node = node
            #if DEBUG
            lastVisitedNodes += 1
            #endif
            return true
        }

        func syncChildren(_ nodes: [AccessibilityNode], parent: AppKitAccessibilityEntry?, scope: AccessibilityIdentity?,
                          previous: [AppKitAccessibilityEntry], focused: inout AccessibilityIdentity?,
                          windowAnnouncer: Bool = false) -> (children: [AppKitAccessibilityEntry], changed: Bool) {
            var occurrences: [TextUTF8Key: Int] = [:]
            // Copy the prefix only when identity, order, or native proxy actually changes.
            var changed: [AppKitAccessibilityEntry]?
            for (index, node) in nodes.enumerated() {
                let id = AccessibilityIdentity(node, parent: scope, occurrences: &occurrences)
                let prior = index < previous.count ? previous[index] : nil
                let candidate = prior?.identity == id ? prior : entries[id]
                let child: AppKitAccessibilityEntry
                if let candidate, candidate.element == nil, candidate.focused == nil,
                   candidate.parent === parent, advanceUnread(node, candidate) {
                    child = candidate
                } else {
                    child = syncNode(node, id, parent: parent, old: candidate,
                                     announce: !windowAnnouncer || index + 1 != nodes.count)
                }
                if focused == nil { focused = child.focused }
                if changed == nil, prior !== child { changed = Array(previous.prefix(index)) }
                changed?.append(child)
            }
            if changed == nil, nodes.count != previous.count { changed = Array(previous.prefix(nodes.count)) }
            guard let changed else { return (previous, false) }
            for old in previous where old.pass != pass { removed.append(old) }
            return (changed, true)
        }

        func syncNode(_ node: AccessibilityNode, _ id: AccessibilityIdentity, parent: AppKitAccessibilityEntry?,
                      old: AppKitAccessibilityEntry?, announce: Bool) -> AppKitAccessibilityEntry {
            #if DEBUG
            lastVisitedNodes += 1
            #endif
            let entry = old ?? AppKitAccessibilityEntry(id, node: node)
            let prior = old?.node
            let reparented = entry.parent !== parent || (parent == nil && parentViewChanged)
            entry.parent = parent
            entry.pass = pass
            entry.node = node
            if old == nil { entries[id] = entry }
            if announce { recordLive(prior, node, id) }
            let field = node.role == .textInput || node.role == .multilineTextInput
            if field, let prior, !node.isSecure, !prior.isSecure,
               (prior.role == .textInput || prior.role == .multilineTextInput),
               !AccessibilityNode.sameBytes(prior.value, node.value) { changedFieldValues.append(entry) }
            if field, let prior, prior.textSelection != node.textSelection,
               prior.textSelection?.count == 4, node.textSelection?.count == 4,
               !prior.isSecure, !node.isSecure {
                changedSelections.append(entry)
            }
            var replaced = false
            if let element = entry.element {
                let needsUpdate = reparented || field || (callbacksChanged && (!node.actions.isEmpty || !node.customActions.isEmpty)) ||
                    prior.map { !node.hasSameAppKitProperties(as: $0) } != false
                if needsUpdate {
                    #if DEBUG
                    lastUpdatedElements += 1
                    #endif
                    replaced = refreshElement(entry) !== element
                    if replaced && node.isFocused { replacedFocusedElement = true }
                } else if movedView || prior?.frame != node.frame {
                    element.setAccessibilityFrame(Self.screenFrame(node.frame, transform: transform))
                }
            }
            if replaced || revisitGeometry || (callbacksChanged && entry.usesCallbacks) || movedView ||
                    prior.map({ !node.sharesChildren(with: $0) }) != false {
                var focus: AccessibilityIdentity?
                let children = syncChildren(node.children, parent: entry, scope: id, previous: entry.children, focused: &focus)
                entry.children = children.children
                if children.changed { entry.element?.cacheChildren(nil) }
                // The parent's native handle can change when a secure field starts exposing
                // a text provider. A descendant handle already held by a client follows it.
                if replaced, let parent = entry.element {
                    for child in entry.children { child.element?.setAccessibilityParent(parent) }
                }
                entry.usesCallbacks = (entry.element != nil && (!node.actions.isEmpty || !node.customActions.isEmpty)) || entry.children.contains(where: \.usesCallbacks)
                entry.focused = node.isFocused ? id : focus
            } else if node.isFocused {
                entry.focused = id
            } else if entry.focused == id {
                entry.focused = entry.children.lazy.compactMap(\.focused).first
            }
            return entry
        }

        let windowGroup = tree.id == "root" && tree.role == .group && tree.label == nil &&
            !tree.isFocusable && !tree.isFocused && !tree.isDisabled && tree.actions.isEmpty
        if windowGroup {
            var rootOcc: [TextUTF8Key: Int] = [:]
            recordLive(previousTree, tree, AccessibilityIdentity(tree, parent: nil, occurrences: &rootOcc))
        }
        var visibleRoots = windowGroup ? tree.children : [tree]
        var announcerSpeech: (String, LiveRegionPoliteness)?
        if let announcement {
            sentAnnouncementCount = announcement.count
            heldWords = fullAnnouncement && announcement.recent(now: now)
            let node = AccessibilityTreeState.announcerNode(announcement, holdWords: heldWords)
            if !fullAnnouncement, let label = node.label, label != announcerLabel { announcerSpeech = (label, node.liveRegion ?? .polite) }
            fullAnnouncement = false
            announcerLabel = node.label
            visibleRoots.append(node)
        }
        var focusedNodeId: AccessibilityIdentity?
        let children = syncChildren(visibleRoots, parent: nil, scope: nil, previous: roots,
                                    focused: &focusedNodeId, windowAnnouncer: announcement != nil)
        roots = children.children
        func discard(_ entry: AppKitAccessibilityEntry) {
            guard entry.pass != pass, entries[entry.identity] === entry else { return }
            entries.removeValue(forKey: entry.identity)
            #if DEBUG
            if entry.element != nil { materializedCount -= 1 }
            #endif
            if let element = entry.element {
                element.invalidate()
                destroyed.append(element)
            }
            for child in entry.children { discard(child) }
        }
        for orphan in removed { discard(orphan) }
        previousTree = tree
        if let announcerSpeech { spoken.append(announcerSpeech) }
        lastSpoken = spoken
        for element in destroyed { NSAccessibility.post(element: element, notification: .uiElementDestroyed) }
        // As in the macOS AccessKit event adapter, readers see changed text before its selection.
        for entry in changedFieldValues { NSAccessibility.post(element: materialize(entry), notification: .valueChanged) }
        for entry in changedSelections {
            if let field = materialize(entry) as? RuneAXTextField { NSAccessibility.post(element: field, notification: .selectedTextChanged) }
        }

        if focusedNodeId != lastFocusedId || replacedFocusedElement {
            lastFocusedId = focusedNodeId
            if let fid = focusedNodeId, let entry = entries[fid] {
                NSAccessibility.post(element: materialize(entry), notification: .focusedUIElementChanged)
            } else {
                NSAccessibility.post(element: parentView, notification: .focusedUIElementChanged)
            }
        }

        for (words, politeness) in spoken {
            let priority: NSAccessibilityPriorityLevel = politeness == .assertive ? .high : .medium
            NSAccessibility.post(
                element: parentView,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: words,
                    .priority: priority.rawValue,
                ]
            )
        }
        return heldWords
    }

    /// An assistive client asked for the tree. The first time (AccessKit's activation), the next
    /// update holds the whole tree that client starts from.
    public func activate() {
        let now = ProcessInfo.processInfo.systemUptime
        queryClock.note(at: now)
        if !directViewActive && (applicationWindow.map { AppKitAccessibilityActivation.registry.pinDirectView($0) } ?? true) {
            directViewActive = true
            lease.activate(at: now)
            onReaderDeadlineChanged?()
        }
        beginDemand()
    }

    /// Install after the hosting view has configured its callbacks. The
    /// application may already be active when a new overlay is created.
    internal func registerApplicationAccessibility() {
        guard applicationWindow == nil else { return }
        AppKitAccessibilityActivation.install(on: NSApplication.shared)
        let window = ApplicationAXRegistry.Window { [weak self] demand in
            if demand { self?.beginDemand() }
            else { self?.endDemand() }
        }
        applicationWindow = window
        window.workspaceChanged = { [weak self] in
            guard let self, case .heldByWorkspace = self.lease else { return }
            self.lease.workspaceChanged(at: ProcessInfo.processInfo.systemUptime)
            self.onReaderDeadlineChanged?()
        }
        if directViewActive && !AppKitAccessibilityActivation.registry.pinDirectView(window) {
            directViewActive = false
            lease = .inactive
        }
        AppKitAccessibilityActivation.registry.register(window)
    }

    private func beginDemand() {
        guard !isActivated else { return }
        isActivated = true
        if previousTree != nil { fullAnnouncement = true }
        onActivate?()
    }

    private func endDemand() {
        guard isActivated && !directViewActive else { return }
        isActivated = false
        lease = .inactive
        for entry in entries.values { entry.element?.invalidate() }
        entries.removeAll()
        roots.removeAll()
        previousTree = nil
        lastFocusedId = nil
        lastCallbacks = nil
        runtimeStamp = nil
        geometryRecords = nil
        viewTransform = nil
        liveModal.removeAll()
        sentLiveSigs.removeAll()
        fullAnnouncement = true
        heldWords = false
        announcerLabel = nil
        sentAnnouncementCount = 0
        lastSpoken.removeAll()
        #if DEBUG
        materializedCount = 0
        #endif
        onDeactivate?()
    }

    // MARK: - Native Child NSView Exposure (`vendor/accesskit_macos.patch`, commit 80f235400)

    /// Returns whether `candidate` is `view` itself, its `NSWindow`, one of its superviews, or its
    /// `accessibilityParent` (`subclass.rs::is_self_or_ancestor`).
    internal static func isSelfOrAncestor(_ candidate: Any, of view: NSView) -> Bool {
        let obj = candidate as AnyObject
        if obj === view { return true }
        if let window = view.window, obj === window { return true }
        var cur = view.superview
        while let sv = cur {
            if obj === sv { return true }
            cur = sv.superview
        }
        if let parent = view.accessibilityParent() as AnyObject?, obj === parent {
            return true
        }
        return false
    }

    /// Internal backdrop material host views are never exposed to VoiceOver (`system_material/macos.rs`).
    private static func isIgnoredBackdropHost(_ view: NSView) -> Bool {
        NSStringFromClass(type(of: view)).contains("RuneMaterialHost")
    }

    /// Unignored visible native child subviews of `view` (e.g. embedded `WKWebView` / AppKit controls).
    internal static func nativeAccessibleSubviews(of view: NSView) -> [Any] {
        let visible = view.subviews.filter { !$0.isHidden && !isIgnoredBackdropHost($0) }
        guard !visible.isEmpty else { return [] }
        return NSAccessibility.unignoredChildren(from: visible)
    }

    /// When `view.window.firstResponder` is a strict descendant `NSView` (e.g. embedded `WKWebView`),
    /// delegates `accessibilityFocusedUIElement` to it with re-entrancy protection (`subclass.rs::focused_native_subview`).
    private func focusedNativeSubview(in view: NSView) -> Any? {
        guard !inNativeFocus else { return nil }
        inNativeFocus = true
        defer { inNativeFocus = false }
        guard let window = view.window,
              let responder = window.firstResponder as? NSView,
              responder !== view,
              responder.isDescendant(of: view),
              !Self.isIgnoredBackdropHost(responder) else {
            return nil
        }
        guard let focused = responder.accessibilityFocusedUIElement,
              !Self.isSelfOrAncestor(focused, of: view) else {
            return nil
        }
        return focused
    }

    /// Hit-tests visible native child `NSView`s before Rune's accessibility nodes (`subclass.rs::hit_test`).
    private static func hitTestNativeSubviews(_ screenPoint: NSPoint, in parentView: NSView) -> Any? {
        for subview in parentView.subviews.reversed() {
            if subview.isHidden || isIgnoredBackdropHost(subview) { continue }
            if let hit = subview.accessibilityHitTest(screenPoint),
               !isSelfOrAncestor(hit, of: parentView) {
                return hit
            }
        }
        return nil
    }

    /// Returns Rune's materialized accessibility elements followed by any unignored native child
    /// `NSView`s attached to `rootView` (commit 80f235400).
    public func accessibilityChildren() -> [Any] {
        activate()
        var result: [Any] = roots.map { materialize($0) }
        if let view = rootView {
            let native = Self.nativeAccessibleSubviews(of: view)
            if !native.isEmpty {
                result.append(contentsOf: native)
            }
        }
        return result
    }

    /// Delegates to a focused native child `NSView` when the window's first responder sits beneath
    /// `rootView`, falling through to Rune's focused accessibility element (commit 80f235400).
    public func accessibilityFocusedUIElement() -> Any? {
        activate()
        if let view = rootView, let nativeFocus = focusedNativeSubview(in: view) {
            return nativeFocus
        }
        if let fid = lastFocusedId {
            return entries[fid].map { materialize($0) }
        }
        return nil
    }

    /// Hit-tests visible native child `NSView`s first before falling through to Rune's tree (commit 80f235400).
    public func accessibilityHitTest(_ screenPoint: NSPoint, in parentView: NSView) -> Any? {
        activate()
        if let nativeHit = Self.hitTestNativeSubviews(screenPoint, in: parentView) {
            return nativeHit
        }
        let transform = viewTransform ?? RuneAXTextField.viewToScreen(parentView)
        func hit(_ entry: AppKitAccessibilityEntry) -> AppKitAccessibilityEntry? {
            for child in entry.children.reversed() {
                if let result = hit(child) { return result }
            }
            return Self.screenFrame(entry.node.frame, transform: transform).contains(screenPoint) ? entry : nil
        }
        for root in roots.reversed() {
            if let result = hit(root) { return materialize(result) }
        }
        return nil
    }
}

#endif
