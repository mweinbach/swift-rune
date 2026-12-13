extension Runtime {
    /// Native accessibility follows the active row of a focused composite. The
    /// browser keeps DOM focus on the composite and exports aria-activedescendant.
    internal func nativeAccessibilitySnapshot(securePaths: Set<String> = []) -> AccessibilityNode {
        // The snapshot may re-enter the runtime through an editor read. The
        // active descendant must come from the same frame as its owner.
        let ownerPath = focusedPath
        let explicit = ownerPath.flatMap { nodeByPath[$0] }.map {
            flatNodes[$0].el.a11yActiveDescendant != nil
        } == true
        var tree = accessibilitySnapshot(securePaths: securePaths)
        guard explicit, let ownerPath, !tree.proxyFlags.contains(.focusInSubtree),
              let owner = tree.route(where: {
                  $0.isFocused && $0.runtimePath.map { TextUTF8Key.equalBytes($0, ownerPath) } == true
              }) else { return tree }
        var composite = tree
        for index in owner { composite = composite.children[index] }
        guard let id = composite.activeDescendant,
              let target = tree.route(where: {
                  TextUTF8Key.equalBytes($0.id, id) || $0.runtimePath.map { TextUTF8Key.equalBytes($0, id) } == true
              }), target != owner else { return tree }
        tree.setNativeFocus(false, at: owner[...])
        tree.setNativeFocus(true, at: target[...])
        return tree
    }
}

private extension AccessibilityNode {
    func route(where matches: (Self) -> Bool) -> [Int]? {
        if matches(self) { return [] }
        for (index, child) in children.enumerated() {
            if let rest = child.route(where: matches) { return [index] + rest }
        }
        return nil
    }

    mutating func setNativeFocus(_ focused: Bool, at route: ArraySlice<Int>) {
        if let index = route.first {
            children[index].setNativeFocus(focused, at: route.dropFirst())
        } else {
            isFocused = focused
        }
    }
}
