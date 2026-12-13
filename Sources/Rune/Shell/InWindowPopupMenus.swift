extension Runtime {
    func installPopupMenus(from app: App<State>) {
        onPopupMenu = app.onPopupMenuHook
        setConfiguredFieldMenu(app.onFieldMenuHook)
        setInWindowPopupMenus(app.inWindowPopupMenusEnabled)
    }

    func installPopupMenus(from spec: AppWindowSpec<State>) {
        onPopupMenu = spec.onPopupMenu
        setConfiguredFieldMenu(spec.onFieldMenu)
        setInWindowPopupMenus(spec.inWindowPopupMenusEnabled)
    }
}

extension App {
    /// Route menus to onPopupMenu even on platforms with a native presenter.
    /// Field-specific callbacks still take precedence.
    public func inWindowPopupMenus(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.inWindowPopupMenusEnabled = enabled
        return copy
    }
}

extension AppWindowSpec {
    public func inWindowPopupMenus(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.inWindowPopupMenusEnabled = enabled
        return copy
    }
}

extension ConfiguredOverlay {
    public func inWindowPopupMenus(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.inWindowPopupMenusEnabled = enabled
        return copy
    }
}

extension OverlaySpec {
    public func inWindowPopupMenus(_ enabled: Bool = true) -> ConfiguredOverlay<State> {
        ConfiguredOverlay(spec: self).inWindowPopupMenus(enabled)
    }

    public func onPopupMenu(
        _ hook: @escaping (inout State, PopupMenuRequest, inout Tx) -> Void
    ) -> ConfiguredOverlay<State> {
        ConfiguredOverlay(spec: self).onPopupMenu(hook)
    }

    public func onFieldMenu(
        _ hook: @escaping (inout State, FieldMenuRequest, inout Tx) -> Void
    ) -> ConfiguredOverlay<State> {
        ConfiguredOverlay(spec: self).onFieldMenu(hook)
    }
}
