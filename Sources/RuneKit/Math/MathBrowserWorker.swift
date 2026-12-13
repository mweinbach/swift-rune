import Foundation
import Rune
import RunePerf

/// The host owns the queue, deadlines and stale-result checks. The browser
/// worker gets a standalone guest and TeX bytes, never the reactor's memory.
internal final class MathBrowserWorker {
    enum Command: UInt32, Sendable {
        case spawn = 1, kill, post, timer, fetch, cancelAssets
    }

    enum Event: Int32, Sendable {
        case ready = 1, spawnFailed, initFailed, crashed, postFailed, answer, due, wasmAsset, fontAsset
    }

    struct Request: Sendable {
        let kind: Command
        var worker: AttemptToken = .init()
        var attempt: AttemptToken = .init()
        var due: Double = 0
        var bytes: [UInt8] = []

        // Six little-endian words followed by the guest or source bytes.
        var byteCount: Int { 24 + bytes.count }

        func write(_ output: UnsafeMutableRawBufferPointer, now: Double) {
            let delay = min(max(0, (due - now).rounded(.up)), Double(Int32.max))
            func word(_ offset: Int, _ value: UInt32) {
                output.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt32.self)
            }
            word(0, kind.rawValue)
            word(4, UInt32(truncatingIfNeeded: worker.rawValue))
            word(8, UInt32(worker.rawValue >> 32))
            word(12, UInt32(truncatingIfNeeded: attempt.rawValue))
            word(16, UInt32(attempt.rawValue >> 32))
            word(20, UInt32(delay))
            if !bytes.isEmpty {
                bytes.withUnsafeBytes { source in
                    UnsafeMutableRawBufferPointer(rebasing: output[24...]).copyMemory(from: source)
                }
            }
        }
    }

    typealias Completion = (MathKey, MathRaster.Rasterized?) -> Void
    struct AssetLoader {
        var decodeGuest: ([UInt8]) -> [UInt8]? = { compressed in
            MathDeflate.inflateRawDeflate(compressed, maxBytes: WasmSandboxLimits.maxWasmInflateBytes)
        }
        var prepareFonts: ([UInt8]) -> Bool = MathRaster.prepareWebFonts
        var failWaiting: () -> Void = KitMath.failWaiting
        var pumpWaiting: () -> Void = KitMath.pumpWaiting
        var notifyClients: () -> Void = KitMath.notifyClients
    }

    private let assetLoader: AssetLoader?
    private(set) var assets = MathAssetMachine()
    private var awaitingAssets = MathDeque<MathWaitingJob>()
    var assetsFailed: Bool { assets.status == .failed }
    private var machine = MathWorkerMachine.Machine<MathWaitingJob>()
    private var pending = MathDeque<Request>()
    private var posting: AttemptToken?
    private var wasm: [UInt8]?
    private let lease = MemoryLease.empty(gauge: MathCacheLimits.gauge)
    private let loadGuest: () -> [UInt8]?
    private let finish: Completion
    private(set) var enabled = false

    static func guest() -> [UInt8]? {
        guard let compressed = MathResources.loadResource(name: "ratex-math.wasm", ext: "deflate") else { return nil }
        return MathDeflate.inflateRawDeflate(compressed, maxBytes: WasmSandboxLimits.maxWasmInflateBytes)
    }

    init(
        loadGuest: @escaping () -> [UInt8]? = MathBrowserWorker.guest,
        assetLoader: AssetLoader? = nil,
        finish: @escaping Completion = KitMath.finishJob
    ) {
        self.loadGuest = loadGuest
        self.assetLoader = assetLoader
        self.finish = finish
    }

    func enable() { enabled = true }

    func enqueue(_ job: MathWaitingJob, now: Double) -> Bool {
        guard enabled, job.key.src.utf8.count <= WasmSandboxLimits.maxInputBytes else { return false }
        switch assetLoader == nil ? MathAssetMachine.Status.ready : assets.status {
        case .ready:
            guard !machine.full else { return false }
            _ = drive(.enqueue(job: job, now: now), now: now)
        case .pending:
            guard awaitingAssets.count < MathWorkerMachine.maxQueued else { return false }
            awaitingAssets.pushBack(job)
            driveAssets(.ensureLoaded, now: now)
        case .failed:
            finish(job.key, nil)
        }
        return true
    }

    // Sequence numbers survive a URL change and a reactor re-mount. Late
    // replies for the old source must never consume a replacement request.
    @discardableResult
    func setBaseURL(_ value: String, now: Double) -> (changed: Bool, hadPriorState: Bool) {
        let normalized = MathAssetMachine.normalize(value)
        guard !assets.baseURL.utf8.elementsEqual(normalized.utf8) else { return (false, false) }
        let prior = !assets.unloaded
        if prior {
            for job in resetWorker().reversed() { awaitingAssets.pushFront(job) }
        }
        driveAssets(.setBaseURL(normalized), now: now)
        if !awaitingAssets.isEmpty { driveAssets(.ensureLoaded, now: now) }
        return (true, prior)
    }

    private func resetWorker() -> [MathWaitingJob] {
        let (worker, jobs) = machine.reset()
        pending = .init()
        if let worker { pending.pushBack(.init(kind: .kill, worker: worker)) }
        pending.pushBack(.init(kind: .cancelAssets))
        posting = nil
        wasm = nil
        lease.set(Int64(assets.loadedBytes))
        return jobs
    }

    @discardableResult
    private func driveAssets(_ event: MathAssetMachine.Event, now: Double) -> Bool {
        guard let assetLoader else { return false }
        let effects = assets.step(event)
        lease.set(Int64(assets.loadedBytes + (wasm?.capacity ?? 0)))
        for effect in effects {
            switch effect {
            case let .fetch(asset, attempt, url):
                pending.pushBack(.init(
                    kind: .fetch, worker: AttemptToken(asset.rawValue), attempt: attempt,
                    due: now + Double(MathAssetMachine.timeoutMilliseconds), bytes: Array(url.utf8)
                ))
            case .assetsReady:
                guard let raw = assets.bytes(.wasm), let guest = assetLoader.decodeGuest(raw),
                      !guest.isEmpty, guest.count <= WasmSandboxLimits.maxWasmInflateBytes else {
                    return driveAssets(.decodeFailed(.wasm), now: now)
                }
                guard let pack = assets.bytes(.fonts), assetLoader.prepareFonts(pack) else {
                    return driveAssets(.decodeFailed(.fonts), now: now)
                }
                wasm = guest
                lease.set(Int64(assets.loadedBytes + guest.capacity))
                let jobs = awaitingAssets.drainAll()
                if jobs.isEmpty {
                    assetLoader.notifyClients()
                } else {
                    for job in jobs { _ = drive(.enqueue(job: job, now: now), now: now) }
                    assetLoader.pumpWaiting()
                }
                return true
            case .assetsFailed:
                let jobs = resetWorker() + awaitingAssets.drainAll()
                for job in jobs { finish(job.key, nil) }
                assetLoader.failWaiting()
                return true
            }
        }
        return false
    }

    func next(now: Double? = nil) -> Request? {
        guard var command = pending.popFront() else { return nil }
        switch command.kind {
        case .spawn: posting = command.worker
        case .post: posting = command.attempt
        case .timer:
            if posting == command.attempt, let now, let due = machine.sent(command.attempt, now: now) {
                command.due = due
            }
            // An early timer may rearm the same attempt. That must keep
            // the existing deadline, including when the clock is coarse.
            posting = nil
        case .kill, .fetch, .cancelAssets: posting = nil
        }
        return command
    }

    @discardableResult
    func receive(_ kind: Event, token: AttemptToken, bytes: [UInt8]? = nil, now: Double) -> Bool {
        guard enabled else { return false }
        let event: MathWorkerMachine.Event<MathWaitingJob>
        switch kind {
        case .ready: event = .ready(worker: token, now: now)
        case .spawnFailed: event = .spawnFailed(worker: token, now: now)
        case .initFailed:
            if assetLoader != nil, case .starting(let worker, _) = machine.state, token == worker {
                return driveAssets(.decodeFailed(.wasm), now: now)
            }
            event = .initFailed(worker: token, now: now)
        case .wasmAsset, .fontAsset:
            let asset: MathWebAsset = kind == .wasmAsset ? .wasm : .fonts
            return driveAssets(.fetched(asset, token, bytes), now: now)
        case .crashed: event = .crashed(worker: token, now: now)
        case .postFailed: event = .postFailed(attempt: token, now: now)
        case .answer:
            let wire = bytes.flatMap { $0.count <= MathWire.maxWireBytes ? $0 : nil }
            event = .answer(attempt: token, bytes: wire, now: now)
        case .due: event = .due(attempt: token, now: now)
        }
        return drive(event, now: now)
    }

    /// Returns true if at least one observed row may need repainting.
    private func drive(_ first: MathWorkerMachine.Event<MathWaitingJob>, now: Double) -> Bool {
        var event: MathWorkerMachine.Event<MathWaitingJob>? = first
        var changed = false
        while let current = event {
            event = nil
            for effect in machine.step(current) {
                switch effect {
                case .spawn(let worker):
                    if wasm == nil {
                        wasm = loadGuest()
                        lease.set(Int64(wasm?.capacity ?? 0))
                    }
                    if let wasm, !wasm.isEmpty, wasm.count <= WasmSandboxLimits.maxWasmInflateBytes {
                        pending.pushBack(.init(kind: .spawn, worker: worker, bytes: wasm))
                    } else {
                        event = .spawnFailed(worker: worker, now: now)
                    }
                case .kill(let worker):
                    pending.pushBack(.init(kind: .kill, worker: worker))
                case .post(let worker, let attempt, let job):
                    pending.pushBack(.init(kind: .post, worker: worker, attempt: attempt, bytes: Array(job.key.src.utf8)))
                case .timer(let attempt, let due):
                    pending.pushBack(.init(kind: .timer, attempt: attempt, due: due))
                case .finish(let job, let bytes):
                    let rendered = bytes.flatMap(MathWire.decode).flatMap {
                        MathRaster.rasterize($0, bodyPt: job.emPt, ink: job.ink, scale: job.scale)
                    }
                    finish(job.key, rendered)
                    changed = true
                }
            }
        }
        return changed
    }

    /// A disposed browser session must not leave source keys pending when a
    /// later session mounts the same reactor.
    func reset() -> [MathKey] {
        let abandoned = (machine.reset().jobs + awaitingAssets.drainAll()).map(\.key)
        assets.release()
        pending = .init()
        posting = nil
        wasm = nil
        lease.set(0)
        enabled = false
        return abandoned
    }
}

#if os(WASI)
extension MathBrowserWorker {
    // WASI guest execution is single-threaded. Queue submissions can run
    // from view builders outside the main actor's annotated callbacks.
    nonisolated(unsafe) static let reactor = MathBrowserWorker(assetLoader: .init())
    static var now: Double { ProcessInfo.processInfo.systemUptime * 1000 }
}

@MainActor @_cdecl("rune_web_math_enable")
public func runeWebMathEnable() {
    MathBrowserWorker.reactor.enable()
}

@MainActor @_cdecl("rune_web_math_next")
public func runeWebMathNext() -> Int {
    guard let command = MathBrowserWorker.reactor.next(now: MathBrowserWorker.now) else { return 0 }
    return RuneWebServiceBuffer.write(command.byteCount) { command.write($0, now: MathBrowserWorker.now) }
}

@MainActor @_cdecl("rune_web_math_event")
public func runeWebMathEvent(_ code: Int32, _ token: UInt64, _ length: Int) {
    guard let event = MathBrowserWorker.Event(rawValue: code) else { return }
    let bytes: [UInt8]?
    let limit: Int
    switch event {
    case .wasmAsset, .fontAsset: limit = MathAssetMachine.maximumFetchBytes
    case .answer: limit = MathWire.maxWireBytes
    default: limit = 0
    }
    if length > 0 && length <= limit {
        bytes = RuneWebServiceBuffer.read(length)
    } else {
        bytes = nil
    }
    if MathBrowserWorker.reactor.receive(event, token: AttemptToken(token), bytes: bytes, now: MathBrowserWorker.now) {
        RuneWebServiceBuffer.requestPaint()
    }
}

@MainActor @_cdecl("rune_web_math_dispose")
public func runeWebMathDispose() {
    KitMath.abandonWebJobs(MathBrowserWorker.reactor.reset())
}
#endif
