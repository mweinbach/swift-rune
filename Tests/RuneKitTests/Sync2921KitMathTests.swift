import Foundation
import Testing
@testable import RuneKit
@testable import Rune

@Suite("Sync2921KitMath — RaTeX Wasm Sandbox, Wire, Raster, Cache & Worker Machine Tests", .serialized)
struct Sync2921KitMathTests {

    // MARK: - Helpers

    private func makeKey(_ src: String) -> MathKey {
        MathKey(src: src, bodyPt: 14.0, ink: .white, scale: 2.0)
    }

    private func rasterSync(_ tex: String, bodyPt: Float = 14.0, ink: Color = .white, scale: Float = 2.0) throws -> MathRaster.Rasterized {
        let bytes = try #require(KitMath.evalWireForProof(tex), "evalWire failed for \(tex)")
        let dl = try #require(MathWire.decode(bytes), "wire decode failed for \(tex)")
        return try #require(MathRaster.rasterize(dl, bodyPt: bodyPt, ink: ink, scale: scale), "rasterize failed for \(tex)")
    }

    private func nonZeroAlphaCount(_ pixels: Pixels) -> Int {
        let rgba = pixels.rgbaBytes()
        var count = 0
        var i = 3
        while i < rgba.count {
            if rgba[i] > 0 { count += 1 }
            i += 4
        }
        return count
    }

    // Wire encoding helpers for adversarial tests
    private func appendU32(_ buf: inout [UInt8], _ v: UInt32) {
        buf.append(UInt8(truncatingIfNeeded: v))
        buf.append(UInt8(truncatingIfNeeded: v >> 8))
        buf.append(UInt8(truncatingIfNeeded: v >> 16))
        buf.append(UInt8(truncatingIfNeeded: v >> 24))
    }

    private func appendF32(_ buf: inout [UInt8], _ v: Float) {
        appendU32(&buf, v.bitPattern)
    }

    private func validSingleGlyphWire(
        width: Float = 1.0,
        height: Float = 0.8,
        depth: Float = 0.2,
        count: UInt32 = 1,
        x: Float = 0.0,
        y: Float = 0.8,
        scale: Float = 1.0,
        charCode: UInt32 = 0x78, // 'x'
        color: (UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 255),
        font: String = "Math-Italic"
    ) -> [UInt8] {
        var b: [UInt8] = Array("RM01".utf8)
        appendF32(&b, width)
        appendF32(&b, height)
        appendF32(&b, depth)
        appendU32(&b, count)
        b.append(0) // Glyph tag
        appendF32(&b, x)
        appendF32(&b, y)
        appendF32(&b, scale)
        appendU32(&b, charCode)
        b.append(contentsOf: [color.0, color.1, color.2, color.3])
        let fontBytes = Array(font.utf8)
        b.append(UInt8(fontBytes.count))
        b.append(contentsOf: fontBytes)
        return b
    }

    // MARK: - 1. Deflate & Bundled Assets

    @Test("Bundled math guest and font digests match the pinned Rust artifacts")
    func compressedAssetDigests() throws {
        let digests = [
            ("ratex-math.wasm", "8167e4645ef3dd936699b69bed0cb9d3765a9e3dd8cc0c59e6700c02ff6eea4d"),
            ("katex-fonts.pack", "b6b5322233648fdfc75db5ba09ce653db71a6cc2bcaf00928eb1bcee4ec84d29"),
        ]
        for (name, expected) in digests {
            let bytes = try #require(MathResources.loadResource(name: name, ext: "deflate"))
            let digest = ImageContentDigest.sha256(Data(bytes))
            #expect(digest.map { String(format: "%02x", $0) }.joined() == expected, "\(name).deflate")
        }
    }

    @Test("Bundled ratex-math.wasm.deflate and katex-fonts.pack.deflate inflate cleanly and enforce bomb cap")
    func deflateAssetsAndBombCap() throws {
        let wasmDeflate = try #require(MathResources.loadResource(name: "ratex-math.wasm", ext: "deflate"))
        let wasm = try #require(MathDeflate.inflateRawDeflate(wasmDeflate, maxBytes: WasmSandboxLimits.maxWasmInflateBytes))
        #expect(wasm.count == 809_586)
        #expect(Array(wasm.prefix(8)) == [0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00])
        // Bomb cap rejects when output exceeds maxBytes
        #expect(MathDeflate.inflateRawDeflate(wasmDeflate, maxBytes: 1024) == nil)

        let fontsDeflate = try #require(MathResources.loadResource(name: "katex-fonts.pack", ext: "deflate"))
        let pack = try #require(MathDeflate.inflateRawDeflate(fontsDeflate, maxBytes: MathRaster.maxFontPackBytes))
        #expect(pack.count == 514_049)
        #expect(Array(pack.prefix(4)) == Array("KF01".utf8))
        #expect(MathDeflate.inflateRawDeflate(fontsDeflate, maxBytes: 4096) == nil)

        // Malformed DEFLATE streams fail cleanly
        #expect(MathDeflate.inflateRawDeflate([], maxBytes: 1024) == nil)
        #expect(MathDeflate.inflateRawDeflate([0xFF, 0xFF, 0xFF], maxBytes: 1024) == nil)
    }

    // MARK: - 2. Cache Tests (Port of cache_tests.rs)

    @Test("Touching moves an entry to the back of the LRU and removing drops it")
    func touchingMovesEntryToBackOfLRUAndRemovingDropsIt() {
        var c = MathCache()
        for s in ["a", "b", "c"] {
            c.insert(makeKey(s), entry: .failed)
        }
        c.touch(makeKey("a"))
        #expect(c.lruKeys() == [makeKey("b"), makeKey("c"), makeKey("a")])
        c.removeEntry(makeKey("b"))
        #expect(c.lruKeys() == [makeKey("c"), makeKey("a")])
        c.insert(makeKey("c"), entry: .pending)
        #expect(c.lruKeys() == [makeKey("a"), makeKey("c")])
        c.touch(makeKey("missing"))
        #expect(c.lruKeys().count == c.entries.count)
    }

    @Test("A full cache evicts the least recently used entry it may")
    func fullCacheEvictsLeastRecentlyUsedEntryItMay() {
        var c = MathCache()
        for i in 0..<256 {
            c.insert(makeKey("s\(i)"), entry: .failed)
        }
        c.insert(makeKey("pending"), entry: .pending)
        c.commit = 100
        c.touch(makeKey("s0"))
        c.insert(makeKey("new"), entry: .failed)
        #expect(c.entries.count == 256)
        #expect(c.entries[makeKey("s0")] != nil, "a touched entry stays")
        #expect(c.entries[makeKey("s1")] == nil, "the least recently used goes first")
        #expect(c.entries[makeKey("pending")] != nil && c.entries[makeKey("new")] != nil)
        #expect(c.lruKeys().count == c.entries.count)
    }

    @Test("Finished sources stay within their entry and byte bounds")
    func finishedSourcesStayWithinEntryAndByteBounds() {
        var f = MathFinished()
        for i in 0..<5000 {
            f.record("x^\(i)")
        }
        #expect(f.len == 4096)
        #expect(f.get("x^4999") == 5000)
        #expect(f.get("x^904") == 905)
        #expect(f.get("x^903") == 904, "a dropped source reads as the newest dropped count")

        var f2 = MathFinished(maxEntries: 1000, maxBytes: 3 * (100 + 64))
        for i in 0..<10 {
            let s = String(repeating: "0", count: 99) + "\(i)"
            f2.record(s)
        }
        #expect(f2.len == 3)
        #expect(f2.bytes <= 3 * (100 + 64))
        let big = String(repeating: "y", count: 10_000)
        f2.record(big)
        #expect(f2.len == 1, "the newest stays even alone over the bound")
        #expect(f2.get(big) == 11)
    }

    @Test("A row still sees a finish whose record was dropped and moves once")
    func rowStillSeesFinishWhoseRecordWasDroppedAndMovesOnce() {
        var f = MathFinished(maxEntries: 2, maxBytes: Int.max)
        let s = "s"
        var waiting: [(String, UInt64)] = [(s, f.get(s))]
        f.record(s)
        f.record("t")
        f.record("u")
        #expect(f.len == 2)
        #expect(f.advance(&waiting), "the finish of s moves the row though s was dropped")
        #expect(!f.advance(&waiting), "and only once")
        // Re-recording a source drops no other.
        f.record("u")
        #expect(f.len == 2)
        // Dropping sources when every window rests moves rows waiting on them too.
        var onT: [(String, UInt64)] = [("t", 0)]
        f.retain { $0 != "t" }
        #expect(f.len == 1)
        #expect(f.advance(&onT))
    }

    @Test("Rows drop only the least recently built past their bound")
    func rowsDropOnlyLeastRecentlyBuiltPastTheirBound() {
        var r = MathRows(limit: 3)
        for k in ["a", "b", "c", "d"] {
            r.setWaiting(k, [])
        }
        #expect(r.len == 3)
        #expect(!r.contains("a") && r.contains("b") && r.contains("d"))
        r.setWaiting("b", [])
        r.setWaiting("e", [])
        #expect(!r.contains("c") && r.contains("b"), "building again counts as use")
    }

    @Test("A row waiting on math counts as used when its version is read")
    func rowWaitingOnMathCountsAsUsedWhenVersionIsRead() {
        var r = MathRows(limit: 3)
        r.setWaiting("w", [("s", 0)])
        r.setWaiting("a", [])
        r.setWaiting("b", [])
        #expect(r.version("w") { w in
            w[0].1 = 7
            return true
        } == 1)
        #expect(r.version("a") { _ in
            Issue.record("a row with nothing waiting reads no finishes")
            return false
        } == 0)
        r.setWaiting("c", [])
        #expect(r.contains("w") && !r.contains("a"))
        #expect(r.version("w") { _ in false } == 1)
        #expect(r.version("gone") { _ in true } == 0)
    }

    @Test("collect keeps the newest rows instead of starting over")
    func collectKeepsNewestRowsInsteadOfStartingOver() {
        for i in 0..<5000 {
            KitMath.collect("row\(i)") {}
        }
        let rows = KitMath.executionRows.rows
        #expect(rows.len == 4096)
        #expect(rows.contains("row4999") && rows.contains("row904") && !rows.contains("row903"))
    }

    // MARK: - 3. Inline Tests (Port of inline_tests.rs)

    @Test("Inline delimiters pick text or display style")
    func inlineDelimitersPickTextOrDisplayStyle() {
        #expect(KitMath.inlineTex("$e^x$") == "\\textstyle e^x")
        #expect(KitMath.inlineTex("\\( z_i \\)") == "\\textstyle z_i")
        #expect(KitMath.inlineTex("$$\\frac{a}{b}$$") == "\\frac{a}{b}")
        #expect(KitMath.inlineTex("$ $") == nil)
        #expect(KitMath.inlineTex("e^x") == nil)
        #expect(KitMath.inlineTex("$$") == nil)
        #expect(KitMath.inlineTex("$") == nil)
    }

    @Test("Documents with any delimiter may have math")
    func documentsWithAnyDelimiterMayHaveMath() {
        #expect(KitMath.mayHaveMath("costs $e^x$"))
        #expect(KitMath.mayHaveMath("a \\(x\\) b"))
        #expect(KitMath.mayHaveMath("\\[x\\]"))
        #expect(KitMath.mayHaveMath("~~~math\nx\n~~~"))
        #expect(KitMath.mayHaveMath("```LATEX\nx\n```"))
        #expect(!KitMath.mayHaveMath("plain text, no math"))
        #expect(KitMath.isMathFence("latex"))
        #expect(KitMath.isMathFence("MATH"))
        #expect(!KitMath.isMathFence("swift"))
        #expect(!KitMath.isMathFence(nil))
    }

    @Test("Inline math stands on a baseline inside its bitmap and text style is shorter")
    func inlineMathStandsOnBaselineInsideBitmapAndTextStyleIsShorter() throws {
        for tex in ["\\textstyle e^x", "\\textstyle z_i", "\\textstyle \\frac{e^{z_i}}{\\sum_j e^{z_j}}"] {
            let r = try rasterSync(tex)
            #expect(r.baselinePt > r.marginPt && r.baselinePt < r.heightPt - r.marginPt, "\(tex): \(r.baselinePt) in \(r.heightPt)")
            #expect(nonZeroAlphaCount(r.pixels) > 0, "\(tex) must draw non-empty ink")
        }
        // A subscript hangs below the baseline; a superscript doesn't.
        let sub = try rasterSync("\\textstyle z_i")
        let sup = try rasterSync("\\textstyle e^x")
        #expect(sub.heightPt - sub.baselinePt > sup.heightPt - sup.baselinePt)

        let text = try rasterSync("\\textstyle \\frac{a}{b}")
        let display = try rasterSync("\\frac{a}{b}")
        #expect(text.heightPt < display.heightPt, "\(text.heightPt) vs \(display.heightPt)")
    }

    // MARK: - 4. Worker Machine Tests (Port of worker_machine_tests.rs, including depth-6 walk)

    private enum ModelOut: Equatable {
        case spawn
        case post(UInt32)
        case finish(UInt32, Bool)
    }

    private enum ModelEv {
        case enqueue
        case ready
        case initErr
        case answer
        case error
        case tick(Double)
        case spawnFails
        case postFails
    }

    private static let modelAlphabet: [ModelEv] = [
        .enqueue, .ready, .initErr, .answer, .error, .tick(300.0), .tick(10_000.0), .spawnFails, .postFails,
    ]

    private struct DevModel {
        var worker = false
        var ready = false
        var inFlight: (UInt32, Double)? = nil
        var queue = MathDeque<UInt32>()
        var now: Double = 0.0
        var spawnFails = false
        var postFails = false
        var out: [ModelOut] = []
        var initDue: Double? = nil
        var failures: UInt32 = 0
        var blockedUntil: Double? = nil

        mutating func kill() {
            worker = false
            ready = false
            initDue = nil
        }

        mutating func crashed() {
            failures += 1
            let wait = MathWorkerMachine.backoffMs(failures)
            if wait > 0.0 {
                blockedUntil = now + wait
            }
        }

        mutating func failQueue() {
            while let job = queue.popFront() {
                out.append(.finish(job, false))
            }
        }

        mutating func ensureWorker() -> Bool? {
            if worker { return true }
            if blockedUntil != nil { return nil }
            out.append(.spawn)
            if spawnFails {
                spawnFails = false
                return false
            }
            worker = true
            ready = false
            initDue = now + MathWorkerMachine.initMs
            return true
        }

        mutating func pump() {
            if inFlight != nil || queue.isEmpty { return }
            switch ensureWorker() {
            case nil: return
            case false?:
                failQueue()
                crashed()
                return
            case true?:
                break
            }
            if !ready || inFlight != nil { return }
            let job = queue.popFront()!
            if postFails {
                postFails = false
                kill()
                out.append(.finish(job, false))
                crashed()
                pump()
                return
            }
            out.append(.post(job))
            inFlight = (job, now + MathWorkerMachine.deadlineMs)
        }

        mutating func handleFailure() {
            let starting = worker && !ready
            kill()
            if let (job, _) = inFlight {
                inFlight = nil
                out.append(.finish(job, false))
            }
            if starting {
                failQueue()
            }
            crashed()
            pump()
        }

        mutating func apply(_ ev: ModelEv, job: UInt32) {
            switch ev {
            case .enqueue:
                queue.pushBack(job)
                pump()
            case .ready:
                ready = true
                initDue = nil
                failures = 0
                pump()
            case .initErr:
                kill()
                failQueue()
                crashed()
            case .answer:
                let (j, _) = inFlight!
                inFlight = nil
                out.append(.finish(j, true))
                pump()
            case .error:
                handleFailure()
            case .tick(let dt):
                now += dt
                while true {
                    if let (_, due) = inFlight, due <= now {
                        handleFailure()
                    } else if worker && !ready, let d = initDue, d <= now {
                        kill()
                        failQueue()
                        crashed()
                    } else if let t = blockedUntil, t <= now {
                        blockedUntil = nil
                        pump()
                    } else {
                        break
                    }
                }
            case .spawnFails:
                spawnFails = true
            case .postFails:
                postFails = true
            }
        }

        func allows(_ ev: ModelEv) -> Bool {
            switch ev {
            case .ready, .initErr: return worker && !ready
            case .answer: return inFlight != nil
            case .error: return worker
            case .spawnFails: return !spawnFails
            case .postFails: return !postFails
            case .enqueue, .tick: return true
            }
        }
    }

    private struct SimModel {
        var m = MathWorkerMachine.Machine<UInt32>()
        var now: Double = 0.0
        var timers: [(AttemptToken, Double)] = []
        var spawnFails = false
        var postFails = false
        var out: [ModelOut] = []

        mutating func feed(_ first: MathWorkerMachine.Event<UInt32>) {
            var events = MathDeque<MathWorkerMachine.Event<UInt32>>()
            events.pushBack(first)
            while let e = events.popFront() {
                for fx in m.step(e) {
                    switch fx {
                    case .spawn(let worker):
                        out.append(.spawn)
                        if spawnFails {
                            spawnFails = false
                            events.pushBack(.spawnFailed(worker: worker, now: now))
                        }
                    case .kill:
                        break
                    case .post(_, let attempt, let job):
                        if postFails {
                            postFails = false
                            events.pushBack(.postFailed(attempt: attempt, now: now))
                        } else {
                            out.append(.post(job))
                        }
                    case .timer(let attempt, let due):
                        timers.append((attempt, due))
                    case .finish(let job, let bytes):
                        out.append(.finish(job, bytes != nil))
                    }
                }
            }
        }

        func worker() -> AttemptToken {
            switch m.state {
            case .starting(let w, _), .ready(let w), .busy(let w, _, _, _): return w
            case .idle, .backoff: return AttemptToken(0)
            }
        }

        mutating func apply(_ ev: ModelEv, job: UInt32) {
            switch ev {
            case .enqueue: feed(.enqueue(job: job, now: now))
            case .ready: feed(.ready(worker: worker(), now: now))
            case .initErr: feed(.initFailed(worker: worker(), now: now))
            case .answer:
                guard case .busy(_, _, let attempt, _) = m.state else {
                    fatalError("no render in flight")
                }
                feed(.answer(attempt: attempt, bytes: [], now: now))
            case .error: feed(.crashed(worker: worker(), now: now))
            case .tick(let dt):
                now += dt
                while let i = timers.firstIndex(where: { $0.1 <= now }) {
                    let (attempt, _) = timers.remove(at: i)
                    feed(.due(attempt: attempt, now: now))
                }
            case .spawnFails: spawnFails = true
            case .postFails: postFails = true
            }
        }

        func matches(_ dev: DevModel) -> String? {
            let stateTuple: (Bool, Bool, UInt32?, Bool)
            switch m.state {
            case .idle: stateTuple = (false, false, nil, false)
            case .backoff: stateTuple = (false, false, nil, true)
            case .starting: stateTuple = (true, false, nil, false)
            case .ready: stateTuple = (true, true, nil, false)
            case .busy(_, let j, _, _): stateTuple = (true, true, j, false)
            }
            let want = (dev.worker, dev.ready, dev.inFlight?.0, dev.blockedUntil != nil)
            if stateTuple != want {
                return "state \(m.state) vs dev \(want)"
            }
            if m.queue != dev.queue {
                return "queue \(m.queue.toArray()) vs dev \(dev.queue.toArray())"
            }
            if out != dev.out {
                return "out \(out) vs dev \(dev.out)"
            }
            return nil
        }
    }

    private func walk(
        sim: SimModel,
        dev: DevModel,
        depth: Int,
        nextJob: UInt32,
        visited: inout Int
    ) throws {
        if depth == 0 { return }
        for ev in Self.modelAlphabet {
            if !dev.allows(ev) { continue }
            var s = sim
            var d = dev
            s.apply(ev, job: nextJob)
            d.apply(ev, job: nextJob)
            visited += 1
            if let mismatch = s.matches(d) {
                Issue.record("Mismatch: \(mismatch)")
                return
            }
            let next: UInt32
            if case .enqueue = ev { next = nextJob + 1 } else { next = nextJob }
            try walk(sim: s, dev: d, depth: depth - 1, nextJob: next, visited: &visited)
        }
    }

    @Test("Every event sequence up to depth six matches the transcribed dev logic")
    func everyEventSequenceUpToSixMatchesTranscribedDevLogic() throws {
        var visited = 0
        try walk(sim: SimModel(), dev: DevModel(), depth: 6, nextJob: 1, visited: &visited)
        #expect(visited > 10_000, "walked \(visited) sequences")
    }

    @Test("Restarts back off from the second crash in a row and cap")
    func restartsBackOffFromSecondCrashInARowAndCap() {
        let inputs: [UInt32] = [1, 2, 3, 4, 7, 8, 40, UInt32.max]
        let got = inputs.map(MathWorkerMachine.backoffMs)
        #expect(got == [0.0, 250.0, 500.0, 1000.0, 8000.0, 8000.0, 8000.0, 8000.0])
    }

    @Test("A worker that crashes while starting is restarted ever more slowly not in a loop")
    func workerThatCrashesWhileStartingIsRestartedEverMoreSlowly() {
        var sim = SimModel()
        var spawnedAt: [Double] = []
        for job in UInt32(1)...6 {
            sim.apply(.enqueue, job: job)
            while true {
                if case .starting = sim.m.state { break }
                sim.apply(.tick(50.0), job: 0)
            }
            spawnedAt.append(sim.now)
            sim.apply(.error, job: 0)
            if case .starting = sim.m.state {
                Issue.record("a crash never respawns at once after the first")
            }
        }
        var gaps: [Double] = []
        for i in 0..<(spawnedAt.count - 1) {
            gaps.append(spawnedAt[i + 1] - spawnedAt[i])
        }
        #expect(gaps == [0.0, 250.0, 500.0, 1000.0, 2000.0])
        let failedCount = sim.out.filter { if case .finish(_, false) = $0 { return true }; return false }.count
        #expect(failedCount == 6)
    }

    @Test("A worker that never says ready fails its queue at the init deadline")
    func workerThatNeverSaysReadyFailsQueueAtInitDeadline() {
        var sim = SimModel()
        sim.apply(.enqueue, job: 1)
        sim.apply(.enqueue, job: 2)
        sim.apply(.tick(MathWorkerMachine.initMs - 1.0), job: 0)
        if case .starting = sim.m.state {} else { Issue.record("expected starting") }
        #expect(sim.out == [.spawn])
        sim.apply(.tick(1.0), job: 0)
        #expect(sim.out == [.spawn, .finish(1, false), .finish(2, false)])
        #expect(sim.m.state == .idle)
        sim.apply(.enqueue, job: 3)
        if case .starting = sim.m.state {} else { Issue.record("expected starting on new work") }
    }

    @Test("Stale answers and timers change nothing")
    func staleAnswersAndTimersChangeNothing() throws {
        var sim = SimModel()
        sim.apply(.enqueue, job: 1)
        guard case .starting(let first, _) = sim.m.state else {
            Issue.record("expected starting"); return
        }
        sim.apply(.ready, job: 0)
        guard case .busy(_, _, let attempt, _) = sim.m.state else {
            Issue.record("expected busy"); return
        }
        sim.apply(.answer, job: 0)
        let before = sim.m.state
        let staleEvents: [MathWorkerMachine.Event<UInt32>] = [
            .answer(attempt: attempt, bytes: nil, now: 0.0),
            .due(attempt: attempt, now: 1e9),
            .due(attempt: first, now: 1e9),
            .ready(worker: AttemptToken(99), now: 0.0),
            .crashed(worker: AttemptToken(99), now: 0.0),
            .postFailed(attempt: attempt, now: 0.0),
        ]
        for e in staleEvents {
            #expect(sim.m.step(e).isEmpty)
            #expect(sim.m.state == before)
        }
    }

    @Test("An early timer rearms for the time left")
    func earlyTimerRearmsForTimeLeft() throws {
        var m = MathWorkerMachine.Machine<UInt32>()
        let fx = m.step(.enqueue(job: 1, now: 0.0)).array
        guard case .timer(let attempt, let due)? = fx.last else {
            Issue.record("expected timer effect"); return
        }
        let again = m.step(.due(attempt: attempt, now: due - 10.0)).array
        #expect(again == [.timer(attempt: attempt, due: due)])
        if case .starting = m.state {} else { Issue.record("expected starting") }
    }

    @Test("A full queue refuses more")
    func fullQueueRefusesMore() {
        var m = MathWorkerMachine.Machine<UInt32>()
        for job in UInt32(0)..<UInt32(MathWorkerMachine.maxQueued) {
            #expect(!m.full)
            _ = m.step(.enqueue(job: job, now: 0.0))
        }
        #expect(m.full)
    }

    // MARK: - 5. End-to-End Real TeX Rendering, Colors, Invalid TeX & CJK Fallback

    @Test("End-to-end display & inline TeX formulas render non-empty RGBA pixels and respect colors")
    func endToEndRealTexAndColors() throws {
        let displayFormulas = [
            "\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}",
            "\\frac{a}{b}",
            "\\sqrt{a^2 + b^2}",
            "\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}",
        ]
        for tex in displayFormulas {
            let rendered = try #require(KitMath.renderSync(tex), "renderSync failed for \(tex)")
            #expect(rendered.widthPt > 4.0)
            #expect(rendered.heightPt > 4.0)
            #expect(rendered.baselinePt > rendered.marginPt)
            #expect(rendered.pixels.size.width > 0 && rendered.pixels.size.height > 0)
            #expect(nonZeroAlphaCount(rendered.pixels) > 20, "\(tex) must contain inked pixels")
        }

        // Invalid TeX command returns nil cleanly
        #expect(KitMath.renderSync("\\notacommand{x}") == nil)
        #expect(KitMath.renderSync("") == nil)
        #expect(KitMath.renderSync("   \n\t ") == nil)

        // Unmapped CJK glyph fails cleanly instead of leaving blank holes
        #expect(KitMath.renderSync("\\text{你好}") == nil)

        // Default ink recolors unstyled [0, 0, 0, 255] glyphs
        let blueInk = Color(r: 0.1, g: 0.3, b: 0.95, a: 1.0)
        let blueX = try #require(KitMath.renderSync("x", bodyPt: 18.0, ink: blueInk, scale: 2.0))
        let blueRgba = blueX.pixels.rgbaBytes()
        var sawBluePixel = false
        for i in stride(from: 0, to: blueRgba.count, by: 4) {
            if blueRgba[i + 3] > 200 && blueRgba[i + 2] > 200 && blueRgba[i] < 60 {
                sawBluePixel = true
                break
            }
        }
        #expect(sawBluePixel, "Default unstyled glyphs must be recolored to ink")

        // Explicit \color{#ff0000}{x} preserves red even when default ink is white
        let redX = try #require(KitMath.renderSync("\\color{#ff0000}{x}", bodyPt: 18.0, ink: .white, scale: 2.0))
        let redRgba = redX.pixels.rgbaBytes()
        var sawRedPixel = false
        for i in stride(from: 0, to: redRgba.count, by: 4) {
            if redRgba[i + 3] > 200 && redRgba[i] > 200 && redRgba[i + 1] < 30 && redRgba[i + 2] < 30 {
                sawRedPixel = true
                break
            }
        }
        #expect(sawRedPixel, "Explicit \\color{#ff0000} must preserve red color")
    }

    // MARK: - 6. Sandbox Security Limits & Clean Recovery

    @Test("Sandbox rejects >16 KiB input and recovers cleanly after fuel exhaustion")
    func sandboxSecurityLimitsAndRecovery() throws {
        let sb = try #require(MathSandbox())

        // > 16 KiB input rejected immediately
        let oversized = String(repeating: "x", count: WasmSandboxLimits.maxInputBytes + 1)
        #expect(sb.evalWire(oversized) == nil)
        #expect(KitMath.evalWireForProof(oversized) == nil)

        // Normal render works
        let first = try #require(sb.evalWire("x^2"))
        #expect(MathWire.decode(first) != nil)
        let genBefore = sb.instanceGeneration

        // Exhaust fuel with tiny budget -> returns nil and recycles guest instance
        let starved = sb.evalWire("\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}", fuelBudget: 5_000)
        #expect(starved == nil)

        // Next formula on same sandbox instantiates fresh guest and succeeds!
        let recovered = try #require(sb.evalWire("\\frac{a}{b}"))
        #expect(sb.instanceGeneration == genBefore + 1, "exhausted instance must be recycled")
        #expect(MathWire.decode(recovered) != nil)
    }

    @Test("Wasm interpreter enforces memory.grow cap, OOB trap, and recursion limit")
    func wasmInterpreterTrapsAndCaps() throws {
        // Minimal Wasm module with:
        // func 0 (divzero): i32.const 1; i32.const 0; i32.div_s; drop
        // func 1 (oob): i32.const 65536; i32.load; drop
        // func 2 (growbig): i32.const 300; memory.grow (300 pages > 16 MiB cap -> returns -1)
        // func 3 (recurse): call 3
        let wasm: [UInt8] = [
            0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00,
            // Type section: type 0 = () -> (), type 1 = () -> i32
            0x01, 0x08, 0x02,
            0x60, 0x00, 0x00,
            0x60, 0x00, 0x01, 0x7F,
            // Function section: 4 funcs [0, 0, 1, 0]
            0x03, 0x05, 0x04, 0x00, 0x00, 0x01, 0x00,
            // Memory section: 1 memory min=1 (no max -> capped by host 16 MiB)
            0x05, 0x03, 0x01, 0x00, 0x01,
            // Export section: divzero=0, oob=1, growbig=2, recurse=3
            0x07, 0x25, 0x04,
            0x07, 0x64, 0x69, 0x76, 0x7A, 0x65, 0x72, 0x6F, 0x00, 0x00,
            0x03, 0x6F, 0x6F, 0x62, 0x00, 0x01,
            0x07, 0x67, 0x72, 0x6F, 0x77, 0x62, 0x69, 0x67, 0x00, 0x02,
            0x07, 0x72, 0x65, 0x63, 0x75, 0x72, 0x73, 0x65, 0x00, 0x03,
            // Code section
            0x0A, 0x22, 0x04,
            // func 0: div_s by 0
            0x08, 0x00, 0x41, 0x01, 0x41, 0x00, 0x6D, 0x1A, 0x0B,
            // func 1: load at 65536 (OOB in 1-page mem)
            0x0A, 0x00, 0x41, 0x80, 0x80, 0x04, 0x28, 0x02, 0x00, 0x1A, 0x0B,
            // func 2: memory.grow(300)
            0x07, 0x00, 0x41, 0xAC, 0x02, 0x40, 0x00, 0x0B,
            // func 3: infinite recursion
            0x04, 0x00, 0x10, 0x03, 0x0B,
        ]
        let mod = try WasmModule(bytes: wasm)
        let inst = try WasmInstance(module: mod)

        #expect(throws: WasmTrap.divisionByZero) {
            _ = try inst.call(name: "divzero", args: [])
        }
        #expect(throws: WasmTrap.outOfBoundsMemory) {
            _ = try inst.call(name: "oob", args: [])
        }
        let growRes = try inst.call(name: "growbig", args: [])
        #expect(growRes == [UInt64(UInt32.max)], "memory.grow past 16 MiB must return -1")

        #expect(throws: WasmTrap.callStackExhausted) {
            _ = try inst.call(name: "recurse", args: [])
        }
    }

    // MARK: - 7. RM01 Wire Fuzz & Bounds Rejections

    @Test("RM01 wire decoder rejects malformed headers, trailing bytes, bad coords, bad tags, and cap breaches")
    func wireFuzzAndBoundsRejections() throws {
        // Baseline valid packet succeeds
        let base = validSingleGlyphWire()
        let decoded = try #require(MathWire.decode(base))
        #expect(decoded.items.count == 1)

        // Too short
        #expect(MathWire.decode(Array(base.prefix(19))) == nil)

        // Trailing garbage byte
        var trailing = base
        trailing.append(0x00)
        #expect(MathWire.decode(trailing) == nil)

        // Bad magic
        var badMagic = base
        badMagic[0] = 0x58
        #expect(MathWire.decode(badMagic) == nil)

        // NaN and Inf and out-of-range coords
        #expect(MathWire.decode(validSingleGlyphWire(x: .nan)) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(y: .infinity)) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(x: 16_385.0)) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(width: -1.0)) == nil)

        // Zero overall dimensions
        #expect(MathWire.decode(validSingleGlyphWire(width: 0.0, height: 0.0, depth: 0.0)) == nil)

        // Zero items or > maxItems (4096)
        #expect(MathWire.decode(validSingleGlyphWire(count: 0)) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(count: 4097)) == nil)

        // Invalid glyph scale
        #expect(MathWire.decode(validSingleGlyphWire(scale: 0.005)) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(scale: 100.5)) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(scale: .nan)) == nil)

        // Invalid Unicode scalar (UTF-16 surrogate & > 0x10FFFF)
        #expect(MathWire.decode(validSingleGlyphWire(charCode: 0xD800)) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(charCode: 0x110000)) == nil)

        // Invalid font names (empty, non-ASCII graphic, > 64 bytes)
        #expect(MathWire.decode(validSingleGlyphWire(font: "")) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(font: "Main Regular")) == nil)
        #expect(MathWire.decode(validSingleGlyphWire(font: String(repeating: "A", count: 65))) == nil)

        // Invalid item tag
        var badTag: [UInt8] = Array("RM01".utf8)
        appendF32(&badTag, 1.0); appendF32(&badTag, 1.0); appendF32(&badTag, 0.0)
        appendU32(&badTag, 1)
        badTag.append(99)
        #expect(MathWire.decode(badTag) == nil)

        // Path exceeding maxPathCommands (16,384)
        var tooManyCmds: [UInt8] = Array("RM01".utf8)
        appendF32(&tooManyCmds, 1.0); appendF32(&tooManyCmds, 1.0); appendF32(&tooManyCmds, 0.0)
        appendU32(&tooManyCmds, 1)
        tooManyCmds.append(3) // Path
        appendF32(&tooManyCmds, 0.0); appendF32(&tooManyCmds, 0.0)
        tooManyCmds.append(1) // fill = true
        tooManyCmds.append(contentsOf: [0, 0, 0, 255])
        appendU32(&tooManyCmds, UInt32(MathWire.maxPathCommands + 1))
        #expect(MathWire.decode(tooManyCmds) == nil)

        // Rasterization rejects oversized logical / texture caps and supports dashed lines + rects + paths
        let syntheticDL = MathWire.DisplayList(
            width: 4.0,
            height: 2.0,
            depth: 0.5,
            items: [
                .line(x: 0.0, y: 0.5, width: 3.5, thickness: 0.05, color: .opaqueBlack, dashed: true),
                .rect(x: 0.2, y: 0.8, width: 1.0, height: 0.5, color: MathRGBA8(r: 0, g: 255, b: 0, a: 255)),
                .path(x: 1.5, y: 0.2, fill: false, color: .opaqueBlack, commands: [
                    .moveTo(0.0, 0.0), .lineTo(1.0, 1.0), .quadTo(1.5, 0.5, 2.0, 1.0), .cubicTo(1.5, 1.5, 0.5, 1.5, 0.0, 1.0), .close,
                ]),
            ]
        )
        let synthRast = try #require(MathRaster.rasterize(syntheticDL, bodyPt: 14.0, ink: .white, scale: 2.0))
        #expect(nonZeroAlphaCount(synthRast.pixels) > 20)

        let hugeDL = MathWire.DisplayList(width: 1000.0, height: 1000.0, depth: 0.0, items: [])
        #expect(MathRaster.rasterize(hugeDL, bodyPt: 14.0, ink: .white, scale: 2.0) == nil)
    }

    @Test("Portable pure-Swift TrueType software rasterizer produces crisp anti-aliased RGBA pixels")
    func portableSoftwareRasterizerFallback() throws {
        for tex in ["\\frac{a}{b}", "\\sqrt{a^2 + b^2}"] {
            let bytes = try #require(KitMath.evalWireForProof(tex))
            let dl = try #require(MathWire.decode(bytes))
            let rast = try #require(MathRaster.rasterizeSoftwareFallback(dl, bodyPt: 14.0, ink: .white, scale: 2.0))
            #expect(rast.pixels.size.width > 0 && rast.pixels.size.height > 0)
            #expect(nonZeroAlphaCount(rast.pixels) > 30, "Software rasterizer must render inked glyphs for \(tex)")
        }
    }

    // MARK: - 8. Async Client Waker, Collect/Version, View & Rest()

    @Test("Async Client waker fires, collect/version tracks pending rows, view builds El, and rest() clears bitmaps")
    func asyncClientWakerCollectVersionAndRest() throws {
        let client1 = KitMath.Client()
        let client2 = KitMath.Client()
        let sema = DispatchSemaphore(value: 0)
        let waker = Waker {
            sema.signal()
        }
        client1.setWaker(waker)

        let uniqueFormula = "\\frac{x^2 + 1}{y + 2} + 42"
        #expect(!KitMath.isRendered(uniqueFormula))

        // First collect sees pending status
        let rowKey = "async-row-math-test"
        let firstStatus: MathStatus = KitMath.collect(rowKey) {
            KitMath.pollOrEnqueue(uniqueFormula, bodyPt: 14.0, ink: .white, scale: 2.0)
        }
        if case .pending = firstStatus {} else {
            Issue.record("Expected initial pollOrEnqueue to be pending")
        }
        let v0 = KitMath.version(rowKey)

        // Wait up to 3s for background worker to finish and fire waker
        let waitResult = sema.wait(timeout: .now() + .seconds(3))
        #expect(waitResult == .success, "Background worker waker must fire")

        #expect(client1.changed())
        #expect(!client1.changed(), "changed() is edge-triggered")

        let v1 = KitMath.version(rowKey)
        #expect(v1 == v0 + 1, "version must advance once when pending source finishes")
        #expect(KitMath.version(rowKey) == v1, "version stays steady until another wait finishes")
        #expect(KitMath.isRendered(uniqueFormula))

        // Now displayMath returns a valid El<Void> with image role and pixels
        let elCentered: El<Void> = try #require(KitMath.displayMath(
            uniqueFormula,
            options: MathOptions(bodyPt: 14.0, ink: .white, scale: 2.0, wideFade: 24.0, availWidth: 500.0, scrollWide: false)
        ))
        #expect(elCentered.children.first?.keyId == "math")
        #expect(elCentered.children.first?.role == .image)

        let elScrolled: El<Void> = try #require(KitMath.displayMath(
            uniqueFormula,
            options: MathOptions(bodyPt: 14.0, ink: .white, scale: 2.0, wideFade: 24.0, availWidth: 10.0, scrollWide: false)
        ))
        #expect(elScrolled.children.first?.keyId == "scroll")

        // Inline math async round-trip
        let inlineSema = DispatchSemaphore(value: 0)
        client1.setWaker { inlineSema.signal() }
        let inlineRaw = "$\\sqrt{a^2 + b^2}$"
        if KitMath.inlineMath(inlineRaw) == nil {
            #expect(inlineSema.wait(timeout: .now() + .seconds(3)) == .success)
        }
        let inlineImg = try #require(KitMath.inlineMath(inlineRaw))
        #expect(inlineImg.width > 0)
        #expect(inlineImg.ascent > 0)
        #expect(inlineImg.bleed == MathRaster.rasterMarginPt)

        // Client.rest(): only clears bitmaps once ALL live clients rest
        #expect(KitMath.readyEntryCountForTest >= 1)
        client1.rest()
        #expect(KitMath.readyEntryCountForTest >= 1, "bitmaps stay while client2 is still holding")
        client2.rest()
        #expect(KitMath.readyEntryCountForTest == 0, "bitmaps clear once all clients rest")
        #expect(!KitMath.isRendered(uniqueFormula))
        client1.hold()
        client2.hold()
    }

    // MARK: - 9. Debug-Mode Benchmark Timing

    @Test("Debug-build real formula rendering completes comfortably within 250ms budget")
    func debugBenchmarkTiming() throws {
        let sb = try #require(MathSandbox())
        // Warm up module + font store once (lazy startup happens off UI thread).
        _ = try #require(sb.renderOne("x", bodyPt: 14.0, ink: .white, scale: 2.0))

        let benchmarks = [
            "\\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}",
            "\\textstyle \\frac{e^{z_i}}{\\sum_j e^{z_j}}",
        ]

        for tex in benchmarks {
            let t0 = ContinuousClock.now
            let r = try #require(sb.renderOne(tex, bodyPt: 14.0, ink: .white, scale: 2.0))
            let dur = t0.duration(to: ContinuousClock.now)
            let ms = Double(dur.components.seconds) * 1000.0 + Double(dur.components.attoseconds) * 1e-15
            print("[KitMath bench] \(tex) -> \(String(format: "%.2f", ms)) ms (fuel=\(sb.lastFuelConsumed), px=\(r.pixels.size.width)x\(r.pixels.size.height))")
            #expect(ms < 250.0, "Debug render of \(tex) took \(ms) ms (budget 250 ms)")
        }
    }
}
