extension Runtime {
    /// Capture the modal layers that constrained the press. A later dialog may take
    /// focus before the key comes up, while the original control still owns release.
    func noteKeyDown(physical: PhysicalKeyCode?, logical: Key?, repeating: Bool, composing: Bool) {
        let consumed = composing && (logical == nil || logical == .enter || logical == .escape)
        let focus = focusedPath
        let active = activeModalPath
        let layers = modalScopeState.layers
        inputMachines.keyReleases.down(composing: composing, imeConsumed: consumed, repeat: repeating,
                                       physical: physical, logical: logical, focus: { focus }) {
            var held: [KeyReleases.PressModal] = []
            if let active {
                held.append(.init(path: active, blockedHost: nil, confined: true))
            }
            for layer in layers {
                let confined = focus.map { layer.ownPaths.contains($0) } ?? false
                held.append(.init(path: layer.modalPath, blockedHost: confined ? nil : layer.hostPath,
                                  confined: confined))
            }
            return held
        }
    }

    var hasReleaseModal: Bool { activeModalPath != nil || !modalScopeState.layers.isEmpty }

    func keyReleaseAllowed(_ i: Int) -> Bool {
        guard flatNodes.indices.contains(i), !flatNodes[i].effectiveInert, !subtreeExiting(i) else { return false }
        return activeModalPath == nil || modalMemberPaths.contains(flatNodes[i].path)
    }

    func keyReleaseAllowedAtPress(_ i: Int, _ press: [KeyReleases.PressModal]) -> Bool {
        guard flatNodes.indices.contains(i), !flatNodes[i].authoredInert, !subtreeExiting(i) else { return false }
        if keyReleaseAllowed(i) || !hasReleaseModal { return true }
        let path = flatNodes[i].path
        return press.allSatisfy { previous in
            let layer = modalScopeState.layers.first { $0.modalPath == previous.path }
            if previous.confined {
                if let layer { return layer.ownPaths.contains(path) }
                if previous.path == activeModalPath { return modalMemberPaths.contains(path) }
                guard let root = currentNodeIndex(previous.path), flatNodes[root].el.isModal else { return false }
                return nodeInsideLayer(i, root)
            }
            if let layer { return !layer.hostPaths.contains(path) }
            if let root = currentNodeIndex(previous.path), flatNodes[root].el.isModal,
               let host = previous.blockedHost.flatMap(currentNodeIndex) {
                return !nodeInsideLayer(i, host) || nodeInsideLayer(i, root)
            }
            return true
        }
    }

    func keyReleaseOriginIndex(_ path: String?, press: [KeyReleases.PressModal]?) -> Int? {
        guard var path else { return nil }
        if let live = currentNodeIndex(path) { return live }
        guard let press, hasReleaseModal else { return nil }
        while let slash = path.lastIndex(of: "/") {
            path.removeSubrange(slash...)
            if let i = currentNodeIndex(path), keyReleaseAllowedAtPress(i, press) { return i }
        }
        return nil
    }
}
