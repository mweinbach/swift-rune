import Foundation

/// Delay before flagging the word currently under the caret as misspelled while typing (`rune::spell::pause`).
public enum SpellPause {
    /// Seconds to wait after typing before showing a red squiggle on the word under the caret.
    public static let pauseDuration: Double = 1.0

    public enum State: Sendable, Equatable {
        case settled
        case typing(caret: Int, until: Double)
    }

    public enum Event: Sendable, Equatable {
        case typed(caret: Int, now: Double)
        case caretMoved(caret: Int, now: Double)
        case tick(now: Double)
    }

    public enum Effect: Sendable, Equatable {
        case schedule(at: Double)
        case clearTimer
        case repaint
    }

    /// Advances the typing pause state machine.
    public static func step(_ state: State, event: Event) -> (State, Effect?) {
        switch (state, event) {
        case let (_, .typed(caret, now)):
            let until = now + pauseDuration
            return (.typing(caret: caret, until: until), .schedule(at: until))

        case (.settled, .caretMoved):
            return (.settled, nil)

        case let (.typing(prevCaret, _), .caretMoved(caret, _)):
            if prevCaret == caret {
                return (state, nil)
            }
            return (.settled, .repaint)

        case (.settled, .tick):
            return (.settled, .clearTimer)

        case let (.typing(_, until), .tick(now)):
            if now >= until {
                return (.settled, .repaint)
            }
            return (state, .schedule(at: until))
        }
    }

    /// Returns the paused caret byte offset if typing suppression is active.
    public static func waitingCaret(in state: State) -> Int? {
        if case let .typing(caret, _) = state { return caret }
        return nil
    }

    /// Read the paused caret for this field without advancing its timer.
    public static func waitingFor(_ watch: SpellPauseWatch?, path: String, range: Range<Int>) -> Int? {
        guard range.isEmpty, let watch, watch.path.utf8.elementsEqual(path.utf8) else { return nil }
        return waitingCaret(in: watch.state)
    }

    /// A stable accessibility invalidation stamp. Settled fields have no suppression.
    public static func stateSig(_ watch: SpellPauseWatch?) -> UInt64 {
        guard let watch, let caret = waitingCaret(in: watch.state) else { return 0 }
        return max(1, InteractionHash.of(watch.path, appendingCaret: caret))
    }

    /// Returns the word byte range around `caret` in `text`, or `nil` when not inside a word.
    public static func wordRange(at caret: Int, in text: String) -> Range<Int>? {
        guard !text.isEmpty else { return nil }
        let len = text.utf8.count
        let clamped = min(max(0, caret), len)

        func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
            CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "\u{2019}"
        }

        // Collect UTF-8 scalar spans.
        var spans: [(range: Range<Int>, isWord: Bool)] = []
        var offset = 0
        for scalar in text.unicodeScalars {
            let next = offset + scalar.utf8.count
            let word = isWordScalar(scalar)
            if let last = spans.last, last.isWord == word {
                spans[spans.count - 1].range = last.range.lowerBound..<next
            } else {
                spans.append((offset..<next, word))
            }
            offset = next
        }

        // Caret inside or immediately at the end of a word matches that word.
        for span in spans where span.isWord {
            if clamped >= span.range.lowerBound && clamped <= span.range.upperBound {
                return span.range
            }
        }
        return nil
    }
}

/// Per-field spellcheck pause & cached range watcher (`rune::spell::pause::Watch`).
public struct SpellPauseWatch: Sendable, Equatable {
    public var path: String
    public var lastText: String
    private var selection: Range<Int>?
    private var attemptSeq: UInt64 = 0
    private var activeAttempt: UInt64 = 0
    private var pendingWake: (attempt: UInt64, at: Double)? = nil
    public var state: SpellPause.State = .settled
    public var wakeAt: Double? = nil

    public static func == (lhs: SpellPauseWatch, rhs: SpellPauseWatch) -> Bool {
        lhs.path.utf8.elementsEqual(rhs.path.utf8)
            && lhs.lastText.utf8.elementsEqual(rhs.lastText.utf8)
            && lhs.selection == rhs.selection
            && lhs.state == rhs.state
            && lhs.wakeAt == rhs.wakeAt
            && lhs.activeAttempt == rhs.activeAttempt
            && lhs.pendingWake?.attempt == rhs.pendingWake?.attempt
            && lhs.pendingWake?.at == rhs.pendingWake?.at
    }

    public init(path: String, text: String = "") {
        self.path = path
        self.lastText = text
    }

    /// Observes the focused field's current text & caret at timestamp `now`, returning the paused caret offset if suppressed.
    public mutating func observe(path: String, text: String, caret: Int, now: Double) -> Int? {
        observe(path: path, text: text, selection: caret..<caret, now: now)
    }

    internal mutating func observe(path: String, text: String, selection range: Range<Int>, now: Double) -> Int? {
        if !self.path.utf8.elementsEqual(path.utf8) {
            self = SpellPauseWatch(path: path, text: text)
            selection = range
            return nil
        }
        let event: SpellPause.Event
        if !lastText.utf8.elementsEqual(text.utf8) {
            attemptSeq &+= 1
            activeAttempt = attemptSeq
            event = .typed(caret: range.upperBound, now: now)
        } else if selection != range {
            state = .settled
            pendingWake = nil
            wakeAt = nil
            selection = range
            return nil
        } else {
            event = .tick(now: now)
        }
        selection = range
        lastText = text
        let (next, effect) = SpellPause.step(state, event: event)
        state = next
        if case let .schedule(t) = effect {
            pendingWake = (activeAttempt, t)
            wakeAt = t
        } else if case .clearTimer = effect {
            pendingWake = nil
            wakeAt = nil
        } else if case .settled = next {
            pendingWake = nil
            wakeAt = nil
        }
        return range.isEmpty ? SpellPause.waitingCaret(in: state) : nil
    }

    /// Advances the timer at `now`, returning `(nextWakeAt, needsRepaint)`.
    /// Clears stale pending wakes once settled or superseded by a newer typing attempt.
    public mutating func tick(now: Double) -> (wakeAt: Double?, needsRepaint: Bool) {
        switch state {
        case .typing:
            let (next, effect) = SpellPause.step(state, event: .tick(now: now))
            state = next
            if effect == .repaint {
                pendingWake = nil
                wakeAt = nil
                return (nil, true)
            }
            let due = pendingWake.flatMap { $0.attempt == activeAttempt ? $0.at : nil }
            pendingWake = nil
            wakeAt = nil
            return (due, false)
        case .settled:
            pendingWake = nil
            wakeAt = nil
            return (nil, false)
        }
    }
}

/// Misspelled squiggle geometry helper & caret-pause filtering.
public enum SpellSquiggle {
    /// Builds polyline wave vertices `(x, y)` for a red spellcheck underline along `rect`.
    public static func wavePoints(rect: MotionRect, amplitude: Float = 1.25, period: Float = 4.0) -> [Vec2] {
        guard rect.width > 0 else { return [] }
        let step = max(1.0, period * 0.5)
        var points: [Vec2] = []
        var x = rect.left
        var up = false
        let baseY = rect.bottom - amplitude * 0.5
        while x < rect.right {
            let y = up ? baseY - amplitude : baseY + amplitude
            points.append(Vec2(x, y))
            up.toggle()
            x += step
        }
        points.append(Vec2(rect.right, up ? baseY - amplitude : baseY + amplitude))
        return points
    }
}

public extension SpellChecker {
    /// Returns misspelled UTF-8 ranges excluding the word currently under the caret while `SpellPauseWatch` is typing.
    func misspelledUTF8Ranges(
        in text: String,
        caretUTF8: Int,
        watch: inout SpellPauseWatch,
        path: String,
        now: Double
    ) -> [Range<Int>] {
        let pausedCaret = watch.observe(path: path, text: text, caret: caretUTF8, now: now)
        let raw = misspelledUTF8Ranges(in: text)
        guard let pausedCaret else { return raw }
        return raw.filter { pausedCaret < $0.lowerBound || pausedCaret > $0.upperBound }
    }
}
