/// The shortcut inhibitor belongs to the mapped surface. It must go away
/// when a watchdog releases keys, even if the application is still stalled.
public enum LayerShellShortcutsInhibit {
    public enum State: Sendable, Equatable {
        case idle, inhibiting, ended

        public var isInhibiting: Bool { self == .inhibiting }
        public var isEnded: Bool { self == .ended }
    }

    public enum Event: Sendable, Equatable {
        case set(inhibit: Bool, managerAvailable: Bool)
        case watchdogRelease, end
    }

    public enum Effect: Sendable, Equatable {
        case create, destroy
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.idle, .set(true, true)):
            state = .inhibiting
            return .one(.create)
        case (.inhibiting, .set(false, _)), (.inhibiting, .watchdogRelease):
            state = .idle
            return .one(.destroy)
        case (.idle, .end), (.inhibiting, .end):
            let destroy = state.isInhibiting
            state = .ended
            return destroy ? .one(.destroy) : .none
        default:
            return .none
        }
    }
}
