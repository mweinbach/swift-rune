extension Runtime {
    /// A pill gets first refusal. Keyboard and pointer menus then share
    /// the same live field, clipboard and application-menu lifecycle.
    @discardableResult
    internal func openFieldMenu(
        path: String,
        at windowPos: Vec2,
        localTextPos: Vec2?,
        at now: Double
    ) -> Bool {
        guard let idx = currentNodeIndex(path), !flatNodes[idx].effectiveInert,
              !flatNodes[idx].isHidden, !isNodeDisabled(idx) else { return false }
        let node = flatNodes[idx]
        if let onPillSecondary = node.el.handlers.onPillSecondary,
           let local = localTextPos,
           let pillId = inputPillAt(idx, x: windowPos.x, y: windowPos.y) {
            let rect = presentedRectByPath[path] ?? node.targetRect
            let press = PointerPress(
                window: windowPos,
                local: local,
                elementSize: Vec2(rect.width, rect.height),
                button: .secondary,
                mods: slice2State.currentMods,
                clicks: 1
            )
            var tx = makeTx(at: now, button: .secondary, source: node.index)
            let handled = invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in onPillSecondary(&state, pillId, press, &tx) }
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: handled)
            if handled {
                return true
            }
        }
        return openFieldMenu(node: node, at: windowPos, fromPointer: localTextPos != nil, at: now)
    }
}
