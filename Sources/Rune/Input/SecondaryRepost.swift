import RuneMotion

internal enum SecondaryPlatform: CaseIterable {
    case windows, macOS, linux, web

    static var current: Self {
        #if os(Windows)
        .windows
        #elseif os(macOS)
        .macOS
        #elseif os(WASI)
        .web
        #else
        .linux
        #endif
    }
}

internal enum OutsideSecondary: Equatable {
    case swallow, dismissSwallow, dismissRepost

    static func policy(_ platform: SecondaryPlatform, menu: Bool, dismissible: Bool, repost: Bool?) -> Self {
        guard dismissible else { return .swallow }
        return (repost ?? (menu && platform == .windows)) ? .dismissRepost : .dismissSwallow
    }
}

extension Runtime {
    /// Re-target a secondary press only if the closing layer is gone and
    /// the remaining layer already existed when the press began.
    internal func secondaryRepostAllowed(after path: String, outer: String?) -> Bool {
        if let i = currentNodeIndex(path), !flatNodes[i].isHidden, flatNodes[i].el.isModal { return false }
        let modal = activeModalPath ?? modalScopeState.layers.last?.modalPath
        return modal == nil || modal == outer
    }

    internal func dismissForSecondary(
        _ index: Int, at position: Vec2, platform: SecondaryPlatform, now: Double
    ) -> SecondaryCapture {
        let node = flatNodes[index]
        guard let dismiss = node.el.handlers.modalDismiss else { return .dismissed }
        let policy = OutsideSecondary.policy(platform, menu: isMenuModal(index),
                                             dismissible: node.el.modalClickOutside,
                                             repost: node.el._cold?.modalSecondaryRepost)
        if policy == .swallow { return .dismissed }
        let capture: SecondaryCapture
        if policy == .dismissRepost {
            let outer = flatNodes.indices.reversed().first {
                $0 != index && !flatNodes[$0].isHidden && flatNodes[$0].el.isModal
            }
            capture = .dismissRepost(modal: node.path, outer: outer.map { flatNodes[$0].path }, down: position)
        } else {
            capture = .dismissed
        }
        var tx = makePressTx(at: now, button: .secondary, source: index)
        invokeInputHandler(&tx, dismiss)
        applyTx(tx, at: now)
        return capture
    }
}
