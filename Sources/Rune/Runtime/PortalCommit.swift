import Foundation
import RuneMotion

internal struct PortalDiagnostics {
    var scans: UInt64 = 0
    var current: [String] = []
    var virtualRows = false

    // A window may encounter the same missing target on every commit. Keep
    // the console budget separate from the latest commit's diagnostic list.
    private var printed: Set<String> = []

    mutating func record(_ key: String, _ message: String) -> Bool {
        if current.count < 64, !current.contains(message) {
            current.append(message)
        }
        return printed.count < 64 && printed.insert(key).inserted
    }

    mutating func warn(_ key: String, _ message: String) {
        if record(key, message) {
            RuneStandardIO.error(message + "\n")
        }
    }
}

private struct PortalOwner {
    var hidden = false
    var inert = false
    var disabled = false
    var selectionOff = false
    var freeze = false
    var secure = false
    var directed = false
    var flow: Flow = .ltr
    var instant = false
    var instantEntrances = false
    var namespace: (className: String, host: String)?
    var motion: Spring?
}

private struct PortalTargetHost {
    let cursor: [Int]
    let band: EscapeBand?
}

private struct PortalAttachment<State> {
    let meta: PortalMeta
    let content: El<State>
    let cursor: [Int]
}

extension Runtime {
    /// Bounded diagnostics from resolving overlay surfaces on the last commit.
    public func portalWarnings() -> [String] { portals.current }
    internal var portalScans: UInt64 { portals.scans }

    /// A target can supply a dismissal band. Without one the lookup follows
    /// logical ownership, independently from the overlay's physical host.
    internal func effectiveEscapeBand(_ index: Int) -> EscapeBand? {
        var current: Int? = index
        var hops = flatNodes.count
        while let i = current, flatNodes.indices.contains(i), hops > 0 {
            let node = flatNodes[i]
            if let data = node.el._cold?.portalData {
                if let band = data.escapeBand ?? data.meta?.targetEscapeBand { return band }
                if let owner = portalOwnerIndex(i) {
                    current = owner
                    hops -= 1
                    continue
                }
            }
            current = node.parentIndex
            hops -= 1
        }
        return nil
    }

    private func gatherPortals(
        _ el: borrowing El<State>, path: String, cursor: inout [Int],
        owner: PortalOwner, band: EscapeBand?, expandedVirtualRows: Bool,
        targets: inout [OverlayTarget: PortalTargetHost], attachments: inout [PortalAttachment<State>]
    ) {
        var context = owner
        let data = el._cold?.portalData
        let inheritedBand = data?.escapeBand ?? band
        if let name = data?.overlayTarget {
            if targets.updateValue(PortalTargetHost(cursor: cursor, band: inheritedBand), forKey: name) != nil {
                portals.warn("dup:\(name.name)", "rune: duplicate OverlayTarget \(String(reflecting: name.name)). The last host wins.")
            }
        }
        if let meta = data?.meta {
            context.hidden = context.hidden || meta.ownerHidden
            context.inert = context.inert || meta.ownerInert
            context.selectionOff = context.selectionOff || meta.ownerSelectionOff
            context.freeze = context.freeze || meta.ownerFreezeWhileSelected
            context.secure = context.secure || meta.ownerInSecure
            if meta.ownerDirected { context.flow = meta.ownerFlow; context.directed = true }
            context.instant = context.instant || meta.ownerInstantChanges
            context.instantEntrances = context.instantEntrances || meta.ownerInstantEntrances
            context.namespace = meta.ownerTraceNamespace ?? context.namespace
            context.motion = meta.ownerMotion ?? context.motion
        }
        context.hidden = context.hidden || el.layout.displayNone
        context.inert = context.inert || context.hidden || el.isInert
        context.disabled = context.disabled || el.a11yDisabled
        context.selectionOff = el._cold?.selectionEnabled.map { !$0 } ?? context.selectionOff
        context.secure = context.secure || el.isSecure || el.inheritsSecureText
            || (el.hasEditLens && el.handlers.activeEditLens(in: state)?.get(state).isSecure == true)
        context.freeze = !context.secure && (el._cold?.freezeWhileSelected ?? context.freeze)
        context.flow = stepDirection(parent: el.isUnmirrored ? .ltr : context.flow, el: el, state: state).0
        context.directed = context.directed || el.explicitDir != nil || el.isUnmirrored
        context.instant = el.hasInstantChanges || (context.instant && !el.hasAnimatedChanges)
        context.instantEntrances = context.instantEntrances || el.hasInstantEntrances
        context.namespace = el.traceNamespaceValue ?? context.namespace
        context.motion = el.styleSpring ?? context.motion
        if let data, !data.entries.isEmpty {
            var duplicates: [String: Int] = [:]
            var ordinal = 0
            for item in data.entries {
                let slot: PortalSlot
                if let key = item.content.storageKeyId {
                    let n = duplicates[key, default: 0]
                    duplicates[key] = n + 1
                    if n != 0 {
                        portals.warn("dup-key:\(path):\(key):\(n)", "rune: duplicate portal key \(String(reflecting: key)) on \(path), using #p\(n)")
                    }
                    slot = .keyed(duplicate: n)
                } else {
                    slot = .unkeyed(ordinal: ordinal)
                    ordinal += 1
                }
                let meta = PortalMeta(target: item.target, ownerPath: path, slot: slot,
                                      ownerHidden: context.hidden, ownerInert: context.inert,
                                      ownerSelectionOff: context.selectionOff,
                                      ownerFreezeWhileSelected: context.freeze, ownerInSecure: context.secure,
                                      ownerDirected: context.directed, ownerInstantChanges: context.instant,
                                      ownerInstantEntrances: context.instantEntrances, ownerFlow: context.flow,
                                      ownerTraceNamespace: context.namespace, ownerMotion: context.motion)
                attachments.append(PortalAttachment(meta: meta, content: item.content, cursor: cursor))
            }
        }
        // Static virtual rows are still all present on the initial pass.
        // Only a mounted row should be allowed to publish its portals.
        if !expandedVirtualRows && el.virtualEstimate != nil { return }
        for i in el.children.indices {
            let child = el.children[i]
            let childPath = child.portalMeta?.path(child.storageKeyId)
                ?? path + "/" + (child.storageKeyId.map { "@" + $0 } ?? String(i))
            cursor.append(i)
            gatherPortals(child, path: childPath, cursor: &cursor, owner: context, band: inheritedBand,
                          expandedVirtualRows: expandedVirtualRows, targets: &targets, attachments: &attachments)
            cursor.removeLast()
        }
    }

    private static func patchPortalTree(
        _ node: inout El<State>, at cursor: ArraySlice<Int>, content: El<State>?
    ) {
        if let first = cursor.first {
            patchPortalTree(&node.children[first], at: cursor.dropFirst(), content: content)
        } else if let content {
            node.children.append(content)
        } else {
            node.portalData.entries = []
            node.portalData.ownsPortal = true
        }
        if node.memoLayoutChildren != nil { node.memoLayoutChildren = nil }
        node.memoRegionReused = false
    }

    private func resolvePortal(
        _ item: PortalAttachment<State>, host: PortalTargetHost?,
        warnings: inout [DuplicateKeyWarning], duplicates: inout [DuplicateKey],
        renames: inout [KeyDiagnostics.Rename]
    ) -> El<State> {
        var meta = item.meta
        meta.fallback = host == nil
        meta.targetEscapeBand = host?.band
        // The portal owns an independent authored tree. Diagnostics describe
        // that tree while the repair lookup uses its relocated storage path.
        let repaired = KeyDiagnostics.repair(item.content, at: nil, onDuplicate: {
            duplicates.append($0)
        }) { rename in
            let key = item.content.storageKeyId
            let original = key.map { "/@" + $0 } ?? "/0"
            let relocated = meta.path(key) + rename.path.dropFirst(original.count)
            renames.append(.init(path: relocated, originalKey: rename.originalKey,
                                 originalStorage: rename.originalStorage, warning: rename.warning))
        }
        warnings.append(contentsOf: repaired.warnings)
        var content = repaired.tree
        if host == nil { content.layout.isAbsolute = true }
        if meta.ownerHidden { content.layout.displayNone = true }
        if meta.ownerInert { content.isInert = true }
        if meta.ownerSelectionOff, content._cold?.selectionEnabled == nil {
            content.ensureCold().selectionEnabled = false
        }
        if meta.ownerInSecure {
            content.ensureCold().freezeWhileSelected = false
        } else if meta.ownerFreezeWhileSelected, content._cold?.freezeWhileSelected == nil {
            content.ensureCold().freezeWhileSelected = true
        }
        if meta.ownerInstantChanges, !content.hasAnimatedChanges { content.hasInstantChanges = true }
        if meta.ownerInstantEntrances { content.ensureCold().hasInstantEntrances = true }
        if let namespace = meta.ownerTraceNamespace, content.traceNamespaceValue == nil {
            content.traceNamespaceValue = namespace
        }
        content.portalData.meta = meta
        if content.mayHaveRetained {
            var cx = regionContext()
            content = expandRetainedRegions(content, cx: &cx)
        }
        if Self.authoredTraits(content).bindings {
            bindAuthoredPaths(&content, path: meta.path(content.storageKeyId))
        }
        return content
    }

    /// Relocate in rounds. A target created by an outer portal is live by
    /// the time its nested content is resolved. A missing host always uses
    /// an out-of-flow root fallback. Never mutate the authored memo template.
    internal func relocatePortals(
        in root: inout El<State>, expandedVirtualRows: Bool = false,
        warnings: inout [DuplicateKeyWarning], duplicates: inout [DuplicateKey],
        renames: inout [KeyDiagnostics.Rename]
    ) {
        portals.scans &+= 1
        var depth = 0
        var cursor: [Int] = []
        let fallback = root.storageKeyId == TitlebarCaption.frameKey && !root.children.isEmpty ? [0] : []
        while true {
            var targets: [OverlayTarget: PortalTargetHost] = [:]
            var attachments: [PortalAttachment<State>] = []
            let path = root.storageKeyId.map { "/@" + $0 } ?? "/0"
            gatherPortals(root, path: path, cursor: &cursor, owner: PortalOwner(), band: nil,
                          expandedVirtualRows: expandedVirtualRows, targets: &targets, attachments: &attachments)
            guard !attachments.isEmpty else { return }
            if depth == 16 {
                portals.warn("depth", "rune: portal nesting exceeded max depth (16). Placing remaining portals in root fallback layer.")
            }
            var last: [Int]?
            for item in attachments {
                if last != item.cursor {
                    Self.patchPortalTree(&root, at: item.cursor[...], content: nil)
                    last = item.cursor
                }
                let name = item.meta.target
                let host = depth >= 16 || name.name.isEmpty ? nil : targets[name]
                if host == nil && depth < 16 {
                    let what = name.name.isEmpty ? "has an empty OverlayTarget name"
                        : "could not find OverlayTarget \(String(reflecting: name.name)) in this window"
                    let warningKey = name.name.isEmpty ? "empty:\(item.meta.ownerPath)"
                        : "missing:\(item.meta.ownerPath):\(name.name)"
                    portals.warn(warningKey, "rune: portal at \(item.meta.ownerPath) \(what), falling back to root layer")
                }
                let child = resolvePortal(item, host: host, warnings: &warnings, duplicates: &duplicates,
                                          renames: &renames)
                Self.patchPortalTree(&root, at: (host?.cursor ?? fallback)[...], content: child)
            }
            depth += 1
            // A cycle created by a retained builder is not a finite value
            // tree. Bound callbacks even when it continually authors itself.
            if depth >= 128 { return }
        }
    }
}
