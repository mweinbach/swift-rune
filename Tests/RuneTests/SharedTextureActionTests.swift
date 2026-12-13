import Testing
@testable import Rune

@Suite("Submission order of lazily initialized shared Metal textures")
struct SharedTextureActionTests {
    private typealias Cell = LazyTextureInit.Subresource
    private typealias Block = LazyTextureInit.SubresourceRange
    private typealias Actions = MetalTextureActions<Texture>

    private final class Texture {
        let state = LazyTextureInit.Tracker(mips: 4, layers: 3)
        var zeroed = [Cell]()
    }

    private let cell = Cell(mip: 1, layer: 1)
    private let one = Block.single(mip: 1, layer: 1)
    private let all = Block(baseMip: 0, mips: 4, baseLayer: 0, layers: 3)

    private func submit(_ batch: Actions) {
        batch.submit { texture, range in
            texture.state.stepWith(.read(range)) { effects in
                for case .clearSubresource(let cell) in effects { texture.zeroed.append(cell) }
            }
        } mark: { texture, range in
            _ = texture.state.step(.writeFull(range))
        } invalidate: { texture, cell in
            texture.state.markDiscarded(cell)
        }
        #expect(batch.isEmpty)
    }

    @Test func rangeExcludesOneCellExactlyAcrossEdgesAndCorners() {
        let input = Block(baseMip: 12, mips: 5, baseLayer: 6, layers: 3)
        var original = Set<Cell>()
        input.forEachSubresource { original.insert($0) }
        for layer in 5...9 {
            for mip in 11...17 {
                let missing = Cell(mip: UInt32(mip), layer: UInt32(layer))
                let parts = input.without(missing)
                #expect(parts.count <= 4)
                var cells = Set<Cell>()
                for part in parts {
                    #expect(input.covers(part))
                    part.forEachSubresource { value in
                        let unique = cells.insert(value).inserted
                        #expect(unique)
                    }
                }
                #expect(cells == original.subtracting([missing]))
            }
        }
        #expect(one.without(cell).isEmpty)
        let overflow = Block(baseMip: .max - 2, mips: 4, baseLayer: .max - 2, layers: 7)
        #expect(!overflow.contains(.init(mip: .max, layer: .max)))
        #expect(overflow.without(.init(mip: .max - 1, layer: .max - 1)).count == 2)
    }

    @Test func trackerTranslatesViewsAndRevertsFailedWrites() throws {
        enum Failed: Error { case upload }
        let texture = Texture()
        let view = try #require(texture.state.view(.init(baseMip: 1, mips: 2, baseLayer: 1, layers: 2)))
        let extent = Block(baseMip: 0, mips: .max, baseLayer: 0, layers: .max)
        #expect(view.uninitialized(in: extent).count == 4)
        let write = Block.single(mip: 0, layer: 0)
        #expect(view.rootRange(write) == one)
        #expect(throws: Failed.self) {
            try view.stepWith(.writePartial(write)) { effects in
                #expect(effects == [.clearSubresource(.init(mip: 0, layer: 0))])
                throw Failed.upload
            }
        }
        #expect(texture.state.isUninit(cell))
        view.stepWith(.writeFull(write)) { effects in #expect(effects.isEmpty) }
        #expect(!texture.state.isUninit(cell))
        #expect(view.uninitialized(in: extent).count == 3)
        #expect(texture.state.uninitialized(in: all).count == 11)
        #expect(view.uninitialized(in: .single(mip: 99, layer: 0)).isEmpty)
    }

    @Test func onlySubmittedCopiesAffectLaterReads() {
        for doSubmit in [false, true] {
            let texture = Texture()
            let write = Actions(), read = Actions()
            read.read(texture, one) { _ in Issue.record("Unexpected in-stream clear") }
            write.initialize(texture, one)
            #expect(texture.state.isUninit(cell))
            if doSubmit { submit(write) }
            submit(read)
            #expect(texture.zeroed == (doSubmit ? [] : [cell]))
            #expect(!texture.state.isUninit(cell))
        }
    }

    @Test func partialFirstWriteZerosOnlyUnreadMipAndLayer() {
        let texture = Texture(), batch = Actions()
        batch.initialize(texture, one)
        batch.read(texture, all) { _ in Issue.record("Unexpected discard") }
        batch.read(texture, one) { _ in Issue.record("Unexpected discard") }
        submit(batch)
        #expect(texture.zeroed.count == 11)
        #expect(!texture.zeroed.contains(cell))
        #expect(!texture.state.hasUninit)
    }

    @Test func discardAndReattachObserveInStreamOrder() {
        let texture = Texture(), batch = Actions()
        batch.initialize(texture, all)
        batch.discard(texture, cell)
        #expect(!batch.initialized(texture, cell))
        #expect(batch.initialized(texture, .init(mip: 2, layer: 1)))
        #expect(batch.prepareAttachment(texture, cell, load: .load, uninitialized: false))
        #expect(batch.prepareAttachment(texture, cell, load: .dontCare, uninitialized: false))
        #expect(!batch.prepareAttachment(texture, cell, load: .clear, uninitialized: true))
        var clears = [Cell]()
        batch.read(texture, all) { clears.append($0) }
        #expect(clears == [cell])
        #expect(!batch.discarded(texture, cell))
        submit(batch)
        #expect(texture.zeroed.isEmpty)
        #expect(!texture.state.hasUninit)
        batch.discard(texture, cell)
        submit(batch)
        #expect(texture.state.uninitialized(in: all) == [cell])
        #expect(!batch.prepareAttachment(texture, cell, load: .load, uninitialized: true))
        batch.initialize(texture, one)
        submit(batch)
        #expect(texture.zeroed == [cell])
    }
}

#if canImport(Dispatch) && !os(WASI)
import Dispatch
import Foundation

extension SharedTextureActionTests {
    @Test func firstWritePublishesOnlyAfterItsCallbackFinishes() {
        let state = LazyTextureInit.Tracker(mips: 1, layers: 1)
        let full = Block.single(mip: 0, layer: 0)
        let started = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        let result = state.stepWith(.writePartial(full)) { effects in
            #expect(effects == [.clearSubresource(.init(mip: 0, layer: 0))])
            Thread.detachNewThread {
                started.signal()
                let read = state.step(.read(full))
                #expect(read.isEmpty)
                done.signal()
            }
            #expect(started.wait(timeout: .now() + 5) == .success)
            #expect(done.wait(timeout: .now() + .milliseconds(30)) == .timedOut)
            return 37
        }
        #expect(result == 37)
        #expect(done.wait(timeout: .now() + 5) == .success)
        #expect(!state.hasUninit)
    }
}
#endif
