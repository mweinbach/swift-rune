import Testing
@testable import Rune

@Suite("Fences for shared texture slots")
struct SharedTextureFenceTests {
    @Test func theCapturedUsesCanCompleteWhileThePageIsBusy() {
        let uses = MetalResourceUseCounter()
        #expect(uses.captureFence() == .idle)
        let first = MetalSubmissionKeep()
        first.use(uses)
        var fence = uses.captureFence()
        #expect(!uses.isFenceComplete(signaled: 10, fence: &fence))
        first.stampSubmit(10)
        #expect(!uses.isFenceComplete(signaled: 9, fence: &fence))
        #expect(fence == .submission(10))

        let second = MetalSubmissionKeep()
        second.use(uses)
        second.stampSubmit(11)
        #expect(uses.activeCount == 2)
        #expect(uses.isFenceComplete(signaled: 10, fence: &fence))
        #expect(fence == .idle)

        var aborted: MetalSubmissionKeep? = MetalSubmissionKeep()
        aborted?.use(uses)
        var abortFence = uses.captureFence()
        aborted = nil
        #expect(!uses.isFenceComplete(signaled: 10, fence: &abortFence))
        #expect(abortFence == .submission(11))
        #expect(uses.isFenceComplete(signaled: 11, fence: &abortFence))

        let recording = MetalSubmissionKeep()
        recording.use(uses)
        var overlap = uses.captureFence()
        let newer = MetalSubmissionKeep()
        newer.use(uses)
        recording.stampSubmit(12)
        #expect(!uses.isFenceComplete(signaled: 11, fence: &overlap))
        #expect(overlap == .submission(12))
        #expect(uses.isFenceComplete(signaled: 12, fence: &overlap))
        #expect(overlap == .idle)
        for command in [first, second, recording, newer] { command.clearForReuse() }
        #expect(uses.activeCount == 0)
        #expect(uses.captureFence() == .idle)
    }

    @Test func transferToACommandBufferCarriesTheOriginalSlotAndRelease() {
        let texture = MetalResourceUseCounter()
        let pass = MetalSubmissionKeep()
        let command = MetalSubmissionKeep()
        pass.use(texture)
        pass.use(texture)
        var fence = texture.captureFence()
        #expect(texture.activeCount == 1)
        command.append(contentsOf: pass)
        pass.clearForReuse()
        #expect(!texture.isFenceComplete(signaled: 100, fence: &fence))
        command.stampSubmit(14)
        #expect(!texture.isFenceComplete(signaled: 13, fence: &fence))
        #expect(fence == .submission(14))
        #expect(texture.isFenceComplete(signaled: 14, fence: &fence))
        command.clearForReuse()
        #expect(texture.activeCount == 0)
    }

    @Test func manualAndCommandReadersRetireIndependently() {
        let resource = MetalResourceUseCounter()
        resource.increment()
        let command = MetalSubmissionKeep()
        command.use(resource)
        var fence = resource.captureFence()
        command.stampSubmit(2)
        #expect(!resource.isFenceComplete(signaled: 2, fence: &fence))
        resource.decrement()
        resource.increment()
        #expect(resource.isFenceComplete(signaled: 2, fence: &fence))
        #expect(resource.activeCount == 2)
        resource.decrement()
        command.clearForReuse()
        #expect(resource.activeCount == 0)
    }

    @Test func tailReclaimIgnoresYoungerReadsUntilTheirOwnFence() {
        let readers = DeviceTailReaders()
        var first: DeviceTailRead? = DeviceTailRead(readers: [readers])
        var captured = readers.capture()
        #expect(!readers.complete(&captured))
        let newer = DeviceTailRead(readers: [readers])
        var next = readers.capture()
        withExtendedLifetime(first) { #expect(!readers.complete(&next)) }
        first = nil
        withExtendedLifetime(newer) {
            #expect(!readers.idle)
            #expect(readers.complete(&captured))
            #expect(!readers.complete(&next))
        }
    }

    @Test func anUnfencedReaderPreventsIndividualSlotReuse() {
        let readers = DeviceTailReaders()
        var hold: DeviceTailRead? = DeviceTailRead(readers: [readers])
        var captured = readers.capture()
        hold?.invalidate()
        hold = nil
        #expect(!readers.idle)
        #expect(!readers.complete(&captured))
    }
}
