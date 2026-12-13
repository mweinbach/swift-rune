import Testing
import Rune
@testable import RuneMermaid

@MainActor
@Suite("Streaming Mermaid fence ownership", .serialized)
struct MermaidFenceTests {
    private let head = "flowchart TD\n  A[Start] --> B[Next]\n"
    private let id = FenceId(document: 7, index: 0, offset: 0)
    private let style = MermaidTheme.neutral(dark: true)

    private func reset() {
        MermaidScenes.clearCache()
        MermaidScenes.fencesSlot().withValue { $0 = MermaidScenes.Fences() }
    }

    private func draw(_ source: String, style: MermaidTheme? = nil, id: FenceId? = nil)
        -> Result<FenceDrawing<Void>, MermaidError> {
        let paint = style ?? self.style
        return tryRenderStreamingFence(source, style: paint, hover: .edges, color: paint.text, fence: id ?? self.id)
    }

    private func keys(_ drawing: FenceDrawing<Void>) -> Set<String> {
        let runtime = Runtime(state: (), viewport: Vec2(600, 600)) { _, _ in drawing.el }
        _ = runtime.frame(at: 0)
        return Set(runtime.elements().filter { !$0.exiting }.compactMap(\.key))
    }

    @Test func realItemLimitHoldsOnlyWithinALiveFence() throws {
        reset()
        let small = style.maxItems(3)
        let failing = head + "  B --> C[Done]\n"
        let first = try draw(head, style: small).get()
        #expect(!first.held)
        let held = try draw(failing, style: small).get()
        #expect(held.held)
        let builds = MermaidScenes.buildCount
        let again = try draw(failing, style: small).get()
        #expect(again.held)
        #expect(MermaidScenes.buildCount == builds)
        let closed: El<Void>? = renderStreamed(failing, style: small, hover: .edges, color: small.text)
        #expect(closed == nil)
        for other in [FenceId(document: 8, index: 0, offset: 0),
                      FenceId(document: 7, index: 1, offset: 0), FenceId(document: 7, index: 0, offset: 8)] {
            #expect((try? draw(failing, style: small, id: other).get()) == nil)
        }
        let repaired = try draw(head + "  %% comment\n", style: small).get()
        #expect(!repaired.held)
        forgetFence(id)
        #expect((try? draw(failing, style: small).get()) == nil)
        #expect(try !draw(head, style: small).get().held)

        // Creating a native runtime may load fonts and advance their epoch.
        // Inspect the drawings after all same-epoch fence updates.
        let firstKeys = keys(first)
        let heldKeys = keys(held)
        #expect(firstKeys == heldKeys)
        #expect(["n:A", "n:B", "e:A>B"].allSatisfy(heldKeys.contains))
        #expect(!heldKeys.contains("n:C"))
        #expect(keys(repaired) == firstKeys)
    }

    @Test func anAppendedLineAfterAHeldFailureReplacesTheDrawing() throws {
        reset()
        let first = try draw(head).get()
        let slot = MermaidScenes.fencesSlot()
        let good = try #require(slot.value.slots.first)
        let failedLine = head + "  B --> C[Done]"
        // A real item limit cannot recover simply by adding more nodes.
        // Seed the cache with the result of a transient failed layout.
        let failed = MermaidScenes.Lookup(src: failedLine, style: style, hover: (.edges, style.text),
                                          growing: true, hash: 0)
        slot.withValue {
            $0.store(id, key: failed, postEpoch: failed.fontEpoch,
                     built: good.built, held: true, good: good.key.src)
        }
        let held = try draw(failedLine).get()
        let recovered = try draw(failedLine + "\n  C --> D[Last]\n").get()
        #expect(held.held && !recovered.held)
        let original = keys(first)
        let newer = keys(recovered)
        #expect(keys(held) == original)
        #expect(original.isSubset(of: newer))
        #expect(["n:C", "n:D", "e:B>C", "e:C>D"].allSatisfy(newer.contains))
    }

    @Test func fontOrWebGenerationChangesInvalidateTheHeldScene() throws {
        reset()
        let small = style.maxItems(3)
        _ = try draw(head, style: small).get()
        #expect(try draw(head + "  B --> C\n", style: small).get().held)
        let slot = MermaidScenes.fencesSlot()
        let previous = try #require(slot.value.slots.first)
        for fontChanged in [true, false] {
            var cache = slot.value
            let old = previous.key
            let new = MermaidScenes.Lookup(src: old.src, style: old.style,
                                           hover: old.hover, growing: true, hash: 0,
                                           fontEpoch: old.fontEpoch &+ (fontChanged ? 1 : 0),
                                           webGeneration: old.webGeneration &+ (fontChanged ? 0 : 1))
            let prior = cache.touch(id, key: new, at: 1)
            #expect(prior == nil)
            #expect(cache.slots.count == 1)
            #expect(cache.slots.first?.held == false)
            #expect(cache.slots.first?.built.shared == nil)
        }
    }

    @Test func eachCompletedLineBuildsOnceAndTracksItsOwnBytes() throws {
        reset()
        let first = try draw(head).get()
        let builds = MermaidScenes.buildCount
        #expect(builds > 0)
        #expect(try !draw(head + "\r\n").get().held)
        #expect(MermaidScenes.buildCount == builds)
        let next = try draw(head + "  B --> C[Done]\n").get()
        #expect(MermaidScenes.buildCount == builds + 1)
        #expect(keys(first).isSubset(of: keys(next)))
        #expect(keys(next).contains("n:C"))
        let cache = MermaidScenes.fencesSlot().value
        let entry = try #require(cache.slots.first)
        let scene = try #require(entry.built.scene)
        let expected = MemoryLayout<MermaidScenes.Fences.Slot>.stride + entry.key.src.utf8.count
            + (entry.goodSource?.utf8.count ?? 0) + MermaidScenes.sceneBytesFor(scene)
            + (entry.built.memory?.heapBytes() ?? 0)
        #expect(entry.bytes == expected)
        #expect(cache.trackedBytes == Int64(expected))
    }

    @Test func singleLineAndCRLFFencesDoNotReuseARewrittenLineOrStyle() throws {
        reset()
        #expect((try? draw("").get()) == nil)
        #expect(try !draw("flowchart TD; A\n").get().held)
        let crlf = "flowchart TD\r\n  A --> B\r\n"
        let small = style.maxItems(3)
        #expect(try !draw(crlf, style: small).get().held)
        let builds = MermaidScenes.buildCount
        #expect(try !draw(crlf + "\r\n", style: small).get().held)
        #expect(MermaidScenes.buildCount == builds)
        #expect(try draw(crlf + "  B --> C\n", style: small).get().held)
        #expect((try? draw("flowchart TD\r\n  A --> B --> C\n", style: small).get()) == nil)
        _ = try draw(head, style: small).get()
        let changed = MermaidTheme.neutral(dark: false).maxItems(3)
        #expect((try? draw(head + "  B --> C\n", style: changed).get()) == nil)
        #expect((try? draw("unsupported\n", style: small).get()) == nil)
    }

    @Test func trimmingExpiredFencesReleasesTheirSlotCapacity() throws {
        var cache = MermaidScenes.Fences()
        let key = MermaidScenes.Lookup(src: head, style: style, hover: nil, growing: true)
        for i in 0..<MermaidScenes.Fences.limit {
            _ = cache.touch(FenceId(document: 3, index: i, offset: 0), key: key, at: 1)
        }
        let oldCapacity = cache.slots.capacity
        let survivor = try #require(cache.slots.first?.id)
        _ = cache.touch(survivor, key: key, at: 2)
        cache.trim(at: 4_098)
        #expect(cache.slots.map(\.id) == [survivor])
        #expect(cache.slots.capacity < oldCapacity)
    }

    @Test func inactiveSlotsExpireAndTheNinthFenceEvictsOnlyTheOldest() throws {
        reset()
        let ids = (0..<9).map { FenceId(document: 1, index: $0, offset: 0) }
        for id in ids.prefix(8) { _ = try draw(head, id: id).get() }
        _ = try draw(head, id: ids[0]).get()
        _ = try draw(head, id: ids[8]).get()
        let slot = MermaidScenes.fencesSlot()
        let kept = slot.value.slots.map(\.id)
        #expect(kept.count == 8 && kept.contains(ids[0]) && !kept.contains(ids[1]))
        slot.withValue { cache in
            let selected = cache.slots[0]
            _ = cache.touch(selected.id, key: selected.key, at: 2)
            cache.trim(at: 4_098)
            #expect(cache.slots.contains { $0.id == selected.id })
            cache.trim(at: 4_099)
            #expect(!cache.slots.contains { $0.id == selected.id })
            #expect(cache.trackedBytes == cache.slots.reduce(Int64(0)) { $0 + Int64($1.bytes) })
        }
        for id in ids { forgetFence(id) }
        #expect(slot.value.slots.isEmpty && slot.value.trackedBytes == 0)
    }
}
