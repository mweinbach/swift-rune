import Foundation
import Testing
@testable import Rune

@Suite("Wayland destination offers")
struct WaylandDropSessionTests {
    private typealias M = WaylandDropMachine
    private final class Seat {
        var state = M.State.idle
        var seq = Seq()
        @discardableResult
        func send(_ event: M.Event) -> [M.Effect] {
            M.step(seq: &seq, state: &state, event: event).array
        }

        @discardableResult
        func enter(_ mimes: [String], selected: M.SelectedAction = .copy,
                   allowed: DragOperations? = [.copy, .move, .ask], version: UInt32 = 3) -> [M.Effect] {
            var info = M.OfferInfo(id: 2, version: version, selectedAction: selected, sourceActions: allowed)
            for mime in mimes { info.addMime(mime) }
            return send(.enter(serial: 7, surface: 1, target: 3, x: 10, y: 12, offer: info))
        }

        @discardableResult
        func feedback(_ actions: UInt32, _ preferred: UInt32) -> [M.Effect] {
            send(.setFeedback(surface: 1, token: 3, accepted: actions != 0, actions: actions, preferred: preferred))
        }

        func finish(_ action: DragOperation?) -> [M.Effect] {
            send(.finishAsk(surface: 1, token: 3, action: action))
        }

        @discardableResult
        func bytes(_ string: String) -> [M.Effect] {
            send(.readComplete(attempt: AttemptToken(seq.current), outcome: .bytes(Array(string.utf8))))
        }

        func ask(_ source: DragOperations = [.copy, .move, .ask]) {
            enter([M.uriListMime], selected: .ask, allowed: source)
            bytes("file:///tmp/item")
            feedback(7, 4)
            send(.drop)
        }
    }

    private func delivered(_ step: M.FileStep) -> M.Effect {
        .enqueueStep(surface: 1, token: 3, step: step)
    }

    @Test func textPriorityRetainsAdvertisedSpelling() {
        for (mime, priority) in [(" Text/Plain; charset=\"UTF-8\" ", 0), ("UTF8_STRING", 1),
                                 ("text/plain", 2), ("text/plain; format=flowed", 2),
                                 ("TEXT", 3), ("STRING", 4)] {
            #expect(M.TextMime(mime)?.priority == UInt8(priority))
        }
        for invalid in ["text/plain;charset=utf-16", "text/plain;charset=iso-8859-1", "text/html", "image/png",
                        "text/plain;x=" + String(repeating: "x", count: 300)] {
            #expect(M.TextMime(invalid) == nil)
        }
        var set = M.OfferSet()
        #expect(set.insert(id: 1, version: 3) == nil)
        for mime in ["STRING", "text/plain", "UTF8_STRING", "text/plain; charset=utf-8", "text/plain;charset=utf-8"] {
            set.addMime(id: 1, mime: mime)
        }
        set.setSourceActions(id: 1, actions: .move)
        let offer = set.take(id: 1)
        #expect(offer?.textMime?.mime == "text/plain; charset=utf-8")
        #expect(offer?.sourceActions == .move)
        #expect(offer?.hasUriList == false)
    }

    @Test func textDecodesLossyUtf8Latin1AndTerminalNuls() throws {
        let text = try #require(M.TextMime("text/plain"))
        #expect(text.decode(Array("hello\0\0".utf8)) == "hello")
        #expect(text.decode([0, 0]) == nil)
        #expect(text.decode([]) == nil)
        #expect(text.decode([111, 107, 255]) == "ok�")
        #expect(M.TextMime("STRING")?.decode([99, 97, 102, 233]) == "café")
        #expect(text.decode(Array(repeating: 65, count: M.maxTextDropBytes + 1)) == nil)
    }

    @Test func textReadsOnlyOnceDroppedAndIgnoresPostDropLeave() {
        let seat = Seat()
        let at = M.Location(x: 10, y: 12, allowed: [.copy, .move, .ask], operation: .copy)
        let enter = seat.enter(["UTF8_STRING"])
        #expect(enter == [.acceptOffer(offer: 2, serial: 7, mime: "UTF8_STRING"),
                          .setActions(offer: 2, copy: true), delivered(.enterTextWith(at: at)), .flush])
        #expect(seat.seq.current == 0)
        #expect(seat.send(.drop) == [.startTextRead(offer: 2, mime: "UTF8_STRING", attempt: AttemptToken(1)), .flush])
        #expect(seat.send(.leave).isEmpty)
        #expect(seat.bytes("hello") == [delivered(.dropTextWith(text: "hello", at: at)),
                                         .finishOffer(2), .destroyOffer(2), .flush])
        #expect(seat.state == .idle)
    }

    @Test func rejectedAndFailedTextDropsLeaveWithoutFinishing() {
        for outcome in [WaylandPipeRead.ReadOutcome.bytes([]), .bytes([0]), .tooLarge, .timedOut, .error] {
            let seat = Seat()
            seat.enter(["STRING"])
            seat.send(.drop)
            let result = seat.send(.readComplete(attempt: AttemptToken(1), outcome: outcome))
            #expect(result == [delivered(.leave), .destroyOffer(2), .flush])
        }
        let seat = Seat()
        seat.enter(["text/plain"], selected: .move)
        #expect(seat.send(.drop) == [delivered(.leave), .destroyOffer(2), .flush])
    }

    @Test func dualOffersChooseLocalFilesAndFallbackForWebUrls() {
        let seat = Seat()
        let at = M.Location(x: 10, y: 12, allowed: [.copy, .move, .ask], operation: .copy)
        let urls = [URL(fileURLWithPath: "/tmp/item")]
        seat.enter(["text/plain", M.uriListMime])
        #expect(seat.bytes("file:///tmp/item\r\n") == [delivered(.enterWith(paths: urls, at: at))])
        #expect(seat.send(.drop) == [delivered(.dropWith(paths: urls, at: at)), .finishOffer(2), .destroyOffer(2), .flush])
        seat.enter([M.uriListMime, "text/plain"])
        #expect(seat.bytes("https://example.com") == [.acceptOffer(offer: 2, serial: 7, mime: "text/plain"),
                                                       delivered(.enterTextWith(at: at)), .flush])
        seat.send(.drop)
        #expect(seat.bytes("link").first == delivered(.dropTextWith(text: "link", at: at)))
    }

    @Test func failedHoverReadRetriesExactlyOnceThenStartsTextFallback() {
        let seat = Seat()
        seat.enter([M.uriListMime, "text/plain"])
        #expect(seat.send(.drop).isEmpty)
        #expect(seat.send(.leave).isEmpty)
        let timeout = seat.send(.readComplete(attempt: AttemptToken(1), outcome: .timedOut))
        #expect(timeout == [.startRead(offer: 2, attempt: AttemptToken(2), phase: .drop), .flush])
        #expect(seat.send(.readComplete(attempt: AttemptToken(1), outcome: .bytes([1]))).isEmpty)
        let fallback = seat.send(.readComplete(attempt: AttemptToken(2), outcome: .error))
        #expect(fallback == [.startTextRead(offer: 2, mime: "text/plain", attempt: AttemptToken(3)), .flush])
        #expect(seat.bytes("here").contains(.finishOffer(2)))
        #expect(seat.state == .idle)
    }

    @Test func feedbackOnlyAdvertisesValidWaylandActions() {
        for mask in UInt32(0)...15 {
            #expect(WaylandDragMime.dndActionMask(M.dragOperations(fromWaylandMask: mask)) == mask & 7)
        }
        let writable = DropFeedback.ask().accepts([.copy, .move, .ask, .link])
        #expect(M.waylandActions(from: writable) == (7, 4))
        #expect(M.waylandActions(from: writable.constrained(to: [.copy, .move])) == (3, 0))
        #expect(M.waylandActions(from: .link()) == (0, 0))
        #expect(M.waylandActions(from: .ask().accepts([.copy, .move])) == (3, 0))
        #expect(M.waylandActions(from: DropFeedback(operation: [.copy, .move])) == (3, 0))
        #expect(M.SelectedAction.fromWaylandMask(3) == .none)
    }

    @Test func sourceChangesAndMotionReportCurrentLocationAndAction() {
        let seat = Seat()
        seat.enter(["text/plain"])
        let changed = seat.send(.offerSourceActions(offer: 2, actions: [.copy, .move]))
        var location = M.Location(x: 10, y: 12, allowed: [.copy, .move], operation: .copy)
        #expect(changed == [delivered(.moveWith(at: location))])
        #expect(seat.send(.offerSourceActions(offer: 2, actions: [.copy, .move])).isEmpty)
        location.operation = .move
        #expect(seat.send(.offerAction(offer: 2, action: .move)) == [delivered(.moveWith(at: location))])
        location.x = 7
        #expect(seat.send(.motion(x: 7, y: 12)) == [delivered(.moveWith(at: location))])
        #expect(seat.send(.offerAction(offer: 1, action: .copy)).isEmpty)
    }

    @Test func refusalAndReacceptanceAreDeduplicatedAndTokenGuarded() {
        let seat = Seat()
        seat.enter(["text/plain"])
        #expect(seat.feedback(1, 1).isEmpty)
        #expect(seat.feedback(0, 4) == [.acceptOffer(offer: 2, serial: 7, mime: nil),
                                       .setActionMask(offer: 2, actions: 0, preferred: 0), .flush])
        #expect(seat.feedback(0, 0).isEmpty)
        #expect(seat.send(.setFeedback(surface: 1, token: 4, accepted: true, actions: 7, preferred: 1)).isEmpty)
        #expect(seat.feedback(15, 3) == [.acceptOffer(offer: 2, serial: 7, mime: "text/plain"),
                                        .setActionMask(offer: 2, actions: 7, preferred: 0), .flush])
        #expect(seat.feedback(7, 0).isEmpty)
    }

    @Test func optedInMoveAutoFinishesAndLegacyVersionDoesNot() {
        let seat = Seat()
        seat.enter([M.uriListMime], selected: .move)
        seat.bytes("file:///tmp/a")
        seat.feedback(3, 2)
        let result = seat.send(.drop)
        #expect(result.contains(.finishOffer(2)))
        let at = M.Location(x: 10, y: 12, allowed: [.copy, .move, .ask], operation: .move)
        #expect(result.first == delivered(.dropWith(paths: [URL(fileURLWithPath: "/tmp/a")], at: at)))
        seat.enter(["STRING"], selected: .none, allowed: nil, version: 2)
        seat.send(.drop)
        let legacy = seat.bytes("legacy")
        #expect(legacy.contains(.destroyOffer(2)) && !legacy.contains(.finishOffer(2)))
    }

    @Test func askSurvivesLeaveAndCommitsOnlyAllowedConcreteOperations() {
        for action: DragOperation? in [.copy, .move, .ask, .link, nil] {
            let seat = Seat()
            seat.ask()
            #expect(seat.send(.leave).isEmpty)
            #expect(seat.send(.finishAsk(surface: 1, token: 4, action: .copy)).isEmpty)
            let result = seat.finish(action)
            if let action, action == .copy || action == .move {
                let mask = WaylandDragMime.dndActionMask(action)
                #expect(result == [.setActionMask(offer: 2, actions: mask, preferred: mask), .finishOffer(2),
                                   .destroyOffer(2), .flush])
            } else {
                #expect(result == [.destroyOffer(2), .flush])
            }
            #expect(seat.finish(.move).isEmpty)
        }
        let restricted = Seat()
        restricted.ask([.copy, .ask])
        #expect(restricted.finish(.move) == [.destroyOffer(2), .flush])
    }

    @Test func textAskAndUnresolvedOffersRetainUntilFinalChoiceOrTeardown() {
        let seat = Seat()
        seat.enter(["text/plain"], selected: .ask)
        seat.feedback(7, 4)
        seat.send(.drop)
        #expect(!seat.bytes("text").contains(.finishOffer(2)))
        #expect(seat.send(.leave).isEmpty)
        #expect(seat.finish(.move).contains(.finishOffer(2)))
        for event in [M.Event.gone, .unregisterWindow(surface: 1, token: 3), .enterForeign(offer: 9)] {
            seat.ask()
            #expect(seat.send(event) == [.destroyOffer(2), .flush])
            #expect(seat.finish(.copy).isEmpty)
        }
    }

    @Test func siblingOffersSurviveDropAndMovesCoalesceWithLatestAction() {
        let seat = Seat()
        seat.send(.enterForeign(offer: 12))
        seat.send(.drop)
        #expect(seat.send(.leave).isEmpty)
        #expect(seat.send(.gone) == [.destroyOffer(12), .flush])
        var map = M.WindowMap()
        let token = map.register(surface: 7)
        var at = M.Location(x: 1, y: 2, allowed: .copy, operation: .copy)
        let first = map.push(surface: 7, token: token, step: .moveWith(at: at))
        #expect(first)
        at.x = 12
        at.allowed = .move
        at.operation = .move
        let second = map.push(surface: 7, token: token, step: .moveWith(at: at))
        #expect(second)
        #expect(map.take(surface: 7) == [.moveWith(at: at)])
    }

    #if os(Linux)
    @Test func nativeTextUsesNegotiatedActionWithoutReadingOrClaimingFiles() {
        let runtime = Runtime(state: [String](), viewport: Vec2(200, 100)) { _, _ -> El<[String]> in
            el().key("drop").size(100, 40).dropFeedback { _ in .moveFiles().accepts([.copy, .move]) }.onDropText { state, text, tx in
                state.append(text)
                #expect(tx.dropOperation() == .move)
                #expect(tx.dragPaths().isEmpty)
            }
        }
        _ = runtime.renderFrame(at: 0)
        let location = M.Location(x: 10, y: 10, allowed: [.copy, .move], operation: .move)
        let start = LinuxWaylandFileDrops.route(.enterTextWith(at: location), runtime: runtime, mods: .none, at: 1)
        #expect(start.1 == .move)
        #expect(runtime.draggingText)
        let end = LinuxWaylandFileDrops.route(.dropTextWith(text: "hello", at: location),
                                              runtime: runtime, mods: .none, at: 2)
        #expect(end.1 == .move)
        #expect(runtime.state == ["hello"])
        #expect(!runtime.draggingText)
    }
    #endif
}
