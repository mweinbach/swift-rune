import Foundation

/// Traits are sampled together so UIKit never sees a new keyboard layout
/// paired with the previous editor's autofill or security settings.
struct IOSKeyboardTraits: Equatable {
    enum Keyboard: Int { case standard = 0, url = 3, number = 4, phone = 5, email = 7, decimal = 8 }
    enum ReturnKey: Int { case standard = 0, go = 1, search = 6, done = 9 }
    let keyboard: Keyboard
    let returnKey: ReturnKey
    let corrections: Bool
    let capitalizeSentences: Bool
    let secure: Bool
    let singleLine: Bool
    let autofill: Autofill?

    init?(mode: InputMode, singleLine: Bool, secure: Bool, autofill: Autofill?) {
        switch mode {
        case .none: return nil
        case .numeric: keyboard = .number
        case .decimal: keyboard = .decimal
        case .tel: keyboard = .phone
        case .email: keyboard = secure ? .standard : .email
        case .url: keyboard = secure ? .standard : .url
        case .text, .search: keyboard = .standard
        }
        if mode == .search { returnKey = .search }
        else if !singleLine { returnKey = .standard }
        else { returnKey = keyboard == .url ? .go : .done }
        self.singleLine = singleLine
        self.secure = secure
        self.autofill = autofill
        corrections = !secure && (mode == .text || mode == .search)
        capitalizeSentences = !secure && mode == .text
    }

    init(purpose: ImePurpose) {
        keyboard = .standard
        returnKey = .standard
        corrections = purpose == .normal
        capitalizeSentences = corrections
        secure = purpose == .password
        singleLine = false
        autofill = nil
    }
}

/// The path alone cannot distinguish a blur followed by a refocus or
/// Rune finishing a composition before a delayed UIKit callback.
enum IOSKeyboardTarget: Equatable {
    case field(path: String, focus: UInt64, composition: UInt64)
    case app(path: String, composition: UInt64)
}

struct IOSKeyboardSample {
    let target: IOSKeyboardTarget
    let traits: IOSKeyboardTraits
    var surrounding: ImeText?
    var preedit: ImePreedit?
    var secureNonempty = false

    func document() -> IOSTextDocument {
        let kind: IOSTextDocument.Kind
        if traits.secure { kind = .secure }
        else if case .app = target { kind = .app }
        else { kind = .field }
        return IOSTextDocument(kind: kind, singleLine: traits.singleLine, surrounding: surrounding,
                               preedit: preedit, secureNonempty: secureNonempty)
    }
}

/// Each responder (and all positions it vends) holds a unique token. Retired
/// responders can outlive the view or receive callbacks after focus moves.
final class IOSKeyboardToken: Equatable, Sendable {
    static func == (lhs: IOSKeyboardToken, rhs: IOSKeyboardToken) -> Bool { lhs === rhs }
}

struct IOSKeyboardSession {
    struct Active {
        let id = IOSKeyboardToken()
        let target: IOSKeyboardTarget
        var traits: IOSKeyboardTraits
        var document: IOSTextDocument
        var pending: IOSKeyboardTraits?
        var dismissed = false

        mutating func takeTraitsIfReady() -> IOSKeyboardTraits? {
            guard document.marked == nil, let next = pending else { return nil }
            pending = nil
            guard traits != next else { return nil }
            traits = next
            return next
        }
    }

    enum Effect: Equatable {
        case retire(IOSKeyboardToken, resign: Bool)
        case open(IOSKeyboardToken, IOSKeyboardTraits)
        case reload(IOSKeyboardToken, IOSKeyboardTraits)
        case notify(IOSKeyboardToken)
        case reopen(IOSKeyboardToken)
        case dismiss(IOSKeyboardToken)
    }

    struct Update {
        var effects: [Effect] = []
        var closed: IOSKeyboardTarget?
    }

    struct Delivery {
        let target: IOSKeyboardTarget
        let secure: Bool
        let edits: [IOSTextDocument.Edit]
        let reload: IOSKeyboardTraits?
    }

    private(set) var active: Active?

    /// UIKit may refuse resignation. Only the matching responder can confirm it.
    func dismissActive() -> Effect? {
        guard let active, !active.dismissed else { return nil }
        return .dismiss(active.id)
    }

    mutating func sync(_ sample: IOSKeyboardSample?, fieldTap: Bool = false) -> Update {
        var result = Update()
        guard let sample, let current = active, current.target == sample.target,
              current.traits.secure == sample.traits.secure else {
            if let old = active {
                result.effects.append(.retire(old.id, resign: sample == nil))
                result.closed = old.target
            }
            active = sample.map { Active(target: $0.target, traits: $0.traits, document: $0.document()) }
            if let opened = active { result.effects.append(.open(opened.id, opened.traits)) }
            return result
        }
        var next = current
        next.document.singleLine = sample.traits.singleLine
        if next.document.reconcile(surrounding: sample.surrounding, preedit: sample.preedit,
                                   secureNonempty: sample.secureNonempty) {
            result.effects.append(.notify(next.id))
        }
        next.pending = sample.traits == next.traits ? nil : sample.traits
        if let traits = next.takeTraitsIfReady() { result.effects.append(.reload(next.id, traits)) }
        if next.dismissed && fieldTap {
            next.dismissed = false
            result.effects.append(.reopen(next.id))
        }
        active = next
        return result
    }

    mutating func mutate(_ id: IOSKeyboardToken,
                         _ change: (inout IOSTextDocument) -> [IOSTextDocument.Edit]) -> Delivery? {
        guard var current = active, current.id == id, !current.dismissed else { return nil }
        let edits = change(&current.document)
        let reload = current.takeTraitsIfReady()
        active = current
        return Delivery(target: current.target, secure: current.traits.secure, edits: edits, reload: reload)
    }

    mutating func resigned(_ id: IOSKeyboardToken) -> IOSKeyboardTarget? {
        guard active?.id == id, active?.dismissed == false else { return nil }
        active?.dismissed = true
        _ = active?.document.unmark()
        return active?.target
    }
}
