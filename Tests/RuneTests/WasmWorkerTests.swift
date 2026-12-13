import Foundation
import Testing
@testable import Rune

@Suite("Browser WebAssembly worker")
struct WasmWorkerTests {
    private typealias Wire = WasmWorkerWire
    private typealias Config = WasmWorkerConfig
    private typealias Outcome = Result<[UInt8], WasmWorkerError>
    private static let module: [UInt8] = [0, 0x61, 0x73, 0x6d, 1, 0, 0, 0]
    private let module = Self.module

    @Test func littleEndianHeaderAndReplyKinds() throws {
        let request = try Wire.encodeRequestFrame(requestID: 0x12345678, payload: [1, 2, 3], maxInputBytes: 3)
        #expect(request == [82, 87, 48, 49, 1, 1, 0, 0, 0x78, 0x56, 0x34, 0x12, 3, 0, 0, 0, 1, 2, 3])
        let decoded = try Wire.decodeRequestFrame(request, maxInputBytes: 3)
        #expect(decoded.kind == .request)
        #expect(decoded.requestID == 0x12345678)
        #expect(decoded.payload == [1, 2, 3])
        #expect(throws: Wire.Error.invalidKind(1)) { try Wire.decodeReplyFrame(request, maxOutputBytes: 3) }
        for ok in [true, false] {
            let reply = try Wire.encodeReplyFrame(requestID: .max, ok: ok, payload: [], maxOutputBytes: 3)
            let read = try Wire.decodeReplyFrame(reply, maxOutputBytes: 3)
            #expect(read.kind == (ok ? .replyOK : .replyError))
            #expect(read.requestID == .max)
            #expect(read.payload.isEmpty)
            #expect(throws: Wire.Error.invalidKind(read.kind.rawValue)) { try Wire.decodeRequestFrame(reply, maxInputBytes: 3) }
        }
    }

    @Test func wireRejectsMalformedMessagesAndCapsBeforeCopy() throws {
        let reply = try Wire.encodeReplyFrame(requestID: 1, ok: true, payload: [1, 2, 3], maxOutputBytes: 3)
        for (position, change, error) in [
            (0, UInt8(0), Wire.Error.badMagic), (4, 9, .unsupportedVersion(9)), (5, 99, .invalidKind(99)),
            (7, 1, .nonZeroReserved(256)), (8, 0, .zeroRequestID),
            (12, 8, .lengthMismatch(declared: 8, actual: 3)), (12, 2, .lengthMismatch(declared: 2, actual: 3)),
            (15, 255, .outputTooLarge(length: 0xff000003, max: 32)),
        ] {
            var malformed = reply
            malformed[position] = change
            #expect(throws: error) { try Wire.decodeReplyFrame(malformed, maxOutputBytes: 32) }
            #expect(!error.description.isEmpty)
        }
        #expect(throws: Wire.Error.tooShort) { try Wire.decodeReplyFrame(Array(reply.prefix(15)), maxOutputBytes: 0) }
        #expect(throws: Wire.Error.zeroRequestID) { try Wire.encodeRequestFrame(requestID: 0, payload: [], maxInputBytes: 1) }
        #expect(throws: Wire.Error.zeroRequestID) {
            try Wire.encodeReplyFrame(requestID: 0, ok: true, payload: [], maxOutputBytes: 1)
        }
        let input = Wire.Error.inputTooLarge(length: 3, max: 2)
        let output = Wire.Error.outputTooLarge(length: 3, max: 2)
        let request = try Wire.encodeRequestFrame(requestID: 1, payload: [1, 2, 3], maxInputBytes: 3)
        #expect(throws: input) { try Wire.encodeRequestFrame(requestID: 1, payload: [1, 2, 3], maxInputBytes: 2) }
        #expect(throws: input) { try Wire.decodeRequestFrame(request, maxInputBytes: 2) }
        #expect(throws: output) { try Wire.encodeReplyFrame(requestID: 1, ok: true, payload: [1, 2, 3], maxOutputBytes: 2) }
        #expect(throws: output) { try Wire.decodeReplyFrame(reply, maxOutputBytes: 2) }
    }

    @Test func configURLAndGuestValidation() throws {
        let cfg = Config().withMaxWasmBytes(1024).withMaxInputBytes(256).withMaxOutputBytes(512)
            .withMaxQueued(8).withFetchTimeoutMS(5_000).withInitDeadlineMS(1_000)
            .withRequestDeadlineMS(100).withMaxBackoffMS(2_000).withExports(.mathCompat())
        try cfg.validate()
        #expect(cfg.exports.call == "render_tex")
        #expect(Config().exports.call == "run")
        for invalid in [
            cfg.withMaxWasmBytes(7), cfg.withMaxInputBytes(0), cfg.withMaxOutputBytes(-1), cfg.withMaxQueued(0),
            cfg.withFetchTimeoutMS(0), cfg.withInitDeadlineMS(0), cfg.withRequestDeadlineMS(0),
            cfg.withExports(.init(alloc: "λ")), cfg.withExports(.init(call: "a-b")),
            cfg.withExports(.init(outPtr: "out\n")), cfg.withExports(.init(memory: "0input")),
        ] {
            #expect(throws: WasmWorkerError.self) { try invalid.validate() }
        }
        try cfg.withMaxBackoffMS(0).validate()
        try WasmWorkerExports(alloc: "$abc1", call: "_", memory: String(repeating: "X", count: 128)).validate()
        #expect(throws: WasmWorkerError.self) {
            try WasmWorkerExports(call: String(repeating: "a", count: 129)).validate()
        }
        for invalid in ["  ", "JavaScript:run()", " \tDATA:x", "VBScript:bad", "a\u{7f}b", "a\0b", String(repeating: "é", count: 2049)] {
            #expect(throws: WasmWorkerError.self) { try Config.validateModuleURL(invalid) }
        }
        #expect(try Config.validateModuleURL("  ../guest.wasm\n") == "../guest.wasm")
        #expect(try Config.validateModuleURL("https://example.org/widget") == "https://example.org/widget")
        try cfg.validateWasmBytes(module)
        for invalid in [[UInt8](), Array(module.dropLast()), Array(repeating: 1, count: 8), module + Array(repeating: 0, count: 1024)] {
            #expect(throws: WasmWorkerError.self) { try cfg.validateWasmBytes(invalid) }
        }
    }

    private final class Fixture {
        var now: Double = 100
        var results: [Outcome] = []
        lazy var bridge = WasmWorkerBridge(now: { [unowned self] in self.now })
        var items: [WasmWorkerBridge.Command] {
            var all = [WasmWorkerBridge.Command]()
            while let request = bridge.next() { all.append(request) }
            return all
        }
        func submit(_ worker: WasmWorker, _ bytes: [UInt8] = [1]) throws {
            try worker.request(bytes) { [unowned self] in results.append($0) }
        }
        func start(_ worker: WasmWorker) throws -> (UInt32, UInt32) {
            try submit(worker)
            let spawn = items
            #expect(spawn.map(\.kind) == [.spawn, .timer])
            let id = try #require(spawn.first?.token)
            worker.receive(.ready, token: id, bytes: nil)
            let post = items
            #expect(post.map(\.kind) == [.post, .timer])
            let requestID = try #require(post.first?.token)
            return (id, requestID)
        }
    }

    @Test func lazyFetchChecksGenerationBeforeInstallingModule() throws {
        let f = Fixture()
        let config = Config(exports: .mathCompat())
        let worker = try WasmWorker(url: "  assets/math.wasm ", config: config, bridge: f.bridge)
        #expect(worker.status == .unloaded)
        #expect(f.items.isEmpty)
        try f.submit(worker)
        try f.submit(worker, [2])
        let fetch = try #require(f.items.first)
        #expect(fetch.kind == .fetch)
        #expect(String(decoding: fetch.payload, as: UTF8.self) == "assets/math.wasm")
        #expect(fetch.arg1 == config.maxWasmBytes)
        #expect(fetch.arg2 == config.fetchTimeoutMS)
        worker.receive(.fetched, token: fetch.token + 1, bytes: module)
        #expect(worker.status == .loading)
        #expect(f.items.isEmpty)
        worker.receive(.fetched, token: fetch.token, bytes: module)
        let spawn = try #require(f.items.first)
        #expect(worker.status == .starting)
        #expect(spawn.payload == module)
        #expect(String(decoding: spawn.metadata, as: UTF8.self) == "alloc_input\0render_tex\0out_ptr\0memory")
        var wire = [UInt8](repeating: 0, count: spawn.byteCount)
        wire.withUnsafeMutableBytes { spawn.write($0, now: f.now) }
        #expect(Wire.word(wire, 0) == 3)
        #expect(Wire.word(wire, 4) == fetch.host)
        #expect(Wire.word(wire, 8) == spawn.token)
        #expect(Wire.word(wire, 12) == config.maxInputBytes)
        #expect(Wire.word(wire, 16) == config.maxOutputBytes)
        #expect(Wire.word(wire, 20) == spawn.metadata.count)
        #expect(wire.dropFirst(24).elementsEqual(spawn.metadata + module))
        worker.receive(.crashed, token: spawn.token, bytes: nil)
        #expect(f.results == [.failure(.workerCrashed), .failure(.workerCrashed)])
        #expect(f.items.map(\.kind) == [.kill])
        try f.submit(worker)
        #expect(f.items.map(\.kind) == [.spawn, .timer])
        worker.terminate()
    }

    @Test func failedFetchIsSticky() throws {
        let f = Fixture()
        let worker = try WasmWorker(url: "guest.wasm", bridge: f.bridge)
        try f.submit(worker)
        let fetch = try #require(f.items.first)
        worker.receive(.fetched, token: fetch.token, bytes: [0, 1, 2])
        #expect(worker.status == .failed)
        #expect(f.results == [.failure(.fetchFailed)])
        #expect(throws: WasmWorkerError.fetchFailed) { try f.submit(worker) }
        #expect(worker.pendingCount == 0)
    }

    @Test func staleWorkerRepliesAndStaleRequestIDsCannotCompleteTheNewJob() throws {
        let f = Fixture()
        let worker = try WasmWorker(bytes: module, bridge: f.bridge)
        let (id, request) = try f.start(worker)
        try f.submit(worker, [42])
        let good = try Wire.encodeReplyFrame(requestID: request, ok: true, payload: [11], maxOutputBytes: 4)
        worker.receive(.reply, token: id + 1, bytes: good)
        worker.receive(.reply, token: id, bytes: try Wire.encodeReplyFrame(
            requestID: request + 1, ok: false, payload: [], maxOutputBytes: 4
        ))
        worker.receive(.due, token: id, bytes: nil)
        #expect(f.items.isEmpty)
        #expect(f.results.isEmpty)
        #expect(worker.pendingCount == 2)
        worker.receive(.reply, token: id, bytes: good)
        #expect(f.results == [.success([11])])
        let next = try #require(f.items.first)
        #expect(next.token > request)
        #expect(try Wire.decodeRequestFrame(next.payload, maxInputBytes: 64).payload == [42])
        worker.receive(.reply, token: id, bytes: good)
        #expect(worker.pendingCount == 1)
        worker.receive(.fatalReply, token: id, bytes: good)
        #expect(worker.status == .idle)
        #expect(f.results == [.success([11]), .failure(.workerCrashed)])
    }

    @Test func earlyTimerRearmsOriginalDeadlineAndTimeoutRestartsOnlyNextJob() throws {
        let f = Fixture()
        let worker = try WasmWorker(bytes: module, config: .init(requestDeadlineMS: 160), bridge: f.bridge)
        let (id, request) = try f.start(worker)
        try f.submit(worker, [2])
        f.now = 200.1
        worker.receive(.due, token: request, bytes: nil)
        let timer = try #require(f.items.first)
        #expect(timer.kind == .timer)
        #expect(timer.token == request)
        #expect(timer.deadline == 260)
        var wire = [UInt8](repeating: 0, count: timer.byteCount)
        wire.withUnsafeMutableBytes { timer.write($0, now: f.now) }
        #expect(Wire.word(wire, 12) == 60)
        #expect(worker.status == .busy)
        f.now = 260
        worker.receive(.due, token: request, bytes: nil)
        let restart = f.items
        #expect(restart.map(\.kind) == [.kill, .spawn, .timer])
        #expect(f.results == [.failure(.requestTimedOut)])
        let next = try #require(restart.first { $0.kind == .spawn })
        #expect(next.token > id)
        worker.receive(.ready, token: id, bytes: nil)
        worker.receive(.reply, token: id, bytes: [])
        #expect(worker.status == .starting)
        worker.receive(.ready, token: next.token, bytes: nil)
        let resumed = try #require(f.items.first)
        #expect(resumed.token > request)
        worker.receive(.reply, token: next.token, bytes: try Wire.encodeReplyFrame(
            requestID: resumed.token, ok: true, payload: [123], maxOutputBytes: 4
        ))
        #expect(worker.status == .ready)
        #expect(f.results == [.failure(.requestTimedOut), .success([123])])
        worker.receive(.crashed, token: next.token, bytes: nil)
        #expect(worker.status == .idle)
    }

    @Test func failedStartupRetriesWithBoundedBackoffAndResetsOnReady() throws {
        let f = Fixture()
        let worker = try WasmWorker(bytes: module, config: .init(initDeadlineMS: 500), bridge: f.bridge)
        try f.submit(worker)
        let first = try #require(f.items.first)
        worker.receive(.due, token: first.token, bytes: nil)
        #expect(f.items.first?.deadline == 600)
        f.now = 600
        worker.receive(.due, token: first.token, bytes: nil)
        #expect(worker.status == .idle)
        #expect(f.items.map(\.kind) == [.kill])
        #expect(f.results == [.failure(.initTimedOut)])
        try f.submit(worker)
        let second = try #require(f.items.first)
        worker.receive(.initFailed, token: second.token, bytes: nil)
        let timer = try #require(f.items.last)
        #expect(timer.kind == .timer)
        #expect(timer.deadline == 850)
        #expect(worker.status == .backoff)
        try f.submit(worker)
        f.now = 649
        worker.receive(.due, token: timer.token, bytes: nil)
        #expect(f.items.last?.deadline == 850)
        f.now = 850
        worker.receive(.due, token: timer.token, bytes: nil)
        let third = try #require(f.items.first)
        worker.receive(.spawnFailed, token: third.token, bytes: nil)
        let retry = try #require(f.items.last)
        #expect(retry.deadline == 1_350)
        f.now = 1_350
        worker.receive(.due, token: retry.token, bytes: nil)
        #expect(worker.status == .idle)
        #expect(f.results == [.failure(.initTimedOut), .failure(.initFailed), .failure(.initFailed)])
        let (id, _) = try f.start(worker)
        worker.receive(.crashed, token: id, bytes: nil)
        #expect(worker.status == .idle)
        typealias M = WasmWorkerMachine<Int>
        #expect(M.backoffMS(failures: .max, max: 8_000) == 8_000)
        #expect(M.backoffMS(failures: 999, max: 0) == 0)
        #expect(M.backoffMS(failures: .max, max: .max) == 256_000)
    }

    @Test func queueCapacityExcludesInFlightAndGuestErrorsCanRecover() throws {
        let f = Fixture()
        let worker = try WasmWorker(
            bytes: module, config: .init(maxInputBytes: 1, maxOutputBytes: 1, maxQueued: 1), bridge: f.bridge
        )
        #expect(throws: WasmWorkerError.inputTooLarge(length: 2, max: 1)) { try f.submit(worker, [1, 2]) }
        try f.submit(worker)
        #expect(throws: WasmWorkerError.queueFull(capacity: 1)) { try f.submit(worker) }
        let spawn = try #require(f.items.first)
        worker.receive(.ready, token: spawn.token, bytes: nil)
        let one = try #require(f.items.first)
        try f.submit(worker)
        #expect(worker.pendingCount == 2)
        #expect(throws: WasmWorkerError.queueFull(capacity: 1)) { try f.submit(worker) }
        worker.receive(.reply, token: spawn.token, bytes: try Wire.encodeReplyFrame(
            requestID: one.token, ok: false, payload: [1], maxOutputBytes: 4
        ))
        let two = try #require(f.items.first)
        let oversized = try Wire.encodeReplyFrame(requestID: two.token, ok: true, payload: [1, 2], maxOutputBytes: 4)
        #expect(!worker.accepts(.reply, length: oversized.count))
        worker.receive(.reply, token: spawn.token, bytes: oversized)
        #expect(worker.status == .ready)
        #expect(worker.pendingCount == 0)
        #expect(f.results == [.failure(.guestFailed), .failure(.outputTooLarge(length: 2, max: 1))])
    }

    @Test func failedPostCorruptFrameAndTrapReplaceGuest() throws {
        for (event, error) in [
            (WasmWorkerBridge.Event.postFailed, WasmWorkerError.workerCrashed),
            (.crashed, .workerCrashed), (.reply, .wire(.tooShort)), (.fatalReply, .guestFailed)
        ] {
            let f = Fixture()
            let worker = try WasmWorker(bytes: module, bridge: f.bridge)
            let (id, request) = try f.start(worker)
            try f.submit(worker)
            let failure = try Wire.encodeReplyFrame(requestID: request, ok: false, payload: [], maxOutputBytes: 32)
            worker.receive(event, token: event == .postFailed ? request : id, bytes: event == .fatalReply ? failure : [])
            #expect(f.results == [.failure(error)])
            #expect(f.items.map(\.kind) == [.kill, .spawn, .timer])
            #expect(worker.status == .starting)
            worker.terminate()
            #expect(f.results == [.failure(error), .failure(.disposed)])
        }
    }

    @Test func terminationDuringCallbackDiscardsPlannedRestartAndFailsRemainingJobs() throws {
        for setup in [true, false] {
            let f = Fixture()
            let worker = try WasmWorker(
                bytes: module, config: .init(initDeadlineMS: 50, requestDeadlineMS: 50), bridge: f.bridge
            )
            try worker.request([1]) { [weak worker] result in
                f.results.append(result)
                worker?.terminate()
            }
            let start = try #require(f.items.first)
            try f.submit(worker, [2])
            if !setup { worker.receive(.ready, token: start.token, bytes: nil) }
            let deadline = setup ? start.token : try #require(f.items.last?.token)
            f.now += 50
            worker.receive(.due, token: deadline, bytes: nil)
            #expect(worker.status == .disposed)
            #expect(worker.pendingCount == 0)
            #expect(f.results == [.failure(setup ? .initTimedOut : .requestTimedOut), .failure(.disposed)])
            #expect(f.items.map(\.kind) == [.release])
            worker.terminate()
            #expect(f.items.isEmpty)
            #expect(throws: WasmWorkerError.disposed) { try f.submit(worker) }
        }
    }

    @Test func bridgeReleasesOnlyItsOwnResourcesAndDeliversEachCompletionOnce() throws {
        final class Count: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func increment() { lock.withLock { n += 1 } }
            var value: Int { lock.withLock { n } }
        }
        let f = Fixture()
        let counter = Count()
        let a = try WasmWorker(url: "guest.wasm", bridge: f.bridge)
        var b = try WasmWorker(bytes: module, bridge: f.bridge) as WasmWorker?
        let c = try WasmWorker(bytes: module, bridge: f.bridge)
        let waker = Waker { counter.increment() }
        a.setWaker(waker)
        b?.setWaker(waker)
        c.setWaker(waker)
        try f.submit(a)
        try f.submit(#require(b))
        try f.submit(c)
        let commands = f.items
        #expect(Set(commands.map(\.host)).count == 3)
        let generation = try #require(commands.last?.token)
        c.receive(.ready, token: generation, bytes: nil)
        try f.submit(c)
        b = nil
        #expect(counter.value == 1)
        #expect(f.items.last?.kind == .release)
        #expect(a.status == .loading)
        #expect(c.status == .busy)
        f.bridge.dispose()
        f.bridge.dispose()
        #expect(counter.value == 4)
        #expect(f.results == Array(repeating: .failure(.disposed), count: 4))
        #expect(a.status == .disposed)
        #expect(c.status == .disposed)
        #expect(f.items.isEmpty)
        for item in commands { #expect(f.bridge.host(item.host) == nil) }
    }
}
