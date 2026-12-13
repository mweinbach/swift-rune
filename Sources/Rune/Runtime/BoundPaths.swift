extension Runtime {
    /// A matching seal describes the immutable child buffer. The exposed
    /// root can still carry modifiers applied after the memo was returned.
    internal static func authoredTraits(_ root: El<State>) -> (bindings: Bool, portals: Bool) {
        let flags = root.subtreeTraits
        if !flags.contains(.uncheckedChildren) {
            return (flags.contains(.pathBinding), flags.contains(.portal))
        }
        var bindings = false, portals = false
        var stack: [El<State>] = []
        var el = root
        while true {
            if el._cold?.handlersBox?.value.onPathBind != nil { bindings = true }
            if el._cold?.portalData?.entries.isEmpty == false { portals = true }
            if let owner = el.memoLayoutChildren, owner.matches(el.children) {
                bindings = bindings || owner.traits.contains(.pathBinding)
                portals = portals || owner.traits.contains(.portal)
            } else if !el.children.isEmpty {
                stack.append(contentsOf: el.children)
            }
            if bindings && portals { break }
            guard let next = stack.popLast() else { break }
            el = next
        }
        return (bindings, portals)
    }

    /// Path handlers must see the repaired storage key, including nested
    /// virtual rows. Portal roots enter this walk after their relocation.
    /// Keep the authored tree unchanged for future commits and memo hits.
    internal func bindAuthoredPaths(_ root: inout El<State>, path: String) {
        _ = bindAuthoredPaths(&root, path: path, rejectInsertedWindows: false)
    }

    internal func bindAuthoredPaths(
        _ root: inout El<State>, path: String, rejectInsertedWindows: Bool
    ) -> Bool {
        typealias Frame = (element: El<State>, path: String, next: Int, keys: [String: Int])
        var stack: [Frame] = []
        var cursor: Frame = (root, path, 0, [:])
        while true {
            if cursor.next == 0, let onBind = cursor.element._cold?.handlersBox?.value.onPathBind {
                var bind = PathBind<State>()
                onBind(cursor.path, &bind)
                bind.mergeInto(&cursor.element.handlers)
                if !bind.children.isEmpty {
                    // A retained splice can only plan windows from its authored
                    // child. Rebuild when binding adds an unplanned container.
                    if rejectInsertedWindows && bind.children.contains(where: { treeContainsVirtual($0) }) {
                        return false
                    }
                    cursor.element.children.append(contentsOf: bind.children)
                }
                cursor.element.handlers.onPathBind = nil
            }
            if cursor.next < cursor.element.children.count {
                let index = cursor.next
                cursor.next += 1
                let child = cursor.element.children[index]
                let segment = layoutPathSegment(keyId: child.storageKeyId, siblingIndex: index,
                                                siblingKeysSeen: &cursor.keys).segment
                guard Self.authoredTraits(child).bindings else { continue }
                stack.append(cursor)
                cursor = (child, cursor.path + "/" + segment, 0, [:])
                continue
            }
            if let owner = cursor.element.memoLayoutChildren, !owner.matches(cursor.element.children) {
                cursor.element.sealMemo()
            }
            guard var parent = stack.popLast() else { break }
            parent.element.children[parent.next - 1] = cursor.element
            cursor = parent
        }
        root = cursor.element
        return true
    }
}
