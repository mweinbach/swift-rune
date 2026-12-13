import Testing
@testable import Rune

@Suite("Reusable flattening storage")
struct MemoBufferReuseTests {
    private struct Model {
        let memoized: Bool
        var move = 0
        var show = true
    }

    private func make(_ memoized: Bool) -> Runtime<Model> {
        Runtime(state: Model(memoized: memoized), viewport: Vec2(500, 540), pixelScale: 1) { model, _ in
            var root: El<Model> = col().key("workspace").wFull().gap(1)
            root = root.child(el().size(24, Float(model.move + 1)))
            if model.show {
                func list() -> El<Model> {
                    var items: El<Model> = col().key("items").wFull().h(384)
                    for index in 0..<96 {
                        items = items.child(el().key("li-\(index)").size(120, 4)
                            .child(el().key("descendant").size(60, 3)))
                    }
                    return col().wFull().h(384).child(items)
                }
                let content = model.memoized
                    ? memo("long-list-memo", 1, build: list) : list().key("long-list-memo")
                root = root.child(content)
            }
            return root
        }
    }

    private func storage<T>(_ array: [T]) -> UInt {
        array.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
    }

    private func longPathPointer(_ runtime: Runtime<Model>) -> UInt? {
        let path = "/@workspace/@long-list-memo/@items/@li-95/@descendant"
        guard let i = runtime.nodeByPath[path] else { return nil }
        return runtime.flatNodes[i].path.utf8.withContiguousStorageIfAvailable { UInt(bitPattern: $0.baseAddress) }
    }

    @Test func heightProbeAndSteadyAncestorMovementKeepBothNodeBuffers() throws {
        let memoized = make(true), fresh = make(false)
        for client in [memoized, fresh] {
            for tick in 0..<4 {
                client.update { state, _ in state.move = tick }
                _ = client.frame(at: Double(tick) / 120)
            }
        }
        #expect(memoized.replayedFlatMemoNodes == 193)
        let longPath = try #require(longPathPointer(memoized))
        let published = storage(memoized.flatNodes)
        let spare = storage(memoized.spareFlatNodes)
        #expect(published != spare)
        #expect(memoized.contentHeight() == fresh.contentHeight())
        #expect(storage(memoized.flatNodes) == published)
        #expect(storage(memoized.spareFlatNodes) == spare)
        #expect(memoized.spareFlatNodes.capacity >= memoized.flatNodes.count)
        for tick in 4..<8 {
            for client in [memoized, fresh] {
                client.update { state, _ in state.move = tick }
                _ = client.frame(at: Double(tick) / 120)
            }
            #expect(longPathPointer(memoized) == longPath)
            #expect(storage(memoized.flatNodes) == (tick.isMultiple(of: 2) ? spare : published))
            #expect(storage(memoized.spareFlatNodes) == (tick.isMultiple(of: 2) ? published : spare))
            #expect(memoized.flatNodes.map(\.targetRect) == fresh.flatNodes.map(\.targetRect))
        }

        // A quiet detach parks the projection without leaving its slot paths
        // published. Clearing the memo cache forces the cold path.
        for (time, clear) in [(0.1, false), (0.3, true)] {
            for client in [memoized, fresh] {
                client.update { state, _ in state.show = false }
                _ = client.frame(at: time)
            }
            #expect(memoized.flatMemoPaths.isEmpty)
            #expect(longPathPointer(memoized) == nil)
            #expect(memoized.memo.parkedMemoStatistics.count == 1)
            if clear { memoized.clearMemo() }
            let splices = memoized.memo.parkedMemoStatistics.splices
            for client in [memoized, fresh] {
                client.update { state, _ in state.show = true }
                _ = client.frame(at: time + 0.1)
            }
            #expect(memoized.replayedFlatMemoNodes == (clear ? 0 : 193))
            #expect(memoized.memo.parkedMemoStatistics.splices == splices + (clear ? 0 : 1))
            #expect(memoized.memo.parkedMemoStatistics.count == 0)
            #expect(longPathPointer(memoized) != nil)
            #expect(memoized.flatNodes.map(\.targetRect) == fresh.flatNodes.map(\.targetRect))
        }
    }
}
