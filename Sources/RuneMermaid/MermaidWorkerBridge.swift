// One outstanding request plus one replacement per diagram. Browser callbacks
// only deliver bytes. Measurement and scene decoding run in the originating
// runtime when the application next reads the diagram.
import Rune

final class MermaidWorkerBridge {
    typealias Wire = MermaidWorkerWire
    typealias Post = (_ id: UInt32, _ frame: [UInt8]) -> Bool
    typealias Sync = (_ id: UInt32, _ frame: [UInt8]) throws -> [UInt8]

    enum Key: Hashable {
        case scene(runtime: UInt64?, hash: UInt64)
        case fence(runtime: UInt64?, id: FenceId)
    }

    private struct Rounds {
        var count = 0
        var lastMissing: Int?

        mutating func measure(_ queries: [Wire.Query], using request: inout Wire.Render) throws -> [[UInt8]] {
            var hash = Hasher()
            for query in queries { hash.combine(query.key) }
            let signature = hash.finalize()
            guard count < Wire.maxRounds, !queries.isEmpty, lastMissing != signature else {
                throw Wire.WorkerFailure.measureLoop
            }
            count += 1
            lastMissing = signature
            guard MermaidScenes.settledEpoch(request.epoch, TextMeasure.currentFontEpoch) != nil
            else { throw MermaidError.moduleUnavailable }
            let results = try queries.map { try $0.answer(using: request.font) }
            guard let epoch = MermaidScenes.settledEpoch(request.epoch, TextMeasure.currentFontEpoch)
            else { throw MermaidError.moduleUnavailable }
            request.epoch = epoch
            return try request.requests(supplying: results)
        }
    }

    private final class Job {
        var render: Wire.Render
        var id: UInt32 = 0
        var rounds = Rounds()
        var next: Wire.Render?
        var reply: [UInt8]?

        init(_ render: Wire.Render) { self.render = render }

        func matches(_ value: Wire.Render) -> Bool {
            render.epoch == value.epoch && render.svg == value.svg && render.flag == value.flag &&
            render.font == value.font && render.options == value.options &&
            render.source.utf8.elementsEqual(value.source.utf8)
        }
    }

    enum Result {
        case synchronous, pending, completed([UInt8])
    }

    private(set) var nextID: UInt32 = 0
    private var jobs: [Key: Job] = [:]
    private var inFlight: [UInt32: Key] = [:]
    private var bufferedBytes = 0
    private static let capacity = 64
    private static let inboxBudget = 8 << 20

    var count: Int { jobs.count }

    private func allocateID() -> UInt32 {
        repeat { nextID = max(1, nextID &+ 1) } while inFlight[nextID] != nil
        return nextID
    }

    /// Request zero is a transport-wide disposal. A late failure from a
    /// forgotten frame must not cancel work submitted to a new worker.
    func interrupted(_ id: UInt32) -> Bool {
        guard !jobs.isEmpty, id == 0 || inFlight[id] != nil else { return false }
        clear()
        return true
    }

    func clear() {
        jobs.removeAll()
        inFlight.removeAll()
        bufferedBytes = 0
    }

    func forget(_ key: Key) {
        if let job = jobs.removeValue(forKey: key) {
            inFlight.removeValue(forKey: job.id)
            bufferedBytes -= job.reply?.count ?? 0
        }
    }

    /// Forget and supply messages are FIFO relative to their render. Their
    /// replies have no attached scene and are intentionally not cached.
    @discardableResult
    func auxiliary(_ payload: [UInt8], post: Post) throws -> Bool {
        let id = allocateID()
        return try post(id, Wire.frame(payload, id: id))
    }

    private func dispatch(_ key: Key, _ job: Job, _ payloads: [[UInt8]], post: Post) throws -> Result {
        guard let final = payloads.last else { throw Wire.Failure.invalidTag }
        for data in payloads.dropLast() {
            guard try auxiliary(data, post: post) else { forget(key); return .synchronous }
        }
        let id = allocateID()
        let frame = try Wire.frame(final, id: id)
        job.id = id
        jobs[key] = job
        inFlight[id] = key
        guard post(id, frame) else { forget(key); return .synchronous }
        return .pending
    }

    /// A newer fence supersedes earlier source while one packet is in flight.
    /// An exact repeat cancels any queued replacement and preserves the current job.
    func request(_ render: Wire.Render, key: Key, post: Post) throws -> Result {
        guard let job = jobs[key] else {
            guard jobs.count < Self.capacity else { return .synchronous }
            return try dispatch(key, Job(render), [render.encode()], post: post)
        }
        guard let reply = job.reply else {
            job.next = job.matches(render) ? nil : render
            return .pending
        }
        forget(key)
        guard job.matches(render) else {
            return try dispatch(key, Job(render), [render.encode()], post: post)
        }
        let bytes = try Wire.payload(reply, expected: job.id)
        switch try Wire.decode(bytes) {
        case let .scene(result) where !render.svg: return .completed(result)
        case let .svg(result) where render.svg: return .completed(result)
        case let .measures(missing):
            let payloads = try job.rounds.measure(missing, using: &job.render)
            job.reply = nil
            return try dispatch(key, job, payloads, post: post)
        default: throw Wire.Failure.badKind
        }
    }

    /// A stale worker or an already-forgotten fence must never publish an old scene.
    /// The return value requests a wake only when the view has new data to read.
    func receive(_ id: UInt32, bytes: [UInt8], post: Post) -> Bool {
        guard let key = inFlight.removeValue(forKey: id), let job = jobs[key], job.id == id else { return false }
        if let next = job.next {
            forget(key)
            do {
                if case .pending = try dispatch(key, Job(next), [next.encode()], post: post) { return false }
            } catch { /* The view will re-evaluate the replacement with normal error handling. */ }
            return true
        }
        guard bytes.count <= Wire.maxOutput + Wire.headerSize else { forget(key); return true }
        while bufferedBytes + bytes.count > Self.inboxBudget,
              let stale = jobs.first(where: { $0.value.reply != nil })?.key { forget(stale) }
        job.reply = bytes
        bufferedBytes += bytes.count
        return true
    }

    func exchange(_ payload: [UInt8], using call: Sync) throws -> Wire.Reply {
        let id = allocateID()
        let reply = try call(id, Wire.frame(payload, id: id))
        return try Wire.decode(Wire.payload(reply, expected: id))
    }

    /// Synchronous requests use the same guest and limits, including the
    /// measure/supply loop, when the browser disallows a worker.
    func run(_ render: Wire.Render, using call: Sync) throws -> [UInt8] {
        var render = render, rounds = Rounds()
        var packets = [try render.encode()]
        while let packet = packets.last {
            for preface in packets.dropLast() {
                guard case .ack = try exchange(preface, using: call) else { throw Wire.Failure.badKind }
            }
            switch try exchange(packet, using: call) {
            case let .scene(result) where !render.svg: return result
            case let .svg(result) where render.svg: return result
            case let .measures(missing):
                packets = try rounds.measure(missing, using: &render)
            default: throw Wire.Failure.badKind
            }
        }
        throw Wire.Failure.badKind
    }
}
