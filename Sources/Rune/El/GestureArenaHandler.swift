public typealias GestureArenaHandler = EventHandler<ArenaOutput, Void>

public extension El {
    /// Registers this element's recognizers for each new gesture inside its bounds.
    /// Child setup runs before ancestor setup in one arena. Each element receives
    /// its own outputs with positions mapped into local layout points.
    func onGestureArena(
        _ setup: @escaping (GestureArena) -> Void,
        _ action: @escaping (inout State, ArenaOutput, inout Tx) -> Void
    ) -> Self {
        var copy = self
        copy.handlers.gestureArenaSetup = setup
        copy.handlers.onGestureArena = action
        return copy
    }

    func onGestureArenaAny(
        _ setup: @escaping (GestureArena) -> Void,
        _ action: @escaping (ArenaOutput, inout Tx) -> Void
    ) -> Self {
        onGestureArena(setup) { _, output, tx in action(output, &tx) }
    }

    func onGestureArenaHandler(
        _ setup: @escaping (GestureArena) -> Void, _ handler: GestureArenaHandler
    ) -> Self {
        onGestureArena(setup, handler.action())
    }
}
