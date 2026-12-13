import Foundation

extension WaylandDropMachine {
    /// Preserve the spelling selected from the advertised names when requesting
    /// a pipe. X11 STRING uses Latin-1, even on a UTF-8 Wayland desktop.
    public struct TextMime: Sendable, Equatable {
        public let mime: String
        public let priority: UInt8
        public let encoding: WaylandPrimarySelection.TextEncoding

        public init?(_ value: String) {
            guard value.utf8.count <= 256, ClipboardMIME.isPlainText(value) else { return nil }
            mime = value
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch trimmed {
            case "utf8_string": priority = 1
            case "text": priority = 3
            case "string": priority = 4
            default: priority = ClipboardMIME.isUTF8Text(value) ? 0 : 2
            }
            encoding = priority == 4 ? .latin1 : .utf8
        }

        public func decode(_ data: [UInt8]) -> String? {
            guard data.count <= maxTextDropBytes else { return nil }
            var bytes = data[...]
            while bytes.last == 0 { bytes = bytes.dropLast() }
            guard !bytes.isEmpty else { return nil }
            if encoding == .utf8 { return String(decoding: bytes, as: UTF8.self) }
            return String(String.UnicodeScalarView(bytes.map(Unicode.Scalar.init)))
        }
    }

    public static func dragOperations(fromWaylandMask mask: UInt32) -> DragOperations {
        var result = DragOperations()
        if mask & WaylandDragMime.dndActionCopy != 0 { result.insert(.copy) }
        if mask & WaylandDragMime.dndActionMove != 0 { result.insert(.move) }
        if mask & WaylandDragMime.dndActionAsk != 0 { result.insert(.ask) }
        return result
    }

    public static func waylandActions(from feedback: DropFeedback) -> (actions: UInt32, preferred: UInt32) {
        let mask = WaylandDragMime.dndActionMask(feedback.acceptedOperations)
        let preferred = feedback.operation.map(WaylandDragMime.dndActionMask) ?? 0
        return (mask, validPreferred(preferred, mask))
    }

    private static func validPreferred(_ value: UInt32, _ mask: UInt32) -> UInt32 {
        value.nonzeroBitCount == 1 && (mask & value) != 0 ? value : 0
    }

    public struct Location: Sendable, Equatable {
        public var x: Float
        public var y: Float
        public var allowed: DragOperations
        public var operation: DragOperation?

        public init(x: Float, y: Float, allowed: DragOperations, operation: DragOperation?) {
            self.x = x
            self.y = y
            self.allowed = allowed
            self.operation = operation
        }
    }

    public struct ActiveOffer: Sendable, Equatable {
        public enum Phase: Sendable, Equatable {
            case fetching(AttemptToken)
            case deferred
            case files([URL])
            case text(TextMime)
            case droppingFiles(AttemptToken, retry: Bool)
            case droppingText(AttemptToken, hovered: Bool)
        }

        public fileprivate(set) var info: OfferInfo
        public fileprivate(set) var serial: UInt32
        public fileprivate(set) var surface: WaylandSurfaceId
        public fileprivate(set) var token: WindowToken
        public fileprivate(set) var x: Float
        public fileprivate(set) var y: Float
        public fileprivate(set) var phase: Phase
        public fileprivate(set) var accepted = true
        public fileprivate(set) var sentActions: UInt32 = 1
        public fileprivate(set) var sentPreferred: UInt32 = 1
        fileprivate var legacy = false

        fileprivate var location: Location {
            Location(x: x, y: y, allowed: info.sourceActions ?? .copy,
                     operation: info.version >= 3 ? info.selectedAction.operation : nil)
        }

        fileprivate var deliverable: Bool {
            accepted && (info.version < 3 || info.selectedAction.waylandBit & sentActions != 0)
        }

        fileprivate var attempt: AttemptToken? {
            switch phase {
            case .fetching(let attempt), .droppingFiles(let attempt, _), .droppingText(let attempt, _): attempt
            default: nil
            }
        }

        fileprivate var hovering: Bool {
            switch phase {
            case .files, .text: true
            default: false
            }
        }

        fileprivate var dropping: Bool {
            switch phase {
            case .droppingFiles, .droppingText: true
            default: false
            }
        }

        fileprivate var mime: String {
            if case .text(let mime) = phase { return mime.mime }
            return uriListMime
        }

        fileprivate func emit(_ step: FileStep) -> Effect {
            .enqueueStep(surface: surface, token: token, step: step)
        }

        fileprivate var move: Effect { emit(legacy ? .move(x: x, y: y) : .moveWith(at: location)) }

        fileprivate var state: State {
            // Preserve the original public case shapes for copy-only file clients.
            guard legacy else { return .negotiating(self) }
            let id = info.id, version = info.version, action = info.selectedAction
            switch phase {
            case .fetching(let attempt):
                return .fetching(offer: id, serial: serial, version: version, selectedAction: action,
                                 surface: surface, token: token, x: x, y: y, attempt: attempt)
            case .deferred:
                return .deferred(offer: id, serial: serial, version: version, selectedAction: action,
                                 surface: surface, token: token, x: x, y: y)
            case .files(let urls):
                return .hovering(offer: id, serial: serial, version: version, selectedAction: action,
                                 surface: surface, token: token, x: x, y: y, paths: urls.map(\.path))
            case .droppingFiles(let attempt, let retry):
                return .dropping(offer: id, version: version, selectedAction: action,
                                 surface: surface, token: token, x: x, y: y, attempt: attempt,
                                 fallbackAvailable: retry)
            default: return .negotiating(self)
            }
        }
    }

    private static func active(_ state: State) -> ActiveOffer? {
        func files(_ id: OfferId, _ serial: UInt32, _ version: UInt32, _ action: SelectedAction,
                   _ surface: WaylandSurfaceId, _ token: WindowToken, _ x: Float, _ y: Float,
                   _ phase: ActiveOffer.Phase) -> ActiveOffer {
            ActiveOffer(info: .init(id: id, version: version, hasUriList: true, selectedAction: action),
                        serial: serial, surface: surface, token: token, x: x, y: y, phase: phase, legacy: true)
        }
        switch state {
        case .idle, .foreign, .rejected: return nil
        case .negotiating(let offer), .awaitingFinish(let offer): return offer
        case let .fetching(id, serial, version, action, surface, token, x, y, attempt):
            return files(id, serial, version, action, surface, token, x, y, .fetching(attempt))
        case let .deferred(id, serial, version, action, surface, token, x, y):
            return files(id, serial, version, action, surface, token, x, y, .deferred)
        case let .hovering(id, serial, version, action, surface, token, x, y, paths):
            return files(id, serial, version, action, surface, token, x, y,
                         .files(paths.map { URL(fileURLWithPath: $0) }))
        case let .dropping(id, version, action, surface, token, x, y, attempt, retry):
            return files(id, 0, version, action, surface, token, x, y, .droppingFiles(attempt, retry: retry))
        }
    }

    private static func destroy(_ id: OfferId, _ effects: inout Effects<Effect>) {
        effects.push(.destroyOffer(id))
        effects.push(.flush)
    }

    private static func reject(_ offer: OfferInfo, _ serial: UInt32, _ effects: inout Effects<Effect>) -> State {
        effects.push(.acceptOffer(offer: offer.id, serial: serial, mime: nil))
        if offer.version >= 3 { effects.push(.setActions(offer: offer.id, copy: false)) }
        effects.push(.flush)
        return .rejected(offer: offer.id)
    }

    private static func teardown(_ state: inout State, leave: Bool, _ effects: inout Effects<Effect>) {
        defer { state = .idle }
        switch state {
        case .foreign(let id, _), .rejected(let id): destroy(id, &effects)
        case .awaitingFinish(let offer): destroy(offer.info.id, &effects)
        default:
            guard let offer = active(state) else { return }
            if let attempt = offer.attempt { effects.push(.cancelRead(attempt)) }
            if leave && offer.hovering { effects.push(offer.emit(.leave)) }
            destroy(offer.info.id, &effects)
        }
    }

    private static func finish(_ current: ActiveOffer, _ effects: inout Effects<Effect>) -> State {
        if current.info.version >= 3 {
            if current.info.selectedAction == .ask { return .awaitingFinish(current) }
            if current.info.selectedAction.isFinalAction { effects.push(.finishOffer(current.info.id)) }
        }
        destroy(current.info.id, &effects)
        return .idle
    }

    /// One protocol session per seat. Only the current offer, window generation
    /// and read attempt can change a negotiation or complete an Ask drop.
    public static func step(seq: inout Seq, state: inout State, event: Event) -> Effects<Effect> {
        var effects = Effects<Effect>()
        switch event {
        case .enterForeign(let id):
            teardown(&state, leave: true, &effects)
            if let id { state = .foreign(offer: id, dropped: false) }
        case .enter(let serial, let surface, let target, let x, let y, let info):
            teardown(&state, leave: true, &effects)
            guard let info else { return effects }
            guard let target, info.hasUriList || info.textMime != nil else {
                state = reject(info, serial, &effects)
                return effects
            }
            var current = ActiveOffer(info: info, serial: serial, surface: surface, token: target,
                                      x: x, y: y, phase: .deferred)
            current.legacy = info.sourceActions == nil && info.textMime == nil
            let mime = info.hasUriList ? uriListMime : info.textMime?.mime
            effects.push(.acceptOffer(offer: info.id, serial: serial, mime: mime))
            if info.version >= 3 { effects.push(.setActions(offer: info.id, copy: true)) }
            if info.hasUriList {
                let attempt = seq.nextAttempt()
                current.phase = .fetching(attempt)
                effects.push(.startRead(offer: info.id, attempt: attempt, phase: .enter))
            } else if let text = info.textMime {
                current.phase = .text(text)
                effects.push(current.emit(.enterTextWith(at: current.location)))
            }
            effects.push(.flush)
            state = current.state
        case .leave:
            if case .foreign(_, true) = state { break }
            if case .awaitingFinish = state { break }
            if active(state)?.dropping != true { teardown(&state, leave: true, &effects) }
        case .gone:
            teardown(&state, leave: false, &effects)
        case .finishAsk(let surface, let token, let op):
            guard case .awaitingFinish(let current) = state, current.surface == surface, current.token == token
            else { break }
            if let op, op == .copy || op == .move, current.info.sourceActions?.contains(op) != false {
                let bit = WaylandDragMime.dndActionMask(op)
                effects.push(.setActionMask(offer: current.info.id, actions: bit, preferred: bit))
                effects.push(.finishOffer(current.info.id))
            }
            destroy(current.info.id, &effects)
            state = .idle
        case .unregisterWindow(let surface, let token):
            guard let current = active(state), current.surface == surface && current.token == token else { break }
            if case .awaitingFinish = state {
                teardown(&state, leave: false, &effects)
            } else if current.dropping {
                teardown(&state, leave: false, &effects)
            } else {
                if let attempt = current.attempt { effects.push(.cancelRead(attempt)) }
                state = reject(current.info, current.serial, &effects)
            }
        case .drop:
            switch state {
            case .foreign(let id, _): state = .foreign(offer: id, dropped: true)
            case .rejected: teardown(&state, leave: false, &effects)
            case .idle, .awaitingFinish: break
            default:
                guard let current = active(state), !current.dropping else { break }
                if current.deliverable {
                    state = startDrop(current, &seq, &effects)
                } else {
                    teardown(&state, leave: true, &effects)
                }
            }
        default:
            if case .awaitingFinish = state { break }
            guard var current = active(state) else { break }
            switch event {
            case .setFeedback(let surface, let token, let accepted, let actions, let preferred):
                guard current.hovering, surface == current.surface, token == current.token else { break }
                let mask = actions & 7
                let preferred = validPreferred(preferred, mask)
                let accepted = accepted && (current.info.version < 3 || mask != 0)
                if current.accepted != accepted {
                    current.accepted = accepted
                    effects.push(.acceptOffer(offer: current.info.id, serial: current.serial,
                                              mime: accepted ? current.mime : nil))
                }
                if current.info.version >= 3 && (current.sentActions != mask || current.sentPreferred != preferred) {
                    current.sentActions = mask
                    current.sentPreferred = preferred
                    effects.push(.setActionMask(offer: current.info.id, actions: mask, preferred: preferred))
                }
                if !effects.array.isEmpty {
                    current.legacy = false
                    effects.push(.flush)
                }
            case .motion(let x, let y):
                guard !current.dropping else { break }
                current.x = x
                current.y = y
                if current.hovering { effects.push(current.move) }
            case .offerSourceActions(let id, let actions):
                guard current.info.id == id, current.info.sourceActions != actions else { break }
                current.legacy = false
                current.info.sourceActions = actions
                if current.hovering { effects.push(current.move) }
            case .offerAction(let id, let action):
                guard current.info.id == id, current.info.selectedAction != action else { break }
                current.info.selectedAction = action
                if current.hovering { effects.push(current.move) }
            case .readComplete(let attempt, let outcome):
                guard current.attempt == attempt else { break }
                state = readComplete(current, outcome, &seq, &effects)
                return effects
            default: break
            }
            state = current.state
        }
        return effects
    }

    private static func startDrop(_ current: ActiveOffer, _ seq: inout Seq, _ effects: inout Effects<Effect>) -> State {
        var next = current
        let id = current.info.id
        switch current.phase {
        case .files(let urls):
            let step: FileStep = current.legacy ? .drop(paths: urls.map(\.path), x: current.x, y: current.y)
                                                 : .dropWith(paths: urls, at: current.location)
            effects.push(current.emit(step))
            return finish(current, &effects)
        case .text(let mime):
            let attempt = seq.nextAttempt()
            next.phase = .droppingText(attempt, hovered: true)
            effects.push(.startTextRead(offer: id, mime: mime.mime, attempt: attempt))
            effects.push(.flush)
        case .deferred:
            let attempt = seq.nextAttempt()
            next.phase = .droppingFiles(attempt, retry: false)
            effects.push(.startRead(offer: id, attempt: attempt, phase: .drop))
            effects.push(.flush)
        case .fetching(let attempt):
            next.phase = .droppingFiles(attempt, retry: true)
        default: break
        }
        return next.state
    }

    private static func readComplete(_ current: ActiveOffer, _ outcome: WaylandPipeRead.ReadOutcome,
                                     _ seq: inout Seq, _ effects: inout Effects<Effect>) -> State {
        var next = current
        let id = current.info.id
        if case .droppingText(_, let hovered) = current.phase {
            if current.deliverable, case .bytes(let bytes) = outcome, let text = current.info.textMime?.decode(bytes) {
                effects.push(current.emit(.dropTextWith(text: text, at: current.location)))
                return finish(current, &effects)
            }
            if hovered { effects.push(current.emit(.leave)) }
            destroy(id, &effects)
            return .idle
        }

        let files: [URL]?
        switch outcome {
        case .bytes(let bytes) where !bytes.isEmpty:
            files = bytes.count <= maxUriListBytes ? ClipboardURIList.parseFileURLs(Data(bytes)) : []
        case .tooLarge: files = []
        default: files = nil
        }
        if case .fetching = current.phase {
            guard let files else {
                next.phase = .deferred
                return next.state
            }
            if !files.isEmpty {
                next.phase = .files(files)
                let step: FileStep = current.legacy ? .enter(paths: files.map(\.path), x: current.x, y: current.y)
                                                     : .enterWith(paths: files, at: current.location)
                effects.push(current.emit(step))
            } else if let mime = current.info.textMime {
                next.phase = .text(mime)
                effects.push(.acceptOffer(offer: id, serial: current.serial, mime: mime.mime))
                effects.push(current.emit(.enterTextWith(at: current.location)))
                effects.push(.flush)
            } else {
                return reject(current.info, current.serial, &effects)
            }
            return next.state
        }

        if current.deliverable {
            if let files, !files.isEmpty {
                next.phase = .files(files)
                return startDrop(next, &seq, &effects)
            }
            if files == nil, case .droppingFiles(_, true) = current.phase {
                next.phase = .deferred
                return startDrop(next, &seq, &effects)
            }
            if let mime = current.info.textMime {
                let attempt = seq.nextAttempt()
                next.phase = .droppingText(attempt, hovered: false)
                effects.push(.startTextRead(offer: id, mime: mime.mime, attempt: attempt))
                effects.push(.flush)
                return next.state
            }
        }
        destroy(id, &effects)
        return .idle
    }
}
