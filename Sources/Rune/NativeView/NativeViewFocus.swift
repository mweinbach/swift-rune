import Foundation

enum NativeFocusDirection: Equatable, Sendable {
    case forward, backward
    init(backward: Bool) { self = backward ? .backward : .forward }
}

enum NativeKeyboardOwner: Equatable, Sendable {
    case rune
    case hosted(view: NativeViewId, confirmed: Bool)
}

enum NativeResponderCommand: Equatable, Sendable {
    case enter(view: NativeViewId, dir: NativeFocusDirection, seq: UInt64)
    case reclaim(view: NativeViewId?)
}

enum NativeFocusEvent: Equatable, Sendable {
    case entered(view: NativeViewId, seq: UInt64)
    case refused(view: NativeViewId, seq: UInt64)
    case clickedIn(view: NativeViewId)
    case tabbedOut(view: NativeViewId, dir: NativeFocusDirection)
}

/// Native responder callbacks may arrive during a view hierarchy mutation.
/// Drain them at the next runtime turn, outside platform callbacks.
final class NativeFocusInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [NativeFocusEvent] = []
    private var wake: (@Sendable () -> Void)?

    var isEmpty: Bool { lock.withLock { events.isEmpty } }

    func setWake(_ callback: (@Sendable () -> Void)?) { lock.withLock { wake = callback } }

    func push(_ event: NativeFocusEvent) {
        let signal = lock.withLock {
            events.append(event)
            return wake
        }
        signal?()
    }

    func takeAll() -> [NativeFocusEvent] {
        lock.withLock {
            var result: [NativeFocusEvent] = []
            swap(&result, &events)
            return result
        }
    }
}

/// Only a successful acknowledgement for the active responder request hides
/// Rune's focus ring. A late refusal cannot undo a more recent click.
struct NativeViewFocus: Equatable {
    private(set) var owner = NativeKeyboardOwner.rune
    private var sequence: UInt64 = 0
    var nextEntryDir = NativeFocusDirection.forward
    var syncingFromPlatform = false
    private var pending: NativeResponderCommand?

    var hasPendingCommand: Bool { pending != nil }

    func suppressesDefaultRing(_ view: NativeViewId) -> Bool { owner == .hosted(view: view, confirmed: true) }
    mutating func takeCommand() -> NativeResponderCommand? {
        defer { pending = nil }
        return pending
    }

    mutating func reconcile(_ focused: NativeViewId?, moved: Bool, keepEntry: Bool) {
        let dir = nextEntryDir
        nextEntryDir = .forward
        guard !syncingFromPlatform else { return }
        switch (owner, focused) {
        case (.hosted(let current, _), .some(let next)) where current == next: break
        case (.rune, .some(let next)):
            if moved || !keepEntry { requestWrapSelf(next, dir: dir) }
        case (.hosted, .some(let next)): requestWrapSelf(next, dir: dir)
        case (.hosted(let old, _), nil): requestReclaim(old)
        case (.rune, nil): break
        }
    }

    mutating func onEntered(_ view: NativeViewId, seq: UInt64) -> Bool {
        guard seq == sequence, owner == .hosted(view: view, confirmed: false) else { return false }
        owner = .hosted(view: view, confirmed: true)
        return true
    }

    mutating func onRefused(_ view: NativeViewId, seq: UInt64) -> Bool {
        guard seq == sequence, case .hosted(let current, _) = owner, current == view else { return false }
        owner = .rune
        return true
    }

    mutating func onClickedIn(_ view: NativeViewId) {
        sequence &+= 1
        owner = .hosted(view: view, confirmed: true)
        pending = nil
    }

    func acceptsTabOut(_ view: NativeViewId, focused: NativeViewId?) -> Bool {
        if case .hosted(let current, _) = owner, current == view { return true }
        return focused == view
    }

    mutating func requestWrapSelf(_ view: NativeViewId, dir: NativeFocusDirection) {
        sequence &+= 1
        owner = .hosted(view: view, confirmed: false)
        pending = .enter(view: view, dir: dir, seq: sequence)
    }

    mutating func requestReclaim(_ view: NativeViewId?) {
        sequence &+= 1
        owner = .rune
        pending = .reclaim(view: view)
    }
}
