import Foundation
import Testing
@testable import RuneStaging
#if canImport(Metal)
@preconcurrency import Metal
#endif

@Suite("RuneStaging Oversized, Rect & DirectTexture Tests")
struct OversizedAndTextureRectTests {
    // MARK: - Oversized State Machine Unit Tests (crates/rune-staging/src/oversized_tests.rs)

    @Test("oversized_tests.rs: oversized state machine transition table")
    func oversizedStateMachineTransitionTable() {
        let last = OversizedStaging.idleFlushes - 1
        let cases: [(OversizedStaging.State, OversizedStaging.Event, OversizedStaging.State, OversizedStaging.Effect?)] = [
            // Cold
            (.cold, .oversizedWrite(poolable: true), .seenOnce(idleFlushes: 0), .chunk(.oneShot)),
            (.cold, .oversizedWrite(poolable: false), .cold, .chunk(.oneShot)),
            (.cold, .flush(hadOversized: false), .cold, nil),
            (.cold, .flush(hadOversized: true), .cold, nil),
            (.cold, .trim, .cold, nil),
            // SeenOnce
            (.seenOnce(idleFlushes: 0), .oversizedWrite(poolable: true), .pooled, .chunk(.recycle)),
            (.seenOnce(idleFlushes: last), .oversizedWrite(poolable: true), .pooled, .chunk(.recycle)),
            (.seenOnce(idleFlushes: 5), .oversizedWrite(poolable: false), .seenOnce(idleFlushes: 5), .chunk(.oneShot)),
            (.seenOnce(idleFlushes: 5), .flush(hadOversized: true), .seenOnce(idleFlushes: 0), nil),
            (.seenOnce(idleFlushes: 0), .flush(hadOversized: false), .seenOnce(idleFlushes: 1), nil),
            (.seenOnce(idleFlushes: last), .flush(hadOversized: false), .cold, nil),
            (.seenOnce(idleFlushes: 3), .trim, .cold, .evict),
            // Pooled
            (.pooled, .oversizedWrite(poolable: true), .pooled, .chunk(.recycle)),
            (.pooled, .oversizedWrite(poolable: false), .pooled, .chunk(.oneShot)),
            (.pooled, .flush(hadOversized: true), .pooled, nil),
            (.pooled, .flush(hadOversized: false), .idleCounting(idleFlushes: 1), nil),
            (.pooled, .trim, .cold, .evict),
            // IdleCounting
            (.idleCounting(idleFlushes: 10), .oversizedWrite(poolable: true), .pooled, .chunk(.recycle)),
            (.idleCounting(idleFlushes: 10), .oversizedWrite(poolable: false), .idleCounting(idleFlushes: 10), .chunk(.oneShot)),
            (.idleCounting(idleFlushes: 10), .flush(hadOversized: true), .pooled, nil),
            (.idleCounting(idleFlushes: 10), .flush(hadOversized: false), .idleCounting(idleFlushes: 11), nil),
            (.idleCounting(idleFlushes: last), .flush(hadOversized: false), .cold, .evict),
            (.idleCounting(idleFlushes: 10), .trim, .cold, .evict),
        ]
        for (start, event, wantState, wantEffect) in cases {
            var st = start
            let got = OversizedStaging.step(&st, event: event)
            #expect(st == wantState, "state mismatch from \(start) on \(event)")
            #expect(got == wantEffect, "effect mismatch from \(start) on \(event)")
        }
    }

    @Test("oversized_tests.rs: exact 64 KiB alignment and 2x reuse window")
    func exact64KiBAlignmentAnd2xReuseWindow() {
        // 1080x2400 RGBA8 padded to 256-byte rows: 4352 * 2400 = 10,444,800 B -> 10.0 MiB (not 16 MiB).
        #expect(OversizedStaging.allocSize(4352 * 2400) == 10 << 20)
        #expect(OversizedStaging.allocSize((4 << 20) + 4) == (4 << 20) + OversizedStaging.align)
        #expect(OversizedStaging.allocSize(8 << 20) == 8 << 20)

        // Fits when chunkSize in [writeSize, 2 * writeSize].
        #expect(OversizedStaging.fitsReusable(chunkSize: 10 << 20, writeSize: 10 << 20))
        #expect(OversizedStaging.fitsReusable(chunkSize: 10 << 20, writeSize: 5 << 20))
        #expect(!OversizedStaging.fitsReusable(chunkSize: 10 << 20, writeSize: (5 << 20) - 1))
        #expect(!OversizedStaging.fitsReusable(chunkSize: (10 << 20) - 1, writeSize: 10 << 20))
        #expect(!OversizedStaging.fitsReusable(chunkSize: 24 << 20, writeSize: 8 << 20))
    }

    @Test("oversized_tests.rs: state predicates match lifecycle")
    func statePredicatesMatchLifecycle() {
        #expect(!OversizedStaging.State.cold.isActive)
        #expect(!OversizedStaging.State.cold.acceptsReturns)
        #expect(OversizedStaging.State.seenOnce(idleFlushes: 0).isActive)
        #expect(!OversizedStaging.State.seenOnce(idleFlushes: 0).acceptsReturns)
        #expect(OversizedStaging.State.pooled.isActive)
        #expect(OversizedStaging.State.pooled.acceptsReturns)
        #expect(OversizedStaging.State.idleCounting(idleFlushes: 1).isActive)
        #expect(OversizedStaging.State.idleCounting(idleFlushes: 1).acceptsReturns)
    }

    // MARK: - Portable In-Memory Staging Pool Tests (crates/rune-staging/src/tests.rs)

    @Test("tests.rs: 2 MiB normal, recurring 4 and 8 MiB oversized chunks are reused")
    func largeChunksUpToKeepBytesAreReused() {
        let backend = InMemoryStagingBackend()
        let tex = InMemoryStagingTexture(width: 1024, height: 1024, bytesPerPixel: 4)

        // 2 MiB: 512 rows of 1024-wide RGBA8 (4096 bytes/row).
        let staging2m = Staging(backend: backend)
        let rows2m = [UInt8](repeating: 0xAA, count: 2 << 20)
        for _ in 0..<4 {
            staging2m.writeTextureRows(tex, y: 0, rows: rows2m)
            let enc = backend.createCommandEncoder()
            staging2m.flush(into: enc)
            backend.submit(enc)
        }
        #expect(staging2m.stats.chunks == 1, "2 MiB chunk should be kept and reused")

        // A 4 MiB page exceeds the active 2 MiB ring, so only recurring writes are pooled.
        let staging4m = Staging(backend: backend)
        let rows4m = [UInt8](repeating: 0xBB, count: 4 << 20)
        for _ in 0..<4 {
            staging4m.writeTextureRows(tex, y: 0, rows: rows4m)
            let enc = backend.createCommandEncoder()
            staging4m.flush(into: enc)
            backend.submit(enc)
        }
        #expect(staging4m.stats.chunks == 2)
        #expect(staging4m.debugKeptNormalBytes() == 0)
        #expect(staging4m.debugKeptOversized() == (1, 4 << 20))

        // 8 MiB: exceeds KEEP_BYTES; first upload is one-shot (dropped), second allocates recyclable chunk -> 2 chunks.
        let staging8m = Staging(backend: backend)
        let buf8m = InMemoryStagingBuffer(size: 8 << 20)
        let data8m = [UInt8](repeating: 0xCC, count: 8 << 20)
        for _ in 0..<2 {
            staging8m.writeBuffer(buf8m, offset: 0, data: data8m)
            let enc = backend.createCommandEncoder()
            staging8m.flush(into: enc)
            backend.submit(enc)
        }
        #expect(staging8m.stats.chunks == 2, "8 MiB chunk exceeds KEEP_BYTES and first upload is one-shot")
    }

    @Test("tests.rs: stage picks smallest fitting free chunk", arguments: [1, 2])
    func stagePicksSmallestFittingFreeChunk(megabytes: Int) {
        let backend = InMemoryStagingBackend()
        let tex = InMemoryStagingTexture(width: 1024, height: 512, bytesPerPixel: 4)
        let staging = Staging(backend: backend)
        let large = [UInt8](repeating: 1, count: megabytes << 20)
        let small = [UInt8](repeating: 2, count: 4096)

        // Warm a large chunk first, then return the large and a 128 KiB chunk together.
        staging.writeTextureRows(tex, y: 0, rows: large)
        do {
            let enc = backend.createCommandEncoder()
            staging.flush(into: enc)
            backend.submit(enc)
        }
        staging.writeTextureRows(tex, y: 0, rows: large)
        staging.writeTextureRows(tex, y: 0, rows: small)
        do {
            let enc = backend.createCommandEncoder()
            staging.flush(into: enc)
            backend.submit(enc)
        }
        #expect(staging.stats.chunks == 2)

        // The 1 MiB pair fits together. The 2 MiB pair must evict the old large chunk.
        staging.writeTextureRows(tex, y: 0, rows: small)
        staging.writeTextureRows(tex, y: 0, rows: large)
        do {
            let enc = backend.createCommandEncoder()
            staging.flush(into: enc)
            backend.submit(enc)
        }
        if megabytes == 1 {
            #expect(staging.stats.chunks == 2)
            #expect(staging.debugKeptNormalBytes() == (1 << 20) + Staging.chunkSize)
        } else {
            #expect(staging.stats.chunks == 3)
            #expect(staging.debugKeptNormalBytes() == 2 << 20)
        }
        #expect(tex.readBytes().prefix(large.count).allSatisfy { $0 == 1 })
    }

    @Test("tests.rs: one-shot oversized retains 0 bytes and preserves lost counter")
    func oneShotOversizedRetainsZeroBytesAndPreservesLostCounter() {
        let backend = InMemoryStagingBackend()
        let tex = InMemoryStagingTexture(width: 1080, height: 2400, bytesPerPixel: 4)
        let staging = Staging(backend: backend)
        let frame = [UInt8](repeating: 0x5A, count: 1080 * 2400 * 4)

        staging.writeTextureRows(tex, y: 0, rows: frame)
        let active = staging.debugActiveChunks()
        #expect(active.count == 1)
        #expect(active[0].length == 10 << 20, "1080x2400 padded allocates 10.0 MiB, not 16 MiB")
        #expect(!active[0].recyclable, "first oversized write is one-shot")

        do {
            let enc = backend.createCommandEncoder()
            staging.flush(into: enc)
            backend.submit(enc)
        }
        #expect(!staging.hasOversizedInFlight)
        let kept = staging.debugKeptOversized()
        #expect(kept.count == 0 && kept.bytes == 0, "one-shot oversized write retains 0 bytes")
        #expect(staging.lost == 0)

        // Dropped unsubmitted encoder with a one-shot oversized write still increments lost.
        let stagingLost = Staging(backend: backend)
        stagingLost.writeTextureRows(tex, y: 0, rows: frame)
        do {
            let enc = backend.createCommandEncoder()
            stagingLost.flush(into: enc)
            _ = enc
        }
        #expect(stagingLost.lost == 1, "dropped unsubmitted one-shot encoder counts as lost")
        let lostKept = stagingLost.debugKeptOversized()
        #expect(lostKept.count == 0 && lostKept.bytes == 0)
    }

    @Test("tests.rs: recurring 1080x2400 reuses 10 MiB chunks in serial and 2-in-flight pipelined loops")
    func recurringOversized1080x2400Reuses10MiBChunksSerialAndPipelined() {
        let backend = InMemoryStagingBackend()
        let tex = InMemoryStagingTexture(width: 1080, height: 2400, bytesPerPixel: 4)
        let frame = [UInt8](repeating: 0x3C, count: 1080 * 2400 * 4)

        // Serial loop: frame 1 one-shot, frame 2 allocates 10 MiB recyclable chunk, frames 3..10 reuse it.
        let serial = Staging(backend: backend)
        for _ in 0..<10 {
            serial.writeTextureRows(tex, y: 0, rows: frame)
            let enc = backend.createCommandEncoder()
            serial.flush(into: enc)
            backend.submit(enc)
        }
        #expect(serial.stats.chunks == 2, "1 one-shot + 1 reused 10 MiB chunk across 10 serial frames")
        let serialKept = serial.debugKeptOversized()
        #expect(serialKept.count == 1 && serialKept.bytes == 10 << 20)

        // 2-in-flight pipelined loop: hold previous encoder in flight while submitting the next.
        let pipeBackend = InMemoryStagingBackend()
        pipeBackend.onSubmitEncoder = { _ in /* defer completion manually */ }
        let pipelined = Staging(backend: pipeBackend)
        var prev: InMemoryStagingEncoder?

        for i in 0..<12 {
            pipelined.writeTextureRows(tex, y: 0, rows: frame)
            let enc = pipeBackend.createCommandEncoder() as! InMemoryStagingEncoder
            pipelined.flush(into: enc)
            pipeBackend.submit(enc)
            if let old = prev {
                old.finishAndRun()
            }
            prev = enc
            if i == 4 {
                #expect(pipelined.stats.chunks <= 3, "pipelined warmup created at most 3 chunks")
            }
        }
        prev?.finishAndRun()
        prev = nil

        let chunksBeforeSteady = pipelined.stats.chunks
        for _ in 0..<6 {
            pipelined.writeTextureRows(tex, y: 0, rows: frame)
            let enc = pipeBackend.createCommandEncoder() as! InMemoryStagingEncoder
            pipelined.flush(into: enc)
            pipeBackend.submit(enc)
            if let old = prev {
                old.finishAndRun()
            }
            prev = enc
        }
        prev?.finishAndRun()
        prev = nil

        #expect(pipelined.stats.chunks == chunksBeforeSteady, "steady 2-in-flight pipelined stream allocates 0 new chunks/frame")
        let kept = pipelined.debugKeptOversized()
        #expect(kept.count <= OversizedStaging.keepChunks && kept.bytes <= OversizedStaging.keepBytes)
        #expect(kept.count >= 1 && kept.bytes <= 20 << 20)
    }

    @Test("tests.rs: oversized pool bounds (2 chunks, 20 MiB), >20 MiB one-shot, small isolation, and 2x slack limit")
    func oversizedPoolBoundsAnd2xSlackLimit() {
        let backend = InMemoryStagingBackend()

        // > 20 MiB is never kept even when repeated.
        let buf36m = InMemoryStagingBuffer(size: 36 << 20)
        let data36m = [UInt8](repeating: 0x11, count: 36 << 20)
        let st36m = Staging(backend: backend)
        for _ in 0..<3 {
            st36m.writeBuffer(buf36m, offset: 0, data: data36m)
            let enc = backend.createCommandEncoder()
            st36m.flush(into: enc)
            backend.submit(enc)
        }
        #expect(st36m.stats.chunks == 3, "> 20 MiB writes are always one-shot")
        let kept36m = st36m.debugKeptOversized()
        #expect(kept36m.count == 0 && kept36m.bytes == 0)

        // Byte cap: two 20 MiB chunks cannot both stay under 20 MiB, so oldest is evicted.
        let deferredBackend = InMemoryStagingBackend()
        deferredBackend.onSubmitEncoder = { _ in }
        let buf24m = InMemoryStagingBuffer(size: 24 << 20)
        let st = Staging(backend: deferredBackend)
        let data20m = [UInt8](repeating: 0x22, count: 20 << 20)
        let data8m = [UInt8](repeating: 0x33, count: 8 << 20)
        let small = [UInt8](repeating: 0x44, count: 4096)

        func flushAndFinish(_ s: Staging) {
            let enc = deferredBackend.createCommandEncoder() as! InMemoryStagingEncoder
            s.flush(into: enc)
            deferredBackend.submit(enc)
            enc.finishAndRun()
        }

        // Arm pool with one-shot + first recyclable 20 MiB chunk.
        st.writeBuffer(buf24m, offset: 0, data: data20m)
        flushAndFinish(st)
        st.writeBuffer(buf24m, offset: 0, data: data20m)
        flushAndFinish(st)
        let afterArm = st.debugKeptOversized()
        #expect(afterArm.count == 1 && afterArm.bytes == 20 << 20)

        // Submit two 20 MiB chunks concurrently: when both return, total 40 MiB > 20 MiB so only 1 (20 MiB) stays.
        let enc1 = deferredBackend.createCommandEncoder() as! InMemoryStagingEncoder
        st.writeBuffer(buf24m, offset: 0, data: data20m)
        st.flush(into: enc1)
        let enc2 = deferredBackend.createCommandEncoder() as! InMemoryStagingEncoder
        st.writeBuffer(buf24m, offset: 0, data: data20m)
        st.flush(into: enc2)
        deferredBackend.submit(enc1)
        deferredBackend.submit(enc2)
        enc1.finishAndRun()
        enc2.finishAndRun()
        let afterCap = st.debugKeptOversized()
        #expect(afterCap.count == 1 && afterCap.bytes == 20 << 20, "20 MiB byte cap evicts oldest 20 MiB chunk")

        // Small <= 2 MiB write must NOT steal the 20 MiB oversized chunk.
        let chunksBeforeSmall = st.stats.chunks
        st.writeBuffer(buf24m, offset: 0, data: small)
        flushAndFinish(st)
        #expect(st.stats.chunks == chunksBeforeSmall + 1, "small write allocates normal chunk, not oversized")
        let afterSmall = st.debugKeptOversized()
        #expect(afterSmall.count == 1 && afterSmall.bytes == 20 << 20)

        // Shrinking stream: 8 MiB write must NOT reuse a 20 MiB chunk (20 > 2 * 8).
        let chunksBefore8m = st.stats.chunks
        st.writeBuffer(buf24m, offset: 0, data: data8m)
        flushAndFinish(st)
        #expect(st.stats.chunks == chunksBefore8m + 1, "8 MiB write must not pin 20 MiB chunk (> 2x slack)")
        let after8m = st.debugKeptOversized()
        #expect(after8m.count == 1 && after8m.bytes == 8 << 20)
    }

    @Test("tests.rs: oversized evicts after 12 idle/empty flushes and on trimOversized + hasOversizedInFlight")
    func oversizedEvictsAfterIdleFlushesAndOnTrimOversized() {
        let backend = InMemoryStagingBackend()
        let buf = InMemoryStagingBuffer(size: 10 << 20)
        let big = [UInt8](repeating: 0x77, count: 8 << 20)
        let small = [UInt8](repeating: 0x88, count: 4096)

        func flushAndWait(_ s: Staging) {
            let enc = backend.createCommandEncoder()
            s.flush(into: enc)
            backend.submit(enc)
        }

        // 1. Flush-count TTL eviction after 12 non-oversized flushes.
        let st = Staging(backend: backend)
        st.writeBuffer(buf, offset: 0, data: small)
        flushAndWait(st)
        for _ in 0..<2 {
            st.writeBuffer(buf, offset: 0, data: big)
            flushAndWait(st)
        }
        #expect(st.debugKeptOversized() == (1, 8 << 20))
        #expect(st.debugKeptNormalBytes() == Staging.chunkSize)

        for i in 0..<(OversizedStaging.idleFlushes - 1) {
            st.writeBuffer(buf, offset: 0, data: small)
            flushAndWait(st)
            #expect(st.debugKeptOversized() == (1, 8 << 20), "still kept after \(i + 1) non-oversized flushes")
        }
        st.writeBuffer(buf, offset: 0, data: small)
        flushAndWait(st)
        #expect(st.debugKeptOversized() == (0, 0), "evicted after OVERSIZED_IDLE_FLUSHES non-oversized flushes")
        #expect(st.debugKeptNormalBytes() == Staging.chunkSize, "normal <= 2 MiB chunk stays kept")

        // Even empty flushes (e.g. Metal Direct path where staging is not busy) age out the pool.
        for _ in 0..<2 {
            st.writeBuffer(buf, offset: 0, data: big)
            flushAndWait(st)
        }
        #expect(st.debugKeptOversized() == (1, 8 << 20))
        for _ in 0..<OversizedStaging.idleFlushes {
            let enc = backend.createCommandEncoder()
            st.flush(into: enc)
        }
        #expect(st.debugKeptOversized() == (0, 0), "empty flushes also age out oversized chunks")

        // 2. trimOversized + hasOversizedInFlight rest flow.
        let deferred = InMemoryStagingBackend()
        deferred.onSubmitEncoder = { _ in }
        let st2 = Staging(backend: deferred)
        func flushNow(_ s: Staging) {
            let enc = deferred.createCommandEncoder() as! InMemoryStagingEncoder
            s.flush(into: enc)
            deferred.submit(enc)
            enc.finishAndRun()
        }
        st2.writeBuffer(buf, offset: 0, data: small)
        flushNow(st2)
        st2.writeBuffer(buf, offset: 0, data: big)
        flushNow(st2)

        // Second oversized write is recyclable and left submitted without finishing yet.
        st2.writeBuffer(buf, offset: 0, data: big)
        let inFlightEnc = deferred.createCommandEncoder() as! InMemoryStagingEncoder
        st2.flush(into: inFlightEnc)
        deferred.submit(inFlightEnc)
        #expect(st2.hasOversizedInFlight, "recyclable oversized chunk reports in-flight before completion")

        inFlightEnc.finishAndRun()
        #expect(!st2.hasOversizedInFlight, "in-flight clears once GPU completes and returns chunk")
        st2.trimOversized()
        #expect(st2.debugKeptOversized() == (0, 0), "trimOversized drops returned and free oversized chunks")
        #expect(st2.debugKeptNormalBytes() == Staging.chunkSize, "trimOversized keeps normal <= 2 MiB chunks")
    }

    @Test("tests.rs: writeTextureRect writes unaligned subrects without clobbering neighbors")
    func writeTextureRectWritesUnalignedSubrectsWithoutClobberingNeighbors() {
        let backend = InMemoryStagingBackend()
        let (w, h) = (32, 16)
        let tex = InMemoryStagingTexture(width: w, height: h, bytesPerPixel: 4)
        let st = Staging(backend: backend)

        func repeatPixel(_ px: [UInt8], count: Int) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(count * 4)
            for _ in 0..<count { out.append(contentsOf: px) }
            return out
        }

        let left = repeatPixel([200, 40, 20, 255], count: 13 * 7)
        let right = repeatPixel([30, 180, 240, 255], count: 11 * 7)
        st.writeTextureRect(tex, x: 2, y: 3, width: 13, height: 7, data: left)
        st.writeTextureRect(tex, x: 17, y: 3, width: 11, height: 7, data: right)
        st.submit()

        // Update only the left sub-rectangle; right sub-rectangle on the same rows must stay intact.
        let left2 = repeatPixel([10, 220, 90, 255], count: 13 * 7)
        st.writeTextureRect(tex, x: 2, y: 3, width: 13, height: 7, data: left2)
        st.submit()

        let pixels = tex.readBytes()
        func px(_ x: Int, _ y: Int) -> [UInt8] {
            let i = (y * w + x) * 4
            return Array(pixels[i..<(i + 4)])
        }
        #expect(px(0, 0) == [0, 0, 0, 0], "untouched corner stays zero")
        #expect(px(2, 3) == [10, 220, 90, 255], "updated left rect top-left")
        #expect(px(14, 9) == [10, 220, 90, 255], "updated left rect bottom-right")
        #expect(px(15, 5) == [0, 0, 0, 0], "gap between rects stays zero")
        #expect(px(17, 3) == [30, 180, 240, 255], "untouched right rect top-left preserved")
        #expect(px(27, 9) == [30, 180, 240, 255], "untouched right rect bottom-right preserved")
    }

    @Test("DirectTexture, DirectTextureRect, setDirectTexture* first-wins, and pending-texture ordering guard")
    func directTextureAndRectHooksAndOrderingGuard() {
        final class DedicatedDirectTexture: StagingTextureHandle, @unchecked Sendable {
            let width: Int
            let height: Int
            let bytesPerPixel: Int = 4
            private let lock = NSLock()
            var rowCalls: Int = 0
            var rectCalls: Int = 0
            var bytes: [UInt8]

            init(width: Int, height: Int) {
                self.width = width
                self.height = height
                self.bytes = [UInt8](repeating: 0, count: width * height * 4)
            }

            func write(x: Int, y: Int, w: Int, h: Int, data: UnsafeRawBufferPointer, isRect: Bool) {
                lock.lock()
                defer { lock.unlock() }
                if isRect { rectCalls += 1 } else { rowCalls += 1 }
                guard let base = data.baseAddress else { return }
                let copyRow = w * 4
                let texRow = width * 4
                for r in 0..<h {
                    let sOff = r * copyRow
                    let dOff = (y + r) * texRow + x * 4
                    for c in 0..<copyRow {
                        bytes[dOff + c] = base.load(fromByteOffset: sOff + c, as: UInt8.self)
                    }
                }
            }
        }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
            func inc() { lock.lock(); value += 1; lock.unlock() }
        }

        let secondRowCalls = Counter()
        let secondRectCalls = Counter()
        Staging.setDirectTexture { tex, y, rows in
            guard let target = tex as? DedicatedDirectTexture else { return false }
            let h = rows.count / (target.width * 4)
            target.write(x: 0, y: y, w: target.width, h: h, data: rows, isRect: false)
            return true
        }
        Staging.setDirectTexture { tex, _, _ in
            guard tex is DedicatedDirectTexture else { return false }
            secondRowCalls.inc()
            return true
        }
        Staging.setDirectTextureRect { tex, x, y, w, h, data in
            guard let target = tex as? DedicatedDirectTexture else { return false }
            target.write(x: x, y: y, w: w, h: h, data: data, isRect: true)
            return true
        }
        Staging.setDirectTextureRect { tex, _, _, _, _, _ in
            guard tex is DedicatedDirectTexture else { return false }
            secondRectCalls.inc()
            return true
        }

        let backend = InMemoryStagingBackend()
        let globalSt = Staging(backend: backend)
        let globalTex = DedicatedDirectTexture(width: 8, height: 4)
        globalSt.writeTextureRect(globalTex, x: 1, y: 1, width: 3, height: 2, data: [UInt8](repeating: 99, count: 3 * 2 * 4))
        #expect(globalTex.rectCalls == 1)
        #expect(secondRectCalls.count == 0)
        #expect(secondRowCalls.count == 0)
        #expect(globalSt.stats.direct == 1)
        #expect(globalSt.stats.chunks == 0)

        // Ordering guard: when a texture already has a pending staged write, a subsequent write to
        // the SAME texture must NOT bypass staging via DirectTexture/DirectTextureRect.
        final class ToggleFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var allow = false
            var enabled: Bool {
                get { lock.lock(); defer { lock.unlock() }; return allow }
                set { lock.lock(); allow = newValue; lock.unlock() }
            }
        }
        let allowDirect = ToggleFlag()
        let directCalls = Counter()
        let orderedSt = Staging(
            backend: backend,
            directTextureRect: { tex, x, y, w, h, data in
                guard allowDirect.enabled, let mem = tex as? InMemoryStagingTexture else { return false }
                directCalls.inc()
                mem.writeRect(from: data, sourceOffset: 0, bytesPerRow: w * 4, x: x, y: y, width: w, height: h)
                return true
            }
        )
        let texA = InMemoryStagingTexture(width: 8, height: 4, bytesPerPixel: 4)
        let texB = InMemoryStagingTexture(width: 8, height: 4, bytesPerPixel: 4)
        // First write to texA stages (direct disabled).
        orderedSt.writeTextureRect(texA, x: 0, y: 0, width: 4, height: 2, data: [UInt8](repeating: 10, count: 4 * 2 * 4))
        #expect(orderedSt.stats.direct == 0)
        #expect(orderedSt.isPending)

        // Enable direct: a second write to texA must STILL stage so it lands after the first write!
        allowDirect.enabled = true
        orderedSt.writeTextureRect(texA, x: 0, y: 0, width: 4, height: 2, data: [UInt8](repeating: 20, count: 4 * 2 * 4))
        #expect(directCalls.count == 0, "pending write on texA must block direct bypass")
        #expect(orderedSt.stats.direct == 0)

        // Meanwhile, an independent texture texB with NO pending writes takes the direct path immediately.
        orderedSt.writeTextureRect(texB, x: 0, y: 0, width: 4, height: 2, data: [UInt8](repeating: 30, count: 4 * 2 * 4))
        #expect(directCalls.count == 1)
        #expect(orderedSt.stats.direct == 1)

        // Flush texA: final pixel value must be 20 (second write), not clobbered by 10!
        orderedSt.submit()
        #expect(texA.readBytes()[0] == 20)
        #expect(texB.readBytes()[0] == 30)

        // After flush, texA has no pending writes and now takes the direct path.
        orderedSt.writeTextureRect(texA, x: 0, y: 0, width: 4, height: 2, data: [UInt8](repeating: 40, count: 4 * 2 * 4))
        #expect(directCalls.count == 2)
        #expect(texA.readBytes()[0] == 40)
    }

    // MARK: - Metal Hardware GPU Tests (Apple Silicon replaceRegion, writeTextureRect & oversized reuse)

    #if canImport(Metal)
    private static func requireMetalDevice() -> (MTLDevice, MTLCommandQueue)? {
        if let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() {
            return (device, queue)
        }
        let allow = ProcessInfo.processInfo.environment["RUNE_ALLOW_NO_GPU"]
        if allow == "1" || allow == "true" || allow == "TRUE" || allow == "yes" {
            FileHandle.standardError.write(Data("skipped: no GPU adapter (RUNE_ALLOW_NO_GPU=1)\n".utf8))
            return nil
        }
        Issue.record("No Metal GPU adapter available (set RUNE_ALLOW_NO_GPU=1 to skip)")
        return nil
    }

    @Test("Metal GPU: writeTextureRect uploads unaligned subrects without clobbering neighbors")
    func metalWriteTextureRectSubrects() throws {
        guard let (device, queue) = Self.requireMetalDevice() else { return }
        let (w, h) = (32, 16)
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        texDesc.storageMode = .shared
        texDesc.usage = [.shaderRead]
        let rawTex = try #require(device.makeTexture(descriptor: texDesc))
        // Zero texture initially
        let zeros = [UInt8](repeating: 0, count: w * h * 4)
        zeros.withUnsafeBytes { ptr in
            rawTex.replace(
                region: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: 0,
                withBytes: ptr.baseAddress!,
                bytesPerRow: w * 4
            )
        }
        let tex = MetalStagingTextureHandle(rawTex, bytesPerPixel: 4)
        let st = Staging(device: device, queue: queue)

        func repeatPixel(_ px: [UInt8], count: Int) -> [UInt8] {
            var out: [UInt8] = []
            out.reserveCapacity(count * 4)
            for _ in 0..<count { out.append(contentsOf: px) }
            return out
        }

        let left = repeatPixel([200, 40, 20, 255], count: 13 * 7)
        let right = repeatPixel([30, 180, 240, 255], count: 11 * 7)
        st.writeTextureRect(tex, x: 2, y: 3, width: 13, height: 7, data: left)
        st.writeTextureRect(tex, x: 17, y: 3, width: 11, height: 7, data: right)
        let cb1 = try #require(queue.makeCommandBuffer())
        st.flush(into: MetalStagingCommandEncoder(commandBuffer: cb1))
        cb1.commit()
        cb1.waitUntilCompleted()

        let left2 = repeatPixel([10, 220, 90, 255], count: 13 * 7)
        st.writeTextureRect(tex, x: 2, y: 3, width: 13, height: 7, data: left2)
        let cb2 = try #require(queue.makeCommandBuffer())
        st.flush(into: MetalStagingCommandEncoder(commandBuffer: cb2))
        cb2.commit()
        cb2.waitUntilCompleted()

        let readback = Readback(device: device, label: "rect readback", width: UInt32(w), height: UInt32(h), bytesPerPixel: 4)
        let cb3 = try #require(queue.makeCommandBuffer())
        readback.copyFrom(commandBuffer: cb3, texture: rawTex)
        cb3.commit()
        let pixels = readback.read(commandBuffer: cb3)
        func px(_ x: Int, _ y: Int) -> [UInt8] {
            let i = (y * w + x) * 4
            return Array(pixels[i..<(i + 4)])
        }
        #expect(px(0, 0) == [0, 0, 0, 0])
        #expect(px(2, 3) == [10, 220, 90, 255])
        #expect(px(14, 9) == [10, 220, 90, 255])
        #expect(px(15, 5) == [0, 0, 0, 0])
        #expect(px(17, 3) == [30, 180, 240, 255])
        #expect(px(27, 9) == [30, 180, 240, 255])
    }

    @Test("Metal GPU: Apple Silicon idle sampled texture writes in place with replaceRegion, falling back while in flight")
    func metalAppleSiliconReplaceRegionIdleAndInFlightFallback() throws {
        guard let (device, queue) = Self.requireMetalDevice() else { return }
        guard device.supportsFamily(.apple1) else { return }

        let tex = try #require(MetalStagingBackend.makeSampledTexture(
            device: device,
            width: 32,
            height: 16,
            pixelFormat: .rgba8Unorm,
            bytesPerPixel: 4,
            label: "apple silicon direct test"
        ))
        #expect(tex.isDirectReplaceable)
        #expect(tex.isIdle)

        let st = Staging(device: device, queue: queue, directTexture: true)

        // 1. Idle sub-rectangle write takes replaceRegion in place with 0 staging chunks allocated!
        var rectData = [UInt8](repeating: 0, count: 10 * 6 * 4)
        for i in stride(from: 0, to: rectData.count, by: 4) {
            rectData[i] = 12
            rectData[i + 1] = 34
            rectData[i + 2] = 56
            rectData[i + 3] = 255
        }
        st.writeTextureRect(tex, x: 4, y: 2, width: 10, height: 6, data: rectData)
        #expect(st.stats.direct == 1)
        #expect(st.stats.chunks == 0)
        #expect(!st.busy)

        // Verify pixels landed immediately via replaceRegion without submitting any command buffer.
        var readback = [UInt8](repeating: 0, count: 32 * 16 * 4)
        readback.withUnsafeMutableBytes { ptr in
            tex.texture.getBytes(
                ptr.baseAddress!,
                bytesPerRow: 32 * 4,
                from: MTLRegionMake2D(0, 0, 32, 16),
                mipmapLevel: 0
            )
        }
        let idx = (2 * 32 + 4) * 4
        #expect(Array(readback[idx..<(idx + 4)]) == [12, 34, 56, 255])
        #expect(Array(readback[0..<4]) == [0, 0, 0, 0])

        // 2. While texture is in flight on the GPU, writeTextureRect falls back to staged blit!
        tex.beginGPUUse()
        #expect(!tex.isIdle)
        let stagedData = [UInt8](repeating: 0xEE, count: 4 * 4 * 4)
        st.writeTextureRect(tex, x: 0, y: 0, width: 4, height: 4, data: stagedData)
        #expect(st.stats.direct == 1, "in-flight texture must stage instead of calling replaceRegion")
        #expect(st.stats.chunks == 1)
        #expect(st.busy)
        tex.endGPUUse()

        let cb = try #require(queue.makeCommandBuffer())
        st.flush(into: MetalStagingCommandEncoder(commandBuffer: cb))
        cb.commit()
        cb.waitUntilCompleted()
        #expect(st.lost == 0)
        #expect(!st.busy)

        readback.withUnsafeMutableBytes { ptr in
            tex.texture.getBytes(
                ptr.baseAddress!,
                bytesPerRow: 32 * 4,
                from: MTLRegionMake2D(0, 0, 32, 16),
                mipmapLevel: 0
            )
        }
        #expect(Array(readback[0..<4]) == [0xEE, 0xEE, 0xEE, 0xEE])
    }

    @Test("Metal GPU: recurring oversized 1080x2400 chunk reuse and trimOversized")
    func metalRecurringOversizedReuseAndTrim() throws {
        guard let (device, queue) = Self.requireMetalDevice() else { return }
        let tex = try #require(MetalStagingBackend.makeSampledTexture(
            device: device,
            width: 1080,
            height: 2400,
            pixelFormat: .rgba8Unorm,
            bytesPerPixel: 4,
            label: "oversized metal test"
        ))
        let st = Staging(device: device, queue: queue)
        let frame = [UInt8](repeating: 0x42, count: 1080 * 2400 * 4)

        for _ in 0..<4 {
            st.writeTextureRows(tex, y: 0, rows: frame)
            let cb = try #require(queue.makeCommandBuffer())
            st.flush(into: MetalStagingCommandEncoder(commandBuffer: cb))
            cb.commit()
            cb.waitUntilCompleted()
        }
        #expect(st.stats.chunks == 2, "1 one-shot + 1 reused 10 MiB chunk on real Metal GPU")
        #expect(st.lost == 0)
        #expect(!st.hasOversizedInFlight)
        #expect(st.debugKeptOversized() == (1, 10 << 20))

        st.trimOversized()
        #expect(st.debugKeptOversized() == (0, 0))

        // Unsubmitted one-shot oversized encoder dropped inside autoreleasepool preserves lost counter.
        let lostSt = Staging(device: device, queue: queue)
        lostSt.writeTextureRows(tex, y: 0, rows: frame)
        autoreleasepool {
            if let unsubmittedCB = queue.makeCommandBuffer() {
                let enc = MetalStagingCommandEncoder(commandBuffer: unsubmittedCB)
                lostSt.flush(into: enc)
                _ = enc
            }
        }
        #expect(lostSt.lost == 1, "unsubmitted Metal one-shot oversized encoder must increment lost")
        #expect(lostSt.debugKeptOversized() == (0, 0))
    }

    @Test("tests.rs (Metal): depth-stencil and out-of-range texture writes stage nothing; far-corner rect stages")
    func metalTextureWritesOutOfRangeOrWithoutBlockSizeStageNothing() throws {
        guard let (device, queue) = Self.requireMetalDevice() else { return }
        let depthDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float_stencil8,
            width: 16,
            height: 16,
            mipmapped: false
        )
        depthDesc.storageMode = .private
        depthDesc.usage = [.renderTarget]
        let depthTex = try #require(device.makeTexture(descriptor: depthDesc))
        let depthHandle = MetalStagingTextureHandle(depthTex, bytesPerPixel: 4)
        #expect(!depthHandle.hasSingleBlockCopySize)

        let st = Staging(device: device, queue: queue)
        st.writeTextureRows(depthHandle, y: 0, rows: [UInt8](repeating: 0, count: 16 * 4 * 2))
        st.writeTextureRect(depthHandle, x: 0, y: 0, width: 4, height: 4, data: [UInt8](repeating: 0, count: 4 * 4 * 4))

        let tex = try #require(MetalStagingBackend.makeSampledTexture(
            device: device,
            width: 32,
            height: 16,
            pixelFormat: .rgba8Unorm,
            bytesPerPixel: 4,
            label: "bounds test"
        ))
        let px = [UInt8](repeating: 7, count: 8 * 8 * 4)
        for (x, y, w, h) in [(30, 0, 4, 4), (0, 14, 4, 4), (32, 0, 1, 1), (Int.max, 0, 1, 1), (0, Int.max, 1, 1), (-1, 0, 2, 2)] {
            st.writeTextureRect(tex, x: x, y: y, width: w, height: h, data: px)
        }
        // Rows from 15: two rows of 32 texels reach past the 16-row texture.
        st.writeTextureRows(tex, y: 15, rows: [UInt8](repeating: 7, count: 32 * 4 * 2))
        #expect(!st.isPending, "nothing staged")
        #expect(st.stats.writes == 0)

        st.writeTextureRect(tex, x: 28, y: 12, width: 4, height: 4, data: px)
        #expect(st.isPending, "a rectangle at the far corner stages")
        let cb = try #require(queue.makeCommandBuffer())
        st.flush(into: MetalStagingCommandEncoder(commandBuffer: cb))
        cb.commit()
        cb.waitUntilCompleted()
        #expect(st.stats.writes == 1)
    }

    @Test("tests.rs (Metal): grow_buffer_past_the_largest_power_of_two_saturates")
    func growBufferPastLargestPowerOfTwoSaturates() {
        guard let (device, _) = Self.requireMetalDevice() else { return }
        var grow = GrowBuffer(
            device: device,
            label: "grow test",
            stride: 16,
            initialCapacity: 4,
            minBytes: 64
        )
        let count = (Int.max >> 1) + 2
        let grew = grow.ensure(device: device, count: count)
        #expect(grew)
        #expect(grow.capacity == count)
        #expect(grow.allocationFailed, "a buffer of saturated size is refused")
    }
    #endif

    @Test("tests.rs: texture_writes_out_of_range_or_without_a_block_size_stage_nothing")
    func textureWritesOutOfRangeOrWithoutBlockSizeStageNothing() {
        final class DepthStencilMockTexture: StagingTextureHandle, @unchecked Sendable {
            let width = 16
            let height = 16
            let bytesPerPixel = 4
            let hasSingleBlockCopySize = false
        }
        let backend = InMemoryStagingBackend()
        let st = Staging(backend: backend)
        let depth = DepthStencilMockTexture()
        st.writeTextureRows(depth, y: 0, rows: [UInt8](repeating: 0, count: 16 * 4 * 2))
        st.writeTextureRect(depth, x: 0, y: 0, width: 4, height: 4, data: [UInt8](repeating: 0, count: 4 * 4 * 4))

        let tex = InMemoryStagingTexture(width: 32, height: 16, bytesPerPixel: 4)
        let px = [UInt8](repeating: 7, count: 8 * 8 * 4)
        for (x, y, w, h) in [(30, 0, 4, 4), (0, 14, 4, 4), (32, 0, 1, 1), (Int.max, 0, 1, 1), (0, Int.max, 1, 1), (-1, 0, 1, 1)] {
            st.writeTextureRect(tex, x: x, y: y, width: w, height: h, data: px)
        }
        // Rows from 15: two rows of 32 texels reach past the 16-row texture.
        st.writeTextureRows(tex, y: 15, rows: [UInt8](repeating: 7, count: 32 * 4 * 2))
        #expect(!st.isPending, "nothing staged")
        #expect(st.stats.writes == 0)

        st.writeTextureRect(tex, x: 28, y: 12, width: 4, height: 4, data: px)
        #expect(st.isPending, "a rectangle at the far corner stages")
        let enc = backend.createCommandEncoder()
        st.flush(into: enc)
        backend.submit(enc)
        #expect(st.stats.writes == 1)
    }

    @Test("tests.rs: row_math_saturates_and_unpad_stops_at_the_data")
    func rowMathSaturatesAndUnpadStopsAtTheData() {
        let align = copyBytesPerRowAlignment
        let maxAligned = (UInt32.max / align) * align
        #expect(paddedRowBytes(width: UInt32.max, bytesPerPixel: 4) == maxAligned, "saturates to the largest aligned stride")
        #expect(paddedRowBytes(width: UInt32.max / 4 + 1, bytesPerPixel: 4) == maxAligned)
        #expect(paddedRowBytes(width: 64, bytesPerPixel: 4) == 256, "unchanged where it fits")

        let data: [UInt8] = [1, 2, 3, 4, 9, 9, 9, 9, 5, 6]
        #expect(unpadRows(data, rowBytes: 4, height: 3, paddedRow: 8) == [1, 2, 3, 4], "the second row isn't whole: stops there")
        #expect(unpadRows(data, rowBytes: 4, height: UInt32.max, paddedRow: UInt32.max) == [1, 2, 3, 4])
        #expect(unpadRows(data, rowBytes: Int.max, height: 2, paddedRow: 8).isEmpty)

        let hugeCount = (Int.max >> 1) + 2
        #expect(nextPowerOfTwoCount(hugeCount) == hugeCount)
    }
}
