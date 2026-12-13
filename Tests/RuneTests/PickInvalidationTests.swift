// crates/rune/src/runtime/{elements,frame/latch}.rs
import Testing
@testable import Rune

@Suite("Pick invalidation during clean host updates")
struct PickInvalidationTests {
    private func prepare() -> Runtime<Int> {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(100, 80)) { _, _ in el().sizeFull().key("body") }
        _ = rt.frame(at: 0)
        rt.markNeedsCommit()
        return rt
    }

    @Test func preexistingDirtyStateCannotMaskACommittedPickCallback() {
        let rt = prepare()
        #expect(!rt.updateIf { _, _ in false })
        let stale = rt.updateIf { _, tx in
            tx.readLayout("body") { (s: inout Int, rect, _) in
                if rect != nil { s += 1 }
            }
            return false
        }
        #expect(stale && rt.state == 1)
        let ordered = rt.updateIfOrdered { _, tx in
            tx.readElements { (s: inout Int, elements, _) in
                if !elements.isEmpty { s += 1 }
            }
            return false
        }
        #expect(ordered.stale && rt.state == 2)
    }

    @Test func independentLiveOnlyPickDoesNotInvalidateAnAlreadyDirtyWindow() {
        let rt = prepare()
        let stale = rt.updateIf { _, tx in
            tx.readLayout("body") { (s: inout Int, _, tx) in s += 1; tx.liveOnly() }
            return false
        }
        #expect(!stale && rt.state == 1)
        let mixed = rt.updateIf { _, tx in
            tx.readLayout("body") { (s: inout Int, _, _) in s += 1 }
            tx.readLayout("body") { (s: inout Int, _, tx) in s += 1; tx.liveOnly() }
            return false
        }
        #expect(mixed && rt.state == 3)
    }

    @Test func aSynchronousResourceReadInvalidatesEvenWhenTheResultIsNil() {
        let rt = prepare()
        let stale = rt.updateIf { _, tx in
            tx.readGpuResources { (s: inout Int, usage, tx) in
                if usage == nil { s += 1 }
                tx.liveOnly()
            }
            return false
        }
        #expect(stale && rt.state == 1)
        rt.setGpuResourcesHosted(true)
        #expect(!rt.updateIf { _, tx in
            tx.readGpuResources { (s: inout Int, _, _) in s += 1 }
            return false
        })
        #expect(rt.hasPendingGpuResourceReads && rt.state == 1)
        #expect(rt.deliverGpuResourceReads(nil) && rt.state == 2)
    }
}
