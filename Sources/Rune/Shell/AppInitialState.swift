// crates/rune/src/app.rs, app/run.rs and tooling.rs
extension AppSpec {
    /// Describe a view before the channels, observers or other values it
    /// needs exist. Supply a factory or state before starting this spec.
    public static func withoutInit(title: String = "Rune", size: Vec2 = Vec2(800, 600),
                                   view: @escaping (State, inout Cx<State>) -> El<State>) -> Self {
        var spec = Self(title: title, size: size, state: missingInitialState(), view: view)
        spec.needsStateFactory = true
        return spec
    }

    private static func missingInitialState() -> State {
        preconditionFailure("AppSpec.withoutInit requires an initializer. Use withInit, withState, App.newWith or App.initState before launching.")
    }

    /// The initializer runs at launch before state restoration and scenes.
    public func withInit(_ make: @escaping () -> State) -> App<State> {
        App.newWith(self, make)
    }

    public func withState(_ state: State) -> App<State> {
        App(self).withState(state)
    }
}

extension App {
    /// Keep the spec's view, options and hooks while supplying a factory
    /// which can capture handles created by the host.
    public static func newWith(_ spec: AppSpec<State>, _ make: @escaping () -> State) -> Self {
        App(spec).initState(make)
    }

    public func withState(_ state: State) -> Self {
        initState { state }
    }
}
