import Testing
@testable import Rune

// crates/rune/src/open_url/instance/windows_tests.rs
@Suite("Windows single-instance pipe protocol")
struct InstancePipeSessionTests {
    private typealias S = InstancePipeSession
    private typealias E = S.Effect
    private let retry: [InstancePipeSession.Effect] = [.disconnect, .connect]

    private func connect(_ state: inout S, now: Double = 0) throws -> AttemptToken {
        let effects = state.step(.connected(now: now))
        guard case let .read(id, count, deadline) = try #require(effects.first) else {
            throw Failed.read
        }
        #expect(count == S.readChunk)
        #expect(deadline == now + 1)
        return id
    }

    private enum Failed: Error { case read, write }

    private func answer(_ state: inout S, stopping: Bool = false, quitting: Bool = false) throws -> AttemptToken {
        let effects = state.step(.held(now: 4, stopping: stopping, quitting: quitting))
        guard case let .write(id, byte, deadline, cancellable) = try #require(effects.first) else {
            throw Failed.write
        }
        #expect(byte == ((stopping || quitting) ? SingleInstance.quittingByte : SingleInstance.acceptedByte))
        #expect(deadline == (stopping ? 4.05 : 5))
        #expect(cancellable == !stopping)
        return id
    }

    @Test func silentClientsAndStaleRepliesCannotWedgeThePipe() throws {
        var state = S()
        #expect(state.step(.connectFailed) == [.connect])
        let a = try connect(&state)
        #expect(state.step(.failed(a, 258)) == retry)
        let b = try connect(&state, now: 2)
        #expect(a != b)
        #expect(state.step(.read(a, [0x42])).isEmpty)
        #expect(state.step(.failed(a, 1)).isEmpty)
        #expect(state.step(.eof(a)).isEmpty)
        #expect(state.step(.read(b, SingleInstance.encodeHandoffMessage(arguments: ["ok"]))) == [.hold])
        let c = try answer(&state)
        #expect(c != b)
        #expect(state.step(.failed(a, 42)).isEmpty)
        #expect(state.step(.wrote(b, 1)).isEmpty)
        #expect(state.step(.wrote(c, 1)) == [.drain(c, deadline: 5, cancellable: true)])
        #expect(state.step(.eof(b)).isEmpty)
        let message = InstanceFrame.DecodedMessage(id: nil, token: nil, cwd: nil, args: ["ok"])
        #expect(state.step(.eof(c)) == [.deliver(message)] + retry)
        #expect(state.step(.eof(c)).isEmpty)
    }

    @Test func partialReadsRetainOneDeadlineAndRequestOnlyRemainingBody() throws {
        var state = S()
        let id = try connect(&state, now: 2)
        let packet = SingleInstance.encodeHandoffMessage(arguments: ["abc"])
        for (index, byte) in packet.enumerated() {
            let effects = state.step(.read(id, [byte]))
            if index + 1 == packet.count {
                #expect(effects == [.hold])
            } else {
                let want = index + 1 < InstanceFrame.headLen ? S.readChunk : packet.count - index - 1
                #expect(effects == [.read(id, want: want, deadline: 3)])
            }
        }
    }

    @Test func invalidMagicTruncationAndOversizedLengthsReleaseTheSlot() throws {
        let excessive: [UInt8] = [255, 255, 255, 255]
        var state = S()
        for packet in [[0x5f], InstanceFrame.magicV2 + excessive, InstanceFrame.magicV3 + excessive,
                       InstanceFrame.magicV2 + [1, 0, 0, 0, 255],
                       InstanceFrame.magicV3 + [5, 0, 0, 0, 4] + excessive] {
            let id = try connect(&state)
            #expect(state.step(.read(id, packet)) == retry)
        }
        let id = try connect(&state)
        let header = InstanceFrame.magicV3 + [42, 0, 0, 0]
        #expect(state.step(.read(id, header)) == [.read(id, want: 42, deadline: 1)])
        #expect(state.step(.eof(id)) == retry)
        #expect(InstanceFrame.decode(packet: InstanceFrame.magicV2 + excessive) == nil)
        #expect(SingleInstance.decodeHandoffMessage(InstanceFrame.magicV2 + excessive) == nil)
    }

    @Test func v1IsBoundedAndRequiresEOF() throws {
        var state = S()
        let id = try connect(&state)
        let chunk = [UInt8](repeating: 65, count: S.readChunk)
        var effects = state.step(.read(id, S.magicV1))
        for _ in 0..<(SingleInstance.maxMessageBytes / S.readChunk) {
            effects = state.step(.read(id, chunk))
        }
        #expect(effects == [.read(id, want: 1, deadline: 1)])
        #expect(state.step(.read(id, [65])) == retry)
        let next = try connect(&state)
        let partial = state.step(.read(next, S.magicV1 + Array("one\0two".utf8)))
        #expect(partial == [.read(next, want: S.readChunk, deadline: 1)])
        #expect(state.step(.eof(next)) == [.hold])
        let message = InstanceFrame.DecodedMessage(id: nil, token: nil, cwd: nil, args: ["one", "two"])
        #expect(state.step(.held(now: 1, stopping: true, quitting: true)) == [.deliver(message), .disconnect, .close])
    }

    @Test func failedWritesAndUnacknowledgedAnswersNeverDeliver() throws {
        for event in [S.Event.failed(AttemptToken(), 258), .drained(AttemptToken(), 1), .stopped] {
            var state = S()
            let id = try connect(&state)
            #expect(state.step(.read(id, SingleInstance.encodeHandoffMessage(arguments: ["target"]))) == [.hold])
            let answer = try answer(&state)
            let drain = E.drain(answer, deadline: 5, cancellable: true)
            #expect(state.step(.wrote(answer, 1)) == [drain])
            #expect(state.step(.drained(answer, 0)) == [drain])
            switch event {
            case .failed:
                #expect(state.step(.failed(answer, 258)) == [.answerFailed(phase: "flush", code: 258)] + retry)
            case .drained:
                #expect(state.step(.drained(answer, 1)) == [.answerFailed(phase: "flush", code: 0)] + retry)
            default:
                #expect(state.step(.stopped) == [.answerFailed(phase: "flush", code: S.cancelled), .disconnect, .close])
            }
            #expect(state.step(.eof(answer)).isEmpty)
        }
        var state = S()
        let id = try connect(&state)
        #expect(state.step(.read(id, SingleInstance.encodeHandoffMessage(arguments: []))) == [.hold])
        let write = try answer(&state)
        #expect(state.step(.wrote(write, 0)) == [.answerFailed(phase: "write", code: 0)] + retry)
    }

    @Test func stopCancelsSilentIOButRepliesToArrivedRequests() throws {
        var state = S()
        _ = try connect(&state)
        #expect(state.step(.stopped) == [.disconnect, .close])
        for stopping in [false, true] {
            state = S()
            let read = try connect(&state)
            #expect(state.step(.read(read, SingleInstance.encodeHandoffMessage(arguments: []))) == [.hold])
            let reply = try answer(&state, stopping: stopping, quitting: true)
            if stopping {
                #expect(state.step(.stopped).isEmpty)
                #expect(state.step(.wrote(reply, 1)) == [.drain(reply, deadline: 4.05, cancellable: false)])
                #expect(state.step(.eof(reply)) == [.disconnect, .close])
            } else {
                #expect(state.step(.stopped) == [.answerFailed(phase: "write", code: S.cancelled), .disconnect, .close])
            }
        }
    }

    @Test func v3CarriesRawArgumentsCWDAndTokenAfterAnswer() throws {
        #if os(Windows)
        let path = OSString(units: [0x43, 0x3a, 0x5c, 0xd800])
        #else
        let path = OSString(bytes: [0x2f, 0xff])
        #endif
        let message = InstanceFrame.DecodedMessage(id: "id", token: "token", cwd: path, args: [path, "", "open"])
        let packet = InstanceFrame.encodeV3(id: "id", token: message.token, cwd: path, args: message.args)
        var state = S()
        let read = try connect(&state)
        #expect(state.step(.read(read, packet)) == [.hold])
        let reply = try answer(&state)
        #expect(state.step(.wrote(reply, 1)) == [.drain(reply, deadline: 5, cancellable: true)])
        #expect(state.step(.eof(reply)) == [.deliver(message)] + retry)
    }
}
