#if os(Linux) || os(Windows)
import Synchronization

/// One slot per language. A run before the first presented frame records
/// interest but does not trigger the system DLL loader during cold startup.
final class DictionaryLoadTable: Sendable {
    enum State: UInt8 { case unloaded, warming, ready, unavailable }
    enum Event { case encountered, spawnFailed, warmSucceeded, warmFailed }
    enum Effect { case useICU, fallback, warmAndFallback }

    private final class Slot: Sendable {
        let value = Atomic<UInt8>(State.unloaded.rawValue)
    }
    private let slots = DictionaryLanguage.allCases.map { _ in Slot() }
    private let launch = Atomic<UInt8>(0)
    private static let presented: UInt8 = 1 << 7

    static func step(_ state: inout State, _ event: Event) -> Effect {
        switch (state, event) {
        case (.unloaded, .encountered): state = .warming; return .warmAndFallback
        case (.warming, .spawnFailed): state = .unloaded; return .fallback
        case (.warming, .warmSucceeded): state = .ready; return .useICU
        case (.warming, .warmFailed): state = .unavailable; return .fallback
        case (.ready, _): return .useICU
        default: return .fallback
        }
    }

    func state(_ language: DictionaryLanguage) -> State {
        State(rawValue: slots[language.rawValue].value.load(ordering: .acquiring))!
    }

    var pendingMask: UInt8 { launch.load(ordering: .acquiring) & ~Self.presented }

    /// At most one caller claims each warm operation. Ready dictionaries
    /// require a single acquire load on the selection path.
    func encounter(_ language: DictionaryLanguage) -> Effect {
        switch state(language) {
        case .ready: return .useICU
        case .warming, .unavailable: return .fallback
        case .unloaded: break
        }
        var observed = launch.load(ordering: .acquiring)
        while observed & Self.presented == 0 {
            if observed & language.bit != 0 { return .fallback }
            let update = launch.compareExchange(expected: observed, desired: observed | language.bit, ordering: .acquiringAndReleasing)
            if update.exchanged { return .fallback }
            observed = update.original
        }
        return transition(language, .encountered)
    }

    func firstFramePresented() -> UInt8 {
        var observed = launch.load(ordering: .acquiring)
        while observed & Self.presented == 0 {
            let update = launch.compareExchange(expected: observed, desired: Self.presented, ordering: .acquiringAndReleasing)
            if update.exchanged { return observed }
            observed = update.original
        }
        return 0
    }

    @discardableResult
    func transition(_ language: DictionaryLanguage, _ event: Event) -> Effect {
        let slot = slots[language.rawValue]
        var observed = slot.value.load(ordering: .acquiring)
        while true {
            var value = State(rawValue: observed)!
            let effect = Self.step(&value, event)
            if value.rawValue == observed { return effect }
            let update = slot.value.compareExchange(expected: observed, desired: value.rawValue, ordering: .acquiringAndReleasing)
            if update.exchanged { return effect }
            observed = update.original
        }
    }
}
#endif
