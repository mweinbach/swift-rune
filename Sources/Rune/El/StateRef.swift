/// The read-only state slots supplied to erased builders. Use an exact type
/// match to distinguish the app state from a secondary component state.
public struct StateRef {
    private let app: (type: ObjectIdentifier, value: Any)
    private let extra: (type: ObjectIdentifier, value: Any)?

    internal init(appSlot: (ObjectIdentifier, Any), extraSlot: (ObjectIdentifier, Any)?) {
        app = appSlot
        extra = extraSlot
    }

    public init<App>(_ state: App) {
        app = (ObjectIdentifier(App.self), state)
        extra = nil
    }

    public init<App, Extra>(_ state: App, extra: Extra) {
        app = (ObjectIdentifier(App.self), state)
        self.extra = (ObjectIdentifier(Extra.self), extra)
    }

    public func cast<S>(_ type: S.Type = S.self) -> S? {
        let requested = ObjectIdentifier(type)
        if app.type == requested { return app.value as? S }
        guard let extra, extra.type == requested else { return nil }
        return extra.value as? S
    }

    public func downcast<S>(_ type: S.Type = S.self) -> S {
        guard let result = cast(type) else {
            preconditionFailure("No state of type \(type) is available to this Rune handler")
        }
        return result
    }
}
